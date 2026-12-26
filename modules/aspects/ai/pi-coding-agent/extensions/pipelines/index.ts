// extensions/pipelines/index.ts
// pi-pipelines: interactive subagents + gated dependency pipelines.
import type { ExtensionAPI } from "@mariozechner/pi-coding-agent";
import { StringEnum, Type } from "@mariozechner/pi-ai";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { discoverAgents } from "./agents.ts";
import { currentBackend, getRun, listRuns, resumePaneRun, spawnRun, stopRun, type ResolvedSpawn } from "./backends.ts";
import { registerCommands } from "./commands.ts";
import {
  loadConfig,
  parentModelFor,
  resolveBtwTools,
  resolveModel,
  resolvePaneConfig,
  resolvePersistentMax,
  resolveStallGraceMs,
  subDir,
} from "./config.ts";
import { createBtwController } from "./btw-controller.ts";
import { registerSpecialistTools } from "./specialists.ts";
import { newId } from "./ids.ts";
import { PipelineEngine, type PipelineHooks, type PipelineState, type StageSpec, type StageState, applyStageDefaults } from "./pipeline.ts";
import { buildResearchTask, chooseResearchAgent } from "./research.ts";
import { createSessionModel, envModel, safeModelFrom } from "./session-model.ts";
import { isCreditLimitError } from "./child-helpers.ts";
import { log } from "./log.ts";
import { savePipeline } from "./store.ts";
import type { CompletionResult, RunHandle } from "./types.ts";
import { registerWidget, type WidgetModel } from "./widget.ts";
import { registerTmlDashboard } from "./tml-dashboard.ts";
import { createCardSync, pipelineCards } from "./tuios-cards.ts";
import { isPlanTodosEvent, PLAN_TODOS_EVENT, planCards } from "./plan-cards.ts";
import { createTuiosFeed } from "./tuios-feed.ts";
import { applyDashboardAction } from "./dashboard-actions.ts";

const EXT_DIR = dirname(fileURLToPath(import.meta.url));
const CHILD_EXT = join(EXT_DIR, "child.ts");
const THINKING_LEVELS = ["off", "minimal", "low", "medium", "high", "xhigh", "max"] as const;

function hasAgent(availableAgents: string[], name: string): boolean {
  return availableAgents.includes(name);
}

export function buildPlanPresetStages(goal: string, availableAgents: string[]): StageSpec[] {
  const scout = hasAgent(availableAgents, "scout") ? "scout" : hasAgent(availableAgents, "planner") ? "planner" : "worker";
  const planner = hasAgent(availableAgents, "planner") ? "planner" : "scout";
  const worker = hasAgent(availableAgents, "worker") ? "worker" : "coder";
  const reviewer = hasAgent(availableAgents, "adversarial-qa") ? "adversarial-qa" : hasAgent(availableAgents, "reviewer") ? "reviewer" : "scout";
  const tester = hasAgent(availableAgents, "test-automation-engineer") ? "test-automation-engineer" : hasAgent(availableAgents, "visual-tester") ? "visual-tester" : "scout";

  return [
    {
      id: "scout",
      agent: scout,
      task: `Survey repository context for this goal: ${goal}\n\nOutput: 1) key findings first, 2) relevant file paths and symbols, 3) constraints or existing patterns to preserve, 4) recommended next step for planning. Max ~300 words.`,
    },
    {
      id: "plan",
      agent: planner,
      task: `Produce an implementation plan for: ${goal}\n\nScout context:\n{stage:scout}\n\nOutput: 1) one-paragraph approach, 2) numbered todos (max 15, each concrete and verifiable), 3) top-3 risks.`,
      dependsOn: ["scout"],
    },
    { id: "confirm", gate: true, task: "Review the plan with the user before implementation.", dependsOn: ["plan"] },
    {
      id: "implement",
      agent: worker,
      task: `Implement the approved plan for: ${goal}\n\nPlan/context:\n{stage:plan}`,
      dependsOn: ["confirm"],
    },
    {
      id: "review",
      agent: reviewer,
      task: `Review the implementation for: ${goal}\n\nImplementation summary:\n{stage:implement}`,
      dependsOn: ["implement"],
    },
    {
      id: "test",
      agent: tester,
      task: `Verify/test the implementation for: ${goal}\n\nReview notes:\n{stage:review}`,
      dependsOn: ["review"],
    },
  ];
}

function clip(text: string, n = 8000): string {
  return text.length > n ? `${text.slice(0, n)}\n…(truncated ${text.length - n} chars)` : text;
}

function agentRoot(): string {
  return process.env.PI_CODING_AGENT_DIR ?? join(homedir(), ".pi", "agent");
}

function skillPath(skillName: string): string {
  if (skillName.startsWith("/")) return skillName;
  return join(agentRoot(), "skills", skillName, "SKILL.md");
}

function extensionPath(extensionName: string): string {
  if (extensionName.startsWith("/")) return extensionName;
  return join(agentRoot(), "extensions", extensionName);
}

type StandaloneSteer = "always" | "pane-only" | "never";

interface RunMeta {
  handle: RunHandle;
  req: ResolvedSpawn;
  stageLabel?: string; // `${pipelineId}:${stageId}` when spawned by a pipeline
  retained?: boolean; // settled and kept (pinged, or idle persistent specialist)
  ping?: string;
}

export default function pipelinesExtension(pi: ExtensionAPI): void {
  const cwd = process.cwd();
  const agents = discoverAgents(cwd);
  const cfg = loadConfig();
  // Children inherit the caller's model unless a stage, agent or config says otherwise.
  // Seeded from the env, updated from pi's context when the model changes.
  const sessionModel = createSessionModel(envModel());
  pi.on("session_start", (_event, ctx) => sessionModel.observe(safeModelFrom(ctx)));
  pi.on("model_select", (event, ctx) => sessionModel.observe(event?.model ?? safeModelFrom(ctx)));
  const byName = new Map(agents.map((agent) => [agent.name, agent]));
  const runs = new Map<string, RunMeta>();
  const stageSessions = new Map<string, string>();
  pi.on("session_shutdown", async () => {
    const ids = new Set([...runs.keys(), ...listRuns().map((run) => run.handle.id)]);
    runs.clear();
    const stopping = [...ids].map(stopRun);
    closeBtw();
    await Promise.all(stopping);
  });

  function steer(kind: string, text: string, details?: Record<string, unknown>): void {
    try {
      pi.sendMessage(
        { customType: "pipelines", content: text, display: true, details: { kind, ...details } },
        { triggerTurn: true, deliverAs: "steer" },
      );
    } catch {
      // Steering is advisory; do not break child/pipeline completion if pi rejects it during teardown.
    }
  }

  function makeResolved(
    id: string,
    opts: {
      name: string;
      agentName?: string;
      task: string;
      model?: string;
      thinking?: string;
      tools?: string[];
      skills?: string[];
      extensions?: string[];
      systemPromptAppend?: string;
      autoExit?: boolean;
      sessionPath?: string;
      persistent?: boolean;
    },
  ): ResolvedSpawn {
    const agent = opts.agentName ? byName.get(opts.agentName) : undefined;
    if (opts.agentName && !agent) {
      throw new Error(`Unknown agent "${opts.agentName}". Available: ${agents.map((a) => a.name).join(", ")}`);
    }
    const harness = agent?.cli ?? "pi";
    return {
      id,
      name: opts.name,
      agentName: opts.agentName ?? agent?.name,
      agent,
      task: opts.task,
      cwd: agent?.cwd ?? cwd,
      harness,
      // Precedence: stage/run override → agent definition → config → parent session.
      // The parent fallback (pi harness only) is what keeps children on a model
      // the caller can actually use.
      model: resolveModel(cfg, opts.agentName, agent?.model, opts.model, parentModelFor(harness, sessionModel.current())),
      thinking: opts.thinking ?? agent?.thinking,
      tools: opts.tools ?? agent?.tools,
      skills: (opts.skills ?? agent?.skills)?.map(skillPath),
      extensions: (opts.extensions ?? agent?.extensions)?.map(extensionPath),
      systemPromptAppend: opts.systemPromptAppend,
      // A retained specialist runs each task one-shot so its pane is free to
      // resume between tasks; the backend keeps the pane itself.
      autoExit: opts.persistent ? true : (opts.autoExit ?? agent?.autoExit ?? true),
      childExtPath: CHILD_EXT,
      sessionPath: opts.sessionPath,
      panePlacement: resolvePaneConfig(cfg),
      retainPane: opts.persistent,
    };
  }

  function steerResultStandalone(id: string, handle: RunHandle, result: CompletionResult): void {
    if (result.reason === "ping") {
      steer(
        "help",
        `Subagent "${handle.name}" needs help: ${result.ping?.message ?? ""}\nResume with subagent_resume({ id: "${id}", message: "..." })`,
        { runId: id },
      );
      return;
    }
    if (result.reason === "error") {
      steer("failure", `Subagent "${handle.name}" FAILED: ${result.errorMessage ?? "unknown error"}`, { runId: id });
      return;
    }
    steer("result", `Subagent "${handle.name}" done:\n${result.output ?? ""}`, {
      runId: id,
      backend: handle.backend,
      sessionPath: handle.sessionPath,
    });
  }

  function shouldSteerStandalone(policy: StandaloneSteer, handle: RunHandle): boolean {
    return policy === "always" || (policy === "pane-only" && handle.backend === "pane");
  }

  function watchCompletion(
    handle: RunHandle,
    req: ResolvedSpawn,
    stageLabel?: string,
    standaloneSteer: StandaloneSteer = "pane-only",
  ): void {
    runs.set(handle.id, { handle, req, stageLabel });
    if (stageLabel && handle.sessionPath) stageSessions.set(stageLabel, handle.sessionPath);
    handle.completion
      .then((result) => {
        if (runs.get(handle.id)?.handle !== handle) return;
        const isCreditLimit =
          result.isCreditLimit === true ||
          (result.errorMessage ? isCreditLimitError(result.errorMessage) : false);
        if (isCreditLimit) {
          log("error", "credit_limit", { id: handle.id, stageLabel, error: result.errorMessage });
          // The engine's schedule() gate stops further spawning; surface the
          // billing error here for visibility. No hard cancel — the human can
          // break the glass with pipeline_cancel or pipeline_proceed.
          if (!stageLabel) {
            steer(
              "failure",
              `CREDIT LIMIT: ${result.errorMessage ?? "Insufficient balance"}. No further work will spawn.`,
              { runId: handle.id, stageLabel },
            );
            runs.delete(handle.id);
            return;
          }
        }
        if (!stageLabel) {
          if (shouldSteerStandalone(standaloneSteer, handle)) steerResultStandalone(handle.id, handle, result);
          if (result.reason === "ping" || req.retainPane) runs.set(handle.id, { handle, req, retained: true, ping: result.reason === "ping" ? (result.ping?.message ?? "") : undefined });
          else runs.delete(handle.id);
          return;
        }
        const split = stageLabel.indexOf(":");
        if (split > 0) engine.complete(stageLabel.slice(0, split), stageLabel.slice(split + 1), result);
        if (result.reason === "ping") runs.set(handle.id, { handle, req, stageLabel, retained: true, ping: result.ping?.message ?? "" });
        else runs.delete(handle.id);
      })
      .catch((error) => {
        if (runs.get(handle.id)?.handle !== handle) return;
        const message = error instanceof Error ? error.message : String(error);
        if (!stageLabel) {
          if (shouldSteerStandalone(standaloneSteer, handle)) steer("failure", `Subagent "${handle.name}" FAILED: ${message}`, { runId: handle.id });
          runs.delete(handle.id);
          return;
        }
        const split = stageLabel.indexOf(":");
        if (split > 0) {
          engine.complete(stageLabel.slice(0, split), stageLabel.slice(split + 1), {
            reason: "error",
            exitCode: 1,
            errorMessage: message,
          });
        }
        runs.delete(handle.id);
      });
  }

  function launch(id: string, opts: Parameters<typeof makeResolved>[1], stageLabel?: string, standaloneSteer: StandaloneSteer = "pane-only"): RunHandle {
    const req = makeResolved(id, opts);
    const timeoutMs = (cfg.stageTimeoutMinutes ?? 30) * 60_000;
    req.timeoutMs = timeoutMs;
    req.stallGraceMs = resolveStallGraceMs(cfg);
    req.onTimeout = (elapsedSeconds) => {
      log("warn", "run_timeout", { id, stageLabel, elapsedSeconds });
      const target = stageLabel ? `Stage "${stageLabel}"` : `Run "${id}"`;
      steer(
        "stuck",
        `${target} has been running ${Math.floor(elapsedSeconds / 60)} min without completing. It may be stuck.\n` +
          `Cancel it: pipeline_cancel_stage({ pipelineId, stageId }) or subagent_interrupt({ id: "${id}" })\n` +
          `Proceed past it: pipeline_proceed({ pipelineId, stageId })`,
        { runId: id, stageLabel },
      );
      // Break-glass: after a 2x grace period, auto-fail so the pipeline cannot
      // run forever. Skipped if the run already settled in the meantime.
      setTimeout(() => {
        const meta = runs.get(id);
        if (!meta || meta.retained) return;
        if (stageLabel) {
          const split = stageLabel.indexOf(":");
          if (split > 0) {
            const pipelineId = stageLabel.slice(0, split);
            const stageId = stageLabel.slice(split + 1);
            const live = findStageRunMeta(pipelineId, stageId);
            if (live) {
              runs.delete(live[0]);
              void live[1].handle.interrupt().catch(() => {});
            }
            engine.failStage(pipelineId, stageId, `stage timed out after ${Math.floor(elapsedSeconds / 60)} min`);
          }
        }
        steer(
          "failure",
          `Run "${id}" auto-cancelled after ${Math.floor(elapsedSeconds / 60)} min without completing. Proceed past it with pipeline_proceed.`,
          { runId: id, stageLabel },
        );
      }, timeoutMs * 2);
    };
    req.onStall = (elapsedSeconds) => {
      if (!stageLabel && standaloneSteer !== "always") return;
      const target = stageLabel ? `Stage "${stageLabel}"` : `Run "${id}"`;
      steer(
        "stalled",
        `${target}: pane unreadable for ${elapsedSeconds}s — supervision degraded; the run may still be working.`,
        { runId: id, stageLabel },
      );
    };
    req.onRecover = (stalledSeconds) => {
      if (!stageLabel && standaloneSteer !== "always") return;
      const target = stageLabel ? `Stage "${stageLabel}"` : `Run "${id}"`;
      steer("recovered", `${target}: pane supervision recovered after ${stalledSeconds}s.`, { runId: id, stageLabel });
    };
    const handle = spawnRun(req);
    watchCompletion(handle, req, stageLabel, standaloneSteer);
    return handle;
  }

  function stageLabelOf(pipelineId: string, stageId: string): string {
    return `${pipelineId}:${stageId}`;
  }

  function findStageRunMeta(pipelineId: string, stageId: string): [string, RunMeta] | undefined {
    const label = stageLabelOf(pipelineId, stageId);
    return [...runs.entries()].find(([, meta]) => meta.stageLabel === label);
  }

  function stopStageRun(pipelineId: string, stageId: string): void {
    const live = findStageRunMeta(pipelineId, stageId);
    if (!live) return;
    runs.delete(live[0]);
    void stopRun(live[0]);
  }

  function findRun(idOrName: string | undefined): [string, RunMeta] | undefined {
    if (!idOrName) return undefined;
    const direct = runs.get(idOrName);
    if (direct) return [idOrName, direct];
    return [...runs.entries()].find(([, meta]) => meta.handle.name === idOrName);
  }

  function persistentCount(): number {
    return [...runs.values()].filter((meta) => meta.req.retainPane).length;
  }

  /** Resume a settled pane run in place and re-watch it. Shared by resume/send. */
  function resumeStandalone(runId: string, meta: RunMeta, message: string): RunHandle | null {
    const resumed = resumePaneRun(runId, message);
    if (!resumed) return null;
    runs.delete(runId);
    watchCompletion(resumed, { ...meta.req, id: resumed.id, task: message }, undefined, "always");
    return resumed;
  }

  const btw = createBtwController({
    available: () => currentBackend() === "pane",
    exitDir: subDir("exit"),
    tools: resolveBtwTools(cfg),
    makeRequest: (id, question, systemPromptAppend, tools) =>
      makeResolved(id, { name: "btw", task: question, autoExit: false, systemPromptAppend, tools }),
    spawn: spawnRun,
    stop: stopRun,
    sendMerge: (message, prompt) => {
      pi.sendMessage({ customType: "pipelines-btw", content: message, display: true }, { triggerTurn: false });
      pi.sendUserMessage(prompt);
    },
  });
  const startBtw = (question: string, sessionFile?: string) => btw.start(question, sessionFile);
  const closeBtw = () => btw.close();

  function cancelPipeline(id: string): boolean {
    const pipeline = engine.get(id);
    if (!pipeline || pipeline.status !== "active") return false;
    log("info", "pipeline_cancelled", { id, name: pipeline.name });
    const prefix = `${id}:`;
    for (const [runId, meta] of runs.entries()) {
      if (!meta.stageLabel?.startsWith(prefix)) continue;
      runs.delete(runId);
      void stopRun(runId);
    }
    engine.cancel(id);
    return true;
  }

  const hooks: PipelineHooks = {
    spawn(p: PipelineState, s: StageState): void {
      if (findStageRunMeta(p.id, s.id)?.[1].retained) stopStageRun(p.id, s.id);
      launch(
        `${p.id}-${s.id}-${s.attempt}`,
        { name: s.id, agentName: s.agent, task: s.task, model: s.model, thinking: s.thinking, autoExit: true },
        `${p.id}:${s.id}`,
      );
    },
    notify(p: PipelineState): void {
      savePipeline(p);
      if (p.status !== "active") setTimeout(() => savePipeline(p), 0);
    },
    steer(p: PipelineState, s: StageState | undefined, kind, text): void {
      if (kind === "gate" && s) {
        steer(
          "gate",
          `Gate "${s.id}" in pipeline "${p.name}" is waiting for your go-ahead.\n\n${clip(text, 2000)}\n\nProceed with subagent_resume({ pipelineId: "${p.id}", stageId: "${s.id}" }) when ready.`,
          { pipelineId: p.id, stageId: s.id },
        );
        return;
      }
      steer(kind, text, { pipelineId: p.id, stageId: s?.id });
    },
    gatePrompt(): void {
      // PipelineEngine already emits hooks.steer(..., "gate", ...); avoid duplicate prompts.
    },
  };
  const engine = new PipelineEngine(hooks);

  const widgetModel = (): WidgetModel => ({
    pipelines: engine.list(),
    runs: [...runs.values()].map((run) => ({
      handle: run.handle,
      stageLabel: run.stageLabel,
      agentName: run.req.agentName,
      task: run.req.task,
      cwd: run.req.cwd,
      retained: run.retained,
      ping: run.ping,
    })),
    sessions: stageSessions,
  });
  const railFeed = cfg.tuios?.rail ? createTuiosFeed() : undefined;
  const cardSync = cfg.tuios?.tasks ? createCardSync() : undefined;
  if (cardSync) {
    let planKeys = new Set<string>();
    pi.events.on(PLAN_TODOS_EVENT, (data: unknown) => {
      if (!isPlanTodosEvent(data)) return;
      const { specs, keys } = planCards(data.todos, data.executing, planKeys);
      planKeys = keys;
      cardSync(specs);
    });
  }
  registerWidget(pi, widgetModel, {
    view: cfg.widget?.view ?? (cfg.widget?.collapsed === false ? "tree" : "collapsed"),
    onTree: (tree) => {
      railFeed?.(tree);
      cardSync?.(pipelineCards(tree));
    },
  });
  registerTmlDashboard(pi, widgetModel, (action, pipelineId, stageId, snapshot) => {
    applyDashboardAction(engine, {
      cancelPipeline,
      stopStage: stopStageRun,
    }, action, pipelineId, stageId, snapshot);
  });

  pi.registerTool({
    name: "subagent_spawn",
    label: "Subagent Spawn",
    description:
      "Spawn a subagent to work on a task. In Herdr or TUIOS it runs in a live pane; otherwise it runs headless. Results steer back unless await_result is true.",
    parameters: Type.Object({
      name: Type.Optional(Type.String({ description: "Display name for the run (default: agent name)" })),
      agent: Type.Optional(Type.String({ description: "Agent definition name (see subagents_list)" })),
      task: Type.String({ description: "Complete task instructions for the subagent" }),
      model: Type.Optional(Type.String({ description: "Model override" })),
      thinking: Type.Optional(StringEnum(THINKING_LEVELS)),
      tools: Type.Optional(Type.String({ description: "Comma-separated tool allowlist" })),
      await_result: Type.Optional(Type.Boolean({ description: "Wait for completion and return the result" })),
      persistent: Type.Optional(
        Type.Boolean({ description: "Keep this specialist's pane for follow-up subagent_send calls (cap: persistent.maxAgents)" }),
      ),
    }),
    async execute(_toolCallId, params, _signal, onUpdate) {
      const agentName = params.agent ?? "scout";
      const id = newId("run");
      const standaloneSteer: StandaloneSteer = params.await_result === true ? "never" : params.await_result === false ? "always" : "pane-only";
      if (params.persistent) {
        const cap = resolvePersistentMax(cfg);
        if (persistentCount() >= cap) {
          return {
            content: [{ type: "text" as const, text: `Persistent specialist cap (${cap}) reached. Stop one with subagent_stop.` }],
            isError: true,
          };
        }
      }
      const handle = launch(id, {
        name: params.name ?? agentName,
        agentName,
        task: params.task,
        model: params.model,
        thinking: params.thinking,
        tools: params.tools?.split(",").map((tool) => tool.trim()).filter(Boolean),
        persistent: params.persistent,
      }, undefined, standaloneSteer);
      const wantResult = params.await_result ?? handle.backend === "headless";
      if (!wantResult) {
        return {
          content: [{ type: "text" as const, text: `Spawned "${handle.name}" (${handle.id}) in ${handle.backend} mode. Results steer back on completion.` }],
          details: { id: handle.id, backend: handle.backend },
        };
      }
      onUpdate?.({ content: [{ type: "text", text: `waiting for ${handle.name}…` }] });
      const result = await handle.completion;
      if (result.reason === "ping") {
        return {
          content: [{ type: "text" as const, text: `Subagent needs help: ${result.ping?.message ?? ""}` }],
          details: { id: handle.id, backend: handle.backend, sessionPath: handle.sessionPath, ping: result.ping },
        };
      }
      return {
        content: [{ type: "text" as const, text: result.reason === "error" ? `Subagent failed: ${result.errorMessage ?? "unknown error"}` : clip(result.output ?? "(no output)") }],
        isError: result.reason === "error",
        details: { id: handle.id, backend: handle.backend, sessionPath: handle.sessionPath },
      };
    },
  });

  pi.registerTool({
    name: "pipeline",
    label: "Pipeline",
    description:
      "Declare a dependency graph of subagent stages and return immediately. gate:true stages pause for a user go-ahead via subagent_resume. A top-level model/thinking applies to every stage unless the stage sets its own.",
    parameters: Type.Object({
      name: Type.String({ description: "Pipeline display name" }),
      model: Type.Optional(
        Type.String({ description: 'Model for every stage, e.g. "opencode-go/glm-5.3". Defaults to each agent, then config, then this session\'s model.' }),
      ),
      thinking: Type.Optional(StringEnum(THINKING_LEVELS)),
      stages: Type.Array(
        Type.Object({
          id: Type.String({ description: "Unique stage id" }),
          agent: Type.Optional(Type.String({ description: "Agent definition name (omit for gate stages)" })),
          task: Type.String({ description: "Task for this stage" }),
          dependsOn: Type.Optional(Type.Array(Type.String(), { description: "Stage ids that must complete first" })),
          gate: Type.Optional(Type.Boolean({ description: "Pause for user go-ahead after dependencies complete" })),
          retries: Type.Optional(Type.Number({ description: "Extra attempts on transient errors (default 0)" })),
          model: Type.Optional(
            Type.String({ description: 'Per-stage model override, e.g. "opencode-go/glm-5.3". Defaults to the agent, config, then this session\'s model.' }),
          ),
          thinking: Type.Optional(StringEnum(THINKING_LEVELS)),
        }),
        { minItems: 1 },
      ),
    }),
    async execute(_toolCallId, params) {
      const specs = applyStageDefaults(params.stages as StageSpec[], { model: params.model, thinking: params.thinking });
      const unknownAgents = [...new Set(specs.map((stage) => stage.agent).filter((agent): agent is string => !!agent && !byName.has(agent)))];
      if (unknownAgents.length > 0) {
        return {
          content: [{ type: "text" as const, text: `Unknown stage agent(s): ${unknownAgents.join(", ")}. Available: ${agents.map((agent) => agent.name).join(", ")}` }],
          isError: true,
        };
      }
      let pipeline: PipelineState;
      try {
        pipeline = engine.create(newId("pl"), params.name, specs);
        engine.start(pipeline.id);
      } catch (error) {
        return {
          content: [{ type: "text" as const, text: `Pipeline rejected: ${error instanceof Error ? error.message : String(error)}` }],
          isError: true,
        };
      }
      if (currentBackend() === "headless") {
        // Headless mode steers progress back to the parent; return immediately
        // (like pane mode) and let the parent poll with pipeline_status.
        const table = pipeline.stages
          .map((stage) => `  ${stage.id}: ${stage.status}${stage.agent ? ` (agent: ${stage.agent})` : " (gate)"}`)
          .join("\n");
        return {
          content: [{ type: "text" as const, text: `Pipeline "${params.name}" (${pipeline.id}) started. Stages steer back as they complete; poll with pipeline_status.\n${table}` }],
          details: { id: pipeline.id },
        };
      }
      const table = pipeline.stages
        .map((stage) => `  ${stage.id}: ${stage.status}${stage.agent ? ` (agent: ${stage.agent})` : " (gate)"}`)
        .join("\n");
      return {
        content: [{ type: "text" as const, text: `Pipeline "${params.name}" (${pipeline.id}) started. Stages steer back as they complete.\n${table}` }],
        details: { id: pipeline.id },
      };
    },
  });

  pi.registerTool({
    name: "pipeline_status",
    label: "Pipeline Status",
    description: "Get the current status of a pipeline and its stages.",
    parameters: Type.Object({
      pipelineId: Type.String({ description: "Pipeline id" }),
    }),
    async execute(_toolCallId, params) {
      const pipeline = engine.get(params.pipelineId);
      if (!pipeline) {
        return { content: [{ type: "text" as const, text: `No pipeline ${params.pipelineId}.` }], isError: true };
      }
      const table = pipeline.stages
        .map((stage) => `  ${stage.id}: ${stage.status}${stage.error ? ` — ${stage.error.slice(0, 60)}` : ""}`)
        .join("\n");
      return {
        content: [{ type: "text" as const, text: `Pipeline "${pipeline.name}" (${pipeline.id}) is ${pipeline.status}.\n${table}` }],
        details: { id: pipeline.id, status: pipeline.status },
      };
    },
  });

  pi.registerTool({
    name: "pipeline_cancel",
    label: "Pipeline Cancel",
    description: "Cancel a running pipeline and halt any unsettled stages.",
    parameters: Type.Object({
      pipelineId: Type.String({ description: "Pipeline id to cancel" }),
    }),
    async execute(_toolCallId, params) {
      return cancelPipeline(params.pipelineId)
        ? { content: [{ type: "text" as const, text: `Cancelled pipeline "${params.pipelineId}".` }] }
        : { content: [{ type: "text" as const, text: `No active pipeline "${params.pipelineId}" to cancel.` }], isError: true };
    },
  });

  pi.registerTool({
    name: "pipeline_cancel_stage",
    label: "Pipeline Cancel Stage",
    description: "Fail a specific running/stuck stage and halt its dependents.",
    parameters: Type.Object({
      pipelineId: Type.String({ description: "Pipeline id" }),
      stageId: Type.String({ description: "Stage id to fail" }),
      reason: Type.Optional(Type.String({ description: "Failure reason" })),
    }),
    async execute(_toolCallId, params) {
      const pipeline = engine.get(params.pipelineId);
      const stage = pipeline?.stages.find((s) => s.id === params.stageId);
      if (!pipeline || !stage) {
        return { content: [{ type: "text" as const, text: `No stage ${params.stageId} in ${params.pipelineId}.` }], isError: true };
      }
      if (stage.status !== "running" && stage.status !== "queued" && stage.status !== "waiting-help") {
        return { content: [{ type: "text" as const, text: `Stage "${stage.id}" is ${stage.status} — not cancellable.` }], isError: true };
      }
      stopStageRun(params.pipelineId, params.stageId);
      engine.failStage(params.pipelineId, params.stageId, params.reason ?? "cancelled by supervisor");
      return { content: [{ type: "text" as const, text: `Failed stage "${stage.id}"; dependents halted.` }] };
    },
  });

  pi.registerTool({
    name: "pipeline_proceed",
    label: "Pipeline Proceed",
    description: "Force-proceed past a failed/halted/waiting stage, marking it done so dependents unblock. Approves a waiting-gate, skips a waiting-help stage, or proceeds past a failed/halted stage.",
    parameters: Type.Object({
      pipelineId: Type.String({ description: "Pipeline id" }),
      stageId: Type.String({ description: "Stage id to proceed past" }),
    }),
    async execute(_toolCallId, params) {
      const pipeline = engine.get(params.pipelineId);
      const stage = pipeline?.stages.find((s) => s.id === params.stageId);
      if (!pipeline || !stage) {
        return { content: [{ type: "text" as const, text: `No stage ${params.stageId} in ${params.pipelineId}.` }], isError: true };
      }
      if (stage.status !== "failed" && stage.status !== "halted" && stage.status !== "waiting-gate" && stage.status !== "waiting-help") {
        return { content: [{ type: "text" as const, text: `Stage "${stage.id}" is ${stage.status} — nothing to proceed past.` }], isError: true };
      }
      if (stage.status === "waiting-help") stopStageRun(params.pipelineId, params.stageId);
      engine.proceedStage(params.pipelineId, params.stageId);
      return { content: [{ type: "text" as const, text: `Proceeded past stage "${stage.id}"; dependents unblocked.` }] };
    },
  });

  pi.registerTool({
    name: "subagent_interrupt",
    label: "Subagent Interrupt",
    description: "Interrupt a running subagent's current turn. The session stays open and resumable.",
    parameters: Type.Object({
      id: Type.Optional(Type.String({ description: "Run id from subagents_list" })),
      pipelineId: Type.Optional(Type.String()),
      stageId: Type.Optional(Type.String()),
    }),
    async execute(_toolCallId, params) {
      let id = params.id;
      if (!id && params.pipelineId && params.stageId) {
        const pipeline = engine.get(params.pipelineId);
        const stage = pipeline?.stages.find((candidate) => candidate.id === params.stageId);
        const live = findStageRunMeta(params.pipelineId, params.stageId);
        if (live) {
          id = live[0];
        } else if (stage?.status === "running") {
          return {
            content: [{ type: "text" as const, text: `Stage "${stage.id}" is marked running but has no live run. Resume it to relaunch the orphaned stage.` }],
            isError: true,
          };
        }
      }
      const handle = id ? runs.get(id)?.handle : undefined;
      if (!handle) return { content: [{ type: "text" as const, text: `No run found for ${id ?? "given args"}.` }], isError: true };
      if (handle.backend === "headless") {
        return {
          content: [{ type: "text" as const, text: `Run ${id} is headless; interrupt would terminate it and cannot be resumed by id.` }],
          isError: true,
        };
      }
      await handle.interrupt();
      return { content: [{ type: "text" as const, text: `Interrupted "${handle.name}" (${id}). Session remains resumable.` }] };
    },
  });

  pi.registerTool({
    name: "subagent_resume",
    label: "Subagent Resume",
    description: "Resume a standalone pane run, pass a pipeline gate, or answer a waiting-help stage.",
    parameters: Type.Object({
      id: Type.Optional(Type.String({ description: "Run id (standalone run)" })),
      pipelineId: Type.Optional(Type.String()),
      stageId: Type.Optional(Type.String()),
      sessionPath: Type.Optional(Type.String({ description: "Child session file to continue" })),
      message: Type.Optional(Type.String({ description: "Guidance for the resumed child" })),
    }),
    async execute(_toolCallId, params) {
      if (params.pipelineId && params.stageId) {
        const pipeline = engine.get(params.pipelineId);
        const stage = pipeline?.stages.find((candidate) => candidate.id === params.stageId);
        if (!pipeline || !stage) return { content: [{ type: "text" as const, text: `No stage ${params.stageId} in ${params.pipelineId}.` }], isError: true };
        if (stage.status === "waiting-gate") {
          engine.proceedGate(params.pipelineId, params.stageId);
          return { content: [{ type: "text" as const, text: `Gate "${stage.id}" passed; pipeline continues.` }] };
        }
        if (stage.status === "waiting-help") {
          stopStageRun(params.pipelineId, params.stageId);
          engine.resumeHelped(params.pipelineId, params.stageId, params.message);
          return { content: [{ type: "text" as const, text: `Resuming stage "${stage.id}" with your guidance.` }] };
        }
        if (stage.status === "running") {
          const live = findStageRunMeta(params.pipelineId, params.stageId);
          if (!live) {
            engine.resumeRunning(params.pipelineId, params.stageId, params.message);
            return { content: [{ type: "text" as const, text: `Relaunched orphaned stage "${stage.id}".` }] };
          }
          const [runId, meta] = live;
          if (meta.handle.backend === "pane" && !meta.handle.paneId) {
            return { content: [{ type: "text" as const, text: `Stage "${stage.id}" is still opening its pane.` }], isError: true };
          }
          const resumed = resumePaneRun(runId, params.message ?? "continue");
          if (resumed) {
            runs.delete(runId);
            const req: ResolvedSpawn = {
              ...meta.req,
              id: resumed.id,
              task: params.message ?? "continue",
              sessionPath: resumed.sessionPath ?? meta.req.sessionPath,
            };
            watchCompletion(resumed, req, stageLabelOf(params.pipelineId, params.stageId));
            return { content: [{ type: "text" as const, text: `Resumed stage "${stage.id}" in its pane (${resumed.id}).` }] };
          }
          if (meta.handle.sessionPath) {
            const req: ResolvedSpawn = {
              ...meta.req,
              id: `${meta.req.id}-r${Date.now().toString(36)}`,
              task: params.message ?? "continue",
              sessionPath: meta.handle.sessionPath,
            };
            const handle = spawnRun(req);
            runs.delete(runId);
            watchCompletion(handle, req, stageLabelOf(params.pipelineId, params.stageId));
            return { content: [{ type: "text" as const, text: `Resumed stage "${stage.id}" in ${handle.backend} mode (${handle.id}).` }] };
          }
        }
        return { content: [{ type: "text" as const, text: `Stage "${stage.id}" is ${stage.status} — nothing to resume.` }], isError: true };
      }

      if (params.id) {
        const meta = runs.get(params.id);
        if (meta?.handle.backend === "pane" && !meta.handle.paneId) {
          return { content: [{ type: "text" as const, text: `Run ${params.id} is still opening its pane.` }], isError: true };
        }
        const resumed = meta ? resumeStandalone(params.id, meta, params.message ?? "continue") : null;
        if (resumed) {
          return { content: [{ type: "text" as const, text: `Resumed "${resumed.name}" in its pane (${resumed.id}).` }] };
        }
        if (meta?.handle.sessionPath) {
          const req: ResolvedSpawn = {
            ...meta.req,
            id: newId("run"),
            task: params.message ?? "continue",
            sessionPath: meta.handle.sessionPath,
          };
          const handle = spawnRun(req);
          runs.delete(params.id);
          watchCompletion(handle, req, undefined, "always");
          return { content: [{ type: "text" as const, text: `Resumed session in ${handle.backend} mode (${handle.id}).` }] };
        }
      }

      if (params.sessionPath) {
        const handle = launch(newId("run"), {
          name: "resumed",
          task: params.message ?? "continue the task",
          sessionPath: params.sessionPath,
        }, undefined, "always");
        return { content: [{ type: "text" as const, text: `Resumed session in ${handle.backend} mode (${handle.id}).` }] };
      }
      if (params.id) {
        const rec = getRun(params.id);
        if (rec?.handle.backend === "pane" && !rec.handle.paneId) {
          return { content: [{ type: "text" as const, text: `Run ${params.id} is still opening its pane.` }], isError: true };
        }
        if (rec?.handle.sessionPath) {
          const req: ResolvedSpawn = {
            ...rec.req,
            id: newId("run"),
            task: params.message ?? "continue the task",
            sessionPath: rec.handle.sessionPath,
          };
          const handle = spawnRun(req);
          watchCompletion(handle, req, undefined, "always");
          return { content: [{ type: "text" as const, text: `Resumed session in ${handle.backend} mode (${handle.id}).` }] };
        }
        return { content: [{ type: "text" as const, text: `Run ${params.id} is not a resumable pane run and has no sessionPath.` }], isError: true };
      }
      return { content: [{ type: "text" as const, text: "Provide id, sessionPath, or pipelineId+stageId." }], isError: true };
    },
  });

  registerSpecialistTools(pi, {
    find: (idOrName) => {
      const found = findRun(idOrName);
      return found ? { runId: found[0], run: found[1] } : undefined;
    },
    send: (runId, run, message) => resumeStandalone(runId, run, message),
    stop: (runId) => {
      runs.delete(runId);
      void stopRun(runId);
    },
  });

  pi.registerTool({
    name: "subagents_list",
    label: "Subagents List",
    description: "List agent definitions, active runs, and active pipelines.",
    parameters: Type.Object({}),
    async execute() {
      const lines: string[] = [];
      lines.push("Agents:", ...agents.map((agent) => `  ${agent.name} [${agent.source}] — ${agent.description}`));
      const active = listRuns().map(
        (run) => `  ${run.handle.id} ${run.handle.name} (${run.handle.backend}${run.req.retainPane ? ", persistent" : ""})`,
      );
      lines.push("Runs:", ...(active.length ? active : ["  (none)"]));
      lines.push("Pipelines:", ...(engine.list().length ? engine.list().map((pipeline) => `  ${pipeline.id} "${pipeline.name}" (${pipeline.status})`) : ["  (none)"]));
      return { content: [{ type: "text" as const, text: lines.join("\n") }] };
    },
  });

  pi.registerTool({
    name: "subagent_research",
    label: "Subagent Research",
    description: "Run a research subagent and return its supervisor summary. Always waits for the result.",
    parameters: Type.Object({
      task: Type.String({ description: "Research question or scouting task" }),
      agent: Type.Optional(Type.String({ description: "Agent to use (default: auto-pick from task)" })),
    }),
    async execute(_toolCallId, params, _signal, onUpdate) {
      const picked = params.agent ?? chooseResearchAgent(params.task) ?? "scout";
      const agentName = !params.agent && (picked === "reviewer" || !byName.has(picked)) ? "scout" : picked;
      const handle = launch(newId("run"), {
        name: `research-${agentName}`,
        agentName,
        task: buildResearchTask(params.task),
      }, undefined, "never");
      onUpdate?.({ content: [{ type: "text", text: `research running via ${agentName}…` }] });
      const result = await handle.completion;
      if (result.reason === "ping") {
        return {
          content: [{ type: "text" as const, text: `Research subagent needs help: ${result.ping?.message ?? ""}` }],
          details: { agent: agentName, id: handle.id, sessionPath: handle.sessionPath, ping: result.ping },
        };
      }
      return {
        content: [{ type: "text" as const, text: result.reason === "error" ? `Research failed: ${result.errorMessage ?? "unknown error"}` : clip(result.output ?? "(no output)") }],
        isError: result.reason === "error",
        details: { agent: agentName, id: handle.id, sessionPath: handle.sessionPath },
      };
    },
  });

  const sub = async (agentName: string, task: string, model?: string): Promise<string> => {
    const handle = launch(newId("run"), { name: agentName, agentName, task, model });
    if (handle.backend === "headless") {
      const result = await handle.completion;
      if (result.reason === "ping") {
        return `NEEDS HELP (${handle.id}): ${result.ping?.message ?? ""}\nResume with subagent_resume({ id: "${handle.id}", message: "..." })`;
      }
      return result.reason === "error" ? `FAILED: ${result.errorMessage ?? "unknown error"}` : clip(result.output ?? "(no output)");
    }
    return `Spawned "${agentName}" (${handle.id}) in a pane; results steer back on completion.`;
  };

  function startPlanPreset(goal: string): string {
    const id = newId("pl");
    engine.create(id, goal.slice(0, 24) || "plan", buildPlanPresetStages(goal, agents.map((agent) => agent.name)));
    engine.start(id);
    return id;
  }

  function startIteratePreset(instruction: string): string {
    const id = newId("pl");
    const worker = byName.has("worker") ? "worker" : "coder";
    const reviewer = byName.has("adversarial-qa") ? "adversarial-qa" : byName.has("reviewer") ? "reviewer" : "scout";
    engine.create(id, `iterate: ${instruction}`.slice(0, 24), [
      { id: "fix", agent: worker, task: instruction },
      {
        id: "review",
        agent: reviewer,
        task: `Review this quick fix and report issues only:\n{stage:fix}`,
        dependsOn: ["fix"],
      },
    ]);
    engine.start(id);
    return id;
  }

  registerCommands(pi, {
    agents,
    listPipelines: () => engine.list(),
    cancelPipeline,
    startPlanPreset,
    startIteratePreset,
    sub,
    startBtw,
    closeBtw,
  });

  (globalThis as { __pipelinesStartPlan?: (goal: { goal: string }) => string }).__pipelinesStartPlan = ({ goal }) =>
    startPlanPreset(goal);
}

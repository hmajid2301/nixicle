// extensions/pipelines/commands.ts
import type { ExtensionAPI } from "@mariozechner/pi-coding-agent";
import type { PipelineState } from "./pipeline.ts";
import { modelString, type ModelLike } from "./session-model.ts";
import type { AgentConfig } from "./types.ts";

export interface CommandDeps {
	agents: AgentConfig[];
	listPipelines: () => PipelineState[];
	cancelPipeline: (id: string) => boolean;
	startPlanPreset: (goal: string) => string;
	startIteratePreset: (instruction: string) => string;
	sub: (agent: string, task: string, model?: string) => Promise<string>;
	startBtw: (question: string, sessionFile?: string) => string;
	closeBtw: () => boolean;
}

function agentLines(agents: AgentConfig[]): string[] {
	const bySource: Record<AgentConfig["source"], AgentConfig[]> = {
		project: [],
		user: [],
		bundled: [],
	};
	for (const agent of agents) bySource[agent.source]?.push(agent);

	const lines = ["Agents:"];
	for (const source of ["project", "user", "bundled"] as const) {
		for (const agent of bySource[source]) {
			const cli = agent.cli && agent.cli !== "pi" ? ` (cli:${agent.cli})` : "";
			lines.push(`  [${source}] ${agent.name}${cli} — ${agent.description || "(no description)"}`);
		}
	}
	return lines;
}

function pipelineLines(pipeline: PipelineState): string[] {
	const rows = pipeline.stages.map((stage) => {
		const tail = stage.status === "failed"
			? ` — ${stage.error ?? "failed"}`
			: stage.status === "done"
				? ` — ${(stage.result ?? "").slice(0, 60)}`
				: "";
		return `  ${stage.id} [${stage.status}]${tail}`;
	});
	return [`Pipeline ${pipeline.id} "${pipeline.name}" (${pipeline.status}):`, ...rows];
}

export function registerCommands(pi: ExtensionAPI, deps: CommandDeps): void {
	pi.registerCommand("agents", {
		description: "List available subagent definitions",
		handler: async (_args: string, ctx: any) => {
			ctx.ui.notify(agentLines(deps.agents).join("\n"), "info");
		},
	});

	pi.registerCommand("sub", {
		description: "Spawn a subagent: /sub [--choose-model] <agent> <task>",
		handler: async (args, ctx) => {
			const tokens = args.trim().split(/\s+/);
			const chooseModel = tokens[0] === "--choose-model";
			if (chooseModel) tokens.shift();
			const [agent, ...rest] = tokens;
			const task = rest.join(" ");
			if (!agent || !task) {
				ctx.ui.notify("Usage: /sub [--choose-model] <agent> <task>", "warning");
				return;
			}
			if (!chooseModel) {
				ctx.ui.notify(await deps.sub(agent, task), "info");
				return;
			}
			const definition = deps.agents.find((entry) => entry.name === agent);
			if (!definition) {
				ctx.ui.notify(`Unknown agent "${agent}". See /agents.`, "warning");
				return;
			}
			if (definition.cli && definition.cli !== "pi") {
				ctx.ui.notify("Model selection is only available for Pi subagents.", "warning");
				return;
			}
			const { scopedModels } = ctx as typeof ctx & { scopedModels?: readonly { model: ModelLike }[] };
			const models = scopedModels?.length ? scopedModels.map(({ model }) => model) : await ctx.modelRegistry.getAvailable();
			const options = [...new Set(models.map(modelString).filter((model): model is string => !!model))];
			if (!options.length) {
				ctx.ui.notify("No Pi models are available.", "warning");
				return;
			}
			const model = await ctx.ui.select(`Choose a model for ${agent}`, options);
			if (model) ctx.ui.notify(await deps.sub(agent, task, model), "info");
		},
	});

	pi.registerCommand("pipeline", {
		description: "List active pipelines, inspect one, or cancel one: /pipeline [id] | /pipeline cancel <id>",
		handler: async (args: string, ctx: any) => {
			const trimmed = args.trim();
			if (trimmed.startsWith("cancel ")) {
				const id = trimmed.slice("cancel ".length).trim();
				if (!id) {
					ctx.ui.notify("Usage: /pipeline cancel <id>", "warning");
					return;
				}
				const cancelled = deps.cancelPipeline(id);
				ctx.ui.notify(
					cancelled ? `Cancelled pipeline "${id}".` : `No active pipeline "${id}" to cancel.`,
					cancelled ? "info" : "warning",
				);
				return;
			}
			const id = trimmed;
			const pipelines = deps.listPipelines();
			if (id) {
				const pipeline = pipelines.find((p) => p.id === id);
				ctx.ui.notify(pipeline ? pipelineLines(pipeline).join("\n") : `No pipeline "${id}"`, pipeline ? "info" : "warning");
				return;
			}

			const active = pipelines.filter((p) => p.status === "active");
			if (active.length === 0) {
				ctx.ui.notify("No active pipelines. Start one via the pipeline tool or /plan <goal>.", "info");
				return;
			}
			ctx.ui.notify(active.flatMap(pipelineLines).join("\n"), "info");
		},
	});

	pi.registerCommand("btw", {
		description: "Ask a side question in a Herdr side pane: /btw <question>",
		handler: async (args: string, ctx: any) => {
			try {
				const id = deps.startBtw(args, ctx.sessionManager?.getSessionFile?.());
				ctx.ui.notify(
					`Opened /btw side thread (${id}). Run /btw-merge <prompt> in that pane to fold it back.`,
					"info",
				);
			} catch (error) {
				ctx.ui.notify(error instanceof Error ? error.message : String(error), "warning");
			}
		},
	});

	pi.registerCommand("btw-close", {
		description: "Close the current /btw side thread",
		handler: async (_args: string, ctx: any) => {
			ctx.ui.notify(deps.closeBtw() ? "Closed /btw side thread." : "No /btw side thread is open.", "info");
		},
	});

	pi.registerCommand("iterate", {
		description: "Quick surgical fix by a worker subagent: /iterate <instruction>",
		handler: async (args: string, ctx: any) => {
			const instruction = args.trim();
			if (!instruction) {
				ctx.ui.notify("Usage: /iterate <instruction>", "warning");
				return;
			}
			const id = deps.startIteratePreset(instruction);
			ctx.ui.notify(`Started quick-fix pipeline ${id}`, "info");
		},
	});
}

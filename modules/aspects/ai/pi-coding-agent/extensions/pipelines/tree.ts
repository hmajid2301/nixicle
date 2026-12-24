import { homedir } from "node:os";
import { basename } from "node:path";
import type { PipelineState, StageState } from "./pipeline.ts";
import type { SessionStats } from "./session-stats.ts";
import type { RunHandle } from "./types.ts";

export const FINISHED_GRACE_MS = 60_000;

export interface WidgetRun {
  handle: RunHandle;
  stageLabel?: string;
  agentName?: string;
  task?: string;
  cwd?: string;
  retained?: boolean;
  ping?: string;
}

export interface WidgetModel {
  pipelines: PipelineState[];
  runs: WidgetRun[];
  sessions?: ReadonlyMap<string, string>;
}

export type NodeState = "working" | "idle" | "needs" | "queued" | "done" | "error" | "halted";

export interface AgentNode {
  key: string;
  name: string;
  role?: string;
  task?: string;
  state: NodeState;
  line: string;
  where?: string;
  ctxPct?: number;
  cost?: number;
  startedAt?: number;
  endedAt?: number;
  waitsOn: string[];
  runId?: string;
  paneId?: string;
  sessionPath?: string;
  pipelineId?: string;
  stageId?: string;
  status?: StageState["status"];
  attempt?: number;
}

export interface AgentGroup {
  key: string;
  title: string;
  state: PipelineState["status"];
  startedAt: number;
  endedAt?: number;
  creditLimit?: boolean;
  nodes: AgentNode[];
}

export type Totals = Record<NodeState, number> & { cost: number };

export interface AgentTree {
  groups: AgentGroup[];
  totals: Totals;
}

export interface TreeDeps {
  stats?: (sessionPath: string) => SessionStats | undefined;
  contextWindow?: (provider?: string, model?: string) => number | undefined;
  now?: number;
  home?: string;
}

const STAGE_STATE: Record<StageState["status"], NodeState> = {
  running: "working",
  queued: "queued",
  "waiting-gate": "needs",
  "waiting-help": "needs",
  done: "done",
  failed: "error",
  halted: "halted",
};

function firstLine(text: string | undefined): string {
  return (text ?? "").trim().split("\n")[0]?.trim() ?? "";
}

export function shortPath(path: string | undefined, home = homedir()): string | undefined {
  if (!path) return undefined;
  const wt = path.match(/\/(?:worktrees|wt)\/(?:[^/]+\/)*([^/]+)\/?$/);
  if (wt) return `wt/${wt[1]}`;
  if (home && (path === home || path.startsWith(`${home}/`))) return `~${path.slice(home.length)}`;
  return path === "/" ? path : path.replace(/\/$/, "") || basename(path);
}

export function activityOf(stats: SessionStats | undefined): string | undefined {
  if (!stats?.lastTool) return undefined;
  const target = stats.lastTarget ? ` ${stats.lastTarget}` : "";
  return `${stats.lastTool}${target}`;
}

function measure(node: AgentNode, deps: TreeDeps): void {
  if (!node.sessionPath || !deps.stats) return;
  const stats = deps.stats(node.sessionPath);
  if (!stats) return;
  node.cost = stats.cost;
  const window = deps.contextWindow?.(stats.provider, stats.model);
  if (stats.contextTokens && window) node.ctxPct = Math.min(100, Math.round((stats.contextTokens / window) * 100));
  if (node.state === "working") node.line = activityOf(stats) ?? node.line;
}

function stageNode(p: PipelineState, s: StageState, run: WidgetRun | undefined, model: WidgetModel, home: string): AgentNode {
  const state = STAGE_STATE[s.status];
  const waitsOn = s.dependsOn.filter((dep) => p.stages.find((d) => d.id === dep)?.status !== "done");
  const line =
    s.status === "waiting-gate" ? "approve to continue"
    : s.status === "waiting-help" ? firstLine(s.helpNote) || "needs help"
    : s.status === "queued" ? (waitsOn.length ? `waits on ${waitsOn.join(", ")}` : "queued")
    : s.status === "done" ? firstLine(s.result) || firstLine(s.task)
    : s.status === "failed" ? firstLine(s.error) || "failed"
    : s.status === "halted" ? "halted upstream"
    : firstLine(s.task);
  const label = `${p.id}:${s.id}`;
  return {
    key: label,
    name: s.id,
    role: s.agent,
    task: firstLine(s.task),
    state,
    line,
    where: shortPath(run?.cwd, home),
    startedAt: s.startedAt,
    endedAt: s.endedAt,
    waitsOn,
    runId: run?.handle.id,
    paneId: run?.handle.paneId,
    sessionPath: run?.handle.sessionPath ?? model.sessions?.get(label),
    pipelineId: p.id,
    stageId: s.id,
    status: s.status,
    attempt: s.attempt,
  };
}

function runNode(run: WidgetRun, home: string): AgentNode {
  const state: NodeState = run.ping ? "needs" : run.retained ? "idle" : "working";
  const task = firstLine(run.task);
  return {
    key: `run:${run.handle.id}`,
    name: run.handle.name,
    role: run.agentName,
    task,
    state,
    line: state === "needs" ? firstLine(run.ping) || "needs help" : task,
    where: shortPath(run.cwd, home),
    startedAt: run.handle.startedAt,
    waitsOn: [],
    runId: run.handle.id,
    paneId: run.handle.paneId,
    sessionPath: run.handle.sessionPath,
  };
}

export function buildTree(model: WidgetModel, deps: TreeDeps = {}): AgentTree {
  const now = deps.now ?? Date.now();
  const home = deps.home ?? homedir();
  const groups: AgentGroup[] = [];
  for (const p of model.pipelines) {
    if (p.status !== "active" && (p.finishedAt ?? 0) < now - FINISHED_GRACE_MS) continue;
    const nodes = p.stages.map((s) =>
      stageNode(p, s, model.runs.find((r) => r.stageLabel === `${p.id}:${s.id}`), model, home),
    );
    groups.push({ key: p.id, title: p.name, state: p.status, startedAt: p.createdAt, endedAt: p.finishedAt, creditLimit: p.creditLimit, nodes });
  }
  const standalone = model.runs.filter((r) => r.stageLabel === undefined).map((r) => runNode(r, home));
  if (standalone.length) {
    groups.push({
      key: "runs",
      title: "subagents",
      state: "active",
      startedAt: Math.min(...standalone.map((n) => n.startedAt ?? now)),
      nodes: standalone,
    });
  }
  const totals: Totals = { working: 0, idle: 0, needs: 0, queued: 0, done: 0, error: 0, halted: 0, cost: 0 };
  for (const group of groups) {
    for (const node of group.nodes) {
      measure(node, deps);
      totals[node.state]++;
      totals.cost += node.cost ?? 0;
    }
  }
  return { groups, totals };
}

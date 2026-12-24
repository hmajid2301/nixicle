import { spawn } from "node:child_process";
import type { AgentNode, AgentTree } from "./tree.ts";
import { fmtCost } from "./tree-render.ts";

export interface Activity {
  event: "subagent_start" | "subagent_update" | "subagent_stop";
  agent_id: string;
  agent_type?: string;
  text?: string;
  outcome?: "failed";
}

interface Seen {
  line: string;
  sentAt: number;
}

const HEARTBEAT_MS = 10 * 60_000;
const META_TTL = "120s";
const META_RENEW_MS = 60_000;
const ENDED = new Set(["done", "error", "halted"]);

export function agentId(node: AgentNode): string {
  return `${node.key}.${node.attempt ?? 0}`.replace(/[^A-Za-z0-9_.:@-]/g, "-").slice(0, 128);
}

function describe(node: AgentNode): string {
  const prefix = node.state === "needs" ? "needs you: " : node.state === "idle" ? "idle: " : "";
  return `${node.name} · ${prefix}${node.line}`.slice(0, 200);
}

export function diffActivity(seen: Map<string, Seen>, tree: AgentTree, now: number): Activity[] {
  const out: Activity[] = [];
  const live = new Set<string>();
  for (const node of tree.groups.flatMap((g) => g.nodes)) {
    if (node.state === "queued") continue;
    const id = agentId(node);
    const prev = seen.get(id);
    if (ENDED.has(node.state)) {
      if (!prev) continue;
      if (node.state === "error") out.push({ event: "subagent_update", agent_id: id, outcome: "failed", text: node.line });
      else out.push({ event: "subagent_stop", agent_id: id, text: node.line });
      seen.delete(id);
      continue;
    }
    live.add(id);
    const text = describe(node);
    if (!prev) {
      out.push({ event: "subagent_start", agent_id: id, agent_type: node.role ?? node.name });
      out.push({ event: "subagent_update", agent_id: id, text });
      seen.set(id, { line: text, sentAt: now });
    } else if (prev.line !== text || now - prev.sentAt >= HEARTBEAT_MS) {
      out.push({ event: "subagent_update", agent_id: id, text });
      seen.set(id, { line: text, sentAt: now });
    }
  }
  for (const id of [...seen.keys()]) {
    if (live.has(id)) continue;
    out.push({ event: "subagent_stop", agent_id: id });
    seen.delete(id);
  }
  return out;
}

export function paneMeta(tree: AgentTree): string {
  const t = tree.totals;
  const parts = [t.working && `●${t.working}`, t.needs && `◐${t.needs} needs you`, t.queued && `○${t.queued}`, t.done && `✓${t.done}`, t.error && `✗${t.error}`].filter(Boolean);
  if (t.cost > 0) parts.push(fmtCost(t.cost));
  return parts.join(" ");
}

export function childMeta(node: AgentNode): string[] {
  const kv: string[] = [];
  if (node.ctxPct !== undefined) kv.push(`context=${node.ctxPct}%`);
  if (node.cost !== undefined) kv.push(`cost=${fmtCost(node.cost)}`);
  kv.push(`summary=${node.line.slice(0, 80)}`);
  return kv;
}

type Run = (args: string[]) => Promise<boolean>;

const runTuios: Run = (args) =>
  new Promise((resolve) => {
    const child = spawn("tuios", args, { stdio: "ignore", timeout: 5000, killSignal: "SIGKILL" });
    child.on("error", () => resolve(false));
    child.on("close", (code) => resolve(code === 0));
  });

export function createTuiosFeed(env = process.env, run: Run = runTuios): ((tree: AgentTree) => void) | undefined {
  const pane = env.TUIOS_PANE_ID?.trim();
  const session = env.TUIOS_SESSION?.trim();
  if (env.TUIOS_ENV !== "1" || !pane || !session) return undefined;
  const seen = new Map<string, Seen>();
  const metaSent = new Map<string, { key: string; at: number }>();
  const refused = new Set<string>();
  let lastPaneMeta: { key: string; at: number } | undefined;
  let queue = Promise.resolve();
  const enqueue = (args: string[], onDone?: (ok: boolean) => void) => {
    queue = queue.then(() => run(args)).then((ok) => onDone?.(ok), () => onDone?.(false));
  };

  return (tree) => {
    const now = Date.now();
    const stale = (sent: { key: string; at: number } | undefined, key: string) => !sent || sent.key !== key || now - sent.at >= META_RENEW_MS;
    for (const activity of diffActivity(seen, tree, now)) {
      const params = { session, window: pane, harness: "pi", harness_pid: process.pid, activity };
      enqueue(["call", "report-agent-activity", JSON.stringify(params)]);
    }
    const summary = paneMeta(tree);
    if ((summary || lastPaneMeta?.key) && stale(lastPaneMeta, summary)) {
      lastPaneMeta = { key: summary, at: now };
      enqueue(["set-agent-meta", "-s", session, "-w", pane, "--source", "pipelines", "--ttl", META_TTL, `pipelines=${summary}`]);
    }
    for (const node of tree.groups.flatMap((g) => g.nodes)) {
      if (!node.paneId || refused.has(node.paneId) || ENDED.has(node.state)) continue;
      const kv = childMeta(node);
      const key = kv.join("\n");
      if (!stale(metaSent.get(node.paneId), key)) continue;
      metaSent.set(node.paneId, { key, at: now });
      const target = node.paneId;
      enqueue(["set-agent-meta", "-s", session, "-w", target, "--source", "pipelines", "--ttl", META_TTL, ...kv], (ok) => {
        if (!ok) refused.add(target);
      });
    }
  };
}

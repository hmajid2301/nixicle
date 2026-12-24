import { spawn } from "node:child_process";
import type { AgentNode, AgentTree } from "./tree.ts";

export type CardWant = "todo" | "plan" | "doing" | "blocked" | "done" | "gone";

export interface CardSpec {
  key: string;
  title: string;
  prompt: string;
  want: CardWant;
  reason?: string;
}

interface CardState {
  id?: string;
  applied?: string;
  held: boolean;
  busy: boolean;
  closed: boolean;
}

export type CardRun = (args: string[]) => Promise<{ ok: boolean; stdout: string }>;

const target = (spec: CardSpec): string => (spec.want === "blocked" ? `blocked:${spec.reason ?? ""}` : spec.want);
const clip = (text: string, n: number): string => (text.length > n ? `${text.slice(0, n - 1)}…` : text);

const runTuios: CardRun = (args) =>
  new Promise((resolve) => {
    const child = spawn("tuios", args, { stdio: ["ignore", "pipe", "ignore"], timeout: 5000, killSignal: "SIGKILL" });
    let stdout = "";
    child.stdout.setEncoding("utf8");
    child.stdout.on("data", (chunk: string) => {
      stdout += chunk;
    });
    child.on("error", () => resolve({ ok: false, stdout }));
    child.on("close", (code) => resolve({ ok: code === 0, stdout }));
  });

export function createCardSync(env = process.env, run: CardRun = runTuios): ((specs: CardSpec[]) => void) | undefined {
  const session = env.TUIOS_SESSION?.trim();
  if (env.TUIOS_ENV !== "1" || !session || !env.TUIOS_PANE_ID?.trim()) return undefined;
  const cards = new Map<string, CardState>();
  let queue = Promise.resolve();

  const task = async (...args: string[]) => (await run(["task", ...args, "-s", session])).ok;

  async function apply(card: CardState, spec: CardSpec): Promise<boolean> {
    if (!card.id) {
      const added = await run(["task", "add", "--ask-first", "-s", session, "-p", clip(spec.prompt, 4000), clip(spec.title, 120), "--json"]);
      if (!added.ok) return false;
      try {
        card.id = JSON.parse(added.stdout).id;
      } catch {}
      if (!card.id) return false;
      card.applied = "todo";
    }
    const id = card.id;
    const claim = async () => card.held || (card.held = await task("claim", id));
    const unblock = async () => !card.applied?.startsWith("blocked:") || (await task("block", id, "--clear"));
    switch (spec.want) {
      case "todo":
        return true;
      case "plan":
        return task("stage", id, "plan");
      case "doing":
        return (await claim()) && (await unblock());
      case "blocked":
        return (await claim()) && (await task("block", id, clip(spec.reason ?? "blocked", 200)));
      case "done":
        if (!(await claim()) || !(await unblock()) || !(await task("done", id))) return false;
        card.held = false;
        card.closed = true;
        return true;
      case "gone":
        card.closed = true;
        return task("rm", id);
    }
  }

  return (specs) => {
    for (const spec of specs) {
      let card = cards.get(spec.key);
      if (!card) {
        if (spec.want === "done" || spec.want === "gone") continue;
        card = { held: false, busy: false, closed: false };
        cards.set(spec.key, card);
      }
      const want = target(spec);
      if (card.busy || card.closed || card.applied === want) continue;
      const current = card;
      current.busy = true;
      queue = queue
        .then(() => apply(current, spec))
        .then(
          (ok) => {
            if (ok) current.applied = want;
            else current.held = false;
          },
          () => {
            current.held = false;
          },
        )
        .finally(() => {
          current.busy = false;
        });
    }
  };
}

function cardFor(group: string, node: AgentNode): CardSpec {
  const base = { key: node.key, title: `${group} · ${node.name}`, prompt: node.task || node.line };
  switch (node.state) {
    case "queued":
      return { ...base, want: "todo" };
    case "working":
    case "idle":
      return { ...base, want: "doing" };
    case "needs":
      return { ...base, want: "blocked", reason: `needs you: ${node.line}` };
    case "error":
      return { ...base, want: "blocked", reason: `failed: ${node.line}` };
    case "halted":
      return { ...base, want: "blocked", reason: "halted upstream" };
    case "done":
      return { ...base, want: "done" };
  }
}

export function pipelineCards(tree: AgentTree): CardSpec[] {
  return tree.groups.filter((g) => g.key !== "runs").flatMap((g) => g.nodes.map((n) => cardFor(g.title, n)));
}

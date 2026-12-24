import { describe, expect, test } from "bun:test";
import type { PipelineState, StageState } from "./pipeline.ts";
import { buildTree, shortPath, type WidgetRun } from "./tree.ts";
import type { RunHandle } from "./types.ts";

const now = 10_000_000;
const stage = (over: Partial<StageState> & { id: string }): StageState => ({ task: over.id, dependsOn: [], gate: false, retries: 0, attempt: 1, status: "queued", ...over });
const pipeline = (stages: StageState[], over: Partial<PipelineState> = {}): PipelineState => ({ id: "p", name: "build", createdAt: now - 60_000, status: "active", stages, ...over });
const run = (id: string, over: Partial<WidgetRun> = {}): WidgetRun => ({ handle: { id, name: id, startedAt: now - 1000 } as RunHandle, ...over });

describe("buildTree", () => {
  test("maps stage states and lines", () => {
    const tree = buildTree({
      pipelines: [pipeline([
        stage({ id: "plan", status: "done", result: "planned\nmore" }),
        stage({ id: "impl", status: "running", task: "implement" }),
        stage({ id: "gate", status: "waiting-gate" }),
        stage({ id: "help", status: "waiting-help", helpNote: "which branch?" }),
        stage({ id: "test", status: "queued", dependsOn: ["impl", "plan"] }),
        stage({ id: "bad", status: "failed", error: "boom" }),
      ])],
      runs: [],
    }, { now });
    const nodes = tree.groups[0].nodes;
    expect(nodes.map((n) => [n.state, n.line])).toEqual([
      ["done", "planned"],
      ["working", "implement"],
      ["needs", "approve to continue"],
      ["needs", "which branch?"],
      ["queued", "waits on impl"],
      ["error", "boom"],
    ]);
    expect(tree.totals).toMatchObject({ done: 1, working: 1, needs: 2, queued: 1, error: 1 });
  });

  test("standalone runs become a subagents group with idle and needs states", () => {
    const tree = buildTree({ pipelines: [], runs: [run("a", { task: "scan" }), run("b", { retained: true, task: "x" }), run("c", { retained: true, ping: "stuck?" })] }, { now });
    expect(tree.groups[0].title).toBe("subagents");
    expect(tree.groups[0].nodes.map((n) => [n.state, n.line])).toEqual([["working", "scan"], ["idle", "x"], ["needs", "stuck?"]]);
  });

  test("session stats fill in cost, context and live activity", () => {
    const tree = buildTree(
      { pipelines: [pipeline([stage({ id: "impl", status: "running" }), stage({ id: "plan", status: "done" })])], runs: [run("r", { stageLabel: "p:impl", cwd: "/h/wt/feat" })], sessions: new Map([["p:plan", "plan.jsonl"]]) },
      {
        now,
        stats: (path) => (path === "plan.jsonl" ? { cost: 1, lastText: "" } : undefined),
        contextWindow: () => 1000,
      },
    );
    expect(tree.groups[0].nodes[1].cost).toBe(1);
    const withRun = buildTree(
      { pipelines: [pipeline([stage({ id: "impl", status: "running" })])], runs: [{ ...run("r", { stageLabel: "p:impl", cwd: "/h/wt/feat" }), handle: { id: "r", name: "r", startedAt: now, sessionPath: "s" } as RunHandle }] },
      { now, stats: () => ({ cost: 2.5, contextTokens: 850, lastTool: "edit", lastTarget: "a.ts", lastText: "" }), contextWindow: () => 1000 },
    );
    expect(withRun.groups[0].nodes[0]).toMatchObject({ cost: 2.5, ctxPct: 85, line: "edit a.ts", where: "wt/feat" });
    expect(withRun.totals.cost).toBe(2.5);
  });

  test("drops finished pipelines after the grace window", () => {
    const tree = buildTree({ pipelines: [pipeline([], { status: "complete", finishedAt: now - 120_000 })], runs: [] }, { now });
    expect(tree.groups).toHaveLength(0);
  });
});

test("shortPath", () => {
  expect(shortPath("/home/u/nixicle", "/home/u")).toBe("~/nixicle");
  expect(shortPath("/home/u/.local/share/worktrunk/worktrees/nixicle/feat-tofu", "/home/u")).toBe("wt/feat-tofu");
  expect(shortPath("/srv/x/", "/home/u")).toBe("/srv/x");
});

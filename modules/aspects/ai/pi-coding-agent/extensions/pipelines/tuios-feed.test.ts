import { describe, expect, test } from "bun:test";
import type { AgentNode, AgentTree } from "./tree.ts";
import { createTuiosFeed, diffActivity, paneMeta } from "./tuios-feed.ts";

const node = (over: Partial<AgentNode> & { key: string }): AgentNode => ({ name: over.key, state: "working", line: "doing", waitsOn: [], attempt: 1, ...over });
const tree = (nodes: AgentNode[], cost = 0): AgentTree => ({
  groups: [{ key: "p", title: "p", state: "active", startedAt: 0, nodes }],
  totals: { working: nodes.filter((n) => n.state === "working").length, idle: 0, needs: nodes.filter((n) => n.state === "needs").length, queued: 0, done: nodes.filter((n) => n.state === "done").length, error: 0, halted: 0, cost },
});

describe("diffActivity", () => {
  test("starts, updates on change, then stops", () => {
    const seen = new Map();
    expect(diffActivity(seen, tree([node({ key: "p:impl", role: "coder" }), node({ key: "p:test", state: "queued" })]), 0)).toEqual([
      { event: "subagent_start", agent_id: "p:impl.1", agent_type: "coder" },
      { event: "subagent_update", agent_id: "p:impl.1", text: "p:impl · doing" },
    ]);
    expect(diffActivity(seen, tree([node({ key: "p:impl" })]), 1000)).toEqual([]);
    expect(diffActivity(seen, tree([node({ key: "p:impl", state: "needs", line: "which?" })]), 2000)).toEqual([
      { event: "subagent_update", agent_id: "p:impl.1", text: "p:impl · needs you: which?" },
    ]);
    expect(diffActivity(seen, tree([node({ key: "p:impl", state: "done", line: "shipped" })]), 3000)).toEqual([
      { event: "subagent_stop", agent_id: "p:impl.1", text: "shipped" },
    ]);
    expect(seen.size).toBe(0);
  });

  test("a failure reports failed, a vanished node stops, and a quiet one gets a heartbeat", () => {
    const seen = new Map();
    diffActivity(seen, tree([node({ key: "a" }), node({ key: "b" })]), 0);
    expect(diffActivity(seen, tree([node({ key: "a", state: "error", line: "boom" })]), 1)).toEqual([
      { event: "subagent_update", agent_id: "a.1", outcome: "failed", text: "boom" },
      { event: "subagent_stop", agent_id: "b.1" },
    ]);
    diffActivity(seen, tree([node({ key: "c" })]), 0);
    expect(diffActivity(seen, tree([node({ key: "c" })]), 11 * 60_000)).toHaveLength(1);
  });

  test("a node already done when first seen sends nothing", () => {
    expect(diffActivity(new Map(), tree([node({ key: "a", state: "done" })]), 0)).toEqual([]);
  });
});

test("paneMeta", () => {
  expect(paneMeta(tree([node({ key: "a" }), node({ key: "b", state: "needs" })], 7.4))).toBe("●1 ◐1 needs you $7.40");
});

describe("createTuiosFeed", () => {
  test("is off outside tuios", () => {
    expect(createTuiosFeed({})).toBeUndefined();
  });

  test("reports activity and metadata for the lead pane and child panes", async () => {
    const calls: string[][] = [];
    const feed = createTuiosFeed({ TUIOS_ENV: "1", TUIOS_PANE_ID: "w1", TUIOS_SESSION: "s" }, async (args) => {
      calls.push(args);
      return args[4] !== "w9";
    })!;
    feed(tree([node({ key: "p:impl", paneId: "w2", ctxPct: 40, cost: 1 }), node({ key: "p:x", paneId: "w9" })], 1));
    await new Promise((r) => setTimeout(r, 10));
    const reports = calls.filter((c) => c[0] === "call").map((c) => JSON.parse(c[2]));
    expect(reports[0]).toMatchObject({ session: "s", window: "w1", harness: "pi", activity: { event: "subagent_start", agent_id: "p:impl.1" } });
    expect(calls).toContainEqual(["set-agent-meta", "-s", "s", "-w", "w1", "--source", "pipelines", "--ttl", "120s", "pipelines=●2 $1.00"]);
    expect(calls).toContainEqual(["set-agent-meta", "-s", "s", "-w", "w2", "--source", "pipelines", "--ttl", "120s", "context=40%", "cost=$1.00", "summary=doing"]);
    calls.length = 0;
    feed(tree([node({ key: "p:impl", paneId: "w2", ctxPct: 50, cost: 1 }), node({ key: "p:x", paneId: "w9", line: "new" })], 1));
    await new Promise((r) => setTimeout(r, 10));
    expect(calls.some((c) => c[4] === "w9")).toBe(false);
    expect(calls.some((c) => c[4] === "w2")).toBe(true);
  });
});

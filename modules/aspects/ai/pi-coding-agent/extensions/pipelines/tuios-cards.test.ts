import { describe, expect, test } from "bun:test";
import type { AgentNode, AgentTree } from "./tree.ts";
import { createCardSync, pipelineCards, type CardSpec } from "./tuios-cards.ts";

const env = { TUIOS_ENV: "1", TUIOS_SESSION: "s", TUIOS_PANE_ID: "w1" };
const flush = () => new Promise((r) => setTimeout(r, 10));

function fake(fail: (args: string[]) => boolean = () => false) {
  const calls: string[][] = [];
  let n = 0;
  const run = async (args: string[]) => {
    calls.push(args);
    if (fail(args)) return { ok: false, stdout: "" };
    if (args[1] === "add") return { ok: true, stdout: JSON.stringify({ id: `t${++n}` }) };
    return { ok: true, stdout: "" };
  };
  return { calls, run, verbs: () => calls.map((c) => [c[1], c[2]].join(" ")) };
}

const spec = (want: CardSpec["want"], reason?: string): CardSpec => ({ key: "k", title: "build · impl", prompt: "implement", want, reason });

describe("createCardSync", () => {
  test("is off outside tuios", () => {
    expect(createCardSync({})).toBeUndefined();
  });

  test("walks a card from todo through blocked to done, only on change", async () => {
    const f = fake();
    const sync = createCardSync(env, f.run)!;
    sync([spec("todo")]);
    await flush();
    expect(f.calls[0]).toEqual(["task", "add", "--ask-first", "-s", "s", "-p", "implement", "build · impl", "--json"]);
    sync([spec("todo")]);
    sync([spec("doing")]);
    await flush();
    sync([spec("blocked", "needs you: which?")]);
    await flush();
    sync([spec("doing")]);
    await flush();
    sync([spec("done")]);
    await flush();
    sync([spec("doing")]);
    await flush();
    expect(f.verbs()).toEqual(["add --ask-first", "claim t1", "block t1", "block t1", "done t1"]);
    expect(f.calls[2]).toEqual(["task", "block", "t1", "needs you: which?", "-s", "s"]);
    expect(f.calls[3]).toEqual(["task", "block", "t1", "--clear", "-s", "s"]);
  });

  test("never adds a card first seen finished, and re-claims after a failure", async () => {
    const f = fake((args) => args[1] === "block" && f.calls.filter((c) => c[1] === "block").length === 1);
    const sync = createCardSync(env, f.run)!;
    sync([{ ...spec("done"), key: "old" }]);
    sync([spec("blocked", "x")]);
    await flush();
    sync([spec("blocked", "x")]);
    await flush();
    expect(f.verbs()).toEqual(["add --ask-first", "claim t1", "block t1", "claim t1", "block t1"]);
  });
});

test("pipelineCards maps states and skips standalone runs", () => {
  const node = (state: AgentNode["state"], line = "l"): AgentNode => ({ key: `p:${state}`, name: state, state, line, task: "task", waitsOn: [] });
  const tree: AgentTree = {
    groups: [
      { key: "p", title: "build", state: "active", startedAt: 0, nodes: [node("queued"), node("working"), node("needs", "which?"), node("error", "boom"), node("done")] },
      { key: "runs", title: "subagents", state: "active", startedAt: 0, nodes: [node("working")] },
    ],
    totals: { working: 0, idle: 0, needs: 0, queued: 0, done: 0, error: 0, halted: 0, cost: 0 },
  };
  expect(pipelineCards(tree).map((c) => [c.title, c.want, c.reason])).toEqual([
    ["build · queued", "todo", undefined],
    ["build · working", "doing", undefined],
    ["build · needs", "blocked", "needs you: which?"],
    ["build · error", "blocked", "failed: boom"],
    ["build · done", "done", undefined],
  ]);
});

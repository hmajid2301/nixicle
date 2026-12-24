import { describe, expect, test } from "bun:test";
import { appendFileSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createStatsReader } from "./session-stats.ts";

const assistant = (cost: number, tokens: number, content: unknown[]) =>
  JSON.stringify({ type: "message", message: { role: "assistant", provider: "anthropic", model: "opus", usage: { totalTokens: tokens, cost: { total: cost } }, content } }) + "\n";

describe("createStatsReader", () => {
  test("sums cost, keeps the last context, tool and text, and reads appends incrementally", () => {
    const file = join(mkdtempSync(join(tmpdir(), "stats-")), "s.jsonl");
    writeFileSync(file, assistant(0.5, 1000, [{ type: "text", text: "looking" }, { type: "toolCall", name: "read", arguments: { path: "a.ts" } }]));
    const read = createStatsReader();
    expect(read(file)).toMatchObject({ cost: 0.5, contextTokens: 1000, lastTool: "read", lastTarget: "a.ts", lastText: "looking", provider: "anthropic", model: "opus" });
    appendFileSync(file, assistant(0.25, 4000, [{ type: "toolCall", name: "bash", arguments: JSON.stringify({ command: "go test ./...\nmore" }) }]));
    expect(read(file)).toMatchObject({ cost: 0.75, contextTokens: 4000, lastTool: "bash", lastTarget: "go test ./..." });
  });

  test("holds a partial trailing line until it is complete", () => {
    const file = join(mkdtempSync(join(tmpdir(), "stats-")), "s.jsonl");
    const line = assistant(1, 10, []);
    writeFileSync(file, line.slice(0, 20));
    const read = createStatsReader();
    expect(read(file)?.cost).toBe(0);
    appendFileSync(file, line.slice(20));
    expect(read(file)?.cost).toBe(1);
  });

  test("missing file gives undefined", () => {
    expect(createStatsReader()("/nonexistent/x.jsonl")).toBeUndefined();
  });
});

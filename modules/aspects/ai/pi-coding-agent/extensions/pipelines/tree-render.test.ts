import { describe, expect, test } from "bun:test";
import type { PipelineState } from "./pipeline.ts";
import { buildTree } from "./tree.ts";
import { fit, fmtAge, lineText, render, VIEWS } from "./tree-render.ts";

const now = 10_000_000;
const m = 60_000;
const p: PipelineState = {
  id: "p", name: "refactor aspects", createdAt: now - 12 * m, status: "active",
  stages: [
    { id: "plan", task: "plan", dependsOn: [], gate: false, retries: 0, attempt: 1, status: "done", result: "planned", startedAt: now - 12 * m, endedAt: now - 8 * m },
    { id: "impl", task: "implement the module", dependsOn: ["plan"], gate: false, retries: 0, attempt: 1, status: "running", startedAt: now - 8 * m },
    { id: "review", task: "review", dependsOn: ["plan"], gate: false, retries: 0, attempt: 1, status: "waiting-help", helpNote: "keep the sprite?", startedAt: now - 3 * m },
    { id: "verify", task: "verify", dependsOn: ["impl"], gate: false, retries: 0, attempt: 0, status: "queued" },
  ],
};
const tree = buildTree({ pipelines: [p], runs: [] }, { now });

describe("render", () => {
  for (const view of VIEWS) {
    for (const width of [40, 60, 80, 120]) {
      test(`${view} lines are exactly ${width} wide`, () => {
        for (const line of render(view, tree, width, now)) expect([...lineText(line)].length).toBeLessThanOrEqual(width);
        if (view !== "collapsed") for (const line of render(view, tree, width, now)) expect([...lineText(line)].length).toBe(width);
      });
    }
  }

  test("tree shows each stage with its glyph and the needs-you badge", () => {
    const text = render("tree", tree, 100, now).map(lineText).join("\n");
    expect(text).toContain("◈ refactor aspects");
    expect(text).toContain("├ ✓ plan");
    expect(text).toContain("├ ● impl");
    expect(text).toContain("◐ review keep the sprite?");
    expect(text).toContain("NEEDS YOU");
    expect(text).toContain("└ ○ verify waits on impl");
    expect(text).toContain("●1 working  ◐1 needs you  ○1 queued  ✓1 done");
  });

  test("collapsed puts what needs you first", () => {
    const [line] = render("collapsed", tree, 100, now);
    expect(lineText(line)).toContain("✓●◐○");
    expect(lineText(line)).toContain("review needs you: keep the sprite?");
  });

  test("timeline draws bars and the blockers", () => {
    const text = render("timeline", tree, 100, now).map(lineText).join("\n");
    expect(text).toMatch(/plan\s+█+✓/);
    expect(text).toMatch(/impl\s+█+▸/);
    expect(text).toMatch(/review\s+▒+◐  needs you/);
    expect(text).toContain("blocked on impl");
  });
});

test("fit and fmtAge", () => {
  expect(fit("abcdef", 4)).toBe("abc…");
  expect(fit("ab", 4, true)).toBe("  ab");
  expect(fmtAge(42_000)).toBe("42s");
  expect(fmtAge(3 * m)).toBe("3m");
  expect(fmtAge(75 * m)).toBe("1h15");
});

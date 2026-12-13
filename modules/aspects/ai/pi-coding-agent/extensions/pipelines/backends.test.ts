import { describe, expect, test, mock } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { agentDir } from "./agents.ts";
import { buildOpts, buildResumedSpawn, register, spawnRun } from "./backends.ts";
import { PipelineEngine, type PipelineHooks } from "./pipeline.ts";
import type { CompletionResult, RunHandle } from "./types.ts";

const paneCloseMock = mock(() => {});
mock.module("./herdr.ts", () => ({
  isHerdrAvailable: () => false,
  paneClose: paneCloseMock,
}));

function done(output = "ok"): CompletionResult {
  return { reason: "done", exitCode: 0, output };
}

describe("buildOpts", () => {
  test("carries timeoutMs and onTimeout into the launch opts", () => {
    const onTimeout = () => {};
    const req = {
      id: "r1",
      name: "n",
      task: "t",
      cwd: process.cwd(),
      harness: "pi" as const,
      autoExit: true,
      timeoutMs: 30_000,
      onTimeout,
    };
    const o = buildOpts(req, "headless");
    expect(o.timeoutMs).toBe(30_000);
    expect(o.onTimeout).toBe(onTimeout);
  });

  test.each(["headless", "pane"] as const)("loads the Claude Code provider in %s mode only when selected", (backend) => {
    const req = {
      id: "claude-provider-test", name: "n", task: "t", cwd: process.cwd(),
      harness: "pi" as const, autoExit: true, extensions: ["/custom.ts"],
    };
    const provider = join(agentDir(), "extensions", "pi-claude-code");
    expect(buildOpts({ ...req, model: "claude-code/default" }, backend).extensions).toEqual([provider, "/custom.ts"]);
    expect(buildOpts({ ...req, model: "openai-codex/gpt-6.2-sol" }, backend).extensions).toEqual(["/custom.ts"]);
  });
});

describe("headless Pi errors", () => {
  test.each([
    ["without a sidecar", "", "Model not found"],
    ["with a sidecar", `printf '%s' '{"type":"error","errorMessage":"provider rejected request"}' > "$PI_SUBAGENT_EXIT_FILE"`, "provider rejected request"],
  ])("reports the best available error %s", async (_label, sidecar, expected) => {
    const dir = mkdtempSync(join(tmpdir(), "pipelines-stderr-"));
    const previous = process.env.PIPELINES_DIR;
    process.env.PIPELINES_DIR = dir;
    try {
      writeFileSync(join(dir, "pi"), `#!/usr/bin/env bash\nprintf 'Model not found\\n' >&2\n${sidecar}\nexit 1\n`, { mode: 0o700 });
      const handle = spawnRun({
        id: "stderr-test", name: "n", task: "t", cwd: dir, harness: "pi", autoExit: true,
        env: { PATH: `${dir}:${process.env.PATH}` },
      });
      expect(await handle.completion).toMatchObject({ reason: "error", exitCode: 1, errorMessage: expected });
    } finally {
      if (previous === undefined) delete process.env.PIPELINES_DIR;
      else process.env.PIPELINES_DIR = previous;
      rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe("register", () => {
  test("closes the pane on done and keeps it open on ping", async () => {
    paneCloseMock.mockClear();
    const doneHandle: RunHandle = {
      id: "r-done", name: "n", backend: "pane", paneId: "p1", startedAt: Date.now(),
      completion: Promise.resolve({ reason: "done", exitCode: 0 }),
      async interrupt() {},
    };
    const req = { id: "r-done", name: "n", task: "t", cwd: process.cwd(), harness: "pi" as const, autoExit: true };
    register(req, doneHandle, doneHandle.completion);
    await doneHandle.completion;
    await new Promise((r) => setTimeout(r, 10));
    expect(paneCloseMock).toHaveBeenCalledWith("p1");

    paneCloseMock.mockClear();
    const pingHandle: RunHandle = {
      id: "r-ping", name: "n", backend: "pane", paneId: "p2", startedAt: Date.now(),
      completion: Promise.resolve({ reason: "ping", exitCode: 0, ping: { name: "n", message: "help" } }),
      async interrupt() {},
    };
    const req2 = { id: "r-ping", name: "n", task: "t", cwd: process.cwd(), harness: "pi" as const, autoExit: true };
    register(req2, pingHandle, pingHandle.completion);
    await pingHandle.completion;
    await new Promise((r) => setTimeout(r, 10));
    expect(paneCloseMock).not.toHaveBeenCalled();
  });
});

describe("buildResumedSpawn", () => {
  test("keeps the original completion linkage so a resumed pipeline stage can complete", () => {
    const hooks: PipelineHooks = {
      spawn() {},
      notify() {},
      steer() {},
      gatePrompt() {},
    };
    const engine = new PipelineEngine(hooks);
    engine.create("p1", "demo", [{ id: "decider", agent: "worker", task: "Decide" }]);
    engine.start("p1");

    const req = {
      id: "pl-demo-decider-1",
      name: "decider",
      task: "Decide",
      cwd: process.cwd(),
      harness: "pi" as const,
      autoExit: true,
      sessionPath: "/tmp/pi-pipelines-test/sessions/pl-demo-decider-1.jsonl",
      watcher(_handle: RunHandle, result: CompletionResult) {
        engine.complete("p1", "decider", result);
      },
    };

    const resumed = buildResumedSpawn(req, "continue", "pl-demo-decider-1-rresume-1");
    expect(resumed.id).toBe("pl-demo-decider-1-rresume-1");
    expect(resumed.sessionPath).toBe(req.sessionPath);
    expect(resumed.watcher).toBe(req.watcher);

    resumed.watcher?.({ id: resumed.id } as RunHandle, done("finished after resume"));
    const stage = engine.get("p1")!.stages[0]!;
    expect(stage.status).toBe("done");
    expect(stage.result).toBe("finished after resume");
    expect(engine.get("p1")!.status).toBe("complete");
  });
});

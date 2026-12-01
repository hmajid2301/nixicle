import { expect, test } from "bun:test";
import { mkdtempSync, readdirSync, rmSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createDockPublisher, readDockStatus } from "./dock-status.ts";

test("aggregates only fresh snapshots in the current session and daemon", () => {
  const root = mkdtempSync(join(tmpdir(), "pipelines-dock-"));
  const env = { XDG_RUNTIME_DIR: root, TUIOS_SOCKET: "/a.sock", TUIOS_SESSION: "one" };
  try {
    const a = createDockPublisher(env);
    const b = createDockPublisher(env);
    const other = createDockPublisher({ ...env, TUIOS_SESSION: "two" });
    const otherDaemon = createDockPublisher({ ...env, TUIOS_SOCKET: "/b.sock" });
    a({ active: 1, waiting: 1 });
    const snapshot = readdirSync(root, { recursive: true }).find((p) => String(p).endsWith(".json"))!;
    const path = join(root, String(snapshot));
    b({ active: 2, waiting: 0 });
    other({ active: 99, waiting: 0 });
    otherDaemon({ active: 99, waiting: 0 });
    expect(readDockStatus(env)).toBe("Pipelines · 3 running · 1 waiting");
    b({ active: 0, waiting: 0 });
    expect(readDockStatus(env)).toBe("Pipelines · 1 running · 1 waiting");
    utimesSync(path, 1, 1);
    expect(readDockStatus(env)).toBe("");
    writeFileSync(path, '{"active":"invalid","waiting":2}');
    expect(readDockStatus(env)).toBe("");
    a();
    expect(readDockStatus(env)).toBe("");
    expect(readDockStatus({})).toBe("");
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

import { createHash, randomUUID } from "node:crypto";
import { mkdirSync, readdirSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from "node:fs";
import { isAbsolute, join } from "node:path";

type Counts = { active: number; waiting: number };
const MAX_AGE_MS = 15_000;

function snapshotDir(env: NodeJS.ProcessEnv): string | undefined {
  const { XDG_RUNTIME_DIR: root, TUIOS_SESSION: session, TUIOS_SOCKET: socket } = env;
  if (!root || !isAbsolute(root) || !session || !socket) return;
  const key = createHash("sha256").update(JSON.stringify([socket, session])).digest("hex");
  return join(root, "pi-pipelines-dock", key);
}

export function createDockPublisher(env = process.env): (counts?: Counts) => void {
  const dir = snapshotDir(env);
  if (!dir) return () => {};
  const path = join(dir, `${randomUUID()}.json`);
  const temp = `${path}.tmp`;
  let published = false;
  return (counts) => {
    try {
      if (!counts || (!counts.active && !counts.waiting)) {
        if (published) rmSync(path, { force: true });
        published = false;
        return;
      }
      mkdirSync(dir, { recursive: true, mode: 0o700 });
      writeFileSync(temp, JSON.stringify({ active: counts.active, waiting: counts.waiting }), { mode: 0o600 });
      renameSync(temp, path);
      published = true;
    } catch {
      try { rmSync(temp, { force: true }); } catch {}
    }
  };
}

export function readDockStatus(env = process.env): string {
  const dir = snapshotDir(env);
  if (!dir) return "";
  let files: string[];
  try { files = readdirSync(dir); } catch { return ""; }
  let active = 0;
  let waiting = 0;
  const cutoff = Date.now() - MAX_AGE_MS;
  for (const file of files) {
    if (!file.endsWith(".json")) continue;
    const path = join(dir, file);
    try {
      const stat = statSync(path);
      if (!stat.isFile() || stat.size > 128 || stat.mtimeMs < cutoff) continue;
      const row = JSON.parse(readFileSync(path, "utf8"));
      if (!Number.isSafeInteger(row?.active) || row.active < 0 || !Number.isSafeInteger(row?.waiting) || row.waiting < 0) continue;
      active += row.active;
      waiting += row.waiting;
    } catch {}
  }
  return active || waiting ? `Pipelines · ${active} running · ${waiting} waiting` : "";
}

if (import.meta.main) process.stdout.write(readDockStatus());

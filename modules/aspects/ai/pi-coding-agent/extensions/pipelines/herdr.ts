// extensions/pipelines/herdr.ts
// Thin herdr CLI seam: availability, exec, and pane/tab primitives.
// Placement policy and ownership live in placement.ts.
import { execFile, execFileSync } from "node:child_process";
import { promisify } from "node:util";

const exec = promisify(execFile);

let availableCache: boolean | null = null;

export function isHerdrAvailable(): boolean {
  if (availableCache === null) {
    const inHerdr = process.env.HERDR_ENV === "1";
    const inTuios = process.env.TUIOS_ENV === "1" && !!process.env.HERDR_BIN_PATH;
    availableCache = (inHerdr || inTuios) && hasBinary(herdrBinary());
  }
  return availableCache;
}

function herdrBinary(): string {
  return process.env.HERDR_BIN_PATH || "herdr";
}

function hasBinary(cmd: string): boolean {
  try {
    execFileSync("/bin/sh", ["-c", 'command -v "$1"', "sh", cmd], { stdio: "ignore" });
    return true;
  } catch {
    return false;
  }
}

export const herdrTimeouts = { default: 10_000, create: 30_000 };

export async function herdrExec(args: string[], options: { timeoutMs?: number } = {}): Promise<string> {
  const timeout = options.timeoutMs ?? herdrTimeouts.default;
  try {
    const { stdout } = await exec(herdrBinary(), args, { encoding: "utf8", timeout, killSignal: "SIGKILL" });
    return stdout;
  } catch (e: any) {
    throw herdrError(args, e, timeout);
  }
}

function herdrError(args: string[], cause: any, timeout: number): Error {
  const stderr = typeof cause?.stderr === "string" ? cause.stderr.trim() : "";
  const status = cause?.killed && cause?.signal
    ? `timed out after ${timeout / 1000}s`
    : typeof cause?.code === "number" ? `exit ${cause.code}` : String(cause?.code ?? cause?.signal ?? "unknown");
  const detail = stderr || cause?.message || "no stderr";
  const error: any = new Error(`failed to run herdr ${args.slice(0, 2).join(" ")}: ${detail} (${status})`, { cause });
  error.stdout = cause?.stdout;
  error.stderr = cause?.stderr;
  error.code = cause?.code;
  return error;
}

export function parseJson(value: string): any {
  try {
    return JSON.parse(value);
  } catch {
    return null;
  }
}

export interface PaneEntry {
  paneId: string;
  tabId: string;
  workspaceId: string;
}

export function recordOf(value: unknown): Record<string, unknown> | null {
  return typeof value === "object" && value !== null ? (value as Record<string, unknown>) : null;
}

export function parsePaneList(output: string): PaneEntry[] {
  const parsed = parseJson(output);
  const panes = parsed?.result?.panes;
  if (parsed?.result?.type !== "pane_list" || !Array.isArray(panes)) {
    throw new Error(`Unexpected herdr pane list output: ${output.trim() || "(empty)"}`);
  }
  return panes.map((raw: unknown): PaneEntry => {
    const pane = recordOf(raw);
    const paneId = pane?.pane_id;
    const tabId = pane?.tab_id;
    const workspaceId = pane?.workspace_id;
    if (typeof paneId !== "string" || typeof tabId !== "string" || typeof workspaceId !== "string") {
      throw new Error("Unexpected herdr pane list entry");
    }
    return { paneId, tabId, workspaceId };
  });
}

export async function listPanes(): Promise<PaneEntry[]> {
  return parsePaneList(await herdrExec(["pane", "list"]));
}

export interface CreatedPane {
  paneId: string;
  tabId?: string;
}

let createLock: Promise<unknown> = Promise.resolve();

/**
 * Run a pane-creating herdr call with the long timeout. herdr may create the
 * pane even when the call times out or fails, so on failure adopt the single
 * new pane matching `isCandidate` instead of leaving an orphan shell behind.
 * Creates are serialized so a failed create never adopts a concurrent one's pane.
 */
export function execCreate(
  args: string[],
  extract: (output: string) => CreatedPane,
  isCandidate: (pane: PaneEntry, before: PaneEntry[]) => boolean,
): Promise<CreatedPane> {
  const run = createLock.then(() => createAdopting(args, extract, isCandidate));
  createLock = run.catch(() => {});
  return run;
}

async function createAdopting(
  args: string[],
  extract: (output: string) => CreatedPane,
  isCandidate: (pane: PaneEntry, before: PaneEntry[]) => boolean,
): Promise<CreatedPane> {
  let baseline: PaneEntry[] | undefined;
  try {
    baseline = await listPanes();
  } catch {
    baseline = undefined;
  }
  try {
    return extract(await herdrExec(args, { timeoutMs: herdrTimeouts.create }));
  } catch (error) {
    if (!baseline) throw error;
    const known = new Set(baseline.map((pane) => pane.paneId));
    let after: PaneEntry[];
    try {
      after = await listPanes();
    } catch {
      throw error;
    }
    const fresh = after.filter((pane) => !known.has(pane.paneId) && isCandidate(pane, baseline));
    if (fresh.length !== 1) throw error;
    return { paneId: fresh[0].paneId, tabId: fresh[0].tabId };
  }
}

export function newTabIn(workspaceId: string): (pane: PaneEntry, before: PaneEntry[]) => boolean {
  return (pane, before) => pane.workspaceId === workspaceId && !before.some((old) => old.tabId === pane.tabId);
}

export function buildTabCreateArgs(name: string, cwd: string, workspaceId: string): string[] {
  return [
    "tab", "create", "--workspace", workspaceId,
    "--label", name, "--cwd", cwd, "--no-focus",
  ];
}

export function extractRootPaneId(output: string): string {
  const paneId = parseJson(output)?.result?.root_pane?.pane_id;
  if (typeof paneId !== "string" || !paneId) {
    throw new Error(`Unexpected herdr tab create output: ${output.trim() || "(empty)"}`);
  }
  return paneId;
}

export async function currentPaneInfo(): Promise<{ paneId: string; tabId: string; workspaceId: string }> {
  // Resolve the calling pane fresh: inherited HERDR_* IDs go stale after a
  // pane moves, and `--current` keeps us on the caller rather than the
  // UI-focused pane (which may belong to another client/workspace).
  try {
    const pane = parseJson(await herdrExec(["pane", "current", "--current"]))?.result?.pane;
    if (pane?.pane_id && pane?.tab_id && pane?.workspace_id) {
      return { paneId: pane.pane_id, tabId: pane.tab_id, workspaceId: pane.workspace_id };
    }
  } catch {
    // not inside a herdr pane yet — fall back to inherited env below
  }
  const paneId = process.env.HERDR_PANE_ID;
  const tabId = process.env.HERDR_TAB_ID;
  const workspaceId = process.env.HERDR_WORKSPACE_ID;
  if (!paneId || !tabId || !workspaceId) throw new Error("herdr pane current: no pane info");
  return { paneId, tabId, workspaceId };
}

export type PaneState = "present" | "missing" | "unavailable";

export function parsePaneGet(output: string, paneId: string): PaneState {
  const parsed = parseJson(output);
  const err = parsed?.error;
  if (err?.code === "pane_not_found" || err?.code === "not_found") return "missing";
  if (parsed?.result?.pane?.pane_id === paneId) return "present";
  return "unavailable";
}

export async function createPane(name: string, cwd: string): Promise<string> {
  const { workspaceId } = await currentPaneInfo();
  const { paneId } = await execCreate(
    buildTabCreateArgs(name, cwd, workspaceId),
    (output) => ({ paneId: extractRootPaneId(output) }),
    newTabIn(workspaceId),
  );
  try {
    await herdrExec(["pane", "rename", paneId, name]);
  } catch {
    // cosmetic — pane label is optional
  }
  return paneId;
}

export async function paneRun(paneId: string, command: string): Promise<void> {
  await herdrExec(["pane", "run", paneId, command]);
}

export async function paneSendKeys(paneId: string, keys: string): Promise<void> {
  await herdrExec(["pane", "send-keys", paneId, keys]);
}

export async function paneReadAsync(paneId: string, lines = 50): Promise<string> {
  return herdrExec(["pane", "read", paneId, "--source", "visible", "--lines", String(lines)]);
}

export async function paneGet(paneId: string): Promise<PaneState> {
  try {
    return parsePaneGet(await herdrExec(["pane", "get", paneId]), paneId);
  } catch (e: any) {
    for (const raw of [e?.stderr, e?.stdout]) {
      if (typeof raw !== "string" || !raw.trim()) continue;
      if (parsePaneGet(raw, paneId) === "missing") return "missing";
      if (/\b(?:pane_not_found|not_found)\b/.test(raw)) return "missing";
    }
    return "unavailable";
  }
}

export async function paneClose(paneId: string): Promise<void> {
  await herdrExec(["pane", "close", paneId]);
}

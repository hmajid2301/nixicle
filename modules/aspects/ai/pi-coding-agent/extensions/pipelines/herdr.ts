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

export async function herdrExec(args: string[]): Promise<string> {
  const { stdout } = await exec(herdrBinary(), args, { encoding: "utf8", timeout: 10_000, killSignal: "SIGKILL" });
  return stdout;
}

export function parseJson(value: string): any {
  try {
    return JSON.parse(value);
  } catch {
    return null;
  }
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
  const paneId = extractRootPaneId(await herdrExec(buildTabCreateArgs(name, cwd, workspaceId)));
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

import { closeSync, openSync, readSync, statSync } from "node:fs";
import { StringDecoder } from "node:string_decoder";

export interface SessionStats {
  cost: number;
  contextTokens?: number;
  provider?: string;
  model?: string;
  lastTool?: string;
  lastTarget?: string;
  lastText: string;
}

interface Cursor {
  offset: number;
  carry: string;
  decoder: StringDecoder;
  stats: SessionStats;
}

const MAX_READ_BYTES = 8 * 1024 * 1024;
const TARGET_KEYS = ["path", "file_path", "filePath", "command", "pattern", "url", "query"];

function contextOf(usage: any): number | undefined {
  if (!usage || typeof usage !== "object") return undefined;
  if (typeof usage.totalTokens === "number" && usage.totalTokens > 0) return usage.totalTokens;
  const parts = [usage.input, usage.output, usage.cacheRead, usage.cacheWrite].filter((n) => typeof n === "number");
  return parts.length ? parts.reduce((a, b) => a + b, 0) : undefined;
}

function argsOf(raw: unknown): Record<string, unknown> | undefined {
  if (raw && typeof raw === "object") return raw as Record<string, unknown>;
  if (typeof raw !== "string") return undefined;
  try {
    return JSON.parse(raw);
  } catch {
    return undefined;
  }
}

function targetOf(args: Record<string, unknown> | undefined): string | undefined {
  if (!args) return undefined;
  for (const key of TARGET_KEYS) {
    const value = args[key];
    if (typeof value === "string" && value.trim()) return value.trim().split("\n")[0];
  }
  return undefined;
}

export function applyEntry(stats: SessionStats, entry: any): void {
  const msg = entry?.message ?? entry;
  if (msg?.role !== "assistant") return;
  const cost = msg.usage?.cost?.total;
  if (typeof cost === "number" && Number.isFinite(cost)) stats.cost += cost;
  const tokens = contextOf(msg.usage);
  if (tokens !== undefined) stats.contextTokens = tokens;
  if (typeof msg.provider === "string") stats.provider = msg.provider;
  if (typeof msg.model === "string") stats.model = msg.model;
  if (!Array.isArray(msg.content)) return;
  for (const part of msg.content) {
    if (part?.type === "text" && typeof part.text === "string" && part.text.trim()) {
      stats.lastText = part.text.trim();
    } else if (part?.type === "toolCall" || part?.type === "tool_call" || part?.type === "toolUse") {
      stats.lastTool = part.name;
      stats.lastTarget = targetOf(argsOf(part.arguments ?? part.input));
    }
  }
}

export function createStatsReader(): (path: string) => SessionStats | undefined {
  const cursors = new Map<string, Cursor>();
  return (path) => {
    let size: number;
    try {
      size = statSync(path).size;
    } catch {
      return cursors.get(path)?.stats;
    }
    let cursor = cursors.get(path);
    if (!cursor || size < cursor.offset) {
      cursor = { offset: 0, carry: "", decoder: new StringDecoder("utf8"), stats: { cost: 0, lastText: "" } };
      cursors.set(path, cursor);
    }
    if (size === cursor.offset) return cursor.stats;
    const length = Math.min(size - cursor.offset, MAX_READ_BYTES);
    const buffer = Buffer.allocUnsafe(length);
    let fd: number | undefined;
    try {
      fd = openSync(path, "r");
      readSync(fd, buffer, 0, length, cursor.offset);
    } catch {
      return cursor.stats;
    } finally {
      if (fd !== undefined) closeSync(fd);
    }
    cursor.offset += length;
    const lines = (cursor.carry + cursor.decoder.write(buffer)).split("\n");
    cursor.carry = lines.pop() ?? "";
    for (const line of lines) {
      if (!line.trim()) continue;
      try {
        applyEntry(cursor.stats, JSON.parse(line));
      } catch {}
    }
    return cursor.stats;
  };
}

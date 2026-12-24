import type { AgentGroup, AgentNode, AgentTree, NodeState } from "./tree.ts";

export type Role = "text" | "muted" | "dim" | "accent" | "success" | "warning" | "error" | "border" | "title";
export interface Seg {
  role: Role;
  text: string;
}
export type Line = Seg[];
export type View = "collapsed" | "tree" | "timeline";
export const VIEWS: View[] = ["collapsed", "tree", "timeline"];

export const GLYPH: Record<NodeState, [string, Role]> = {
  working: ["●", "success"],
  idle: ["●", "dim"],
  needs: ["◐", "warning"],
  queued: ["○", "dim"],
  done: ["✓", "accent"],
  error: ["✗", "error"],
  halted: ["⊘", "dim"],
};

const seg = (text: string, role: Role = "text"): Seg => ({ role, text });
const len = (text: string): number => [...text].length;
export const lineText = (line: Line): string => line.map((s) => s.text).join("");
const lineLen = (line: Line): number => line.reduce((n, s) => n + len(s.text), 0);

export function fit(text: string, n: number, right = false): string {
  if (n <= 0) return "";
  const chars = [...text];
  if (chars.length > n) return n === 1 ? "…" : `${chars.slice(0, n - 1).join("")}…`;
  const pad = " ".repeat(n - chars.length);
  return right ? pad + text : text + pad;
}

function fitLeft(text: string, n: number): string {
  const chars = [...text];
  if (chars.length <= n) return text.padEnd(n);
  return n <= 1 ? "…" : `…${chars.slice(chars.length - n + 1).join("")}`;
}

function padLine(line: Line, width: number): Line {
  const used = lineLen(line);
  if (used <= width) return [...line, seg(" ".repeat(width - used))];
  const out: Line = [];
  let room = width;
  for (const s of line) {
    if (room <= 0) break;
    const n = len(s.text);
    if (n < room) {
      out.push(s);
      room -= n;
    } else {
      out.push({ role: s.role, text: fit(s.text, room) });
      room = 0;
    }
  }
  return out;
}

export function fmtAge(ms: number): string {
  const s = Math.max(0, Math.floor(ms / 1000));
  if (s < 60) return `${s}s`;
  const m = Math.floor(s / 60);
  if (m < 60) return `${m}m`;
  return `${Math.floor(m / 60)}h${String(m % 60).padStart(2, "0")}`;
}

export function fmtCost(cost: number | undefined): string {
  return cost === undefined ? "" : `$${cost.toFixed(2)}`;
}

export function ctxBar(pct: number, cells = 5): Line {
  const full = Math.max(0, Math.min(cells, Math.round((pct / 100) * cells)));
  const role: Role = pct >= 90 ? "error" : pct >= 80 ? "warning" : "accent";
  return [seg("▓".repeat(full), role), seg("░".repeat(cells - full), "border")];
}

function ageOf(node: AgentNode, now: number): string {
  if (!node.startedAt) return "";
  return fmtAge((node.endedAt ?? now) - node.startedAt);
}

export function summary(tree: AgentTree, short = false): Line {
  const t = tree.totals;
  const parts: Line = [];
  const add = (n: number, glyph: string, role: Role, word: string) => {
    if (!n) return;
    if (parts.length) parts.push(seg(short ? " " : "  "));
    parts.push(seg(`${glyph}${n}`, role));
    if (!short) parts.push(seg(` ${word}`, "dim"));
  };
  add(t.working, "●", "success", "working");
  add(t.needs, "◐", "warning", "needs you");
  add(t.idle, "●", "dim", "idle");
  add(t.queued, "○", "dim", "queued");
  add(t.done, "✓", "accent", "done");
  add(t.error, "✗", "error", "failed");
  if (t.cost > 0) parts.push(seg(short ? " " : "  "), seg(fmtCost(t.cost), "title"));
  return parts;
}

function box(title: Line, tree: AgentTree, body: Line[], width: number, foot?: Line): Line[] {
  const inner = width - 2;
  const long = summary(tree);
  const right = lineLen(long) + lineLen(title) + 10 <= width ? long : summary(tree, true);
  const top: Line = [seg("╭─", "border"), seg(" "), ...title, seg(" ")];
  const tail: Line = right.length ? [seg(" "), ...right, seg(" ")] : [];
  const fill = width - lineLen(top) - lineLen(tail) - 1;
  const head = fill >= 1 ? [...top, seg("─".repeat(fill), "border"), ...tail, seg("╮", "border")] : [...padLine(top, width - 1), seg("╮", "border")];
  const bottom: Line = [seg("╰─", "border")];
  if (foot?.length) bottom.push(seg(" "), ...foot, seg(" "));
  const bfill = width - lineLen(bottom) - 1;
  const last = bfill >= 0 ? [...bottom, seg("─".repeat(bfill), "border"), seg("╯", "border")] : [seg("╰", "border"), seg("─".repeat(inner), "border"), seg("╯", "border")];
  return [head, ...body.map((l) => [seg("│", "border"), ...padLine(l, inner), seg("│", "border")]), last];
}

function groupHeader(group: AgentGroup, now: number, inner: number): Line {
  const glyph = group.state === "active" ? "◈" : group.state === "complete" ? "✓" : group.state === "failed" ? "✗" : "⊘";
  const role: Role = group.state === "failed" ? "error" : group.state === "active" ? "accent" : "dim";
  const left: Line = [seg(" "), seg(glyph, role), seg(" "), seg(group.title, "title")];
  if (group.creditLimit) left.push(seg("  credit limit hit", "error"));
  if (group.state !== "active") left.push(seg(`  ${group.state}`, "dim"));
  const age = fmtAge((group.endedAt ?? now) - group.startedAt);
  const pad = inner - lineLen(left) - len(age) - 1;
  return pad > 0 ? [...left, seg(" ".repeat(pad)), seg(age, "dim"), seg(" ")] : left;
}

interface Cols {
  name: number;
  where: number;
  ctx: boolean;
  cost: boolean;
  age: boolean;
}

function columns(tree: AgentTree, inner: number): Cols {
  const names = tree.groups.flatMap((g) => g.nodes.map((n) => len(n.name)));
  return {
    name: Math.min(14, Math.max(6, ...names)),
    where: inner >= 96 ? 20 : inner >= 84 ? 14 : 0,
    ctx: inner >= 70,
    cost: inner >= 56,
    age: inner >= 46,
  };
}

function nodeRow(node: AgentNode, prefix: string, cols: Cols, inner: number, now: number): Line {
  const [glyph, grole] = GLYPH[node.state];
  const needs = node.state === "needs";
  const left: Line = [seg(" "), seg(prefix, "border"), seg(glyph, grole), seg(" "), seg(fit(node.name, cols.name), needs ? "warning" : "title"), seg(" ")];
  const right: Line = [];
  if (cols.where) right.push(node.where ? seg("  → ", "dim") : seg("    "), seg(node.where ? fitLeft(node.where, cols.where) : " ".repeat(cols.where), "muted"));
  if (cols.ctx) {
    if (node.ctxPct === undefined) right.push(seg(" ".repeat(10)));
    else right.push(seg(" "), ...ctxBar(node.ctxPct), seg(fit(`${node.ctxPct}%`, 4, true), node.ctxPct >= 80 ? "warning" : "muted"));
  }
  if (cols.cost) right.push(seg(fit(fmtCost(node.cost), 7, true)));
  if (cols.age) right.push(seg(fit(ageOf(node, now), 5, true), "dim"));
  right.push(seg(" "));
  const badge = needs ? " NEEDS YOU" : "";
  const room = inner - lineLen(left) - lineLen(right) - len(badge);
  const lineRole: Role = needs ? "warning" : node.state === "queued" || node.state === "halted" || node.state === "idle" ? "dim" : node.state === "error" ? "error" : "muted";
  const body: Line = [seg(fit(node.line, Math.max(0, room)), lineRole)];
  if (badge) body.push(seg(badge, "warning"));
  return [...left, ...body, ...right];
}

export function renderTree(tree: AgentTree, width: number, now = Date.now(), foot?: Line): Line[] {
  const inner = width - 2;
  const cols = columns(tree, inner);
  const body: Line[] = [];
  tree.groups.forEach((group, gi) => {
    if (gi > 0) body.push([]);
    body.push(groupHeader(group, now, inner));
    group.nodes.forEach((node, i) => {
      body.push(nodeRow(node, i === group.nodes.length - 1 ? "└ " : "├ ", cols, inner, now));
    });
  });
  return box([seg("◈ ", "accent"), seg("pipelines", "title")], tree, body, width, foot);
}

function focus(tree: AgentTree): Line {
  const nodes = tree.groups.flatMap((g) => g.nodes);
  const needs = nodes.find((n) => n.state === "needs");
  if (needs) return [seg(needs.name, "warning"), seg(" needs you: ", "warning"), seg(needs.line, "warning")];
  const hot = nodes.filter((n) => n.state === "working" && (n.ctxPct ?? 0) >= 80).sort((a, b) => (b.ctxPct ?? 0) - (a.ctxPct ?? 0))[0];
  if (hot) return [seg(`${hot.name} `, "muted"), seg(`${hot.ctxPct}% ctx`, "warning")];
  const working = nodes.find((n) => n.state === "working");
  if (working) return [seg(`${working.name} `, "text"), seg(working.line, "muted")];
  const failed = nodes.find((n) => n.state === "error");
  if (failed) return [seg(`${failed.name} failed: `, "error"), seg(failed.line, "muted")];
  return [seg("idle", "dim")];
}

export function renderCollapsed(tree: AgentTree, width: number, now = Date.now()): Line[] {
  const nodes = tree.groups.flatMap((g) => g.nodes);
  const lead = tree.groups.find((g) => g.state === "active") ?? tree.groups[0];
  const dots: Line = [seg("  ")];
  for (const n of nodes.slice(0, 16)) {
    const [glyph, role] = GLYPH[n.state];
    dots.push(seg(glyph, role));
  }
  if (nodes.length > 16) dots.push(seg("…", "dim"));
  const tail: Line = [];
  if (lead && width >= 70) tail.push(seg("  ·  ", "dim"), seg(fmtAge((lead.endedAt ?? now) - lead.startedAt), "dim"));
  if (tree.totals.cost > 0) tail.push(seg("  ·  ", "dim"), seg(fmtCost(tree.totals.cost), "title"));
  const mid: Line = [seg("  ·  ", "dim"), ...focus(tree)];
  const more = tree.groups.length > 1 ? ` +${tree.groups.length - 1}` : "";
  const fixed = 3 + lineLen(dots) + lineLen(tail);
  const titleW = lead ? Math.min(len(lead.title) + len(more), Math.max(8, width - fixed - Math.min(lineLen(mid), 30))) : 0;
  const head: Line = [seg(" ◈ ", "accent")];
  if (lead) head.push(seg(fit(lead.title + more, titleW).trimEnd(), "title"));
  const room = width - lineLen(head) - lineLen(dots) - lineLen(tail);
  return [[...head, ...dots, ...padLine(mid, Math.max(0, Math.min(room, lineLen(mid)))), ...tail]];
}

const BAR: Record<NodeState, [string, string, Role]> = {
  working: ["█", "▸", "success"],
  idle: ["░", "●", "dim"],
  needs: ["▒", "◐", "warning"],
  queued: ["", "", "dim"],
  done: ["█", "✓", "accent"],
  error: ["█", "✗", "error"],
  halted: ["", "⊘", "dim"],
};

function clock(ms: number): string {
  const s = Math.floor(ms / 1000);
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  return h > 0 ? `${h}:${String(m).padStart(2, "0")}h` : `${m}:${String(s % 60).padStart(2, "0")}`;
}

function axis(span: number, cells: number): { ticks: string; labels: string } {
  const step = Math.max(8, Math.floor(cells / 4));
  let ticks = "";
  let labels = "";
  for (let c = 0; c < cells; c++) ticks += c % step === 0 ? "┊" : " ";
  for (let c = 0; c < cells; c += step) {
    const label = clock((span * c) / cells);
    if (c + len(label) > cells) break;
    labels = labels.padEnd(c) + label;
  }
  return { ticks, labels: labels.padEnd(cells) };
}

export function renderTimeline(tree: AgentTree, width: number, now = Date.now(), foot?: Line): Line[] {
  const inner = width - 2;
  const nameW = Math.min(14, Math.max(6, ...tree.groups.flatMap((g) => g.nodes.map((n) => len(n.name) + 2))));
  const tailW = 16;
  const cells = Math.max(10, inner - nameW - tailW - 2);
  const body: Line[] = [];
  tree.groups.forEach((group, gi) => {
    if (gi > 0) body.push([]);
    body.push(groupHeader(group, now, inner));
    const start = group.startedAt;
    const end = Math.max(group.endedAt ?? now, start + 1000);
    const span = end - start;
    const at = (t: number) => Math.max(0, Math.min(cells - 1, Math.floor(((t - start) / span) * cells)));
    const { ticks, labels } = axis(span, cells);
    body.push([seg(" ".repeat(nameW + 1)), seg(labels, "dim")]);
    body.push([seg(" ".repeat(nameW + 1)), seg(ticks, "border")]);
    for (const node of group.nodes) {
      const [fill, cap, role] = BAR[node.state];
      const row: Line = [seg(" "), seg(fit(node.name, nameW), node.state === "needs" ? "warning" : node.state === "queued" ? "dim" : "title")];
      let note: Line;
      if (node.state === "queued" || !node.startedAt) {
        const from = at(now) > cells - 6 ? Math.max(0, cells - 6) : at(now);
        if (node.state === "needs") {
          row.push(seg(" ".repeat(at(now))), seg("◐", "warning"));
          note = [seg(`  ${node.line}`, "warning")];
        } else {
          row.push(seg(" ".repeat(from)), seg("┄".repeat(Math.min(4, cells - from)), "border"));
          note = [seg(` ${node.line}`, "dim")];
        }
      } else {
        const a = at(node.startedAt);
        const b = Math.max(a, at(node.state === "needs" ? now : (node.endedAt ?? now)));
        row.push(seg(" ".repeat(a)), seg(fill.repeat(Math.max(0, b - a)), role), seg(cap, role));
        const extra =
          node.state === "needs" ? "needs you"
          : node.state === "working" && node.ctxPct !== undefined ? `${node.ctxPct}% ctx`
          : ageOf(node, now);
        note = [seg(`  ${extra}`, node.state === "needs" ? "warning" : node.ctxPct !== undefined && node.ctxPct >= 80 ? "warning" : "dim")];
      }
      body.push([...row, ...note]);
    }
    const waiting = group.nodes.filter((n) => n.state === "queued" && n.waitsOn.length);
    const blockers = [...new Set(waiting.flatMap((n) => n.waitsOn))];
    if (blockers.length) body.push([seg(" ".repeat(nameW + 1)), seg(`blocked on ${blockers.join(", ")}`, "dim")]);
  });
  return box([seg("◈ ", "accent"), seg("timeline", "title")], tree, body, width, foot);
}

export function render(view: View, tree: AgentTree, width: number, now = Date.now(), foot?: Line): Line[] {
  if (view === "collapsed") return renderCollapsed(tree, width, now);
  if (view === "timeline") return renderTimeline(tree, width, now, foot);
  return renderTree(tree, width, now, foot);
}

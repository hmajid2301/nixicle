import type { ExtensionAPI, ExtensionContext, Theme } from "@earendil-works/pi-coding-agent";
import { truncateToWidth, visibleWidth, wrapTextWithAnsi } from "@mariozechner/pi-tui";

type BadgeAccent = "syntaxKeyword" | "syntaxFunction";
export type FooterTheme = Pick<Theme, "fg" | "style"> & {
	colors: Pick<Theme["colors"], BadgeAccent | "userMessageBg" | "customMessageBg">;
};

function tab(theme: FooterTheme, icon: string, text: string, accent: BadgeAccent): string {
	return theme.fg(accent, "")
		+ theme.style(` ${icon} `, { fg: theme.colors.userMessageBg, bg: theme.colors[accent], bold: true })
		+ theme.style(` ${text} `, { fg: "customMessageText", bg: "customMessageBg" })
		+ theme.style("", { fg: theme.colors.customMessageBg });
}

export interface FooterStats {
	branch?: string | null;
	sessionName?: string;
	modelId: string;
	thinkingLevel?: string;
	used: number | null;
	total: number;
	quotaStatus?: string;
}

function clean(text: string): string {
	return text.replace(/[\x00-\x1f\x7f-\x9f]/g, " ").replace(/\s+/g, " ").trim();
}

function fmtK(n: number): string {
	return `${Math.round(n / 1000)}k`;
}

function wrap(text: string, width: number): string[] {
	return wrapTextWithAnsi(text, width).map(line => truncateToWidth(line, width, ""));
}

export function renderFooterLines(data: FooterStats, width: number, theme: FooterTheme): string[] {
	if (width <= 0) return [];
	const separator = theme.fg("dim", " │ ");
	const pct = data.used === null ? null : Math.max(0, Math.min(100, data.total > 0 ? data.used / data.total * 100 : 0));
	const color = pct === null ? "accent" : pct >= 90 ? "error" : pct >= 70 ? "bashMode" : pct >= 40 ? "warning" : "success";
	const filled = pct === null ? 0 : Math.floor(pct / 10);
	const bar = theme.fg(color, "▓".repeat(filled)) + theme.fg("dim", "░".repeat(10 - filled));
	const usedLabel = data.used === null ? "--" : fmtK(data.used);
	const context = `${theme.fg(color, "")} ${bar} ${theme.fg(color, `${usedLabel}/${fmtK(data.total)}`)}`;
	const thinking = data.thinkingLevel && data.thinkingLevel !== "off" ? ` ·${clean(data.thinkingLevel)}` : "";
	const model = theme.fg("accent", `󰚩 ${clean(data.modelId)}${thinking}`);
	const stats = [context, data.quotaStatus, model].filter((part): part is string => Boolean(part));
	const right = stats.join(separator);
	const names = [
		{ icon: "", text: clean(data.branch ?? ""), accent: "syntaxFunction" as const },
		{ icon: "", text: clean(data.sessionName ?? ""), accent: "syntaxKeyword" as const },
	].filter(name => name.text);
	const left = names.map(name => tab(theme, name.icon, name.text, name.accent)).join(" ");
	const gap = width - visibleWidth(left) - visibleWidth(right);
	if (gap >= 1) return [left ? `${left}${" ".repeat(gap)}${right}` : right];

	const lines: string[] = [];
	if (left && visibleWidth(left) <= width) {
		lines.push(left);
	} else {
		const name = names.find(name => name.icon === "") ?? names[0];
		if (name) {
			const bodyWidth = width - visibleWidth(tab(theme, name.icon, "", name.accent));
			lines.push(...(bodyWidth > 0
				? wrap(name.text, bodyWidth).map(part => tab(theme, name.icon, part, name.accent))
				: wrap(name.text, width)));
		}
	}
	let line = "";
	for (const part of stats) {
		const next = line ? `${line}${separator}${part}` : part;
		if (visibleWidth(next) <= width) {
			line = next;
		} else {
			if (line) lines.push(line);
			const wrapped = wrap(part, width);
			lines.push(...wrapped.slice(0, -1));
			line = wrapped.at(-1) ?? "";
		}
	}
	if (line) lines.push(line);
	return lines;
}

export default function statusline(pi: ExtensionAPI) {
	let enabled = false;

	function buildFooter(ctx: ExtensionContext) {
		let currentCtx = ctx;
		return (tui: { requestRender(): void }, _theme: unknown, footerData: {
			getGitBranch(): string | null;
			getExtensionStatuses(): ReadonlyMap<string, string>;
			onBranchChange(callback: () => void): () => void;
		}) => {
			const refresh = (_event: unknown, nextCtx: ExtensionContext) => {
				currentCtx = nextCtx;
				tui.requestRender();
			};
			const unsub = [
				pi.on("turn_start", refresh),
				pi.on("turn_end", refresh),
				pi.on("model_select", refresh),
				pi.on("session_info_changed", refresh),
				footerData.onBranchChange(() => tui.requestRender()),
			];
			return {
				dispose() { unsub.forEach(fn => fn()); },
				invalidate() {},
				render(width: number): string[] {
					const usage = currentCtx.getContextUsage();
					return renderFooterLines({
						used: usage?.tokens ?? null,
						total: usage?.contextWindow ?? currentCtx.model?.contextWindow ?? 128000,
						branch: footerData.getGitBranch(),
						sessionName: pi.getSessionName(),
						modelId: currentCtx.model?.id || "no-model",
						thinkingLevel: pi.getThinkingLevel(),
						quotaStatus: footerData.getExtensionStatuses().get("provider-quota"),
					}, width, currentCtx.ui.theme);
				},
			};
		};
	}

	pi.registerCommand("statusline", {
		description: "Toggle statusline footer bar",
		handler: async (_args: string, ctx: ExtensionContext) => {
			enabled = !enabled;
			ctx.ui.setFooter(enabled ? buildFooter(ctx) : undefined);
			ctx.ui.notify(enabled ? "Statusline enabled" : "Default footer restored", "info");
		},
	});

	pi.on("session_start", async (_event, ctx) => {
		if (!ctx.hasUI) return;
		enabled = true;
		ctx.ui.setFooter(buildFooter(ctx));
	});
}

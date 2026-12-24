import type { ExtensionAPI, ExtensionContext } from "@mariozechner/pi-coding-agent";
import { Key, truncateToWidth } from "@mariozechner/pi-tui";
import { createDockPublisher } from "./dock-status.ts";
import { createStatsReader } from "./session-stats.ts";
import { buildTree, type AgentTree, type WidgetModel } from "./tree.ts";
import { render, VIEWS, type Line, type Role, type View } from "./tree-render.ts";

export type { WidgetModel } from "./tree.ts";

const THEME: Record<Exclude<Role, "title" | "border">, string> = {
	text: "text",
	muted: "muted",
	dim: "dim",
	accent: "accent",
	success: "success",
	warning: "warning",
	error: "error",
};

export function nextView(view: View): View {
	return VIEWS[(VIEWS.indexOf(view) + 1) % VIEWS.length];
}

function paint(theme: any, line: Line): string {
	return line
		.map(({ role, text }) => {
			if (!text.trim()) return text;
			if (role === "title") return theme.bold(theme.fg("text", text));
			return theme.fg(role === "border" ? "borderMuted" : THEME[role], text);
		})
		.join("");
}

export function registerWidget(
	pi: ExtensionAPI,
	getModel: () => WidgetModel,
	opts: { view?: View; onTree?: (tree: AgentTree) => void } = {},
): void {
	let timer: ReturnType<typeof setInterval> | undefined;
	let publishDock: ReturnType<typeof createDockPublisher> | undefined;
	let tuiRef: { requestRender?: () => void } | undefined;
	let view: View = opts.view ?? "collapsed";
	let current: ExtensionContext | undefined;
	const stats = createStatsReader();

	const contextWindow = (ctx: ExtensionContext) => (provider?: string, model?: string): number | undefined => {
		const found = provider && model ? ctx.modelRegistry?.find?.(provider, model) : undefined;
		return found?.contextWindow ?? ctx.model?.contextWindow;
	};

	const draw = (ctx: ExtensionContext): void => {
		const tree = buildTree(getModel(), { stats, contextWindow: contextWindow(ctx) });
		opts.onTree?.(tree);
		publishDock?.({ active: tree.totals.working, waiting: tree.totals.needs + tree.totals.queued });
		if (!ctx.hasUI) return;
		if (tree.groups.length === 0) {
			ctx.ui.setWidget("pipelines", undefined);
			tuiRef = undefined;
			return;
		}
		ctx.ui.setWidget("pipelines", (tui: any, theme: any) => {
			tuiRef = tui;
			return {
				render(width: number): string[] {
					const foot: Line = [{ role: "dim", text: `${view} · ctrl+alt+v` }];
					return render(view, tree, Math.max(30, width), Date.now(), foot).map((line) => truncateToWidth(paint(theme, line), width));
				},
				invalidate() {},
				dispose() {
					if (tuiRef === tui) tuiRef = undefined;
				},
			};
		});
	};

	const setView = (next: View, ctx?: ExtensionContext): void => {
		view = next;
		const target = ctx ?? current;
		if (target) draw(target);
		tuiRef?.requestRender?.();
	};

	pi.registerCommand("pipelines-view", {
		description: `Switch the pipelines widget view: ${VIEWS.join(", ")} (no argument cycles)`,
		handler: async (args: string, ctx: ExtensionContext) => {
			const wanted = args?.trim() as View;
			if (wanted && !VIEWS.includes(wanted)) {
				ctx.ui.notify(`Unknown view "${wanted}". Use ${VIEWS.join(", ")}.`, "warning");
				return;
			}
			setView(wanted || nextView(view), ctx);
		},
	});

	try {
		pi.registerShortcut(Key.ctrlAlt("v"), {
			description: "Cycle the pipelines widget view",
			handler: async (ctx: ExtensionContext) => setView(nextView(view), ctx),
		});
	} catch {}

	pi.on("session_start", (_event, ctx: ExtensionContext) => {
		if (timer) return;
		current = ctx;
		if (process.env.TUIOS_ENV === "1") publishDock = createDockPublisher();
		draw(ctx);
		timer = setInterval(() => {
			draw(ctx);
			tuiRef?.requestRender?.();
		}, 1000);
		if (timer.unref) timer.unref();
	});

	pi.on("session_shutdown", () => {
		if (timer) clearInterval(timer);
		timer = undefined;
		publishDock?.();
		publishDock = undefined;
		tuiRef = undefined;
		current = undefined;
	});
}

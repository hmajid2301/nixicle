import { basename } from "node:path";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

export function terminalTitle(name: string | undefined, cwd: string): string {
	const clean = name?.replace(/[\x00-\x1f\x7f-\x9f]/g, " ").replace(/\s+/g, " ").trim();
	return clean || `π ${basename(cwd)}`;
}

export default function (pi: ExtensionAPI) {
	const apply = (ctx: ExtensionContext) => {
		if (ctx.hasUI) ctx.ui.setTitle(terminalTitle(pi.getSessionName(), ctx.cwd));
	};
	pi.on("session_start", (_event, ctx) => {
		setTimeout(() => apply(ctx), 100);
	});
	pi.on("session_info_changed", (_event, ctx) => apply(ctx));
	pi.on("agent_start", (_event, ctx) => apply(ctx));
	pi.on("agent_end", (_event, ctx) => apply(ctx));
}

import { expect, test } from "bun:test";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import terminalTitleExtension, { terminalTitle } from "./terminal-title.ts";

test("uses the session name alone, else the cwd", () => {
	expect(terminalTitle("Forgejo Migration", "/home/haseeb/nixicle")).toBe("Forgejo Migration");
	expect(terminalTitle(undefined, "/home/haseeb/nixicle")).toBe("π nixicle");
	expect(terminalTitle(" \x1b]0;x\x07 ", "/tmp/a")).toBe("]0;x");
	expect(terminalTitle("  ", "/tmp/a")).toBe("π a");
});

test("retitles when the session name changes", () => {
	const handlers = new Map<string, Function>();
	const titles: string[] = [];
	let name: string | undefined = "First";
	terminalTitleExtension({
		on: (event: string, handler: Function) => handlers.set(event, handler),
		getSessionName: () => name,
	} as unknown as ExtensionAPI);
	const ctx = { hasUI: true, cwd: "/home/haseeb/nixicle", ui: { setTitle: (t: string) => titles.push(t) } } as unknown as ExtensionContext;
	handlers.get("session_info_changed")?.({}, ctx);
	name = undefined;
	handlers.get("agent_start")?.({}, ctx);
	name = "Renamed";
	handlers.get("agent_end")?.({}, ctx);
	expect(titles).toEqual(["First", "π nixicle", "Renamed"]);
});

import { expect, mock, test } from "bun:test";
import type { ExtensionAPI } from "@mariozechner/pi-coding-agent";
import { registerCommands } from "./commands.ts";
import type { ModelLike } from "./session-model.ts";

function subCommand(choice?: string) {
	const handlers = new Map<string, Parameters<ExtensionAPI["registerCommand"]>[1]["handler"]>();
	const sub = mock(async (_agent: string, _task: string, _model?: string) => "spawned");
	registerCommands({ registerCommand: (name, command) => handlers.set(name, command.handler) } as ExtensionAPI, {
		agents: [
			{ name: "explore", description: "", systemPrompt: "", source: "user", filePath: "/explore.md" },
			{ name: "external", description: "", systemPrompt: "", source: "user", filePath: "/external.md", cli: "claude" },
		],
		sub,
		listPipelines: () => [],
		cancelPipeline: () => false,
		startPlanPreset: () => "",
		startIteratePreset: () => "",
		startBtw: () => "",
		closeBtw: () => false,
	});
	const select = mock(async (_title: string, _models: string[]) => choice);
	const notify = mock(() => {});
	const getAvailable = mock(() => [{ provider: "claude-code", id: "default" }]);
	const ctx = { ui: { select, notify }, modelRegistry: { getAvailable } };
	return {
		sub, select, notify, getAvailable,
		run: (args: string, scopedModels: { model: ModelLike }[] = []) =>
			handlers.get("sub")!(args, { ...ctx, scopedModels } as Parameters<NonNullable<ReturnType<typeof handlers.get>>>[1]),
	};
}

test("plain /sub starts without asking for a model", async () => {
	const { run, select, sub } = subCommand();
	await run("explore check the repo");
	expect(select).not.toHaveBeenCalled();
	expect(sub).toHaveBeenCalledWith("explore", "check the repo");
});

test("/sub --choose-model launches with the selected provider-qualified model", async () => {
	const { run, select, sub } = subCommand("claude-code/default");
	await run("--choose-model explore check the repo");
	expect(select).toHaveBeenCalledWith("Choose a model for explore", ["claude-code/default"]);
	expect(sub).toHaveBeenCalledWith("explore", "check the repo", "claude-code/default");
});

test("the model picker respects session scope and cancellation does not spawn", async () => {
	const { run, select, sub, getAvailable } = subCommand();
	await run("--choose-model explore check the repo", [{ model: { provider: "openai-codex", id: "gpt-6.2-sol" } }]);
	expect(select).toHaveBeenCalledWith("Choose a model for explore", ["openai-codex/gpt-6.2-sol"]);
	expect(getAvailable).not.toHaveBeenCalled();
	expect(sub).not.toHaveBeenCalled();
});

test("the Pi model picker does not start non-Pi agents", async () => {
	const { run, select, sub, notify } = subCommand();
	await run("--choose-model external check the repo");
	expect(notify).toHaveBeenCalledWith("Model selection is only available for Pi subagents.", "warning");
	expect(select).not.toHaveBeenCalled();
	expect(sub).not.toHaveBeenCalled();
});

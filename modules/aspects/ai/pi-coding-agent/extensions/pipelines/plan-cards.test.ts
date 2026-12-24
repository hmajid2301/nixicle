import { expect, test } from "bun:test";
import { isPlanTodosEvent, planCards } from "./plan-cards.ts";

const todos = [
	{ step: 1, text: "Read the code", completed: true },
	{ step: 2, text: "Write the fix", completed: false },
	{ step: 3, text: "Run tests", completed: false },
];

test("planning puts every step in plan", () => {
	expect(planCards(todos, false, new Set()).specs.map((s) => s.want)).toEqual(["plan", "plan", "plan"]);
});

test("executing marks done, the first open step doing, the rest todo", () => {
	const { specs, keys } = planCards(todos, true, new Set());
	expect(specs.map((s) => [s.title, s.want])).toEqual([
		["plan · Read the code", "done"],
		["plan · Write the fix", "doing"],
		["plan · Run tests", "todo"],
	]);
	expect(planCards([], false, keys).specs.map((s) => s.want)).toEqual(["gone", "gone", "gone"]);
});

test("isPlanTodosEvent rejects malformed payloads", () => {
	expect(isPlanTodosEvent({ todos, executing: true })).toBe(true);
	expect(isPlanTodosEvent({ todos: [{ text: 1 }], executing: true })).toBe(false);
	expect(isPlanTodosEvent(null)).toBe(false);
});

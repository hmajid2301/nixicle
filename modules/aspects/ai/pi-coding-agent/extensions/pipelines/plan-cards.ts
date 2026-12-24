import type { CardSpec } from "./tuios-cards.ts";

export interface TodoItem {
	step: number;
	text: string;
	completed: boolean;
}

export interface PlanTodosEvent {
	todos: TodoItem[];
	executing: boolean;
}

export const PLAN_TODOS_EVENT = "plan-mode:todos";

export function isPlanTodosEvent(value: unknown): value is PlanTodosEvent {
	const v = value as PlanTodosEvent;
	return !!v && typeof v.executing === "boolean" && Array.isArray(v.todos) && v.todos.every((t) => typeof t?.text === "string" && typeof t.step === "number" && typeof t.completed === "boolean");
}

export function planCards(todos: TodoItem[], executing: boolean, previous: ReadonlySet<string>): { specs: CardSpec[]; keys: Set<string> } {
	const keys = new Set<string>();
	const firstOpen = todos.findIndex((t) => !t.completed);
	const specs: CardSpec[] = todos.map((todo, i) => {
		const key = `plan:${todo.step}:${todo.text}`;
		keys.add(key);
		const want = !executing ? "plan" : todo.completed ? "done" : i === firstOpen ? "doing" : "todo";
		return { key, title: `plan · ${todo.text}`, prompt: todo.text, want };
	});
	for (const key of previous) {
		if (!keys.has(key)) specs.push({ key, title: "", prompt: "", want: "gone" });
	}
	return { specs, keys };
}

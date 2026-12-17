import { expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { projectSkills } from "./project-skills.ts";

test("detects slidev from an ancestor package.json", () => {
	const root = mkdtempSync(join(tmpdir(), "project-skills-"));
	writeFileSync(join(root, "package.json"), JSON.stringify({ devDependencies: { "@slidev/cli": "^52" } }));
	mkdirSync(join(root, "decks/talk"), { recursive: true });
	expect(projectSkills(join(root, "decks/talk"))).toEqual(["slidev"]);
});

test("stops at the nearest matching package.json and ignores others", () => {
	const root = mkdtempSync(join(tmpdir(), "project-skills-"));
	writeFileSync(join(root, "package.json"), JSON.stringify({ dependencies: { react: "^19" } }));
	expect(projectSkills(root)).toEqual([]);
	writeFileSync(join(root, "package.json"), "{not json");
	expect(projectSkills(root)).toEqual([]);
});

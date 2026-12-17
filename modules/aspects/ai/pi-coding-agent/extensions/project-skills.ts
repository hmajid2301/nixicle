import { existsSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const skillsRoot = join(process.env.XDG_DATA_HOME || join(homedir(), ".local/share"), "pi/project-skills");

const detectors: Record<string, (pkg: Record<string, Record<string, string> | undefined>) => boolean> = {
	slidev: (pkg) =>
		Object.keys({ ...pkg.dependencies, ...pkg.devDependencies }).some((name) => name.startsWith("@slidev/")),
};

export function projectSkills(cwd: string): string[] {
	for (let dir = cwd; ; dir = dirname(dir)) {
		const file = join(dir, "package.json");
		if (existsSync(file)) {
			try {
				const pkg = JSON.parse(readFileSync(file, "utf8"));
				const matched = Object.keys(detectors).filter((name) => detectors[name](pkg));
				if (matched.length > 0) return matched;
			} catch {}
		}
		if (dirname(dir) === dir) return [];
	}
}

export default function (pi: ExtensionAPI) {
	pi.on("resources_discover", (event) => ({
		skillPaths: projectSkills(event.cwd)
			.map((name) => join(skillsRoot, name))
			.filter((path) => existsSync(path)),
	}));
}

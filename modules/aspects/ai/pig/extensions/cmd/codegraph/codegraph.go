package main

import (
	"errors"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

type runResult struct {
	Stdout   string
	Stderr   string
	ExitCode int
	Killed   bool
}

type runner interface {
	Run(args []string, cwd string, timeoutMs int) (runResult, error)
}

type tool struct {
	name        string
	label       string
	description string
	params      []param
	timeoutMs   int
	args        func(p map[string]any) []string
	details     func(p map[string]any) map[string]any
	indexed     bool
}

type param struct {
	name        string
	kind        string
	description string
	required    bool
}

const projectPathDescription = "Project path to run codegraph in (defaults to current cwd)"

var tools = []tool{
	{
		name: "codegraph_explore", label: "codegraph explore",
		description: "Explore an indexed codebase with codegraph. Prefer this over grep/find for structural questions and codebase understanding.",
		params: []param{
			{"query", "string", "Exploration query, e.g. 'how does auth reach the database?'", true},
			{"projectPath", "string", projectPathDescription, false},
		},
		timeoutMs: 120_000,
		args:      func(p map[string]any) []string { return []string{"explore", str(p, "query")} },
		details: func(p map[string]any) map[string]any {
			return map[string]any{"command": "explore", "query": str(p, "query")}
		},
		indexed: true,
	},
	{
		name: "codegraph_status", label: "codegraph status",
		description: "Show codegraph index status for the current project.",
		params:      []param{{"projectPath", "string", projectPathDescription, false}},
		timeoutMs:   30_000,
		args:        func(map[string]any) []string { return []string{"status"} },
		details:     func(map[string]any) map[string]any { return map[string]any{"command": "status"} },
		indexed:     true,
	},
	{
		name: "codegraph_init", label: "codegraph init",
		description: "Initialize a codegraph index for the current project.",
		params:      []param{{"projectPath", "string", "Project path to initialize (defaults to current cwd)", false}},
		timeoutMs:   300_000,
		args:        func(map[string]any) []string { return []string{"init"} },
		details:     func(map[string]any) map[string]any { return map[string]any{"command": "init"} },
	},
	{
		name: "codegraph_sync", label: "codegraph sync",
		description: "Sync changes since the last index. Run this when codegraph tools fail or return stale results after files changed.",
		params:      []param{{"projectPath", "string", "Project path to sync (defaults to current cwd)", false}},
		timeoutMs:   120_000,
		args:        func(map[string]any) []string { return []string{"sync"} },
		details:     func(map[string]any) map[string]any { return map[string]any{"command": "sync"} },
	},
	{
		name: "codegraph_node", label: "codegraph node",
		description: "Read one symbol or file through codegraph with structural context.",
		params: []param{
			{"target", "string", "Symbol or file path to inspect", true},
			{"projectPath", "string", projectPathDescription, false},
		},
		timeoutMs: 60_000,
		args:      func(p map[string]any) []string { return []string{"node", str(p, "target")} },
		details: func(p map[string]any) map[string]any {
			return map[string]any{"command": "node", "target": str(p, "target")}
		},
		indexed: true,
	},
	{
		name: "codegraph_impact", label: "codegraph impact",
		description: "Analyze the blast radius of changing a symbol before refactoring.",
		params: []param{
			{"symbol", "string", "Symbol to analyze", true},
			{"depth", "number", "Traversal depth", false},
			{"projectPath", "string", projectPathDescription, false},
		},
		timeoutMs: 60_000,
		args: func(p map[string]any) []string {
			args := []string{"impact", str(p, "symbol")}
			if d, ok := p["depth"].(float64); ok {
				args = append(args, "--depth", jsNumber(d))
			}
			return args
		},
		details: func(p map[string]any) map[string]any {
			return map[string]any{"command": "impact", "symbol": str(p, "symbol"), "depth": p["depth"]}
		},
		indexed: true,
	},
}

func str(p map[string]any, key string) string {
	s, _ := p[key].(string)
	return s
}

func jsNumber(f float64) string {
	if f == math.Trunc(f) && math.Abs(f) < 1e21 {
		return strconv.FormatFloat(f, 'f', -1, 64)
	}
	return strconv.FormatFloat(f, 'g', -1, 64)
}

func schema(params []param) map[string]any {
	props := map[string]any{}
	required := []string{}
	for _, p := range params {
		props[p.name] = map[string]any{"type": p.kind, "description": p.description}
		if p.required {
			required = append(required, p.name)
		}
	}
	return map[string]any{"type": "object", "properties": props, "required": required}
}

func findIndexedProject(start string) string {
	dir, err := filepath.Abs(start)
	if err != nil {
		return ""
	}
	for {
		if _, err := os.Stat(filepath.Join(dir, ".codegraph")); err == nil {
			return dir
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			return ""
		}
		dir = parent
	}
}

func resolveCwd(base, projectPath string) string {
	if strings.TrimSpace(projectPath) == "" {
		return base
	}
	if filepath.IsAbs(projectPath) {
		return projectPath
	}
	return filepath.Join(base, projectPath)
}

func preferenceText(cwd string) string {
	if project := findIndexedProject(cwd); project != "" {
		return "[CODEGRAPH PREFERENCE]\nA .codegraph index is available for this project at " + project + ".\nFor codebase exploration and structural questions, prefer codegraph_explore before grep/find/broad file reading.\nUse codegraph_node for a specific symbol or file, and codegraph_impact before refactors.\nTreat code returned by codegraph as already-read context. Only fall back to grep/read when you need live file verification, coverage outside the indexed project, or codegraph indicates stale/missing coverage.\nIf codegraph tools fail or return stale results after files changed, run codegraph_sync (or codegraph_init if not yet indexed)."
	}
	return "[CODEGRAPH PREFERENCE]\nThe local codegraph CLI is installed. If you want structural exploration for this repo, run codegraph_init first, then prefer codegraph_explore over grep/find for codebase understanding. Until indexed, use normal tools."
}

func run(r runner, t tool, base string, params map[string]any) (string, map[string]any, error) {
	cwd := resolveCwd(base, str(params, "projectPath"))
	args := t.args(params)
	res, err := r.Run(args, cwd, t.timeoutMs)
	if err != nil {
		return "", nil, err
	}
	out := strings.TrimSpace(res.Stdout)
	if out == "" {
		out = strings.TrimSpace(res.Stderr)
	}
	if out == "" {
		out = "(no output)"
	}
	if res.Killed {
		return "", nil, fmt.Errorf("codegraph timed out after %ds", int(math.Round(float64(t.timeoutMs)/1000)))
	}
	if res.ExitCode != 0 {
		return "", nil, errors.New(out)
	}
	details := t.details(params)
	if t.indexed {
		if project := findIndexedProject(cwd); project != "" {
			details["indexedProject"] = project
		}
	}
	details["args"], details["cwd"], details["exitCode"] = args, cwd, res.ExitCode
	return out, details, nil
}

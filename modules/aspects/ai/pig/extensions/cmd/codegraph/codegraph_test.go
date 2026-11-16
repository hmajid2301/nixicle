package main

import (
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

type fakeRunner struct {
	result runResult
	err    error
	args   []string
	cwd    string
	ms     int
}

func (f *fakeRunner) Run(args []string, cwd string, ms int) (runResult, error) {
	f.args, f.cwd, f.ms = args, cwd, ms
	return f.result, f.err
}

func toolNamed(t *testing.T, name string) tool {
	t.Helper()
	for _, tl := range tools {
		if tl.name == name {
			return tl
		}
	}
	t.Fatalf("no tool %s", name)
	return tool{}
}

func TestToolNamesMatchTS(t *testing.T) {
	var names []string
	for _, tl := range tools {
		names = append(names, tl.name)
	}
	want := []string{"codegraph_explore", "codegraph_status", "codegraph_init", "codegraph_sync", "codegraph_node", "codegraph_impact"}
	if !reflect.DeepEqual(names, want) {
		t.Fatalf("names = %v", names)
	}
}

func TestArgsAndTimeouts(t *testing.T) {
	cases := []struct {
		tool   string
		params map[string]any
		args   []string
		ms     int
	}{
		{"codegraph_explore", map[string]any{"query": "how does auth work"}, []string{"explore", "how does auth work"}, 120_000},
		{"codegraph_status", nil, []string{"status"}, 30_000},
		{"codegraph_init", nil, []string{"init"}, 300_000},
		{"codegraph_sync", nil, []string{"sync"}, 120_000},
		{"codegraph_node", map[string]any{"target": "main"}, []string{"node", "main"}, 60_000},
		{"codegraph_impact", map[string]any{"symbol": "Run"}, []string{"impact", "Run"}, 60_000},
		{"codegraph_impact", map[string]any{"symbol": "Run", "depth": 3.0}, []string{"impact", "Run", "--depth", "3"}, 60_000},
		{"codegraph_impact", map[string]any{"symbol": "Run", "depth": 1.5}, []string{"impact", "Run", "--depth", "1.5"}, 60_000},
	}
	for _, c := range cases {
		t.Run(strings.Join(c.args, " "), func(t *testing.T) {
			f := &fakeRunner{result: runResult{Stdout: "ok"}}
			if _, _, err := run(f, toolNamed(t, c.tool), "/base", c.params); err != nil {
				t.Fatal(err)
			}
			if !reflect.DeepEqual(f.args, c.args) || f.ms != c.ms || f.cwd != "/base" {
				t.Fatalf("args=%v ms=%d cwd=%s", f.args, f.ms, f.cwd)
			}
		})
	}
}

func TestResolveCwd(t *testing.T) {
	cases := map[string]string{"": "/base", "  ": "/base", "/abs": "/abs", "sub/dir": "/base/sub/dir", "../up": "/up"}
	for in, want := range cases {
		if got := resolveCwd("/base", in); got != want {
			t.Errorf("resolveCwd(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestRunOutcomes(t *testing.T) {
	status := toolNamed(t, "codegraph_status")
	cases := []struct {
		name   string
		result runResult
		err    error
		out    string
		errMsg string
	}{
		{"stdout trimmed", runResult{Stdout: "  indexed\n"}, nil, "indexed", ""},
		{"stderr fallback", runResult{Stderr: "warn\n"}, nil, "warn", ""},
		{"empty", runResult{}, nil, "(no output)", ""},
		{"non-zero exit uses output", runResult{Stderr: "not indexed", ExitCode: 1}, nil, "", "not indexed"},
		{"killed reports timeout", runResult{Killed: true, ExitCode: 1}, nil, "", "codegraph timed out after 30s"},
		{"exec error passes through", runResult{}, errors.New("spawn failed"), "", "spawn failed"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			out, details, err := run(&fakeRunner{result: c.result, err: c.err}, status, "/base", map[string]any{})
			if c.errMsg != "" {
				if err == nil || err.Error() != c.errMsg {
					t.Fatalf("err = %v, want %q", err, c.errMsg)
				}
				return
			}
			if err != nil || out != c.out {
				t.Fatalf("out = %q err = %v", out, err)
			}
			if details["command"] != "status" || details["cwd"] != "/base" || details["exitCode"] != 0 {
				t.Fatalf("details = %v", details)
			}
		})
	}
}

func TestIndexedProjectDetectionAndPreference(t *testing.T) {
	root := t.TempDir()
	nested := filepath.Join(root, "a", "b")
	if err := os.MkdirAll(nested, 0o755); err != nil {
		t.Fatal(err)
	}
	if strings.Contains(preferenceText(nested), "index is available") {
		t.Fatal("unindexed project reported as indexed")
	}
	if err := os.Mkdir(filepath.Join(root, ".codegraph"), 0o755); err != nil {
		t.Fatal(err)
	}
	if got := findIndexedProject(nested); got != root {
		t.Fatalf("findIndexedProject = %q, want %q", got, root)
	}
	if text := preferenceText(nested); !strings.Contains(text, "available for this project at "+root+".") {
		t.Fatalf("preference = %q", text)
	}
	_, details, err := run(&fakeRunner{result: runResult{Stdout: "x"}}, toolNamed(t, "codegraph_node"), nested, map[string]any{"target": "f"})
	if err != nil || details["indexedProject"] != root {
		t.Fatalf("details = %v err = %v", details, err)
	}
	_, details, _ = run(&fakeRunner{result: runResult{Stdout: "x"}}, toolNamed(t, "codegraph_init"), nested, nil)
	if _, ok := details["indexedProject"]; ok {
		t.Fatal("init must not report indexedProject")
	}
}

func TestSchemaRequiredFields(t *testing.T) {
	s := schema(toolNamed(t, "codegraph_impact").params)
	if !reflect.DeepEqual(s["required"], []string{"symbol"}) {
		t.Fatalf("required = %v", s["required"])
	}
	props := s["properties"].(map[string]any)
	if props["depth"].(map[string]any)["type"] != "number" {
		t.Fatalf("depth = %v", props["depth"])
	}
}

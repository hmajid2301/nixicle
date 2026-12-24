package main

import (
	"encoding/json"
	"reflect"
	"strings"
	"testing"
)

func TestIsSafeCommand(t *testing.T) {
	cases := map[string]bool{
		"git status --short": true,
		"nix eval .#nixosConfigurations.rpi.config.system.build.toplevel.drvPath": true,
		"grep -R 'TODO' modules":   true,
		"rm -rf result":            false,
		"echo hi > generated.txt":  false,
		"git commit -m nope":       false,
		"grep 'rm -rf' README.md":  true,
		"cat a >> b":               false,
		"cat <<EOF":                true,
		"cat <> f":                 true,
		"ls | xargs rm":            false,
		"rg foo && git push":       false,
		"sudo ls":                  false,
		"curl https://x":           false,
		"  ls -la":                 true,
		"SYSTEMCTL status nginx":   true,
		"systemctl restart nginx":  false,
		"go test -c ./...":         true,
		"go test ./...":            false,
		"echo \"a > b\"":           true,
		"echo 'unterminated > out": false,
		"vim file":                 false,
		"docker compose ps":        true,
		"nix build --dry-run .#x":  true,
		"find . -name '*.go' -exec mv {} /tmp \\;": false,
	}
	for cmd, want := range cases {
		if got := isSafeCommand(cmd); got != want {
			t.Errorf("isSafeCommand(%q) = %v, want %v", cmd, got, want)
		}
	}
}

func TestExtractTodosNormalizes(t *testing.T) {
	got := extractTodos("Intro\n\n**Plan:**\n1. **Read the target files**\n   - preserve details\n2) Run `bun test modules/aspects/ai/pi-coding-agent/extensions`\n3. Update the extension entrypoint with a very long implementation detail that should be truncated cleanly\n")
	want := []todo{
		{Step: 1, Text: "**Read the target files"},
		{Step: 2, Text: "Bun test..."},
		{Step: 3, Text: "Extension entrypoint with a very long..."},
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got %#v", got)
	}
}

func TestExtractTodosEdgeCases(t *testing.T) {
	if got := extractTodos("no plan here\n1. Do something useful"); got != nil {
		t.Fatalf("got %v without header", got)
	}
	got := extractTodos("Plan:\n1. ok\n2. `code first`\n3. /slash step\n4. Investigate the failing build\n")
	if len(got) != 1 || got[0].Text != "Investigate the failing build" || got[0].Step != 1 {
		t.Fatalf("got %#v", got)
	}
}

func TestMarkCompleted(t *testing.T) {
	todos := []todo{{1, "One", true}, {2, "Two", false}, {3, "Three", false}}
	got := markCompleted("Finished [done:2] and [DONE:99]", todos)
	want := []todo{{1, "One", true}, {2, "Two", true}, {3, "Three", false}}
	if !reflect.DeepEqual(got, want) || todos[1].Completed {
		t.Fatalf("got %v (input mutated: %v)", got, todos[1].Completed)
	}
}

func raws(t *testing.T, items ...string) []json.RawMessage {
	t.Helper()
	out := make([]json.RawMessage, len(items))
	for i, s := range items {
		out[i] = json.RawMessage(s)
	}
	return out
}

func TestRestoreReappliesDoneAfterLatestExecute(t *testing.T) {
	got := restore(state{}, raws(t,
		`{"type":"message","message":{"role":"assistant","content":[{"type":"text","text":"stale [DONE:2]"}]}}`,
		`{"type":"custom","customType":"plan-mode","data":{"enabled":false,"executing":true,"todos":[{"step":1,"text":"One","completed":false},{"step":2,"text":"Two","completed":false}]}}`,
		`{"type":"custom","customType":"plan-mode-execute"}`,
		`{"type":"message","message":{"role":"assistant","content":[{"type":"text","text":"fresh [DONE:1]"}]}}`,
	))
	want := state{Executing: true, Todos: []todo{{1, "One", true}, {2, "Two", false}}}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got %#v", got)
	}
}

func TestRestoreKeepsInitialWithoutEntryAndFlag(t *testing.T) {
	got := restore(state{Enabled: true}, raws(t, `{"type":"message","message":{"role":"user","content":"hi"}}`))
	if !got.Enabled || got.Executing {
		t.Fatalf("got %#v", got)
	}
	got = restore(state{Enabled: true}, raws(t, `{"type":"custom","customType":"plan-mode","data":{"enabled":false}}`))
	if got.Enabled {
		t.Fatal("persisted enabled=false should win")
	}
}

func TestKeepWhenNotPlanning(t *testing.T) {
	cases := []struct {
		msg  any
		keep bool
	}{
		{map[string]any{"role": "custom", "customType": "plan-mode-context", "content": "x"}, false},
		{map[string]any{"role": "user", "content": "[PLAN MODE ACTIVE] stuff"}, false},
		{map[string]any{"role": "user", "content": []any{map[string]any{"type": "text", "text": "a [PLAN MODE ACTIVE]"}}}, false},
		{map[string]any{"role": "user", "content": "normal"}, true},
		{map[string]any{"role": "assistant", "content": "[PLAN MODE ACTIVE]"}, true},
		{map[string]any{"role": "user", "content": []any{map[string]any{"type": "image", "data": "x"}}}, true},
	}
	for _, c := range cases {
		if got := keepWhenNotPlanning(c.msg); got != c.keep {
			t.Errorf("keep(%v) = %v", c.msg, got)
		}
	}
}

func TestExecutionContextListsRemaining(t *testing.T) {
	got := executionContext([]todo{{1, "One", true}, {2, "Two", false}})
	if !strings.Contains(got, "Remaining steps:\n2. Two\n\nExecute") || strings.Contains(got, "1. One") {
		t.Fatalf("got %q", got)
	}
}

func TestTrackerLifecycle(t *testing.T) {
	init := handleInit([]string{"Explore", "Implement"})
	if !strings.Contains(init.Text, "Plan initialized with 2 tasks.") || !reflect.DeepEqual(init.Tasks, []task{{"Explore", "pending"}, {"Implement", "pending"}}) {
		t.Fatalf("init = %+v", init)
	}
	one := 1
	updated := handleUpdate(init.Tasks, &one, "in_progress")
	if updated.UpdatedIndex == nil || *updated.UpdatedIndex != 1 || init.Tasks[1].Status != "pending" {
		t.Fatalf("updated = %+v", updated)
	}
	if !strings.Contains(formatStatus(updated.Tasks), "Plan: 0/2 complete (1 in progress, 1 pending)") {
		t.Fatal(formatStatus(updated.Tasks))
	}
	if !strings.Contains(handleReview(updated.Tasks).Text, "IN PROGRESS (1):\n  → [1] Implement") {
		t.Fatal(handleReview(updated.Tasks).Text)
	}
	if c := handleClear(updated.Tasks); c.Text != "Plan cleared (2 tasks removed)." || len(c.Tasks) != 0 {
		t.Fatalf("clear = %+v", c)
	}
}

func TestTrackerErrors(t *testing.T) {
	if r := handleInit(nil); r.Error != "tasks required" {
		t.Fatalf("%+v", r)
	}
	if r := handleUpdate(nil, nil, ""); r.Error != "index and status required" {
		t.Fatalf("%+v", r)
	}
	zero, five := 0, 5
	if r := handleUpdate(nil, &zero, "complete"); r.Error != "no plan active" {
		t.Fatalf("%+v", r)
	}
	if r := handleUpdate([]task{{"a", "pending"}}, &five, "complete"); r.Text != "Error: index 5 out of range (0-0)" {
		t.Fatalf("%+v", r)
	}
	if handleReview(nil).Text != "No plan active." || handleClear(nil).Text != "No plan was active." {
		t.Fatal("empty texts")
	}
}

func TestReconstructLastValid(t *testing.T) {
	got := reconstruct(raws(t,
		`{"type":"message","message":{"role":"toolResult","toolName":"plan_tracker","details":{"action":"init","tasks":[{"name":"Old","status":"pending"}]}}}`,
		`{"type":"message","message":{"role":"toolResult","toolName":"plan_tracker","details":{"action":"update","tasks":[{"name":"Broken","status":"bogus"}]}}}`,
		`{"type":"message","message":{"role":"toolResult","toolName":"other","details":{"action":"clear","tasks":[]}}}`,
		`{"type":"message","message":{"role":"toolResult","toolName":"plan_tracker","details":{"action":"update","tasks":[{"name":"New","status":"complete"}]}}}`,
		`{"type":"message","message":{"role":"toolResult","toolName":"plan_tracker","details":{"action":"update","error":"x","tasks":[]}}}`,
	))
	if !reflect.DeepEqual(got, []task{{"New", "complete"}}) {
		t.Fatalf("got %v", got)
	}
}

type plainTheme struct{}

func (plainTheme) Fg(_, s string) string         { return s }
func (plainTheme) Bold(s string) string          { return s }
func (plainTheme) Strikethrough(s string) string { return "~" + s + "~" }

func TestRenderWidget(t *testing.T) {
	tasks := []task{{"Done thing", "complete"}, {"Working on a very long task name indeed", "in_progress"}, {"Later", "pending"}}
	got := renderWidget(tasks, plainTheme{}, 30)
	want := []string{"Plan [━▸─] 1/3  →1 ○1", "  → [1] Working on a very…", "  ○ [2] Later", "  ✓ [0] Done thing"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got %q", got)
	}
	if renderWidget([]task{{"a", "complete"}}, plainTheme{}, 80) != nil {
		t.Fatal("all-complete should render nothing")
	}
	if got := renderTodoWidget([]todo{{1, "A", true}, {2, "B", false}}, plainTheme{}); !reflect.DeepEqual(got, []string{"☑ ~A~", "☐ B"}) {
		t.Fatalf("todo widget %q", got)
	}
}

func TestTodosEventPayload(t *testing.T) {
	got, _ := json.Marshal(todosEvent(state{Executing: true, Todos: []todo{{Step: 1, Text: "Fix", Completed: true}}}))
	if string(got) != `{"executing":true,"todos":[{"step":1,"text":"Fix","completed":true}]}` {
		t.Fatalf("payload = %s", got)
	}
	empty, _ := json.Marshal(todosEvent(state{}))
	if string(empty) != `{"executing":false,"todos":[]}` {
		t.Fatalf("empty payload = %s", empty)
	}
}

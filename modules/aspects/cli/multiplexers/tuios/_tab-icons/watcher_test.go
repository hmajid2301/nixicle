package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

type fakeClient struct {
	windows        []Window
	spaces         []Workspace
	sessions       []string
	writes         []string
	denied, broken bool
}

func (f *fakeClient) Sessions() ([]string, error) { return f.sessions, nil }
func (f *fakeClient) Windows(string) ([]Window, error) {
	if f.broken {
		return nil, errors.New("SECRET")
	}
	return f.windows, nil
}

func (f *fakeClient) Workspaces(string) ([]Workspace, error) { return f.spaces, nil }
func (f *fakeClient) Rename(s string, n int, label string) error {
	if s != "work" {
		return errors.New("unexpected session")
	}
	if f.denied {
		return errors.New("SECRET")
	}
	for i := range f.spaces {
		if f.spaces[i].Number == n {
			f.spaces[i].Name = label
			f.writes = append(f.writes, label)
			return nil
		}
	}
	return errors.New("unknown workspace")
}

func seq(n uint64) *uint64 { return &n }
func flag(b bool) *bool    { return &b }

var epoch = time.Unix(1, 0)

func fixture(t *testing.T) (*Watcher, *fakeClient, *bytes.Buffer) {
	t.Helper()
	f := &fakeClient{sessions: []string{"work"}, windows: []Window{{ID: "a", Index: 1, Workspace: 1, PID: 123, Sequence: seq(1), Prompt: flag(false), Foreground: "nvim"}}, spaces: []Workspace{{Number: 1}}}
	log := &bytes.Buffer{}
	w, err := newWatcher(f, t.TempDir(), log)
	if err != nil {
		t.Fatal(err)
	}
	w.Handle(Event{Type: "subscribed", Boot: "boot"}, epoch)
	if f.spaces[0].Name != " Terminal" {
		t.Fatal(f.spaces)
	}
	return w, f, log
}

func expectLabel(t *testing.T, f *fakeClient, want string) {
	t.Helper()
	if got := f.spaces[0].Name; got != want {
		t.Fatalf("got %q want %q", got, want)
	}
}

func event(w *Watcher, typ string, at time.Duration) {
	w.Handle(Event{Type: typ, Session: "work", Window: "a", Workspace: 1}, epoch.Add(at))
}

func TestDeadlines(t *testing.T) {
	w, f, _ := fixture(t)
	w.Expire(epoch.Add(2999 * time.Millisecond))
	expectLabel(t, f, " Terminal")
	w.Expire(epoch.Add(3 * time.Second))
	expectLabel(t, f, " Neovim")
	n := len(f.writes)
	event(w, "window-focused", 4*time.Second)
	if len(f.writes) != n {
		t.Fatal("unchanged rename")
	}
	f.windows[0].Prompt = flag(true)
	event(w, "prompt", 4*time.Second)
	expectLabel(t, f, " Terminal")
	if _, ok := w.NextDeadline(); ok {
		t.Fatal("idle deadline")
	}
}

func TestRepeatedIconCountTracksEligibility(t *testing.T) {
	w, f, _ := fixture(t)
	f.windows[0].Foreground = "task"
	event(w, "command-started", 0)
	w.Expire(epoch.Add(3 * time.Second))
	expectLabel(t, f, " Terminal ")
	f.windows = append(f.windows, Window{ID: "b", Index: 2, Workspace: 1, Foreground: "make"})
	w.Handle(Event{Type: "window-created", Session: "work", Window: "b"}, epoch.Add(3*time.Second))
	w.Expire(epoch.Add(5999 * time.Millisecond))
	expectLabel(t, f, " Terminal ")
	w.Expire(epoch.Add(6 * time.Second))
	expectLabel(t, f, " Terminal ×2")
	f.windows[1].Prompt = flag(true)
	w.Handle(Event{Type: "prompt", Session: "work", Window: "b"}, epoch.Add(7*time.Second))
	expectLabel(t, f, " Terminal ")
	f.windows[0].Prompt = flag(true)
	event(w, "prompt", 8*time.Second)
	expectLabel(t, f, " Terminal")
}

func TestShortAndReplacementCommands(t *testing.T) {
	t.Run("short", func(t *testing.T) {
		w, f, _ := fixture(t)
		f.windows[0].Prompt = flag(true)
		event(w, "command-finished", 100*time.Millisecond)
		w.Expire(epoch.Add(3 * time.Second))
		expectLabel(t, f, " Terminal")
	})
	t.Run("replacement", func(t *testing.T) {
		w, f, _ := fixture(t)
		f.windows[0].Foreground = "git"
		f.windows[0].Sequence = seq(2)
		event(w, "command-started", 2*time.Second)
		w.Expire(epoch.Add(3 * time.Second))
		expectLabel(t, f, " Terminal")
		w.Handle(Event{Type: "command-finished", Session: "work", Window: "a", CommandSequence: seq(1)}, epoch.Add(4*time.Second))
		w.Expire(epoch.Add(5 * time.Second))
		expectLabel(t, f, " Terminal ")
	})
	t.Run("finish before snapshot", func(t *testing.T) {
		w, f, _ := fixture(t)
		w.Expire(epoch.Add(3 * time.Second))
		event(w, "command-finished", 4*time.Second)
		expectLabel(t, f, " Terminal")
		event(w, "agent-state", 5*time.Second)
		expectLabel(t, f, " Terminal")
	})
}

func TestLateMetadata(t *testing.T) {
	w, f, _ := fixture(t)
	f.windows[0].Prompt = flag(true)
	event(w, "prompt", time.Millisecond)
	w.Handle(Event{Type: "command-started", Session: "work", Window: "a", CommandSequence: seq(2), Command: "nvim SECRET"}, epoch.Add(100*time.Millisecond))
	if _, ok := w.NextDeadline(); !ok {
		t.Fatal("late metadata lost timer")
	}
	f.windows[0].Prompt = flag(false)
	f.windows[0].Sequence = seq(2)
	w.Expire(epoch.Add(3100 * time.Millisecond))
	expectLabel(t, f, " Neovim")
}

func TestLateMetadataDoesNotObservePreviousSequence(t *testing.T) {
	w, f, _ := fixture(t)
	w.Handle(Event{Type: "command-started", Session: "work", Window: "a", CommandSequence: seq(2), Command: "git fetch SECRET"}, epoch.Add(time.Second))
	f.windows[0].Foreground = "git"
	f.windows[0].Sequence = seq(2)
	w.Expire(epoch.Add(4 * time.Second))
	expectLabel(t, f, " Terminal ")
}

func TestPendingSequenceCannotPromoteOldSnapshot(t *testing.T) {
	w, f, _ := fixture(t)
	w.Handle(Event{Type: "command-started", Session: "work", Window: "a", CommandSequence: seq(2), Command: "git fetch SECRET"}, epoch.Add(time.Second))
	w.Expire(epoch.Add(4 * time.Second))
	expectLabel(t, f, " Terminal")
	if _, ok := w.NextDeadline(); ok {
		t.Fatal("unverified pending command deadline spins")
	}
}

func TestFinishBeforeCommandMetadata(t *testing.T) {
	w, f, _ := fixture(t)
	f.windows[0].Foreground = ""
	f.windows[0].Command = ""
	event(w, "window-retitled", time.Millisecond)
	f.windows[0].Foreground = "git"
	f.windows[0].Sequence = seq(2)
	w.Handle(Event{Type: "command-finished", Session: "work", Window: "a", CommandSequence: seq(2)}, epoch.Add(time.Second))
	w.Expire(epoch.Add(4 * time.Second))
	expectLabel(t, f, " Terminal")
}

func TestMissingMetadata(t *testing.T) {
	w, f, _ := fixture(t)
	f.windows[0].Sequence = nil
	event(w, "window-retitled", time.Second)
	w.Expire(epoch.Add(4 * time.Second))
	expectLabel(t, f, " Neovim")
	f.windows[0].Foreground = ""
	f.windows[0].Command = ""
	event(w, "agent-state", 5*time.Second)
	expectLabel(t, f, " Terminal")
	if _, ok := w.NextDeadline(); ok {
		t.Fatal("missing metadata deadline")
	}
}

func TestPaneMovesAndExit(t *testing.T) {
	w, f, _ := fixture(t)
	f.windows = append(f.windows, Window{ID: "b", Index: 2, Workspace: 1, Foreground: "git"})
	event(w, "window-created", 0)
	w.Expire(epoch.Add(3 * time.Second))
	expectLabel(t, f, " Neovim ")
	f.spaces = append(f.spaces, Workspace{Number: 2})
	f.windows[1].Workspace = 2
	w.Handle(Event{Type: "window-moved", Session: "work", Window: "b", Workspace: 2}, epoch.Add(4*time.Second))
	expectLabel(t, f, " Neovim")
	if f.spaces[1].Name != " Terminal " {
		t.Fatal(f.spaces)
	}
	f.windows[0].Exited = true
	event(w, "window-exit", 5*time.Second)
	expectLabel(t, f, " Terminal")
	f.windows = nil
	event(w, "window-closed", 6*time.Second)
	if _, ok := w.NextDeadline(); ok {
		t.Fatal("closed pane timer")
	}
}

func TestOwnership(t *testing.T) {
	w, f, log := fixture(t)
	f.spaces[0].Name = "Manual"
	event(w, "workspace-renamed", time.Second)
	w.Expire(epoch.Add(3 * time.Second))
	expectLabel(t, f, "Manual")
	next, err := newWatcher(f, w.stateDir, log)
	if err != nil {
		t.Fatal(err)
	}
	next.Handle(Event{Type: "subscribed", Boot: "boot"}, epoch.Add(4*time.Second))
	next.Expire(epoch.Add(7 * time.Second))
	expectLabel(t, f, "Manual")
	f.spaces[0].Name = ""
	event(next, "workspace-renamed", 8*time.Second)
	expectLabel(t, f, " Neovim")
	info, err := os.Stat(filepath.Join(w.stateDir, "ownership.json"))
	if err != nil {
		t.Fatal(err)
	}
	if info.Mode().Perm() != 0600 {
		t.Fatal(info.Mode())
	}
	next.Handle(Event{Type: "subscribed", Boot: "new-boot"}, epoch.Add(9*time.Second))
	next.Expire(epoch.Add(12 * time.Second))
	expectLabel(t, f, " Neovim")
	data, err := os.ReadFile(filepath.Join(w.stateDir, "ownership.json"))
	if err != nil {
		t.Fatal(err)
	}
	var o struct {
		Sessions map[string]map[string]string `json:"sessions"`
	}
	if err := json.Unmarshal(data, &o); err != nil {
		t.Fatal(err)
	}
	if o.Sessions["work"]["1"] != "\uf36f Neovim" {
		t.Fatal("new boot did not adopt its own label")
	}
}

func TestCorruptAndMissingIdentity(t *testing.T) {
	for _, state := range []string{"not json", `{"boot_id":"boot","sessions":{"work":null}}`, `{"boot_id":"boot","sessions":{"work":{"1":null}}}`, `null`} {
		t.Run(state, func(t *testing.T) {
			w, f, log := fixture(t)
			if err := os.WriteFile(filepath.Join(w.stateDir, "ownership.json"), []byte(state), 0600); err != nil {
				t.Fatal(err)
			}
			next, err := newWatcher(f, w.stateDir, log)
			if err != nil {
				t.Fatal(err)
			}
			f.spaces[0].Name = "custom"
			next.Handle(Event{Type: "subscribed", Boot: "boot"}, epoch)
			next.Expire(epoch.Add(3 * time.Second))
			expectLabel(t, f, "custom")
			if !strings.Contains(log.String(), "invalid ownership") {
				t.Fatal(log.String())
			}
		})
	}
	w, f, _ := fixture(t)
	f.spaces[0].Name = ""
	f.writes = nil
	w.Handle(Event{Type: "subscribed"}, epoch)
	event(w, "window-focused", time.Second)
	w.Expire(epoch.Add(4 * time.Second))
	if len(f.writes) > 0 {
		t.Fatal("write without daemon identity")
	}
}

func TestFailures(t *testing.T) {
	w, f, log := fixture(t)
	f.denied = true
	w.Expire(epoch.Add(3 * time.Second))
	expectLabel(t, f, " Terminal")
	data, err := os.ReadFile(filepath.Join(w.stateDir, "ownership.json"))
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(data), "") {
		t.Fatal("failed rename persisted")
	}
	f.denied = false
	event(w, "agent-state", 4*time.Second)
	expectLabel(t, f, " Terminal")
	f.spaces = append(f.spaces, Workspace{Number: 2})
	w.Handle(Event{Type: "workspace-renamed", Session: "work", Workspace: 2}, epoch.Add(4*time.Second))
	expectLabel(t, f, " Terminal")
	event(w, "window-focused", 5*time.Second)
	expectLabel(t, f, " Neovim")
	if strings.Contains(log.String(), "SECRET") {
		t.Fatal("CLI error leaked")
	}
	w, f, _ = fixture(t)
	f.broken = true
	w.Expire(epoch.Add(3 * time.Second))
	expectLabel(t, f, " Terminal")
	if _, ok := w.NextDeadline(); ok {
		t.Fatal("failed snapshot deadline spins")
	}
}

func TestReconnectAndPruning(t *testing.T) {
	w, f, _ := fixture(t)
	w.Handle(Event{Type: "gap", Boot: "boot"}, epoch.Add(time.Second))
	w.Expire(epoch.Add(3999 * time.Millisecond))
	expectLabel(t, f, " Terminal")
	w.Expire(epoch.Add(4 * time.Second))
	expectLabel(t, f, " Neovim")
	f.spaces = nil
	event(w, "workspace-renamed", 5*time.Second)
	data, _ := os.ReadFile(filepath.Join(w.stateDir, "ownership.json"))
	if strings.Contains(string(data), `"1"`) {
		t.Fatal("closed workspace ownership")
	}
	w.Handle(Event{Type: "session-closed", Session: "work"}, epoch.Add(6*time.Second))
	if _, ok := w.NextDeadline(); ok {
		t.Fatal("closed session deadline")
	}
	data, _ = os.ReadFile(filepath.Join(w.stateDir, "ownership.json"))
	if strings.Contains(string(data), `"work"`) {
		t.Fatal("closed session ownership")
	}
}

func TestPrivacyAndUnknownCommands(t *testing.T) {
	for _, tt := range []struct{ cmd, want string }{
		{"kubectl port-forward SECRET", " Terminal 󱃾"}, {"kubectl logs -f SECRET", " Terminal 󱃾"},
		{"journalctl -f SECRET", " Terminal "}, {"tail -f SECRET", " Terminal "},
		{"ollama run SECRET", " Terminal 󰚩"}, {"ollama serve SECRET", " Terminal 󰚩"}, {"tofu plan SECRET", " Terminal "},
		{"sudo -u root nvim SECRET", " Terminal "},
	} {
		t.Run(tt.cmd, func(t *testing.T) {
			w, f, log := fixture(t)
			f.windows[0].Foreground = ""
			f.windows[0].Command = tt.cmd
			event(w, "command-started", 0)
			w.Expire(epoch.Add(2999 * time.Millisecond))
			expectLabel(t, f, " Terminal")
			w.Expire(epoch.Add(3 * time.Second))
			expectLabel(t, f, tt.want)
			data, _ := os.ReadFile(filepath.Join(w.stateDir, "ownership.json"))
			if strings.Contains(string(data)+strings.Join(f.writes, "")+log.String(), "SECRET") {
				t.Fatal("argument leaked")
			}
		})
	}
}

func TestAdoptsPipelineTabsRunningNeovim(t *testing.T) {
	for _, tc := range []struct{ name, want string }{
		{"Agents", " Neovim"},
		{"Agents 2", " Neovim"},
		{"Agents 10", " Neovim"},
		{"Agents notes", "Agents notes"},
		{"Agents 1", "Agents 1"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			w, f, _ := fixture(t)
			f.spaces[0].Name = tc.name
			event(w, "workspace-renamed", time.Second)
			w.Expire(epoch.Add(3 * time.Second))
			expectLabel(t, f, tc.want)
		})
	}
}

func TestAdoptsToolingNames(t *testing.T) {
	for _, name := range []string{"\uf489 Terminal", "\U000f06a9 Pi", "project"} {
		t.Run(name, func(t *testing.T) {
			f := &fakeClient{sessions: []string{"work"}, windows: []Window{{ID: "a", Index: 1, Workspace: 1, PID: 1, Sequence: seq(1), Prompt: flag(false), Foreground: "pi", Cwd: "/src/project"}}, spaces: []Workspace{{Number: 1, Name: name}}}
			w, err := newWatcher(f, t.TempDir(), &bytes.Buffer{})
			if err != nil {
				t.Fatal(err)
			}
			w.Handle(Event{Type: "subscribed", Boot: "boot"}, epoch)
			w.Expire(epoch.Add(3 * time.Second))
			expectLabel(t, f, "\U000f06a9 Pi")
		})
	}
}

func TestSaveFailureKeepsNaming(t *testing.T) {
	w, f, log := fixture(t)
	if err := os.Chmod(w.stateDir, 0500); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(w.stateDir, 0700) })
	w.Expire(epoch.Add(3 * time.Second))
	expectLabel(t, f, "\uf36f Neovim")
	if !strings.Contains(log.String(), "cannot save ownership state") {
		t.Fatal("missing diagnostic")
	}
	f.windows[0].Prompt = flag(true)
	event(w, "prompt", 4*time.Second)
	expectLabel(t, f, "\uf120 Terminal")
	if err := os.Chmod(w.stateDir, 0700); err != nil {
		t.Fatal(err)
	}
	event(w, "agent-state", 5*time.Second)
	data, err := os.ReadFile(filepath.Join(w.stateDir, "ownership.json"))
	if err != nil || !strings.Contains(string(data), "\uf120 Terminal") {
		t.Fatalf("state not saved after recovery: %s %v", data, err)
	}
}

func TestUnchangedStateIsNotRewritten(t *testing.T) {
	w, _, log := fixture(t)
	if err := os.Chmod(w.stateDir, 0500); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(w.stateDir, 0700) })
	event(w, "agent-state", time.Second)
	event(w, "window-focused", 2*time.Second)
	if strings.Contains(log.String(), "cannot save") {
		t.Fatal("unchanged state was rewritten")
	}
}

func TestRepeatedDiagnosticsLoggedOnce(t *testing.T) {
	w, f, log := fixture(t)
	if err := os.Chmod(w.stateDir, 0500); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(w.stateDir, 0700) })
	w.Expire(epoch.Add(3 * time.Second))
	f.windows[0].Prompt = flag(true)
	event(w, "prompt", 4*time.Second)
	if n := strings.Count(log.String(), "cannot save"); n != 1 {
		t.Fatalf("logged %d times, want 1", n)
	}
	if err := os.Chmod(w.stateDir, 0700); err != nil {
		t.Fatal(err)
	}
	f.windows[0].Prompt = flag(false)
	f.windows[0].Sequence = seq(2)
	event(w, "command-started", 5*time.Second)
	w.Expire(epoch.Add(8 * time.Second))
	if err := os.Chmod(w.stateDir, 0500); err != nil {
		t.Fatal(err)
	}
	f.windows[0].Prompt = flag(true)
	event(w, "prompt", 9*time.Second)
	if n := strings.Count(log.String(), "cannot save"); n != 2 {
		t.Fatalf("recurrence after recovery logged %d times, want 2", n)
	}
}

func TestBatchedEventsWaitForFlush(t *testing.T) {
	w, f, _ := fixture(t)
	w.Expire(epoch.Add(3 * time.Second))
	expectLabel(t, f, "\uf36f Neovim")
	w.dirty = map[string]bool{}
	f.windows[0].Prompt = flag(true)
	event(w, "prompt", 4*time.Second)
	event(w, "agent-state", 4*time.Second)
	expectLabel(t, f, "\uf36f Neovim")
	w.Flush(epoch.Add(4 * time.Second))
	expectLabel(t, f, "\uf120 Terminal")
	if len(w.dirty) != 0 {
		t.Fatal("dirty sessions not cleared")
	}
}

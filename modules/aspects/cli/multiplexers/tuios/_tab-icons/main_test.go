package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"
)

func TestMain(m *testing.M) {
	if os.Getenv("TAB_ICONS_TEST_CLI") == "1" {
		os.Exit(helperCLI())
	}
	os.Exit(m.Run())
}

func helperCLI() int {
	root := os.Getenv("TAB_ICONS_TEST_ROOT")
	if len(os.Args) < 2 {
		return 2
	}
	switch os.Args[1] {
	case "subscribe":
		if len(os.Args) != 4 || os.Args[2] != "--types" || strings.Contains(os.Args[3], "output") {
			return 2
		}
		file, err := os.OpenFile(filepath.Join(root, "subscribers"), os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0600)
		if err != nil {
			return 1
		}
		fmt.Fprintf(file, "%d %d\n", os.Getpid(), time.Now().UnixMilli())
		file.Close()
		fmt.Println(`{"type":"subscribed","boot_id":"boot","seq":1}`)
		burst, _ := strconv.Atoi(os.Getenv("TAB_ICONS_TEST_BURST"))
		for i := range burst {
			fmt.Printf("{\"type\":\"agent-state\",\"boot_id\":\"boot\",\"seq\":%d,\"session\":\"work\",\"window\":\"a\"}\n", i+2)
		}
		if os.Getenv("TAB_ICONS_TEST_EOF") == "1" {
			return 0
		}
		ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
		defer stop()
		<-ctx.Done()
	case "call":
		if len(os.Args) != 3 || os.Args[2] != "list-sessions" {
			return 2
		}
		data, err := os.ReadFile(filepath.Join(root, "sessions.json"))
		if err != nil {
			return 1
		}
		os.Stdout.Write(data)
	case "list-windows", "list-workspaces":
		if len(os.Args) != 5 || os.Args[2] != "-s" || os.Args[3] != "work" || os.Args[4] != "--json" {
			return 2
		}
		name := "windows.json"
		if os.Args[1] == "list-workspaces" {
			name = "workspaces.json"
		} else if file, err := os.OpenFile(filepath.Join(root, "snapshots"), os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0600); err == nil {
			fmt.Fprintln(file, time.Now().UnixMilli())
			file.Close()
		}
		data, err := os.ReadFile(filepath.Join(root, name))
		if err != nil {
			return 1
		}
		os.Stdout.Write(data)
	case "set-workspace-name":
		if len(os.Args) != 6 || os.Args[2] != "-s" || os.Args[3] != "work" || os.Args[4] != "1" {
			return 2
		}
		data, _ := json.Marshal(map[string]any{"workspaces": []Workspace{{Number: 1, Name: os.Args[5]}}})
		if os.WriteFile(filepath.Join(root, "next.json"), data, 0600) != nil {
			return 1
		}
		if os.Rename(filepath.Join(root, "next.json"), filepath.Join(root, "workspaces.json")) != nil {
			return 1
		}
	default:
		return 2
	}
	return 0
}

func cliFixture(t *testing.T) (cliClient, string, context.CancelFunc) {
	t.Helper()
	root := t.TempDir()
	t.Setenv("TAB_ICONS_TEST_CLI", "1")
	t.Setenv("TAB_ICONS_TEST_ROOT", root)
	write := func(name, data string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(root, name), []byte(data), 0600); err != nil {
			t.Fatal(err)
		}
	}
	write("sessions.json", `{"sessions":[{"name":"work","windows":1,"attached":true}]}`)
	write("windows.json", `{"type":"window_list","windows":[{"window_id":"a","index":1,"workspace":1,"pid":123,"foreground_cmd":"nvim","cwd":"/repo","host":"remote","command_seq":1,"at_prompt":false,"agent_state":"none"}]}`)
	write("workspaces.json", `{"type":"workspace_list","workspaces":[{"workspace":1,"name":"","focused_window_id":"a","windows":1,"active":true}]}`)
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	bin, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	return cliClient{ctx: ctx, bin: bin}, root, cancel
}

func TestCLIAdapter(t *testing.T) {
	c, root, _ := cliFixture(t)
	sessions, err := c.Sessions()
	if err != nil || len(sessions) != 1 || sessions[0] != "work" {
		t.Fatalf("%v %v", sessions, err)
	}
	for _, shape := range []string{`{"result":{"sessions":[]}}`, `{"sessions":[]}`} {
		os.WriteFile(filepath.Join(root, "sessions.json"), []byte(shape), 0600)
		sessions, err = c.Sessions()
		if err != nil || len(sessions) != 0 {
			t.Fatalf("%v %v", sessions, err)
		}
	}
	panes, err := c.Windows("work")
	if err != nil || len(panes) != 1 || windowApp(panes[0]) != "nvim" {
		t.Fatalf("%v %v", panes, err)
	}
	if err := c.Rename("work", 1, " API 日本"); err != nil {
		t.Fatal(err)
	}
	spaces, err := c.Workspaces("work")
	if err != nil || spaces[0].Name != " API 日本" {
		t.Fatalf("%v %v", spaces, err)
	}
	for _, data := range []string{`{}`, `{"windows":null}`, `{"windows":[{}]}`, `{"windows":[{"window_id":"a"}]}`, `{"windows":[{"window_id":"a","workspace":1},{"window_id":"a","workspace":1}]}`} {
		os.WriteFile(filepath.Join(root, "windows.json"), []byte(data), 0600)
		if _, err := c.Windows("work"); err == nil {
			t.Fatalf("accepted %s", data)
		}
	}
	for _, data := range []string{`{}`, `{"workspaces":null}`, `{"workspaces":[{"workspace":1}]}`, `{"workspaces":[{"workspace":1,"name":null}]}`} {
		os.WriteFile(filepath.Join(root, "workspaces.json"), []byte(data), 0600)
		if _, err := c.Workspaces("work"); err == nil {
			t.Fatalf("accepted %s", data)
		}
	}
}

func waitFile(t *testing.T, path string, accept func([]byte) bool) []byte {
	t.Helper()
	deadline := time.Now().Add(10 * time.Second)
	for time.Now().Before(deadline) {
		data, err := os.ReadFile(path)
		if err == nil && accept(data) {
			return data
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatalf("timed out waiting for %s", path)
	return nil
}

func TestSilentStreamTimerAndCleanup(t *testing.T) {
	c, root, cancel := cliFixture(t)
	w, err := newWatcher(c, filepath.Join(root, "state"), io.Discard)
	if err != nil {
		t.Fatal(err)
	}
	done := make(chan error, 1)
	go func() { done <- run(c.ctx, c, w) }()
	defer func() {
		cancel()
		select {
		case err := <-done:
			if err != nil {
				t.Error(err)
			}
		case <-time.After(5 * time.Second):
			t.Error("subscriber did not stop")
		}
	}()
	waitFile(t, filepath.Join(root, "workspaces.json"), func(data []byte) bool { return strings.Contains(string(data), " Neovim") })
	data := waitFile(t, filepath.Join(root, "subscribers"), func(data []byte) bool { return len(data) > 0 })
	pid, err := strconv.Atoi(strings.Fields(string(data))[0])
	if err != nil {
		t.Fatal(err)
	}
	cancel()
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
		done <- nil
	case <-time.After(5 * time.Second):
		t.Fatal("shutdown timed out")
	}
	if err := syscall.Kill(pid, 0); err != syscall.ESRCH {
		t.Fatalf("owned subscriber %d not reaped: %v", pid, err)
	}
}

func TestReconnectBackoff(t *testing.T) {
	c, root, cancel := cliFixture(t)
	t.Setenv("TAB_ICONS_TEST_EOF", "1")
	w, err := newWatcher(c, filepath.Join(root, "state"), io.Discard)
	if err != nil {
		t.Fatal(err)
	}
	done := make(chan error, 1)
	go func() { done <- run(c.ctx, c, w) }()
	defer func() {
		cancel()
		select {
		case <-done:
		case <-time.After(5 * time.Second):
			t.Error("reconnect did not stop")
		}
	}()
	data := waitFile(t, filepath.Join(root, "subscribers"), func(data []byte) bool { return len(strings.Split(strings.TrimSpace(string(data)), "\n")) >= 2 })
	rows := strings.Split(strings.TrimSpace(string(data)), "\n")
	first, _ := strconv.ParseInt(strings.Fields(rows[0])[1], 10, 64)
	second, _ := strconv.ParseInt(strings.Fields(rows[1])[1], 10, 64)
	if second-first < 1900 {
		t.Fatal("reconnected without backoff")
	}
}

func TestEventBurstReconcilesOnce(t *testing.T) {
	c, root, cancel := cliFixture(t)
	t.Setenv("TAB_ICONS_TEST_BURST", "20")
	w, err := newWatcher(c, filepath.Join(root, "state"), io.Discard)
	if err != nil {
		t.Fatal(err)
	}
	done := make(chan error, 1)
	go func() { done <- run(c.ctx, c, w) }()
	defer func() {
		cancel()
		select {
		case <-done:
		case <-time.After(5 * time.Second):
			t.Error("subscriber did not stop")
		}
	}()
	waitFile(t, filepath.Join(root, "snapshots"), func(data []byte) bool { return strings.Count(string(data), "\n") >= 2 })
	time.Sleep(4 * flushDelay)
	data, err := os.ReadFile(filepath.Join(root, "snapshots"))
	if err != nil {
		t.Fatal(err)
	}
	if n := strings.Count(string(data), "\n"); n != 2 {
		t.Fatalf("burst of 20 events took %d snapshots, want 2", n)
	}
}

func TestLogFileTruncatesWhenLarge(t *testing.T) {
	dir := t.TempDir()
	name := filepath.Join(dir, "tab-icons.log")
	if err := os.WriteFile(name, make([]byte, maxLogSize+1), 0600); err != nil {
		t.Fatal(err)
	}
	file, err := openLog(dir)
	if err != nil {
		t.Fatal(err)
	}
	fmt.Fprintln(file, "fresh")
	file.Close()
	data, _ := os.ReadFile(name)
	if string(data) != "fresh\n" {
		t.Fatalf("log not truncated: %d bytes", len(data))
	}
}

package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"os/exec"
	"os/signal"
	"strconv"
	"syscall"
	"time"
)

type cliClient struct {
	ctx context.Context
	bin string
}

func (c cliClient) output(args ...string) ([]byte, error) {
	ctx, cancel := context.WithTimeout(c.ctx, 5*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, c.bin, args...).Output()
	if err != nil {
		return nil, errors.New("TUIOS operation failed")
	}
	return out, nil
}
func listField(data []byte, key string) ([]json.RawMessage, error) {
	var obj map[string]json.RawMessage
	if json.Unmarshal(data, &obj) != nil {
		return nil, errors.New("invalid snapshot")
	}
	if result, ok := obj["result"]; ok {
		if json.Unmarshal(result, &obj) != nil {
			return nil, errors.New("invalid snapshot")
		}
	}
	var rows []json.RawMessage
	if json.Unmarshal(obj[key], &rows) != nil || rows == nil {
		return nil, errors.New("missing snapshot list")
	}
	return rows, nil
}
func (c cliClient) Sessions() ([]string, error) {
	data, err := c.output("call", "list-sessions")
	if err != nil {
		return nil, err
	}
	rows, err := listField(data, "sessions")
	if err != nil {
		return nil, err
	}
	names := []string{}
	seen := map[string]bool{}
	for _, row := range rows {
		var s struct {
			Name string `json:"name"`
		}
		if json.Unmarshal(row, &s) != nil || s.Name == "" || seen[s.Name] {
			return nil, errors.New("invalid session")
		}
		names = append(names, s.Name)
		seen[s.Name] = true
	}
	return names, nil
}
func (c cliClient) Windows(session string) ([]Window, error) {
	data, err := c.output("list-windows", "-s", session, "--json")
	if err != nil {
		return nil, err
	}
	rows, err := listField(data, "windows")
	if err != nil {
		return nil, err
	}
	windows := []Window{}
	seen := map[string]bool{}
	for _, row := range rows {
		var pane Window
		if json.Unmarshal(row, &pane) != nil || pane.ID == "" || pane.Workspace < 1 || seen[pane.ID] {
			return nil, errors.New("invalid pane snapshot")
		}
		windows = append(windows, pane)
		seen[pane.ID] = true
	}
	return windows, nil
}
func (c cliClient) Workspaces(session string) ([]Workspace, error) {
	data, err := c.output("list-workspaces", "-s", session, "--json")
	if err != nil {
		return nil, err
	}
	rows, err := listField(data, "workspaces")
	if err != nil {
		return nil, err
	}
	spaces := []Workspace{}
	seen := map[int]bool{}
	for _, row := range rows {
		var ws Workspace
		var required struct {
			Name *string `json:"name"`
		}
		if json.Unmarshal(row, &ws) != nil || json.Unmarshal(row, &required) != nil || required.Name == nil || ws.Number < 1 || seen[ws.Number] {
			return nil, errors.New("invalid workspace snapshot")
		}
		spaces = append(spaces, ws)
		seen[ws.Number] = true
	}
	return spaces, nil
}
func (c cliClient) Rename(session string, number int, label string) error {
	_, err := c.output("set-workspace-name", "-s", session, strconv.Itoa(number), label)
	return err
}

const eventTypes = "command-started,command-finished,prompt,window-created,window-closed,window-exit,window-focused,window-moved,window-retitled,workspace-switched,workspace-renamed,session-created,session-closed,agent-state"

func subscribe(ctx context.Context, c cliClient, w *Watcher) error {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	cmd := exec.CommandContext(ctx, c.bin, "subscribe", "--types", eventTypes)
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	if err := cmd.Start(); err != nil {
		return err
	}
	events := make(chan Event)
	readerDone := make(chan struct{})
	go func() {
		defer close(events)
		defer close(readerDone)
		scanner := bufio.NewScanner(stdout)
		scanner.Buffer(make([]byte, 4096), 1024*1024)
		for scanner.Scan() {
			var ev Event
			if json.Unmarshal(scanner.Bytes(), &ev) != nil {
				continue
			}
			select {
			case events <- ev:
			case <-ctx.Done():
				return
			}
		}
	}()
	defer func() { cancel(); _ = stdout.Close(); <-readerDone; _ = cmd.Wait() }()
	timer := time.NewTimer(time.Hour)
	defer timer.Stop()
	for {
		if !timer.Stop() {
			select {
			case <-timer.C:
			default:
			}
		}
		var deadline <-chan time.Time
		if at, ok := w.NextDeadline(); ok {
			timer.Reset(max(time.Until(at), 0))
			deadline = timer.C
		}
		select {
		case <-ctx.Done():
			return nil
		case ev, ok := <-events:
			if !ok {
				return io.EOF
			}
			w.Handle(ev, time.Now())
		case <-deadline:
			w.Expire(time.Now())
		}
	}
}
func run(ctx context.Context, c cliClient, w *Watcher) error {
	for ctx.Err() == nil {
		err := subscribe(ctx, c, w)
		w.active = false
		w.observed = map[string]map[string]observation{}
		if ctx.Err() != nil {
			return nil
		}
		if err != nil {
			w.diagnostic("event stream disconnected; reconnecting")
		}
		timer := time.NewTimer(2 * time.Second)
		select {
		case <-ctx.Done():
			timer.Stop()
			return nil
		case <-timer.C:
		}
	}
	return nil
}
func main() {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	bin, dir := os.Getenv("TUIOS_BIN"), os.Getenv("TUIOS_PLUGIN_STATE_DIR")
	if bin == "" || dir == "" {
		io.WriteString(os.Stderr, "tab-icons: missing plugin environment\n")
		os.Exit(1)
	}
	c := cliClient{ctx: ctx, bin: bin}
	w, err := newWatcher(c, dir, os.Stderr)
	if err != nil {
		io.WriteString(os.Stderr, "tab-icons: cannot initialize private state\n")
		os.Exit(1)
	}
	if err := run(ctx, c, w); err != nil {
		os.Exit(1)
	}
}

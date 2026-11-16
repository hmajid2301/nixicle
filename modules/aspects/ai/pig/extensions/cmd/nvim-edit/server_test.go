package main

import (
	"bufio"
	"context"
	"encoding/json"
	"net"
	"os"
	"strings"
	"sync"
	"testing"
	"time"
)

type notes struct {
	mu  sync.Mutex
	all []string
}

func (n *notes) add(m, _ string) { n.mu.Lock(); n.all = append(n.all, m); n.mu.Unlock() }

func (n *notes) text() string {
	n.mu.Lock()
	defer n.mu.Unlock()
	return strings.Join(n.all, "\n")
}

func startServer(t *testing.T) (*server, *notes) {
	t.Helper()
	n := &notes{}
	s := newServer(t.TempDir(), 1000, 42, n.add)
	if err := s.start("/work", 42, time.Date(2026, 1, 2, 3, 4, 5, 0, time.UTC)); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(s.stop)
	return s, n
}

func dial(t *testing.T, s *server) (net.Conn, *bufio.Reader) {
	t.Helper()
	c, err := net.Dial("unix", s.socket)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { c.Close() })
	deadline := time.Now().Add(time.Second)
	for time.Now().Before(deadline) {
		s.mu.Lock()
		ok := s.client != nil
		s.mu.Unlock()
		if ok {
			break
		}
		time.Sleep(5 * time.Millisecond)
	}
	return c, bufio.NewReader(c)
}

func TestSessionFileMatchesNeovimDiscovery(t *testing.T) {
	s, n := startServer(t)
	if !strings.HasSuffix(s.dir, "pi-nvim-edit-1000-42") {
		t.Fatalf("dir = %s", s.dir)
	}
	var info map[string]any
	data, _ := os.ReadFile(s.session)
	if err := json.Unmarshal(data, &info); err != nil {
		t.Fatal(err)
	}
	if info["cwd"] != "/work" || info["socket"] != s.socket || info["pid"] != 42.0 || info["startedAt"] != "2026-01-02T03:04:05.000Z" {
		t.Fatalf("session = %v", info)
	}
	if !strings.Contains(n.text(), "Listening on "+s.socket) {
		t.Fatalf("notes = %v", n.text())
	}
	s.stop()
	if _, err := os.Stat(s.socket); !os.IsNotExist(err) {
		t.Fatal("socket not removed")
	}
	if _, err := os.Stat(s.session); !os.IsNotExist(err) {
		t.Fatal("session not removed")
	}
}

func TestNoClient(t *testing.T) {
	s, _ := startServer(t)
	r := s.edit(context.Background(), map[string]any{})
	if !strings.HasPrefix(r.Text, "Error: No Neovim client connected.") {
		t.Fatalf("r = %+v", r)
	}
}

func TestPing(t *testing.T) {
	s, _ := startServer(t)
	c, rd := dial(t, s)
	c.Write([]byte("garbage\n{\"type\":\"ping\"}\n"))
	line, _ := rd.ReadString('\n')
	if line != "{\"type\":\"pong\"}\n" {
		t.Fatalf("line = %q", line)
	}
}

func TestEditRoundTrip(t *testing.T) {
	s, _ := startServer(t)
	c, rd := dial(t, s)
	done := make(chan result)
	go func() {
		done <- s.edit(context.Background(), map[string]any{"file": "a.go", "line": 3.0, "content": "x", "changeType": "replace", "ignored": true})
	}()
	line, err := rd.ReadString('\n')
	if err != nil {
		t.Fatal(err)
	}
	var req map[string]any
	json.Unmarshal([]byte(line), &req)
	if req["type"] != "edit" || req["id"] != "1" || req["file"] != "a.go" || req["line"] != 3.0 || req["changeType"] != "replace" {
		t.Fatalf("req = %v", req)
	}
	if _, ok := req["ignored"]; ok {
		t.Fatal("unknown param forwarded")
	}

	busy := s.edit(context.Background(), map[string]any{})
	if busy.Text != "Error: Cannot send new edit while 1 pending edit is awaiting Neovim response" || busy.Details["pending"] != 1 {
		t.Fatalf("busy = %+v", busy)
	}

	c.Write([]byte(`{"type":"response","id":"1","approved":true,"comment":"lgtm","editedContent":"y"}` + "\n"))
	r := <-done
	if r.Text != "Neovim approved edit." || r.Details["approved"] != true || r.Details["comment"] != "lgtm" || r.Details["editedContent"] != "y" {
		t.Fatalf("r = %+v", r)
	}

	go func() { done <- s.edit(context.Background(), map[string]any{}) }()
	line, _ = rd.ReadString('\n')
	json.Unmarshal([]byte(line), &req)
	c.Write([]byte(`{"type":"response","id":"` + req["id"].(string) + `","approved":false}` + "\n"))
	if r := <-done; r.Text != "Neovim rejected edit." || r.Details["approved"] != false {
		t.Fatalf("r = %+v", r)
	}
}

func TestDisconnectCancelAndTimeout(t *testing.T) {
	s, n := startServer(t)
	c, rd := dial(t, s)
	done := make(chan result)
	go func() { done <- s.edit(context.Background(), map[string]any{}) }()
	rd.ReadString('\n')
	c.Close()
	if r := <-done; r.Text != "Error: Neovim client disconnected" {
		t.Fatalf("r = %+v", r)
	}
	time.Sleep(20 * time.Millisecond)
	if !strings.Contains(n.text(), "client disconnected") {
		t.Fatalf("notes = %v", n.text())
	}

	_, rd = dial(t, s)
	ctx, cancel := context.WithCancel(context.Background())
	go func() { done <- s.edit(ctx, map[string]any{}) }()
	rd.ReadString('\n')
	cancel()
	if r := <-done; r.Text != "Error: nvim_edit cancelled" {
		t.Fatalf("r = %+v", r)
	}

	s.timeout = 30 * time.Millisecond
	go func() { done <- s.edit(context.Background(), map[string]any{}) }()
	rd.ReadString('\n')
	if r := <-done; r.Text != "Error: Timeout waiting for Neovim response" {
		t.Fatalf("r = %+v", r)
	}
	s.mu.Lock()
	left := len(s.pending)
	s.mu.Unlock()
	if left != 0 {
		t.Fatalf("pending = %d", left)
	}
}

func TestNewClientReplacesOld(t *testing.T) {
	s, _ := startServer(t)
	first, _ := dial(t, s)
	second, rd := dial(t, s)
	_ = second
	deadline := time.Now().Add(time.Second)
	for time.Now().Before(deadline) {
		s.mu.Lock()
		cur := s.client
		s.mu.Unlock()
		if cur != nil && cur.RemoteAddr() != nil {
			break
		}
		time.Sleep(5 * time.Millisecond)
	}
	first.SetReadDeadline(time.Now().Add(500 * time.Millisecond))
	if _, err := first.Read(make([]byte, 1)); err == nil {
		t.Fatal("first client still open")
	}
	second.Write([]byte(`{"type":"ping"}` + "\n"))
	if line, _ := rd.ReadString('\n'); !strings.Contains(line, "pong") {
		t.Fatalf("line = %q", line)
	}
}

func TestOversizedMessageDropsClient(t *testing.T) {
	s, _ := startServer(t)
	c, _ := dial(t, s)
	c.Write([]byte(strings.Repeat("x", maxMessageSize+10)))
	c.SetReadDeadline(time.Now().Add(time.Second))
	if _, err := c.Read(make([]byte, 1)); err == nil {
		t.Fatal("connection not closed")
	}
}

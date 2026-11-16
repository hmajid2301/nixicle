package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"sync"
	"time"
)

const maxMessageSize = 1024 * 1024

type result struct {
	Text    string
	Details map[string]any
}

func fail(message string, details map[string]any) result {
	if details == nil {
		details = map[string]any{}
	}
	return result{Text: "Error: " + message, Details: details}
}

type clientMessage struct {
	Type          string  `json:"type"`
	ID            string  `json:"id"`
	Approved      bool    `json:"approved"`
	Comment       *string `json:"comment,omitempty"`
	EditedContent *string `json:"editedContent,omitempty"`
}

type server struct {
	dir, socket, session string
	notify               func(message, level string)

	mu       sync.Mutex
	listener net.Listener
	client   net.Conn
	nextID   int
	pending  map[string]chan result
	timeout  time.Duration
}

func newServer(tmp string, uid, pid int, notify func(string, string)) *server {
	dir := filepath.Join(tmp, fmt.Sprintf("pi-nvim-edit-%d-%d", uid, pid))
	return &server{
		dir: dir, socket: filepath.Join(dir, "socket"), session: filepath.Join(dir, "session.json"),
		notify: notify, nextID: 1, pending: map[string]chan result{}, timeout: 5 * time.Minute,
	}
}

func (s *server) start(cwd string, pid int, now time.Time) error {
	if err := os.MkdirAll(s.dir, 0o700); err != nil {
		return err
	}
	_ = os.Remove(s.socket)
	info, _ := json.Marshal(map[string]any{"pid": pid, "cwd": cwd, "socket": s.socket, "startedAt": now.UTC().Format("2006-01-02T15:04:05.000Z")})
	if err := os.WriteFile(s.session, info, 0o600); err != nil {
		return err
	}
	l, err := net.Listen("unix", s.socket)
	if err != nil {
		return err
	}
	s.mu.Lock()
	s.listener = l
	s.mu.Unlock()
	s.notify("nvim-edit: Listening on "+s.socket, "success")
	go func() {
		for {
			conn, err := l.Accept()
			if err != nil {
				return
			}
			s.attach(conn)
		}
	}()
	return nil
}

func (s *server) attach(conn net.Conn) {
	s.mu.Lock()
	if s.client != nil && s.client != conn {
		s.client.Close()
	}
	s.client = conn
	s.mu.Unlock()
	s.notify("nvim-edit: Neovim client connected", "info")
	go s.read(conn)
}

func (s *server) read(conn net.Conn) {
	r := bufio.NewReaderSize(conn, 64*1024)
	var buf []byte
	for {
		chunk, err := r.ReadSlice('\n')
		buf = append(buf, chunk...)
		if len(buf) > maxMessageSize {
			conn.Close()
			break
		}
		if errors.Is(err, bufio.ErrBufferFull) {
			continue
		}
		if err != nil {
			break
		}
		s.handleLine(conn, buf)
		buf = buf[:0]
	}
	s.disconnected(conn)
}

func (s *server) handleLine(conn net.Conn, line []byte) {
	var msg clientMessage
	if json.Unmarshal(line, &msg) != nil {
		return
	}
	switch msg.Type {
	case "ping":
		_, _ = conn.Write([]byte(`{"type":"pong"}` + "\n"))
	case "response":
		s.mu.Lock()
		ch := s.pending[msg.ID]
		delete(s.pending, msg.ID)
		s.mu.Unlock()
		if ch == nil {
			return
		}
		text := "Neovim rejected edit."
		if msg.Approved {
			text = "Neovim approved edit."
		}
		details := map[string]any{"approved": msg.Approved}
		if msg.Comment != nil {
			details["comment"] = *msg.Comment
		}
		if msg.EditedContent != nil {
			details["editedContent"] = *msg.EditedContent
		}
		ch <- result{Text: text, Details: details}
	}
}

func (s *server) disconnected(conn net.Conn) {
	s.mu.Lock()
	if s.client != conn {
		s.mu.Unlock()
		return
	}
	s.client = nil
	pending := s.pending
	s.pending = map[string]chan result{}
	s.mu.Unlock()
	for id, ch := range pending {
		ch <- fail("Neovim client disconnected", map[string]any{"id": id})
	}
	s.notify("nvim-edit: Neovim client disconnected", "info")
}

func (s *server) edit(ctx context.Context, params map[string]any) result {
	s.mu.Lock()
	client := s.client
	if client == nil {
		s.mu.Unlock()
		return fail("No Neovim client connected. Start Neovim and load nvim-edit. Socket: "+s.socket, nil)
	}
	if n := len(s.pending); n > 0 {
		s.mu.Unlock()
		verb := "s are"
		if n == 1 {
			verb = " is"
		}
		return fail(fmt.Sprintf("Cannot send new edit while %d pending edit%s awaiting Neovim response", n, verb), map[string]any{"pending": n})
	}
	id := strconv.Itoa(s.nextID)
	s.nextID++
	ch := make(chan result, 1)
	s.pending[id] = ch
	s.mu.Unlock()

	payload := map[string]any{"type": "edit", "id": id}
	for _, k := range []string{"file", "line", "content", "changeType", "comment"} {
		if v, ok := params[k]; ok {
			payload[k] = v
		}
	}
	data, _ := json.Marshal(payload)
	if _, err := client.Write(append(data, '\n')); err != nil {
		s.drop(id)
		return fail("Failed to send edit request: "+err.Error(), map[string]any{"id": id})
	}
	timer := time.NewTimer(s.timeout)
	defer timer.Stop()
	select {
	case r := <-ch:
		return r
	case <-timer.C:
		s.drop(id)
		return fail("Timeout waiting for Neovim response", map[string]any{"id": id})
	case <-ctx.Done():
		s.drop(id)
		return fail("nvim_edit cancelled", map[string]any{"id": id})
	}
}

func (s *server) drop(id string) {
	s.mu.Lock()
	delete(s.pending, id)
	s.mu.Unlock()
}

func (s *server) stop() {
	s.mu.Lock()
	s.pending = map[string]chan result{}
	if s.client != nil {
		s.client.Close()
		s.client = nil
	}
	if s.listener != nil {
		s.listener.Close()
		s.listener = nil
	}
	s.mu.Unlock()
	_ = os.Remove(s.socket)
	_ = os.Remove(s.session)
}

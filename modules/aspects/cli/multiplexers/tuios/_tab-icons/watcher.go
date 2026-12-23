package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
)

const eligibilityDelay = 3 * time.Second

type Event struct {
	Type            string  `json:"type"`
	Boot            string  `json:"boot_id"`
	Sequence        uint64  `json:"seq"`
	Session         string  `json:"session"`
	Window          string  `json:"window"`
	Workspace       int     `json:"workspace"`
	CommandSequence *uint64 `json:"command_seq"`
	Command         string  `json:"cmdline"`
}

type Client interface {
	Sessions() ([]string, error)
	Windows(string) ([]Window, error)
	Workspaces(string) ([]Workspace, error)
	Rename(string, int, string) error
}

type ownership struct {
	Boot     string                       `json:"boot_id"`
	Sessions map[string]map[string]string `json:"sessions"`
}

type identity struct {
	PID         int
	Sequence    uint64
	HasSequence bool
	App         string
}

func paneIdentity(w Window, app string) identity {
	id := identity{PID: w.PID, App: app}
	if w.Sequence != nil {
		id.Sequence = *w.Sequence
		id.HasSequence = true
	}
	return id
}

type observation struct {
	Identity              identity
	Since                 time.Time
	Ready, Pending, Ended bool
	Workspace             int
}

type Watcher struct {
	client       Client
	stateDir     string
	log          io.Writer
	owned        ownership
	observed     map[string]map[string]observation
	failed       map[string]map[int]string
	active       bool
	lastSequence uint64
	saved        []byte
	lastLog      string
	dirty        map[string]bool
}

func newWatcher(client Client, dir string, log io.Writer) (*Watcher, error) {
	if err := os.MkdirAll(dir, 0700); err != nil {
		return nil, errors.New("cannot create private state directory")
	}
	if err := os.Chmod(dir, 0700); err != nil {
		return nil, errors.New("cannot protect private state directory")
	}
	w := &Watcher{client: client, stateDir: dir, log: log, owned: ownership{Sessions: map[string]map[string]string{}}, observed: map[string]map[string]observation{}, failed: map[string]map[int]string{}}
	data, err := os.ReadFile(filepath.Join(dir, "ownership.json"))
	if err == nil {
		if o, ok := decodeOwnership(data); ok {
			w.owned = o
		} else {
			w.diagnostic("invalid ownership state; existing names will be preserved")
		}
	} else if !os.IsNotExist(err) {
		return nil, errors.New("cannot read private ownership state")
	}
	return w, nil
}

func decodeOwnership(data []byte) (ownership, bool) {
	var raw struct {
		Boot     *string                               `json:"boot_id"`
		Sessions map[string]map[string]json.RawMessage `json:"sessions"`
	}
	if json.Unmarshal(data, &raw) != nil || raw.Boot == nil || raw.Sessions == nil {
		return ownership{}, false
	}
	o := ownership{Boot: *raw.Boot, Sessions: map[string]map[string]string{}}
	for session, spaces := range raw.Sessions {
		if spaces == nil {
			return ownership{}, false
		}
		o.Sessions[session] = map[string]string{}
		for ws, label := range spaces {
			var text *string
			if json.Unmarshal(label, &text) != nil || text == nil {
				return ownership{}, false
			}
			o.Sessions[session][ws] = *text
		}
	}
	return o, true
}

func (w *Watcher) diagnostic(text string) {
	if text == w.lastLog {
		return
	}
	w.lastLog = text
	fmt.Fprintln(w.log, time.Now().Format(time.RFC3339)+" tab-icons: "+text)
}

func (w *Watcher) save() error {
	data, err := json.Marshal(w.owned)
	if err != nil {
		return err
	}
	if bytes.Equal(data, w.saved) {
		return nil
	}
	file, err := os.CreateTemp(w.stateDir, ".ownership-*")
	if err == nil {
		defer os.Remove(file.Name())
		_, err = file.Write(data)
		if err == nil {
			err = file.Sync()
		}
		closeErr := file.Close()
		if err == nil {
			err = closeErr
		}
		if err == nil {
			err = os.Rename(file.Name(), filepath.Join(w.stateDir, "ownership.json"))
		}
	}
	if err != nil {
		w.diagnostic("cannot save ownership state; retrying on next event")
		return err
	}
	w.saved = data
	w.lastLog = ""
	return nil
}

func (w *Watcher) Reconcile(session string, now time.Time) error {
	if !w.active {
		return nil
	}
	windows, err := w.client.Windows(session)
	if err != nil {
		return w.snapshotFailed(session)
	}
	spaces, err := w.client.Workspaces(session)
	if err != nil {
		return w.snapshotFailed(session)
	}
	next := map[string]observation{}
	eligible := map[string]string{}
	for _, pane := range windows {
		prev, exists := w.observed[session][pane.ID]
		app := windowApp(pane)
		id := paneIdentity(pane, app)
		if exists && prev.Ended && (prev.Identity == id || (prev.Identity.HasSequence && id.HasSequence && id.Sequence <= prev.Identity.Sequence)) {
			next[pane.ID] = prev
			continue
		}
		if exists && prev.Pending && prev.Identity.HasSequence && (!id.HasSequence || id.Sequence < prev.Identity.Sequence) {
			prev.Ready = !now.Before(prev.Since.Add(eligibilityDelay))
			next[pane.ID] = prev
			continue
		}
		if app == "" {
			if exists && prev.Pending && now.Before(prev.Since.Add(eligibilityDelay)) {
				next[pane.ID] = prev
			}
			continue
		}
		obs := observation{Identity: id, Since: now, Workspace: pane.Workspace}
		if exists && !prev.Ended && prev.Identity == id {
			obs.Since = prev.Since
		}
		if exists && prev.Pending && ((prev.Identity.HasSequence && id.HasSequence && prev.Identity.Sequence == id.Sequence) || (!prev.Identity.HasSequence && (prev.Identity.App == app || prev.Identity.App == "?"))) {
			obs.Since = prev.Since
		}
		obs.Ready = !now.Before(obs.Since.Add(eligibilityDelay))
		next[pane.ID] = obs
		if obs.Ready {
			eligible[pane.ID] = app
		}
	}
	w.observed[session] = next
	if w.owned.Sessions[session] == nil {
		w.owned.Sessions[session] = map[string]string{}
	}
	live := map[string]bool{}
	for _, ws := range spaces {
		key := strconv.Itoa(ws.Number)
		live[key] = true
		populated := false
		for _, pane := range windows {
			if pane.Workspace == ws.Number {
				populated = true
				break
			}
		}
		if !populated {
			continue
		}
		last := w.owned.Sessions[session][key]
		if ws.Name != "" && ws.Name != last && !adoptable(ws, windows) {
			delete(w.owned.Sessions[session], key)
			continue
		}
		label := workspaceLabel(ws, windows, eligible)
		if ws.Name == label || w.failed[session][ws.Number] == label {
			continue
		}
		if err := w.client.Rename(session, ws.Number, label); err != nil {
			if w.failed[session] == nil {
				w.failed[session] = map[int]string{}
			}
			w.failed[session][ws.Number] = label
			w.diagnostic("cannot rename tab; check plugin approval and admin grant outside TUIOS")
			continue
		}
		w.owned.Sessions[session][key] = label
	}
	for key := range w.owned.Sessions[session] {
		if !live[key] {
			delete(w.owned.Sessions[session], key)
		}
	}
	return w.save()
}

var pipelineTabName = regexp.MustCompile(`^Agents( ([2-9]|[1-9][0-9]+))?$`)

func adoptable(ws Workspace, windows []Window) bool {
	if pipelineTabName.MatchString(ws.Name) {
		return true
	}
	for _, icon := range []string{"\U000f06a9 ", "\uf36f ", "\uf489 "} {
		if strings.HasPrefix(ws.Name, icon) {
			return true
		}
	}
	for _, pane := range windows {
		if pane.Workspace == ws.Number && pane.Cwd != "" && filepath.Base(pane.Cwd) == ws.Name {
			return true
		}
	}
	return false
}

func (w *Watcher) snapshotFailed(session string) error {
	delete(w.observed, session)
	w.diagnostic("cannot read pane/workspace snapshots; check TUIOS version and plugin grants")
	return errors.New("snapshot unavailable")
}

func (w *Watcher) Handle(ev Event, now time.Time) {
	if ev.Type == "subscribed" || ev.Type == "gap" {
		w.active = false
		w.observed = map[string]map[string]observation{}
		w.failed = map[string]map[int]string{}
		if ev.Boot == "" {
			w.diagnostic("missing daemon identity; preserving tab names")
			return
		}
		if w.owned.Boot != ev.Boot {
			w.owned = ownership{Boot: ev.Boot, Sessions: map[string]map[string]string{}}
		}
		sessions, err := w.client.Sessions()
		if err != nil {
			w.diagnostic("cannot list sessions; preserving tab names")
			return
		}
		live := map[string]bool{}
		for _, s := range sessions {
			live[s] = true
		}
		for s := range w.owned.Sessions {
			if !live[s] {
				delete(w.owned.Sessions, s)
			}
		}
		w.active = true
		w.lastSequence = ev.Sequence
		for _, s := range sessions {
			_ = w.Reconcile(s, now)
		}
		return
	}
	if !w.active || ev.Session == "" || (ev.Boot != "" && ev.Boot != w.owned.Boot) {
		return
	}
	if ev.Sequence > 0 {
		if ev.Sequence <= w.lastSequence {
			return
		}
		w.lastSequence = ev.Sequence
	}
	if ev.Type == "session-closed" {
		delete(w.owned.Sessions, ev.Session)
		delete(w.observed, ev.Session)
		delete(w.failed, ev.Session)
		delete(w.dirty, ev.Session)
		_ = w.save()
		return
	}
	switch ev.Type {
	case "command-started":
		if w.observed[ev.Session] == nil {
			w.observed[ev.Session] = map[string]observation{}
		}
		prev, exists := w.observed[ev.Session][ev.Window]
		if ev.CommandSequence != nil && exists && prev.Identity.HasSequence && *ev.CommandSequence <= prev.Identity.Sequence {
			break
		}
		app := commandApp(ev.Command)
		if app == "" {
			app = "?"
		}
		obs := observation{Identity: identity{App: app}, Since: now, Pending: true, Workspace: ev.Workspace}
		if ev.CommandSequence != nil {
			obs.Identity.HasSequence = true
			obs.Identity.Sequence = *ev.CommandSequence
		}
		w.observed[ev.Session][ev.Window] = obs
	case "command-finished", "prompt", "window-exit", "window-closed":
		obs, ok := w.observed[ev.Session][ev.Window]
		if (ok || ev.CommandSequence != nil) && !(ev.CommandSequence != nil && obs.Identity.HasSequence && *ev.CommandSequence < obs.Identity.Sequence) {
			if w.observed[ev.Session] == nil {
				w.observed[ev.Session] = map[string]observation{}
			}
			if ev.CommandSequence != nil {
				obs.Identity.HasSequence = true
				obs.Identity.Sequence = *ev.CommandSequence
			}
			obs.Ready = false
			obs.Pending = false
			obs.Ended = true
			w.observed[ev.Session][ev.Window] = obs
		}
	}
	switch ev.Type {
	case "window-focused", "window-moved", "workspace-switched", "workspace-renamed":
		number := ev.Workspace
		if number == 0 {
			number = w.observed[ev.Session][ev.Window].Workspace
		}
		delete(w.failed[ev.Session], number)
	}
	if w.dirty != nil {
		w.dirty[ev.Session] = true
		return
	}
	_ = w.Reconcile(ev.Session, now)
}

func (w *Watcher) Flush(now time.Time) {
	for s := range w.dirty {
		delete(w.dirty, s)
		_ = w.Reconcile(s, now)
	}
}

func (w *Watcher) NextDeadline() (time.Time, bool) {
	var nearest time.Time
	if !w.active {
		return nearest, false
	}
	for _, panes := range w.observed {
		for _, obs := range panes {
			if obs.Ready || obs.Ended {
				continue
			}
			deadline := obs.Since.Add(eligibilityDelay)
			if nearest.IsZero() || deadline.Before(nearest) {
				nearest = deadline
			}
		}
	}
	return nearest, !nearest.IsZero()
}

func (w *Watcher) Expire(now time.Time) {
	for s, panes := range w.observed {
		for _, obs := range panes {
			if !obs.Ready && !obs.Ended && !now.Before(obs.Since.Add(eligibilityDelay)) {
				_ = w.Reconcile(s, now)
				break
			}
		}
	}
}

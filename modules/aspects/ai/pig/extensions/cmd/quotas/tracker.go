package main

import (
	"context"
	"sync"
	"time"
)

const cacheTTL = time.Minute

type ui interface {
	Provider() string
	HasUI() bool
	Fg(color, text string) string
	SetStatus(text string)
	ClearStatus()
	Notify(message, level string)
}

type fetchFunc func(ctx context.Context, provider string) (usage, error)

type cached struct {
	at    time.Time
	usage usage
}

type call struct {
	done chan struct{}
	u    usage
	err  error
}

type tracker struct {
	mu         sync.Mutex
	fetch      fetchFunc
	now        func() time.Time
	cache      map[string]cached
	inFlight   map[string]*call
	generation int
	turnWarned bool
	lastStatus *string
	current    ui
}

func newTracker(fetch fetchFunc, now func() time.Time) *tracker {
	return &tracker{fetch: fetch, now: now, cache: map[string]cached{}, inFlight: map[string]*call{}}
}

func (t *tracker) usage(provider string) (usage, error) {
	t.mu.Lock()
	if c := t.inFlight[provider]; c != nil {
		t.mu.Unlock()
		<-c.done
		return c.u, c.err
	}
	c := &call{done: make(chan struct{})}
	t.inFlight[provider] = c
	t.mu.Unlock()

	c.u, c.err = t.fetch(context.Background(), provider)

	t.mu.Lock()
	if c.err == nil {
		t.cache[provider] = cached{at: t.now(), usage: c.u}
	}
	delete(t.inFlight, provider)
	t.mu.Unlock()
	close(c.done)
	return c.u, c.err
}

func (t *tracker) setStatus(u ui, text string) {
	if !u.HasUI() {
		return
	}
	t.mu.Lock()
	if t.lastStatus != nil && *t.lastStatus == text {
		t.mu.Unlock()
		return
	}
	t.lastStatus = &text
	t.mu.Unlock()
	if text == "" {
		u.ClearStatus()
		return
	}
	u.SetStatus(text)
}

func (t *tracker) resetStatus() {
	t.mu.Lock()
	t.lastStatus = nil
	t.mu.Unlock()
}

func (t *tracker) checkWarnings(u ui, us usage) {
	msg, level := warning(us, t.now())
	t.mu.Lock()
	if msg == "" {
		t.turnWarned = false
		t.mu.Unlock()
		return
	}
	if t.turnWarned {
		t.mu.Unlock()
		return
	}
	t.turnWarned = true
	t.mu.Unlock()
	if u.HasUI() {
		u.Notify(msg, level)
	}
}

func (t *tracker) refresh(u ui, force bool) {
	t.mu.Lock()
	gen := t.generation
	t.mu.Unlock()
	provider := quotaProvider(u.Provider())
	if provider == "" {
		t.mu.Lock()
		t.turnWarned = false
		t.cache = map[string]cached{}
		t.mu.Unlock()
		t.setStatus(u, "")
		return
	}
	if !u.HasUI() {
		return
	}
	t.mu.Lock()
	c, ok := t.cache[provider]
	t.mu.Unlock()
	if !force && ok && t.now().Sub(c.at) < cacheTTL {
		t.setStatus(u, formatFooter(u.Fg, c.usage, t.now()))
		t.checkWarnings(u, c.usage)
		return
	}
	us, err := t.usage(provider)
	t.mu.Lock()
	stale := gen != t.generation || t.current != u
	t.mu.Unlock()
	if stale {
		return
	}
	if err != nil {
		t.setStatus(u, u.Fg("warning", "usage unavailable"))
		return
	}
	t.setStatus(u, formatFooter(u.Fg, us, t.now()))
	t.checkWarnings(u, us)
}

func (t *tracker) activate(u ui) bool {
	t.mu.Lock()
	t.current = u
	t.generation++
	t.turnWarned = false
	quota := quotaProvider(u.Provider()) != ""
	if !quota {
		t.cache = map[string]cached{}
	}
	t.mu.Unlock()
	t.resetStatus()
	if !quota {
		t.setStatus(u, "")
	}
	return quota
}

func (t *tracker) turnStart(u ui) {
	t.mu.Lock()
	t.turnWarned = false
	t.current = u
	t.mu.Unlock()
}

func (t *tracker) turnEnd(u ui) bool {
	t.mu.Lock()
	t.current = u
	t.mu.Unlock()
	return quotaProvider(u.Provider()) != ""
}

func (t *tracker) shutdown(u ui) {
	t.mu.Lock()
	t.current = nil
	t.generation++
	t.turnWarned = false
	t.cache = map[string]cached{}
	t.mu.Unlock()
	t.setStatus(u, "")
	t.resetStatus()
}

func (t *tracker) currentUI() ui {
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.current
}

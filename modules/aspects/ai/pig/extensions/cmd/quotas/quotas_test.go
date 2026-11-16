package main

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

var now = time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)

func plainFg(_, text string) string { return text }

var (
	primary = window{Label: "5h", UsedPercent: 28, ResetsAt: now.Add(134 * time.Minute), WindowSeconds: 18000}
	weekly  = window{Label: "7d", UsedPercent: 16, ResetsAt: now.Add(72 * time.Hour), WindowSeconds: 604800}
)

func TestFormatFooterPrimaryResetOnly(t *testing.T) {
	got := formatFooter(plainFg, usage{Provider: providerCodex, Windows: []window{primary, weekly}}, now)
	if want := "\uf017 28% ⟳2h14m │ \uf073 16%"; got != want {
		t.Fatalf("got %q want %q", got, want)
	}
}

func TestFormatFooterZenMonthlyLimitedAndErrors(t *testing.T) {
	monthly := weekly
	monthly.Label, monthly.UsedPercent, monthly.WindowSeconds = "m", 9, 2592000
	cases := []struct {
		windows []window
		want    string
	}{
		{[]window{primary, weekly, monthly}, "\uf017 28% ⟳2h14m │ \uf073 16% │ \uf073 m9%"},
		{[]window{{UsedPercent: 100, Limited: true, ResetsAt: now.Add(-time.Millisecond), WindowSeconds: 18000}}, "\uf017 100% ⟳0m!"},
		{[]window{{UsedPercent: 28, ResetsAt: time.UnixMilli(0), WindowSeconds: 18000}}, "\uf017 28%"},
		{nil, ""},
	}
	for _, c := range cases {
		if got := formatFooter(plainFg, usage{Windows: c.windows}, now); got != c.want {
			t.Errorf("got %q want %q", got, c.want)
		}
	}
}

func TestFormatFooterSeverityColours(t *testing.T) {
	var colours []string
	fg := func(c, text string) string { colours = append(colours, c); return text }
	formatFooter(fg, usage{Windows: []window{{UsedPercent: 10, WindowSeconds: week}, {UsedPercent: 85, WindowSeconds: week}, {UsedPercent: 95, WindowSeconds: week}}}, now)
	if want := []string{"success", "warning", "error", "dim"}; !reflect.DeepEqual(colours, want) {
		t.Fatalf("colours = %v", colours)
	}
}

func TestParseCodexUsage(t *testing.T) {
	data := map[string]any{
		"rate_limit": map[string]any{
			"primary_window":   map[string]any{"used_percent": 42.0, "limit_window_seconds": 18000.0, "reset_at": float64(now.Unix())},
			"secondary_window": map[string]any{"percent_left": 70.0, "reset_time_ms": float64(now.UnixMilli())},
		},
		"credits":       map[string]any{"has_credits": true, "balance": "12.5", "approx_local_messages": 30.0},
		"spend_control": map[string]any{"reached": true},
	}
	u := parseCodexUsage(data)
	if len(u.Windows) != 2 || u.Windows[0].Label != "5h" || u.Windows[0].UsedPercent != 42 || !u.Windows[0].ResetsAt.Equal(now) {
		t.Fatalf("primary = %+v", u.Windows)
	}
	if u.Windows[1].Label != "7d" || u.Windows[1].UsedPercent != 30 || !u.Windows[1].ResetsAt.Equal(now) {
		t.Fatalf("secondary = %+v", u.Windows[1])
	}
	if u.Credits == nil || u.Credits.Balance != 12.5 || u.Credits.ApproxLocalMessages != 30 || !u.SpendCapReached {
		t.Fatalf("credits = %+v cap=%v", u.Credits, u.SpendCapReached)
	}
	alt := parseCodexUsage(map[string]any{"rate_limits": map[string]any{"five_hour": map[string]any{"remaining_percent": 90.0}}})
	if len(alt.Windows) != 1 || alt.Windows[0].UsedPercent != 10 || alt.Windows[0].WindowSeconds != fiveHours || alt.Credits != nil {
		t.Fatalf("alt = %+v", alt)
	}
	if empty := parseCodexUsage(map[string]any{}); len(empty.Windows) != 0 {
		t.Fatalf("empty = %+v", empty)
	}
}

func TestParseZenUsage(t *testing.T) {
	u, err := parseZenUsage(map[string]any{"usage": map[string]any{
		"rolling": map[string]any{"status": "ok", "percent": 140.0, "resetsAt": now.Format(time.RFC3339)},
		"weekly":  map[string]any{"status": "rate-limited", "percent": "55"},
		"monthly": map[string]any{"status": "unknown", "percent": 1.0},
	}})
	if err != nil || len(u.Windows) != 2 {
		t.Fatalf("u=%+v err=%v", u, err)
	}
	if u.Windows[0].Label != "r" || u.Windows[0].UsedPercent != 100 || !u.Windows[0].ResetsAt.Equal(now) || u.Windows[0].Limited {
		t.Fatalf("rolling = %+v", u.Windows[0])
	}
	if u.Windows[1].Label != "w" || u.Windows[1].UsedPercent != 55 || !u.Windows[1].Limited {
		t.Fatalf("weekly = %+v", u.Windows[1])
	}
	for _, bad := range []map[string]any{{}, {"usage": []any{}}, {"usage": map[string]any{"rolling": map[string]any{"status": "off"}}}} {
		if _, err := parseZenUsage(bad); err == nil {
			t.Errorf("expected error for %v", bad)
		}
	}
}

func TestHelpers(t *testing.T) {
	labels := map[int]string{86400: "1d", 604800: "7d", 18000: "5h", 90: "90s", 120: "2m"}
	for in, want := range labels {
		if got := windowLabel(in); got != want {
			t.Errorf("windowLabel(%d)=%q", in, got)
		}
	}
	remaining := map[time.Duration]string{-time.Second: "now", 30 * time.Second: "1m", 59 * time.Minute: "59m", 2*time.Hour + time.Minute: "2h", 50 * time.Hour: "2d2h"}
	for d, want := range remaining {
		if got := timeRemaining(now.Add(d), now); got != want {
			t.Errorf("timeRemaining(%v)=%q want %q", d, got, want)
		}
	}
	if quotaProvider("ollama") != "" || quotaProvider("claude-code") != "" || quotaProvider(providerZen) != providerZen {
		t.Fatal("quotaProvider")
	}
}

func TestWarningAndReport(t *testing.T) {
	u := usage{Provider: providerCodex, Windows: []window{
		{Label: "5h", UsedPercent: 85, ResetsAt: now.Add(90 * time.Minute)},
		{Label: "7d", UsedPercent: 20, ResetsAt: now.Add(48 * time.Hour)},
	}, Credits: &credits{Balance: 3, ApproxLocalMessages: 12}, SpendCapReached: true}
	msg, level := warning(u, now)
	if msg != "codex quota warning:\n- 5h: 85% used, resets in 1h" || level != "warning" {
		t.Fatalf("msg=%q level=%q", msg, level)
	}
	u.Windows[1].UsedPercent = 92
	if _, level := warning(u, now); level != "error" {
		t.Fatalf("level = %q", level)
	}
	want := "codex\n5h: 85% used (15% left), resets in 1h\n7d: 92% used (8% left), resets in 2d0h\nCredits: $3.00 (~12 local msgs)\nSpend cap: REACHED"
	if got := report(u, now); got != want {
		t.Fatalf("report =\n%s", got)
	}
	if msg, _ := warning(usage{Windows: []window{{UsedPercent: 10}}}, now); msg != "" {
		t.Fatal("unexpected warning")
	}
}

func TestFetcherCodexAndZen(t *testing.T) {
	dir := t.TempDir()
	os.WriteFile(filepath.Join(dir, "auth.json"), []byte(`{"openai-codex":{"access":"tok","accountId":"acc"},"opencode-go":{"key":"zk"}}`), 0o600)
	var seen sync.Map
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		seen.Store(r.URL.Path, r.Header.Get("Authorization")+"|"+r.Header.Get("ChatGPT-Account-Id"))
		switch r.URL.Path {
		case "/codex":
			w.Write([]byte(`{"rate_limit":{"primary":{"used_percent":5}}}`))
		case "/zen/usage":
			w.Write([]byte(`{"usage":{"rolling":{"status":"ok","percent":7}}}`))
		case "/bad/usage":
			w.Write([]byte(`not json`))
		default:
			w.WriteHeader(http.StatusUnauthorized)
		}
	}))
	defer srv.Close()
	f := fetcher{client: srv.Client(), authDir: dir, codex: srv.URL + "/codex", zen: srv.URL + "/zen/usage"}

	u, err := f.fetch(context.Background(), providerCodex)
	if err != nil || u.Windows[0].UsedPercent != 5 {
		t.Fatalf("codex u=%+v err=%v", u, err)
	}
	if v, _ := seen.Load("/codex"); v != "Bearer tok|acc" {
		t.Fatalf("codex headers = %v", v)
	}
	u, err = f.fetch(context.Background(), providerZen)
	if err != nil || u.Windows[0].UsedPercent != 7 {
		t.Fatalf("zen must ignore the inference base URL: u=%+v err=%v", u, err)
	}
	f.zen = srv.URL + "/bad/usage"
	if _, err := f.fetch(context.Background(), providerZen); err == nil || err.Error() != "Invalid JSON response" {
		t.Fatalf("bad json err = %v", err)
	}
	f.zen = srv.URL + "/nope"
	if _, err := f.fetch(context.Background(), providerZen); err == nil || err.Error() != "HTTP 401" {
		t.Fatalf("401 err = %v", err)
	}
	os.WriteFile(filepath.Join(dir, "auth.json"), []byte(`{"openai-codex":{"access":"tok"}}`), 0o600)
	if _, err := f.fetch(context.Background(), providerCodex); err == nil || err.Error() != "No Codex account id found" {
		t.Fatalf("missing account err = %v", err)
	}
	if _, err := f.fetch(context.Background(), providerZen); err == nil || err.Error() != "No OpenCode Go API key found" {
		t.Fatalf("missing key err = %v", err)
	}
}

type fakeUI struct {
	mu       sync.Mutex
	provider string
	hasUI    bool
	statuses []string
	notes    []string
}

func (f *fakeUI) Provider() string         { return f.provider }
func (f *fakeUI) HasUI() bool              { return f.hasUI }
func (f *fakeUI) Fg(_, text string) string { return text }
func (f *fakeUI) SetStatus(text string) {
	f.mu.Lock()
	f.statuses = append(f.statuses, text)
	f.mu.Unlock()
}
func (f *fakeUI) ClearStatus() {
	f.mu.Lock()
	f.statuses = append(f.statuses, "<clear>")
	f.mu.Unlock()
}
func (f *fakeUI) Notify(message, _ string) {
	f.mu.Lock()
	f.notes = append(f.notes, message)
	f.mu.Unlock()
}

func TestTrackerCachesWarnsOncePerTurnAndClearsForLocalModels(t *testing.T) {
	var calls atomic.Int32
	high := usage{Provider: providerCodex, Windows: []window{{Label: "5h", UsedPercent: 85, ResetsAt: now.Add(time.Hour), WindowSeconds: 18000}}}
	tr := newTracker(func(context.Context, string) (usage, error) { calls.Add(1); return high, nil }, func() time.Time { return now })
	u := &fakeUI{provider: providerCodex, hasUI: true}

	if !tr.activate(u) {
		t.Fatal("codex should be a quota provider")
	}
	tr.refresh(u, false)
	tr.refresh(u, false)
	if calls.Load() != 1 {
		t.Fatalf("fetches = %d, want cached second refresh", calls.Load())
	}
	if len(u.notes) != 1 {
		t.Fatalf("notes = %v, want one warning per turn", u.notes)
	}
	if len(u.statuses) != 1 || u.statuses[0] != "\uf017 85% ⟳1h0m" {
		t.Fatalf("statuses = %q (unchanged text must not re-render)", u.statuses)
	}
	tr.turnStart(u)
	tr.refresh(u, false)
	if len(u.notes) != 2 {
		t.Fatalf("notes = %v, want re-armed after turn_start", u.notes)
	}
	tr.refresh(u, true)
	if calls.Load() != 2 {
		t.Fatalf("force should refetch, fetches = %d", calls.Load())
	}

	u.provider = "ollama"
	if tr.activate(u) {
		t.Fatal("ollama is not a quota provider")
	}
	if last := u.statuses[len(u.statuses)-1]; last != "<clear>" {
		t.Fatalf("status not cleared: %q", u.statuses)
	}
}

func TestTrackerErrorsAndStaleness(t *testing.T) {
	tr := newTracker(func(context.Context, string) (usage, error) { return usage{}, errors.New("down") }, func() time.Time { return now })
	u := &fakeUI{provider: providerZen, hasUI: true}
	tr.activate(u)
	tr.refresh(u, false)
	if !reflect.DeepEqual(u.statuses, []string{"usage unavailable"}) {
		t.Fatalf("statuses = %q", u.statuses)
	}

	release := make(chan struct{})
	tr = newTracker(func(context.Context, string) (usage, error) {
		<-release
		return usage{Provider: providerZen, Windows: []window{{UsedPercent: 1, WindowSeconds: week}}}, nil
	}, func() time.Time { return now })
	old := &fakeUI{provider: providerZen, hasUI: true}
	tr.activate(old)
	done := make(chan struct{})
	go func() { tr.refresh(old, false); close(done) }()
	time.Sleep(10 * time.Millisecond)
	tr.activate(&fakeUI{provider: "ollama", hasUI: true})
	close(release)
	<-done
	if len(old.statuses) != 0 {
		t.Fatalf("stale refresh wrote %q", old.statuses)
	}
}

func TestTrackerDedupesConcurrentFetches(t *testing.T) {
	var calls atomic.Int32
	release := make(chan struct{})
	tr := newTracker(func(context.Context, string) (usage, error) {
		calls.Add(1)
		<-release
		return usage{Provider: providerCodex}, nil
	}, func() time.Time { return now })
	var wg sync.WaitGroup
	for range 5 {
		wg.Add(1)
		go func() { defer wg.Done(); tr.usage(providerCodex) }()
	}
	time.Sleep(20 * time.Millisecond)
	close(release)
	wg.Wait()
	if calls.Load() != 1 {
		t.Fatalf("fetches = %d", calls.Load())
	}
}

func TestNoUIDoesNotPollOrRender(t *testing.T) {
	var calls atomic.Int32
	tr := newTracker(func(context.Context, string) (usage, error) { calls.Add(1); return usage{}, nil }, func() time.Time { return now })
	u := &fakeUI{provider: providerCodex}
	tr.activate(u)
	tr.refresh(u, false)
	if calls.Load() != 0 || len(u.statuses) != 0 || !strings.Contains(strings.Join(u.notes, ""), "") {
		t.Fatalf("calls=%d statuses=%v", calls.Load(), u.statuses)
	}
}

package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func write(t *testing.T, path string, lines ...string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(strings.Join(lines, "\n")+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
}

const (
	asstA = `{"type":"message","message":{"role":"assistant","provider":"anthropic","model":"opus","usage":{"input":100,"output":50,"cacheRead":1000,"cacheWrite":10,"totalTokens":1160,"cost":{"total":1.5}}}}`
	asstB = `{"type":"message","message":{"role":"assistant","provider":"openai","model":"gpt","usage":{"input":10,"output":5,"totalTokens":15,"cost":{"total":0.004}}}}`
	asstC = `{"type":"message","message":{"role":"assistant","usage":{"input":1,"output":1,"totalTokens":2}}}`
	user  = `{"type":"message","message":{"role":"user","usage":{"input":999}}}`
	noUse = `{"type":"message","message":{"role":"assistant","provider":"x","model":"y"}}`
)

func TestAggregateFlatAndNestedSessionDirs(t *testing.T) {
	dir := t.TempDir()
	write(t, filepath.Join(dir, "flat.jsonl"), asstA, user, "not json", asstB)
	write(t, filepath.Join(dir, "project", "nested.jsonl"), asstA, asstC)
	write(t, filepath.Join(dir, "empty.jsonl"), user, noUse)
	write(t, filepath.Join(dir, "deeper", "x", "ignored.jsonl"), asstA)

	agg := aggregateFiles(sessionFiles(dir))
	if agg.Sessions != 2 || agg.Messages != 4 {
		t.Fatalf("sessions=%d messages=%d", agg.Sessions, agg.Messages)
	}
	if agg.Totals.Input != 211 || agg.Totals.CacheRead != 2000 || agg.Totals.TotalTokens != 2337 {
		t.Fatalf("totals = %+v", agg.Totals)
	}
	if len(agg.ByModel) != 3 || agg.ByModel[0].Model != "opus" || agg.ByModel[0].Messages != 2 || agg.ByModel[0].Tokens.Cost != 3 {
		t.Fatalf("byModel = %+v", agg.ByModel)
	}
	if last := agg.ByModel[2]; last.Provider != "unknown" || last.Model != "unknown" {
		t.Fatalf("unknown model = %+v", last)
	}
}

func TestSessionsDir(t *testing.T) {
	cases := []struct {
		env  map[string]string
		want string
	}{
		{map[string]string{"PI_CODING_AGENT_SESSION_DIR": "/state/sessions", "PI_CODING_AGENT_DIR": "/cfg"}, "/state/sessions"},
		{map[string]string{"PI_CODING_AGENT_DIR": "/cfg"}, "/cfg/sessions"},
		{map[string]string{"HOME": "/home/u"}, "/home/u/.pi/agent/sessions"},
	}
	for _, c := range cases {
		if got := sessionsDir(func(k string) string { return c.env[k] }); got != c.want {
			t.Errorf("sessionsDir(%v) = %q, want %q", c.env, got, c.want)
		}
	}
}

func TestFormatCost(t *testing.T) {
	cases := map[float64]string{0: "$0.00", 0.004: "<$0.01", 0.01: "$0.01", 12.345: "$12.35", 999.99: "$999.99", 1000: "$1.0K", 12345: "$12.3K"}
	for in, want := range cases {
		if got := formatCost(in); got != want {
			t.Errorf("formatCost(%v) = %q, want %q", in, got, want)
		}
	}
}

func TestFormatInt(t *testing.T) {
	cases := map[float64]string{0: "0", 999: "999", 1000: "1,000", 1234567: "1,234,567", -1234: "-1,234"}
	for in, want := range cases {
		if got := formatInt(in); got != want {
			t.Errorf("formatInt(%v) = %q, want %q", in, got, want)
		}
	}
}

func TestReport(t *testing.T) {
	dir := t.TempDir()
	write(t, filepath.Join(dir, "a.jsonl"), asstA, asstB)
	got := report(aggregateFiles(sessionFiles(dir)))
	want := strings.Join([]string{
		"Token Usage: 1 sessions, 2 messages",
		"  Input: 110 · Output: 55",
		"  Cache Read: 1,000 · Cache Write: 10",
		"  Total: 1,175 tokens · $1.50",
		"  anthropic/opus: $1.50 (1 msgs)",
		"  openai/gpt: <$0.01 (1 msgs)",
	}, "\n")
	if got != want {
		t.Fatalf("report =\n%s\nwant\n%s", got, want)
	}
}

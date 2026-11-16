package main

import (
	"regexp"
	"strings"
	"testing"

	"github.com/MichaelKinsy/PiG/extensions/sdk/tui"
)

func intp(n int) *int { return &n }

var sample = stats{
	Branch:        "main",
	SessionName:   "Fix login bug",
	ModelID:       "gpt-5.4",
	ThinkingLevel: "medium",
	Used:          intp(32000),
	Total:         128000,
	QuotaStatus:   "\uf017 28% ⟳2h14m │ \uf073 16%",
}

var sgr = regexp.MustCompile(`\x1b\[[0-9;]*m`)

func plain(s string) string { return sgr.ReplaceAllString(s, "") }

func TestFusedTabsAndCompactUsage(t *testing.T) {
	lines := renderLines(sample, 150)
	text := plain(strings.Join(lines, "\n"))
	if len(lines) != 1 {
		t.Fatalf("lines = %d", len(lines))
	}
	for _, want := range []string{"\ue0b6 \uf126  main \ue0b4", "\ue0b6 \uf30d  Fix login bug \ue0b4", "\uf0e4 ▓▓░░░░░░░░ 32k/128k", "\uf017 28% ⟳2h14m │ \uf073 16%", "\U000f06a9 gpt-5.4 ·medium"} {
		if !strings.Contains(text, want) {
			t.Errorf("missing %q in %q", want, text)
		}
	}
	if regexp.MustCompile(`working|idle|↑|↓|\$`).MatchString(text) {
		t.Errorf("unexpected token in %q", text)
	}
	for _, want := range []string{"\x1b[48;2;180;190;254m", "\x1b[48;2;49;50;68m"} {
		if !strings.Contains(lines[0], want) {
			t.Errorf("missing colour %q", want)
		}
	}
}

func TestRightAlignsAgainstEdge(t *testing.T) {
	line := renderLines(sample, 150)[0]
	if w := tui.VisibleWidth(line); w != 150 {
		t.Fatalf("width = %d", w)
	}
	p := plain(line)
	if !strings.HasSuffix(p, "gpt-5.4 ·medium") || !strings.HasPrefix(p, "\ue0b6 \uf126 ") {
		t.Fatalf("line = %q", p)
	}
}

func TestLongNamesNotTruncated(t *testing.T) {
	d := sample
	d.SessionName = "Improve footer names without shortening their useful context"
	d.Branch = "feat/a-branch-name-longer-than-twenty-four-columns"
	text := plain(strings.Join(renderLines(d, 240), "\n"))
	if !strings.Contains(text, d.SessionName) || !strings.Contains(text, d.Branch) || strings.ContainsAny(text, "…") || strings.Contains(text, "...") {
		t.Fatalf("text = %q", text)
	}
}

func TestNameAboveStatsWhenNarrow(t *testing.T) {
	d := sample
	d.SessionName = "Investigate a long session title without losing any of its words"
	lines := renderLines(d, 50)
	text := plain(strings.Join(lines, "\n"))
	if len(lines) < 2 {
		t.Fatalf("lines = %d", len(lines))
	}
	for _, w := range strings.Fields(d.SessionName) {
		if !strings.Contains(text, w) {
			t.Errorf("missing word %q", w)
		}
	}
	if !strings.Contains(text, "gpt-5.4") || !strings.Contains(text, "28%") || strings.Contains(text, "…") {
		t.Fatalf("text = %q", text)
	}
	for _, l := range lines {
		if tui.VisibleWidth(l) > 50 {
			t.Fatalf("line too wide: %q", plain(l))
		}
	}
}

func TestWrapsUnicodeWithinColumns(t *testing.T) {
	strip := strings.NewReplacer("\ue0b6", "", "\ue0b4", "", "\uf30d", "", "\uf126", "", " ", "", "\n", "", "\t", "")
	for _, name := range []string{strings.Repeat("修复登录", 30), strings.Repeat("a", 160), strings.Repeat("👩‍💻", 20)} {
		for _, width := range []int{0, 1, 5, 10, 30, 80, 120} {
			d := sample
			d.SessionName = name
			lines := renderLines(d, width)
			for _, l := range lines {
				if tui.VisibleWidth(l) > width {
					t.Fatalf("width %d: line %q too wide", width, plain(l))
				}
			}
			joined := plain(strings.Join(lines, ""))
			if strings.Contains(joined, "…") {
				t.Fatalf("ellipsis at width %d", width)
			}
			if width >= 30 && !strings.Contains(strip.Replace(joined), name) {
				t.Fatalf("width %d lost name %q", width, name)
			}
		}
	}
}

func TestUnsetValuesAndControlChars(t *testing.T) {
	d := sample
	d.Branch, d.SessionName, d.QuotaStatus, d.ThinkingLevel, d.Used = "", "", "", "off", nil
	text := plain(strings.Join(renderLines(d, 50), "\n"))
	if !strings.Contains(text, "--/128k") || !strings.Contains(text, "gpt-5.4") || regexp.MustCompile("undefined|off|\uf126|\uf30d").MatchString(text) || strings.HasPrefix(text, "\ue0b6") {
		t.Fatalf("text = %q", text)
	}
	cases := map[string]stats{"200k/128k": {ModelID: "m", Used: intp(200000), Total: 128000}, "0k/128k": {ModelID: "m", Used: intp(0), Total: 128000}}
	for want, d := range cases {
		if got := plain(strings.Join(renderLines(d, 150), "")); !strings.Contains(got, want) {
			t.Errorf("want %q in %q", want, got)
		}
	}
	d = sample
	d.SessionName = "hello\x1b\nworld"
	if got := plain(strings.Join(renderLines(d, 150), "")); !strings.Contains(got, "hello world") {
		t.Fatalf("got %q", got)
	}
}

func TestContextColours(t *testing.T) {
	cases := []struct {
		used  int
		color string
	}{{0, "green"}, {51200, "yellow"}, {89600, "peach"}, {115200, "red"}}
	for _, c := range cases {
		line := renderLines(stats{ModelID: "m", Used: intp(c.used), Total: 128000}, 150)[0]
		if !strings.Contains(line, "\x1b[38;2;"+mocha[c.color]+"m") {
			t.Errorf("used %d: want %s", c.used, c.color)
		}
	}
}

func TestZeroWidth(t *testing.T) {
	if lines := renderLines(sample, 0); lines != nil {
		t.Fatalf("lines = %v", lines)
	}
}

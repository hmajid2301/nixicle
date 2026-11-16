package main

import (
	"fmt"
	"math"
	"regexp"
	"strings"

	"github.com/MichaelKinsy/PiG/extensions/sdk/tui"
)

var mocha = map[string]string{
	"lavender": "180;190;254",
	"green":    "166;227;161",
	"yellow":   "249;226;175",
	"peach":    "250;179;135",
	"red":      "243;139;168",
	"sky":      "137;220;235",
	"text":     "205;214;244",
	"overlay":  "88;91;112",
	"surface":  "49;50;68",
	"crust":    "17;17;27",
}

type stats struct {
	Branch        string
	SessionName   string
	ModelID       string
	ThinkingLevel string
	Used          *int
	Total         int
	QuotaStatus   string
}

func fg(color, text string) string {
	return "\x1b[38;2;" + mocha[color] + "m" + text + "\x1b[0m"
}

var (
	controlChars = regexp.MustCompile(`[\x00-\x1f\x7f-\x9f]`)
	spaces       = regexp.MustCompile(`\s+`)
)

func clean(text string) string {
	return strings.TrimSpace(spaces.ReplaceAllString(controlChars.ReplaceAllString(text, " "), " "))
}

func tab(icon, text string) string {
	return fg("lavender", "\ue0b6") +
		"\x1b[48;2;" + mocha["lavender"] + "m\x1b[38;2;" + mocha["crust"] + "m\x1b[1m " + icon + " \x1b[0m" +
		"\x1b[48;2;" + mocha["surface"] + "m\x1b[38;2;" + mocha["text"] + "m " + text + " \x1b[0m" +
		fg("surface", "\ue0b4")
}

var separator = fg("overlay", " │ ")

func fmtK(n int) string {
	return fmt.Sprintf("%dk", int(math.Floor(float64(n)/1000+0.5)))
}

func wrap(text string, width int) []string {
	var out []string
	for _, line := range tui.WrapTextWithAnsi(text, width) {
		out = append(out, tui.TruncateToWidth(line, width, "", false))
	}
	return out
}

func renderLines(d stats, width int) []string {
	if width <= 0 {
		return nil
	}
	color, filled, usedLabel := "sky", 0, "--"
	if d.Used != nil {
		pct := 0.0
		if d.Total > 0 {
			pct = float64(*d.Used) / float64(d.Total) * 100
		}
		pct = math.Max(0, math.Min(100, pct))
		switch {
		case pct >= 90:
			color = "red"
		case pct >= 70:
			color = "peach"
		case pct >= 40:
			color = "yellow"
		default:
			color = "green"
		}
		filled = int(math.Floor(pct / 10))
		usedLabel = fmtK(*d.Used)
	}
	bar := fg(color, strings.Repeat("▓", filled)) + fg("overlay", strings.Repeat("░", 10-filled))
	context := fg(color, "\uf0e4") + " " + bar + " " + fg(color, usedLabel+"/"+fmtK(d.Total))
	thinking := ""
	if d.ThinkingLevel != "" && d.ThinkingLevel != "off" {
		thinking = " ·" + clean(d.ThinkingLevel)
	}
	model := fg("lavender", "󰚩 "+clean(d.ModelID)+thinking)
	parts := []string{context}
	if d.QuotaStatus != "" {
		parts = append(parts, d.QuotaStatus)
	}
	parts = append(parts, model)
	right := strings.Join(parts, separator)

	type name struct{ icon, text string }
	var names []name
	for _, n := range []name{{"\uf126", clean(d.Branch)}, {"\uf30d", clean(d.SessionName)}} {
		if n.text != "" {
			names = append(names, n)
		}
	}
	var tabs []string
	for _, n := range names {
		tabs = append(tabs, tab(n.icon, n.text))
	}
	left := strings.Join(tabs, " ")
	if gap := width - tui.VisibleWidth(left) - tui.VisibleWidth(right); gap >= 1 {
		if left == "" {
			return []string{right}
		}
		return []string{left + strings.Repeat(" ", gap) + right}
	}

	var lines []string
	if left != "" && tui.VisibleWidth(left) <= width {
		lines = append(lines, left)
	} else if len(names) > 0 {
		chosen := names[0]
		for _, n := range names {
			if n.icon == "\uf30d" {
				chosen = n
				break
			}
		}
		if body := width - tui.VisibleWidth(tab(chosen.icon, "")); body > 0 {
			for _, part := range wrap(chosen.text, body) {
				lines = append(lines, tab(chosen.icon, part))
			}
		} else {
			lines = append(lines, wrap(chosen.text, width)...)
		}
	}
	line := ""
	for _, part := range parts {
		next := part
		if line != "" {
			next = line + separator + part
		}
		if tui.VisibleWidth(next) <= width {
			line = next
			continue
		}
		if line != "" {
			lines = append(lines, line)
		}
		wrapped := wrap(part, width)
		if len(wrapped) == 0 {
			line = ""
			continue
		}
		lines = append(lines, wrapped[:len(wrapped)-1]...)
		line = wrapped[len(wrapped)-1]
	}
	if line != "" {
		lines = append(lines, line)
	}
	return lines
}

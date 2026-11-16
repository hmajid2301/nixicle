package main

import (
	"regexp"
	"strconv"
	"strings"
	"unicode/utf16"
)

type todo struct {
	Step      int    `json:"step"`
	Text      string `json:"text"`
	Completed bool   `json:"completed"`
}

var (
	boldOrItalic = regexp.MustCompile(`\*{1,2}([^*]+)\*{1,2}`)
	inlineCode   = regexp.MustCompile("`([^`]+)`")
	verbPrefix   = regexp.MustCompile(`(?i)^(Use|Run|Execute|Create|Write|Read|Check|Verify|Update|Modify|Add|Remove|Delete|Install)\s+(the\s+)?`)
	listPrefix   = regexp.MustCompile(`^(?:\s*[-*+]\s+|\s*\d+[.)]\s+)`)
	whitespace   = regexp.MustCompile(`\s+`)
	planHeader   = regexp.MustCompile(`(?i)\*{0,2}Plan:\*{0,2}[ \t\r\f\v]*\n`)
	stepStart    = regexp.MustCompile(`(?m)^\s*(\d+)[.)]\s+`)
	bulletLine   = regexp.MustCompile(`^\s*[-*]\s+`)
	trailingStar = regexp.MustCompile(`\*{1,2}$`)
	doneTag      = regexp.MustCompile(`(?i)\[DONE:(\d+)\]`)
)

func jsSlice(s string, n int) string {
	u := utf16.Encode([]rune(s))
	if len(u) <= n {
		return s
	}
	return string(utf16.Decode(u[:n]))
}

func jsLen(s string) int { return len(utf16.Encode([]rune(s))) }

func cleanStepText(text string) string {
	c := boldOrItalic.ReplaceAllString(text, "$1")
	c = inlineCode.ReplaceAllString(c, "$1")
	c = verbPrefix.ReplaceAllString(c, "")
	c = listPrefix.ReplaceAllString(c, "")
	c = strings.TrimSpace(whitespace.ReplaceAllString(c, " "))
	if c != "" {
		r := []rune(c)
		c = strings.ToUpper(string(r[0])) + string(r[1:])
	}
	if jsLen(c) > 50 {
		t := jsSlice(c, 47)
		if i := strings.LastIndex(t, " "); i > 0 {
			t = t[:i]
		}
		c = t + "..."
	}
	return c
}

func extractTodos(message string) []todo {
	loc := planHeader.FindStringIndex(message)
	if loc == nil {
		return nil
	}
	section := message[loc[1]:]
	starts := stepStart.FindAllStringSubmatchIndex(section, -1)
	var items []todo
	for i, m := range starts {
		end := len(section)
		if i+1 < len(starts) {
			end = starts[i+1][0]
		}
		line, _, _ := strings.Cut(section[m[1]:end], "\n")
		var text string
		if strings.TrimSpace(line) != "" && !bulletLine.MatchString(line) {
			text = strings.TrimSpace(trailingStar.ReplaceAllString(strings.TrimSpace(line), ""))
		}
		if text == "" || jsLen(text) <= 5 || strings.HasPrefix(text, "`") || strings.HasPrefix(text, "/") || strings.HasPrefix(text, "-") {
			continue
		}
		if cleaned := cleanStepText(text); jsLen(cleaned) > 3 {
			items = append(items, todo{Step: len(items) + 1, Text: cleaned})
		}
	}
	return items
}

func markCompleted(text string, items []todo) []todo {
	done := map[int]bool{}
	for _, m := range doneTag.FindAllStringSubmatch(text, -1) {
		if n, err := strconv.Atoi(m[1]); err == nil {
			done[n] = true
		}
	}
	out := make([]todo, len(items))
	for i, it := range items {
		it.Completed = it.Completed || done[it.Step]
		out[i] = it
	}
	return out
}

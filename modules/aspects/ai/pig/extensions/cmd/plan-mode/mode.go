package main

import (
	"encoding/json"
	"fmt"
	"strings"
)

var (
	planTools   = []string{"read", "bash", "grep", "find", "ls", "ask_user_question"}
	normalTools = []string{"read", "bash", "edit", "write", "grep", "find", "ls", "ask_user_question"}
)

func planContext() string {
	return `[PLAN MODE ACTIVE]
You are in plan mode - a read-only exploration mode for safe code analysis.

Restrictions:
- You can only use: read, bash, grep, find, ls, ask_user_question
- You CANNOT use: edit, write (file modifications are disabled)
- Bash is restricted to an allowlist of read-only commands

Ask clarifying questions using the ask_user_question tool.
Use brave-search skill via bash for web research.

Create a detailed numbered plan under a "Plan:" header:

Plan:
1. First step description
2. Second step description
...

Do NOT attempt to make changes - just describe what you would do.`
}

func executionContext(items []todo) string {
	var remaining []string
	for _, t := range items {
		if !t.Completed {
			remaining = append(remaining, fmt.Sprintf("%d. %s", t.Step, t.Text))
		}
	}
	return "[EXECUTING PLAN - Full tool access enabled]\n\nRemaining steps:\n" + strings.Join(remaining, "\n") +
		"\n\nExecute each step in order.\nAfter completing a step, include a [DONE:n] tag in your response."
}

func renderTodoWidget(items []todo, th interface {
	Fg(color, text string) string
	Strikethrough(text string) string
}) []string {
	lines := make([]string, len(items))
	for i, t := range items {
		if t.Completed {
			lines[i] = th.Fg("success", "☑ ") + th.Fg("muted", th.Strikethrough(t.Text))
		} else {
			lines[i] = th.Fg("muted", "☐ ") + t.Text
		}
	}
	return lines
}

type message struct {
	Role       string          `json:"role"`
	CustomType string          `json:"customType"`
	Content    json.RawMessage `json:"content"`
}

type contentBlock struct {
	Type string `json:"type"`
	Text string `json:"text"`
}

func blocks(raw json.RawMessage) ([]contentBlock, string, bool) {
	var s string
	if json.Unmarshal(raw, &s) == nil {
		return nil, s, true
	}
	var b []contentBlock
	if json.Unmarshal(raw, &b) == nil {
		return b, "", false
	}
	return nil, "", false
}

func assistantText(raw json.RawMessage) (string, bool) {
	var m message
	if json.Unmarshal(raw, &m) != nil || m.Role != "assistant" {
		return "", false
	}
	b, _, isString := blocks(m.Content)
	if isString || b == nil {
		return "", false
	}
	var parts []string
	for _, c := range b {
		if c.Type == "text" {
			parts = append(parts, c.Text)
		}
	}
	return strings.Join(parts, "\n"), true
}

func keepWhenNotPlanning(raw any) bool {
	data, _ := json.Marshal(raw)
	var m message
	if json.Unmarshal(data, &m) != nil {
		return true
	}
	if m.CustomType == "plan-mode-context" {
		return false
	}
	if m.Role != "user" {
		return true
	}
	b, s, isString := blocks(m.Content)
	if isString {
		return !strings.Contains(s, "[PLAN MODE ACTIVE]")
	}
	for _, c := range b {
		if c.Type == "text" && strings.Contains(c.Text, "[PLAN MODE ACTIVE]") {
			return false
		}
	}
	return true
}

type persisted struct {
	Enabled   *bool   `json:"enabled"`
	Todos     *[]todo `json:"todos"`
	Executing *bool   `json:"executing"`
}

type sessionEntry struct {
	Type       string          `json:"type"`
	CustomType string          `json:"customType"`
	Data       *persisted      `json:"data"`
	Message    json.RawMessage `json:"message"`
}

type state struct {
	Enabled   bool
	Executing bool
	Todos     []todo
}

func restore(initial state, raw []json.RawMessage) state {
	entries := make([]sessionEntry, len(raw))
	last := -1
	for i, r := range raw {
		_ = json.Unmarshal(r, &entries[i])
		if entries[i].Type == "custom" && entries[i].CustomType == "plan-mode" {
			last = i
		}
	}
	s := initial
	if last < 0 {
		return s
	}
	if d := entries[last].Data; d != nil {
		if d.Enabled != nil {
			s.Enabled = *d.Enabled
		}
		if d.Todos != nil {
			s.Todos = *d.Todos
		}
		if d.Executing != nil {
			s.Executing = *d.Executing
		}
	}
	if !s.Executing || len(s.Todos) == 0 {
		return s
	}
	execute := -1
	for i := len(entries) - 1; i >= 0; i-- {
		if entries[i].CustomType == "plan-mode-execute" {
			execute = i
			break
		}
	}
	var texts []string
	for _, e := range entries[execute+1:] {
		if e.Type != "message" {
			continue
		}
		if t, ok := assistantText(e.Message); ok {
			texts = append(texts, t)
		}
	}
	s.Todos = markCompleted(strings.Join(texts, "\n"), s.Todos)
	return s
}

func todoList(items []todo, check bool) string {
	lines := make([]string, len(items))
	for i, t := range items {
		mark := "☐"
		if check {
			mark = "○"
			if t.Completed {
				mark = "✓"
			}
		}
		lines[i] = fmt.Sprintf("%d. %s %s", i+1, mark, t.Text)
	}
	return strings.Join(lines, "\n")
}

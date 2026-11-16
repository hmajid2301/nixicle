package main

import (
	"encoding/json"
	"fmt"
	"strings"
	"unicode/utf8"
)

type task struct {
	Name   string `json:"name"`
	Status string `json:"status"`
}

type trackerDetails struct {
	Action       string `json:"action"`
	Tasks        []task `json:"tasks"`
	Error        string `json:"error,omitempty"`
	UpdatedIndex *int   `json:"updatedIndex,omitempty"`
}

type actionResult struct {
	Text         string
	Tasks        []task
	Error        string
	UpdatedIndex *int
}

func isStatus(s string) bool { return s == "pending" || s == "in_progress" || s == "complete" }

func clone(tasks []task) []task { return append([]task{}, tasks...) }

func handleInit(names []string) actionResult {
	if len(names) == 0 {
		return actionResult{Text: "Error: tasks array required for init", Tasks: []task{}, Error: "tasks required"}
	}
	tasks := make([]task, len(names))
	for i, n := range names {
		tasks[i] = task{Name: n, Status: "pending"}
	}
	return actionResult{Text: fmt.Sprintf("Plan initialized with %d tasks.\n%s", len(tasks), formatStatus(tasks)), Tasks: tasks}
}

func handleUpdate(tasks []task, index *int, status string) actionResult {
	if index == nil || status == "" {
		return actionResult{Text: "Error: index and status required for update", Tasks: clone(tasks), Error: "index and status required"}
	}
	if len(tasks) == 0 {
		return actionResult{Text: "Error: no plan active. Use init first.", Tasks: []task{}, Error: "no plan active"}
	}
	i := *index
	if i < 0 || i >= len(tasks) {
		return actionResult{Text: fmt.Sprintf("Error: index %d out of range (0-%d)", i, len(tasks)-1), Tasks: clone(tasks), Error: fmt.Sprintf("index %d out of range", i)}
	}
	updated := clone(tasks)
	updated[i].Status = status
	return actionResult{Text: fmt.Sprintf("Task %d %q → %s\n%s", i, updated[i].Name, status, formatStatus(updated)), Tasks: updated, UpdatedIndex: &i}
}

func counts(tasks []task) (complete, inProgress, pending int) {
	for _, t := range tasks {
		switch t.Status {
		case "complete":
			complete++
		case "in_progress":
			inProgress++
		case "pending":
			pending++
		}
	}
	return
}

func formatStatus(tasks []task) string {
	if len(tasks) == 0 {
		return "No plan active."
	}
	c, ip, p := counts(tasks)
	lines := []string{fmt.Sprintf("Plan: %d/%d complete (%d in progress, %d pending)", c, len(tasks), ip, p), ""}
	for i, t := range tasks {
		icon := "○"
		switch t.Status {
		case "complete":
			icon = "✓"
		case "in_progress":
			icon = "→"
		}
		lines = append(lines, fmt.Sprintf("  %s [%d] %s", icon, i, t.Name))
	}
	return strings.Join(lines, "\n")
}

var reviewGroups = []struct{ label, status, icon string }{
	{"IN PROGRESS", "in_progress", "→"},
	{"PENDING", "pending", "○"},
	{"COMPLETE", "complete", "✓"},
}

func handleReview(tasks []task) actionResult {
	if len(tasks) == 0 {
		return actionResult{Text: "No plan active.", Tasks: []task{}}
	}
	c, _, _ := counts(tasks)
	lines := []string{fmt.Sprintf("Plan Review: %d/%d complete", c, len(tasks))}
	for _, g := range reviewGroups {
		var group []string
		for i, t := range tasks {
			if t.Status == g.status {
				group = append(group, fmt.Sprintf("  %s [%d] %s", g.icon, i, t.Name))
			}
		}
		if len(group) > 0 {
			lines = append(lines, "", fmt.Sprintf("%s (%d):", g.label, len(group)))
			lines = append(lines, group...)
		}
	}
	return actionResult{Text: strings.Join(lines, "\n"), Tasks: clone(tasks)}
}

func handleClear(tasks []task) actionResult {
	if len(tasks) > 0 {
		return actionResult{Text: fmt.Sprintf("Plan cleared (%d tasks removed).", len(tasks)), Tasks: []task{}}
	}
	return actionResult{Text: "No plan was active.", Tasks: []task{}}
}

type theme interface {
	Fg(color, text string) string
	Bold(text string) string
}

func renderWidget(tasks []task, th theme, width int) []string {
	if len(tasks) == 0 {
		return nil
	}
	c, ip, p := counts(tasks)
	if c == len(tasks) {
		return nil
	}
	var bar strings.Builder
	for _, t := range tasks {
		switch t.Status {
		case "complete":
			bar.WriteString(th.Fg("success", "━"))
		case "in_progress":
			bar.WriteString(th.Fg("warning", "▸"))
		default:
			bar.WriteString(th.Fg("dim", "─"))
		}
	}
	lines := []string{fmt.Sprintf("%s [%s] %s  %s", th.Bold(th.Fg("accent", "Plan")), bar.String(), th.Fg("muted", fmt.Sprintf("%d/%d", c, len(tasks))), th.Fg("dim", fmt.Sprintf("→%d ○%d", ip, p)))}
	colours := map[string]string{"complete": "success", "in_progress": "warning", "pending": "dim"}
	maxName := max(10, width-12)
	for _, g := range reviewGroups {
		for i, t := range tasks {
			if t.Status != g.status {
				continue
			}
			name := t.Name
			if utf8.RuneCountInString(name) > maxName {
				name = string([]rune(name)[:maxName-1]) + "…"
			}
			lines = append(lines, fmt.Sprintf("  %s %s %s", th.Fg(colours[g.status], g.icon), th.Fg("muted", fmt.Sprintf("[%d]", i)), name))
		}
	}
	return lines
}

type branchEntry struct {
	Type    string `json:"type"`
	Message *struct {
		Role     string          `json:"role"`
		ToolName string          `json:"toolName"`
		Details  json.RawMessage `json:"details"`
	} `json:"message"`
}

func reconstruct(entries []json.RawMessage) []task {
	tasks := []task{}
	for _, raw := range entries {
		var e branchEntry
		if json.Unmarshal(raw, &e) != nil || e.Type != "message" || e.Message == nil || e.Message.Role != "toolResult" || e.Message.ToolName != "plan_tracker" {
			continue
		}
		var d trackerDetails
		if json.Unmarshal(e.Message.Details, &d) != nil || d.Error != "" || d.Tasks == nil {
			continue
		}
		valid := true
		for _, t := range d.Tasks {
			if !isStatus(t.Status) {
				valid = false
				break
			}
		}
		if valid {
			tasks = clone(d.Tasks)
		}
	}
	return tasks
}

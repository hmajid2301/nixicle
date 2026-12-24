package main

import (
	"encoding/json"
	"fmt"
	"os"
	"strings"
	"sync"
	"sync/atomic"

	sdk "github.com/Pi-in-Go/PiG/extensions/sdk"
)

func safe(fn func()) {
	defer func() { _ = recover() }()
	fn()
}

func toRaw[T any](items []T) []json.RawMessage {
	out := make([]json.RawMessage, 0, len(items))
	for _, it := range items {
		b, err := json.Marshal(it)
		if err == nil {
			out = append(out, b)
		}
	}
	return out
}

type planMode struct {
	mu    sync.Mutex
	st    state
	tasks []task
}

func (p *planMode) snapshot() state {
	p.mu.Lock()
	defer p.mu.Unlock()
	return state{Enabled: p.st.Enabled, Executing: p.st.Executing, Todos: append([]todo{}, p.st.Todos...)}
}

func (p *planMode) set(fn func(s *state)) state {
	p.mu.Lock()
	fn(&p.st)
	s := state{Enabled: p.st.Enabled, Executing: p.st.Executing, Todos: append([]todo{}, p.st.Todos...)}
	p.mu.Unlock()
	return s
}

var cardsLive atomic.Bool

func todosEvent(s state) map[string]any {
	todos := s.Todos
	if todos == nil {
		todos = []todo{}
	}
	return map[string]any{"todos": todos, "executing": s.Executing}
}

func updateStatus(ctx sdk.Context, s state) {
	if cardsLive.Load() {
		safe(func() { _ = ctx.Events().Emit("plan-mode:todos", todosEvent(s)) })
	}
	safe(func() {
		if !ctx.HasUI() {
			return
		}
		th := ctx.UITheme()
		switch {
		case s.Executing && len(s.Todos) > 0:
			done := 0
			for _, t := range s.Todos {
				if t.Completed {
					done++
				}
			}
			ctx.SetStatus("plan-mode", th.Fg("accent", fmt.Sprintf("📋 %d/%d", done, len(s.Todos))))
		case s.Enabled:
			ctx.SetStatus("plan-mode", th.Fg("warning", "⏸ plan"))
		default:
			ctx.ClearStatus("plan-mode")
		}
		if s.Executing && len(s.Todos) > 0 {
			_ = ctx.SetWidget("plan-todos", renderTodoWidget(s.Todos, th))
		} else {
			_ = ctx.SetWidget("plan-todos", nil)
		}
	})
}

func persist(ctx sdk.Context, s state) {
	todos := s.Todos
	if todos == nil {
		todos = []todo{}
	}
	safe(func() {
		_ = ctx.AppendEntry("plan-mode", map[string]any{"enabled": s.Enabled, "todos": todos, "executing": s.Executing})
	})
}

func (p *planMode) toggle(ctx sdk.Context) {
	s := p.set(func(s *state) {
		s.Enabled = !s.Enabled
		s.Executing = false
		s.Todos = nil
	})
	if s.Enabled {
		ctx.SetActiveTools(planTools)
		ctx.Notify("Plan mode enabled. Tools: "+strings.Join(planTools, ", "), "info")
	} else {
		ctx.SetActiveTools(normalTools)
		ctx.Notify("Plan mode disabled. Full access restored.", "info")
	}
	updateStatus(ctx, s)
}

func (p *planMode) execute(ctx sdk.Context) {
	s := p.set(func(s *state) {
		s.Enabled = false
		s.Executing = len(s.Todos) > 0
	})
	ctx.SetActiveTools(normalTools)
	updateStatus(ctx, s)
	msg := "Execute the plan you just created."
	if len(s.Todos) > 0 {
		msg = "Execute the plan. Start with: " + s.Todos[0].Text
	}
	trigger := true
	_ = ctx.SendMessage("plan-mode-execute", msg, true, sdk.SendMessageOptions{TriggerTurn: &trigger})
}

func send(ctx sdk.Context, customType, content string) {
	no := false
	_ = ctx.SendMessage(customType, content, true, sdk.SendMessageOptions{TriggerTurn: &no})
}

func (p *planMode) agentEnd(ctx sdk.Context, data map[string]any) {
	s := p.snapshot()
	if s.Executing && len(s.Todos) > 0 {
		all := true
		for _, t := range s.Todos {
			all = all && t.Completed
		}
		if all {
			var done []string
			for _, t := range s.Todos {
				done = append(done, "~~"+t.Text+"~~")
			}
			send(ctx, "plan-complete", "**Plan Complete!** ✓\n\n"+strings.Join(done, "\n"))
			s = p.set(func(s *state) { s.Executing, s.Todos = false, nil })
			ctx.SetActiveTools(normalTools)
			updateStatus(ctx, s)
			persist(ctx, s)
		}
		return
	}
	if !s.Enabled {
		return
	}
	msgs, _ := data["messages"].([]any)
	for i := len(msgs) - 1; i >= 0; i-- {
		raw, _ := json.Marshal(msgs[i])
		if text, ok := assistantText(raw); ok {
			s = p.set(func(s *state) { s.Todos = extractTodos(text) })
			cardsLive.Store(true)
			updateStatus(ctx, s)
			break
		}
	}
	if len(s.Todos) > 0 {
		send(ctx, "plan-todo-list", fmt.Sprintf("**Plan Steps (%d):**\n\n%s", len(s.Todos), todoList(s.Todos, false)))
	}
	if !ctx.HasUI() {
		if len(s.Todos) == 0 {
			send(ctx, "plan-mode-warning", "Warning: no todo items were extracted from the plan. Proceeding with full access and without progress tracking.")
		}
		p.execute(ctx)
		return
	}
	execLabel := "Execute the plan"
	if len(s.Todos) > 0 {
		execLabel = "Execute the plan (track progress)"
	}
	choice, ok, _ := ctx.Select("Plan mode - what next?", []string{execLabel, "Stay in plan mode", "Refine the plan"})
	if !ok {
		return
	}
	switch choice {
	case execLabel:
		if len(s.Todos) > 0 {
			p.execute(ctx)
			return
		}
		confirm, ok, _ := ctx.Select("No todo items were extracted. Executing now will restore full access without progress tracking. Continue?", []string{"Continue", "Stay in plan mode"})
		if ok && confirm == "Continue" {
			p.execute(ctx)
		}
	case "Refine the plan":
		text, ok, _ := ctx.Editor("Refine the plan:", "")
		if s, _ := text.(string); ok && strings.TrimSpace(s) != "" {
			_ = ctx.SendUserMessage(strings.TrimSpace(s), "followUp")
		}
	}
}

func (p *planMode) turnEnd(ctx sdk.Context, data map[string]any) {
	s := p.snapshot()
	if !s.Executing || len(s.Todos) == 0 {
		return
	}
	raw, _ := json.Marshal(data["message"])
	text, ok := assistantText(raw)
	if !ok {
		return
	}
	next := markCompleted(text, s.Todos)
	changed := false
	for i := range next {
		changed = changed || next[i].Completed != s.Todos[i].Completed
	}
	s = p.set(func(st *state) { st.Todos = next })
	if changed {
		updateStatus(ctx, s)
	}
	persist(ctx, s)
}

func (p *planMode) sessionStart(ctx sdk.Context) {
	flag, _ := ctx.GetFlag("plan")
	entries, _ := ctx.GetEntries()
	s := p.set(func(s *state) {
		if flag == true {
			s.Enabled = true
		}
		*s = restore(*s, entries)
	})
	if s.Enabled {
		ctx.SetActiveTools(planTools)
	}
	updateStatus(ctx, s)
}

func (p *planMode) branchTasks(ctx sdk.Context) {
	safe(func() {
		branch, err := ctx.SessionManager().GetBranch(nil)
		if err != nil {
			return
		}
		tasks := reconstruct(toRaw(branch))
		p.mu.Lock()
		p.tasks = tasks
		p.mu.Unlock()
	})
}

func (p *planMode) trackerWidget(ctx sdk.Context) {
	p.mu.Lock()
	tasks := clone(p.tasks)
	p.mu.Unlock()
	safe(func() {
		if !ctx.HasUI() {
			return
		}
		lines := renderWidget(tasks, ctx.UITheme(), max(ctx.Width(), 1))
		if len(lines) == 0 {
			_ = ctx.SetWidget("plan_tracker", nil)
			return
		}
		_ = ctx.SetWidget("plan_tracker", lines)
	})
}

func (p *planMode) tracker(ctx sdk.Context, params map[string]any) (any, error) {
	action, _ := params["action"].(string)
	p.mu.Lock()
	tasks := clone(p.tasks)
	p.mu.Unlock()
	var r actionResult
	mutates := true
	switch action {
	case "init":
		var names []string
		list, _ := params["tasks"].([]any)
		for _, n := range list {
			if s, ok := n.(string); ok {
				names = append(names, s)
			}
		}
		r = handleInit(names)
	case "update":
		var idx *int
		if f, ok := params["index"].(float64); ok {
			i := int(f)
			idx = &i
		}
		status, _ := params["status"].(string)
		r = handleUpdate(tasks, idx, status)
	case "status":
		r, mutates = actionResult{Text: formatStatus(tasks), Tasks: clone(tasks)}, false
	case "review":
		r, mutates = handleReview(tasks), false
	case "clear":
		r = handleClear(tasks)
	default:
		return sdk.ToolResult{Content: "Unknown action: " + action, Details: trackerDetails{Action: "status", Tasks: tasks, Error: "unknown action"}}, nil
	}
	if r.Tasks == nil {
		r.Tasks = []task{}
	}
	if mutates {
		p.mu.Lock()
		p.tasks = clone(r.Tasks)
		p.mu.Unlock()
		p.trackerWidget(ctx)
	}
	return sdk.ToolResult{Content: r.Text, Details: trackerDetails{Action: action, Tasks: r.Tasks, Error: r.Error, UpdatedIndex: r.UpdatedIndex}}, nil
}

const trackerDescription = `Track implementation plan progress with a persistent TUI widget.

Actions:
- init: Set task list (pass tasks array of names)
- update: Change a task's status by index (0-based)
- status: Show current plan state
- review: Review todos grouped by status (in_progress → pending → complete)
- clear: Remove active plan

Note: task indices are 0-based.

The widget shows: Tasks: [━━▸──] (2/5) Task 3: Name

State persists across conversation branches via tool result details.`

func main() {
	ext := sdk.New("plan-mode")
	p := &planMode{}

	ext.Flag("plan", sdk.FlagOptions{Description: "Start in plan mode (read-only exploration)", Type: sdk.FlagBoolean, Default: false})

	ext.RegisterTool(sdk.ToolDefinition{
		Name: "plan_tracker", Label: "Plan Tracker", Description: trackerDescription,
		PromptSnippet: "Track plan progress with init/update/status/review/clear actions",
		PromptGuidelines: []string{
			"Use plan_tracker init with a task list before starting multi-step work.",
			"Use plan_tracker update to mark tasks in_progress or complete as you work.",
			"Use plan_tracker status or review to check remaining work.",
			"Use plan_tracker clear to dismiss the plan widget when done.",
		},
		Parameters: map[string]any{
			"type": "object",
			"properties": map[string]any{
				"action": map[string]any{"type": "string", "enum": []string{"init", "update", "status", "review", "clear"}, "description": "Action to perform"},
				"tasks":  map[string]any{"type": "array", "items": map[string]any{"type": "string"}, "description": "Task names (for init)"},
				"index":  map[string]any{"type": "integer", "minimum": 0, "description": "Task index, 0-based (for update)"},
				"status": map[string]any{"type": "string", "enum": []string{"pending", "in_progress", "complete"}, "description": "New status (for update)"},
			},
			"required": []string{"action"},
		},
		Execute: p.tracker,
	})

	ext.RegisterCommand("plan", sdk.CommandOptions{
		Description: "Toggle plan mode (read-only exploration)",
		Handler:     func(ctx sdk.Context, _ string) error { p.toggle(ctx); return nil },
	})
	ext.RegisterCommand("todos", sdk.CommandOptions{
		Description: "Show current plan todo list",
		Handler: func(ctx sdk.Context, _ string) error {
			s := p.snapshot()
			if len(s.Todos) == 0 {
				ctx.Notify("No todos. Create a plan first with /plan", "info")
				return nil
			}
			ctx.Notify("Plan Progress:\n"+todoList(s.Todos, true), "info")
			return nil
		},
	})
	ext.RegisterCommand("plan-status", sdk.CommandOptions{
		Description: "Show current plan tracker status",
		Handler: func(ctx sdk.Context, _ string) error {
			p.branchTasks(ctx)
			p.mu.Lock()
			tasks := clone(p.tasks)
			p.mu.Unlock()
			level := "warning"
			if len(tasks) > 0 {
				level = "info"
			}
			ctx.Notify(formatStatus(tasks), level)
			return nil
		},
	})
	ext.RegisterCommand("plan-review", sdk.CommandOptions{
		Description: "Review plan todos grouped by status",
		Handler: func(ctx sdk.Context, _ string) error {
			p.branchTasks(ctx)
			p.mu.Lock()
			tasks := clone(p.tasks)
			p.mu.Unlock()
			level := "warning"
			if len(tasks) > 0 {
				level = "info"
			}
			ctx.Notify(handleReview(tasks).Text, level)
			return nil
		},
	})
	ext.RegisterCommand("plan-clear", sdk.CommandOptions{
		Description: "Clear the active plan",
		Handler: func(ctx sdk.Context, _ string) error {
			p.branchTasks(ctx)
			p.mu.Lock()
			count := len(p.tasks)
			p.tasks = []task{}
			p.mu.Unlock()
			p.trackerWidget(ctx)
			if count > 0 {
				ctx.Notify(fmt.Sprintf("Plan cleared (%d tasks)", count), "success")
			} else {
				ctx.Notify("No plan was active", "warning")
			}
			return nil
		},
	})
	ext.Shortcut("ctrl+alt+p", "Toggle plan mode", func(ctx sdk.Context) error { p.toggle(ctx); return nil })

	ext.OnEvent(sdk.EventToolCall, func(_ sdk.Context, data map[string]any) (any, error) {
		if !p.snapshot().Enabled || data["toolName"] != "bash" {
			return nil, nil
		}
		input, _ := data["input"].(map[string]any)
		command, _ := input["command"].(string)
		if isSafeCommand(command) {
			return nil, nil
		}
		return map[string]any{"block": true, "reason": "Plan mode: command blocked (not allowlisted). Use /plan to disable plan mode first.\nCommand: " + command}, nil
	})
	ext.OnEvent(sdk.EventContext, func(_ sdk.Context, data map[string]any) (any, error) {
		if p.snapshot().Enabled {
			return nil, nil
		}
		msgs, _ := data["messages"].([]any)
		kept := make([]any, 0, len(msgs))
		for _, m := range msgs {
			if keepWhenNotPlanning(m) {
				kept = append(kept, m)
			}
		}
		return map[string]any{"messages": kept}, nil
	})
	ext.OnEvent(sdk.EventBeforeAgentStart, func(sdk.Context, map[string]any) (any, error) {
		s := p.snapshot()
		switch {
		case s.Enabled:
			return map[string]any{"message": map[string]any{"customType": "plan-mode-context", "content": planContext(), "display": false}}, nil
		case s.Executing && len(s.Todos) > 0:
			return map[string]any{"message": map[string]any{"customType": "plan-execution-context", "content": executionContext(s.Todos), "display": false}}, nil
		}
		return nil, nil
	})
	ext.OnEvent(sdk.EventTurnEnd, func(ctx sdk.Context, data map[string]any) (any, error) {
		p.turnEnd(ctx, data)
		return nil, nil
	})
	ext.OnEvent(sdk.EventAgentEnd, func(ctx sdk.Context, data map[string]any) (any, error) {
		p.agentEnd(ctx, data)
		return nil, nil
	})
	ext.OnSessionStart(func(ctx sdk.Context, _ map[string]any) (any, error) {
		p.sessionStart(ctx)
		p.branchTasks(ctx)
		p.trackerWidget(ctx)
		return nil, nil
	})
	ext.OnEvent(sdk.EventSessionTree, func(ctx sdk.Context, _ map[string]any) (any, error) {
		p.branchTasks(ctx)
		p.trackerWidget(ctx)
		return nil, nil
	})
	if err := ext.Run(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

package main

import (
	"context"
	"fmt"
	"os"
	"sync"
	"time"

	sdk "github.com/MichaelKinsy/PiG/extensions/sdk"
)

func main() {
	ext := sdk.New("nvim-edit")
	var mu sync.Mutex
	var notifyCtx *sdk.Context
	notify := func(message, level string) {
		mu.Lock()
		ctx := notifyCtx
		mu.Unlock()
		if ctx == nil {
			return
		}
		defer func() { _ = recover() }()
		ctx.Notify(message, level)
	}
	s := newServer(os.TempDir(), os.Getuid(), os.Getpid(), notify)

	ext.RegisterTool(sdk.ToolDefinition{
		Name:        "nvim_edit",
		Label:       "Nvim Edit",
		Description: "Send a line-oriented edit request to Neovim for review, approval, rejection, or manual adjustment.",
		Parameters: map[string]any{
			"type": "object",
			"properties": map[string]any{
				"file":       map[string]any{"type": "string", "description": "File path to edit"},
				"line":       map[string]any{"type": "number", "description": "Line number (1-indexed)"},
				"content":    map[string]any{"type": "string", "description": "Replacement/inserted content. Ignored for delete."},
				"changeType": map[string]any{"anyOf": []any{map[string]any{"const": "replace", "type": "string"}, map[string]any{"const": "insert", "type": "string"}, map[string]any{"const": "delete", "type": "string"}}, "description": "Type of line-oriented change"},
				"comment":    map[string]any{"type": "string", "description": "Optional comment explaining the requested change"},
			},
			"required": []string{"file", "line", "content", "changeType"},
		},
		Execute: func(ctx sdk.Context, params map[string]any) (any, error) {
			signal := ctx.Signal()
			if signal == nil {
				signal = context.Background()
			}
			r := s.edit(signal, params)
			return sdk.ToolResult{Content: r.Text, Details: r.Details}, nil
		},
	})
	ext.OnSessionStart(func(ctx sdk.Context, _ map[string]any) (any, error) {
		mu.Lock()
		notifyCtx = &ctx
		mu.Unlock()
		if err := s.start(ctx.Cwd(), os.Getpid(), time.Now()); err != nil {
			notify(fmt.Sprintf("nvim-edit: Failed to start server: %v", err), "error")
		}
		return nil, nil
	})
	ext.OnSessionShutdown(func(sdk.Context, map[string]any) (any, error) {
		mu.Lock()
		notifyCtx = nil
		mu.Unlock()
		s.stop()
		return nil, nil
	})
	if err := ext.Run(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

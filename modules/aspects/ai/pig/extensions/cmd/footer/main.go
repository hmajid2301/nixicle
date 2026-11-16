package main

import (
	"fmt"
	"os"
	"sync"

	sdk "github.com/MichaelKinsy/PiG/extensions/sdk"
)

type statusline struct {
	mu      sync.Mutex
	enabled bool
}

func currentStats(ctx sdk.Context) stats {
	d := stats{Total: 128000, ModelID: ctx.Model()}
	if d.ModelID == "" {
		d.ModelID = "no-model"
	}
	if usage, err := ctx.GetContextUsage(); err == nil && usage != nil {
		d.Used = usage.Tokens
		if usage.ContextWindow > 0 {
			d.Total = usage.ContextWindow
		}
	}
	if name, err := ctx.GetSessionName(); err == nil && name != nil {
		d.SessionName = *name
	}
	d.ThinkingLevel, _ = ctx.GetThinkingLevel()
	data := ctx.FooterData()
	d.Branch, _ = data.GitBranch()
	d.QuotaStatus = data.ExtensionStatuses()["provider-quota"]
	return d
}

func (s *statusline) install(ctx sdk.Context) {
	defer func() { _ = recover() }()
	_ = ctx.SetFooterRenderer(func(width int) []string {
		return renderLines(currentStats(ctx), width)
	})
}

func (s *statusline) refresh(ctx sdk.Context, _ map[string]any) (any, error) {
	s.mu.Lock()
	enabled := s.enabled
	s.mu.Unlock()
	if enabled && ctx.HasUI() {
		s.install(ctx)
	}
	return nil, nil
}

func main() {
	ext := sdk.New("footer")
	s := &statusline{}
	ext.RegisterCommand("statusline", sdk.CommandOptions{
		Description: "Toggle statusline footer bar",
		Handler: func(ctx sdk.Context, _ string) error {
			s.mu.Lock()
			s.enabled = !s.enabled
			enabled := s.enabled
			s.mu.Unlock()
			if enabled {
				s.install(ctx)
				ctx.Notify("Statusline enabled", "info")
			} else {
				_ = ctx.SetFooterRenderer(nil)
				ctx.Notify("Default footer restored", "info")
			}
			return nil
		},
	})
	ext.OnSessionStart(func(ctx sdk.Context, _ map[string]any) (any, error) {
		if !ctx.HasUI() {
			return nil, nil
		}
		s.mu.Lock()
		s.enabled = true
		s.mu.Unlock()
		s.install(ctx)
		return nil, nil
	})
	for _, event := range []string{sdk.EventTurnStart, sdk.EventTurnEnd, sdk.EventModelSelect, sdk.EventSessionInfoChanged} {
		ext.OnEvent(event, s.refresh)
	}
	if err := ext.Run(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

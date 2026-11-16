package main

import (
	"fmt"
	"os"
	"sync"
	"time"

	sdk "github.com/MichaelKinsy/PiG/extensions/sdk"
)

const statusID = "token-usage"

type tracker struct {
	mu       sync.Mutex
	ctx      *sdk.Context
	stop     chan struct{}
	inFlight sync.Mutex
}

func setStatus(ctx sdk.Context, text func() string) {
	defer func() { _ = recover() }()
	if !ctx.HasUI() {
		return
	}
	if text == nil {
		ctx.ClearStatus(statusID)
		return
	}
	ctx.SetStatus(statusID, text())
}

func (t *tracker) refresh(ctx sdk.Context) {
	if !t.inFlight.TryLock() {
		return
	}
	defer t.inFlight.Unlock()
	agg := aggregateFiles(sessionFiles(sessionsDir(os.Getenv)))
	setStatus(ctx, func() string {
		theme := ctx.UITheme()
		return theme.Fg("dim", "spend:") + theme.Fg("accent", formatCost(agg.Totals.Cost))
	})
}

func (t *tracker) start(ctx sdk.Context) {
	t.mu.Lock()
	if t.stop != nil {
		close(t.stop)
	}
	t.ctx, t.stop = &ctx, make(chan struct{})
	stop := t.stop
	t.mu.Unlock()
	go func() {
		ticker := time.NewTicker(time.Minute)
		defer ticker.Stop()
		for {
			select {
			case <-stop:
				return
			case <-ticker.C:
				t.mu.Lock()
				current := t.ctx
				t.mu.Unlock()
				if current != nil {
					t.refresh(*current)
				}
			}
		}
	}()
	go t.refresh(ctx)
}

func (t *tracker) shutdown(ctx sdk.Context) {
	t.mu.Lock()
	if t.stop != nil {
		close(t.stop)
	}
	t.ctx, t.stop = nil, nil
	t.mu.Unlock()
	setStatus(ctx, nil)
}

func main() {
	ext := sdk.New("tokens")
	t := &tracker{}
	ext.RegisterCommand("tokens", sdk.CommandOptions{
		Description: "Display token usage and cost across all sessions",
		Handler: func(ctx sdk.Context, _ string) error {
			ctx.Notify(report(aggregateFiles(sessionFiles(sessionsDir(os.Getenv)))), "info")
			return nil
		},
	})
	ext.OnSessionStart(func(ctx sdk.Context, _ map[string]any) (any, error) {
		t.start(ctx)
		return nil, nil
	})
	ext.OnEvent(sdk.EventTurnEnd, func(ctx sdk.Context, _ map[string]any) (any, error) {
		t.mu.Lock()
		t.ctx = &ctx
		t.mu.Unlock()
		go t.refresh(ctx)
		return nil, nil
	})
	ext.OnSessionShutdown(func(ctx sdk.Context, _ map[string]any) (any, error) {
		t.shutdown(ctx)
		return nil, nil
	})
	if err := ext.Run(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

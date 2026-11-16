package main

import (
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"sync"
	"time"

	sdk "github.com/MichaelKinsy/PiG/extensions/sdk"
)

const statusID = "provider-quota"

type piUI struct{ ctx sdk.Context }

func safe(fn func()) {
	defer func() { _ = recover() }()
	fn()
}

func (p piUI) Provider() (provider string) {
	safe(func() { provider = p.ctx.ModelProvider() })
	return
}

func (p piUI) HasUI() (ok bool) {
	safe(func() { ok = p.ctx.HasUI() })
	return
}

func (p piUI) Fg(color, text string) (out string) {
	out = text
	safe(func() { out = p.ctx.UITheme().Fg(color, text) })
	return
}

func (p piUI) SetStatus(text string)        { safe(func() { p.ctx.SetStatus(statusID, text) }) }
func (p piUI) ClearStatus()                 { safe(func() { p.ctx.ClearStatus(statusID) }) }
func (p piUI) Notify(message, level string) { safe(func() { p.ctx.Notify(message, level) }) }
func agentDir() string {
	if dir := os.Getenv("PI_CODING_AGENT_DIR"); dir != "" {
		return dir
	}
	home, _ := os.UserHomeDir()
	return filepath.Join(home, ".pi", "agent")
}

type poller struct {
	mu   sync.Mutex
	stop chan struct{}
}

func (p *poller) start(t *tracker) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.stop != nil {
		return
	}
	p.stop = make(chan struct{})
	stop := p.stop
	go func() {
		ticker := time.NewTicker(time.Minute)
		defer ticker.Stop()
		for {
			select {
			case <-stop:
				return
			case <-ticker.C:
				if u := t.currentUI(); u != nil {
					t.refresh(u, false)
				}
			}
		}
	}()
}

func (p *poller) halt() {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.stop != nil {
		close(p.stop)
		p.stop = nil
	}
}

func main() {
	ext := sdk.New("quotas")
	f := fetcher{client: &http.Client{}, authDir: agentDir(), codex: codexUsageURL, zen: defaultZenURL}
	t := newTracker(f.fetch, time.Now)
	p := &poller{}

	ext.RegisterCommand("quotas", sdk.CommandOptions{
		Description: "Display remaining usage/quota for the active provider",
		Handler: func(ctx sdk.Context, _ string) error {
			u := piUI{ctx}
			provider := quotaProvider(u.Provider())
			if provider == "" {
				if u.HasUI() {
					name := u.Provider()
					if name == "" {
						name = "unknown"
					}
					u.Notify(fmt.Sprintf("No quota source for provider %q", name), "info")
				}
				return nil
			}
			us, err := t.usage(provider)
			if !u.HasUI() {
				return nil
			}
			if err != nil {
				u.Notify(fmt.Sprintf("%s usage: %s", providerLabels[provider], err), "warning")
				return nil
			}
			u.Notify(report(us, time.Now()), "info")
			return nil
		},
	})
	activate := func(force bool) sdk.EventFunc {
		return func(ctx sdk.Context, _ map[string]any) (any, error) {
			u := piUI{ctx}
			if !t.activate(u) {
				p.halt()
				return nil, nil
			}
			p.start(t)
			go t.refresh(u, force)
			return nil, nil
		}
	}
	ext.OnSessionStart(activate(false))
	ext.OnEvent(sdk.EventModelSelect, activate(true))
	ext.OnEvent(sdk.EventTurnStart, func(ctx sdk.Context, _ map[string]any) (any, error) {
		t.turnStart(piUI{ctx})
		return nil, nil
	})
	ext.OnEvent(sdk.EventTurnEnd, func(ctx sdk.Context, _ map[string]any) (any, error) {
		u := piUI{ctx}
		if t.turnEnd(u) {
			go t.refresh(u, false)
		}
		return nil, nil
	})
	ext.OnSessionShutdown(func(ctx sdk.Context, _ map[string]any) (any, error) {
		p.halt()
		t.shutdown(piUI{ctx})
		return nil, nil
	})
	if err := ext.Run(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

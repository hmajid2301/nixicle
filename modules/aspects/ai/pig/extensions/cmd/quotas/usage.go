package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

const (
	warnPercent      = 80
	errorPercent     = 90
	defaultZenURL    = "https://opencode.ai/zen/go/v1/usage"
	codexUsageURL    = "https://chatgpt.com/backend-api/wham/usage"
	fetchTimeout     = 15 * time.Second
	providerCodex    = "openai-codex"
	providerZen      = "opencode-go"
	day              = 24 * 60 * 60
	fiveHours        = 5 * 60 * 60
	week             = 7 * day
	month            = 30 * day
	iconPrimary      = "\uf017"
	iconLongerWindow = "\uf073"
)

var providerLabels = map[string]string{providerCodex: "codex", providerZen: "zen"}

type window struct {
	Label         string
	UsedPercent   float64
	ResetsAt      time.Time
	WindowSeconds int
	Limited       bool
}

type credits struct {
	Balance             float64
	ApproxLocalMessages float64
}

type usage struct {
	Provider        string
	Windows         []window
	Credits         *credits
	SpendCapReached bool
}

func quotaProvider(provider string) string {
	if provider == providerCodex || provider == providerZen {
		return provider
	}
	return ""
}

func clamp(v float64) float64 { return math.Max(0, math.Min(100, v)) }

func num(v any) (float64, bool) {
	switch n := v.(type) {
	case float64:
		return n, true
	case string:
		f, err := strconv.ParseFloat(strings.TrimSpace(n), 64)
		return f, err == nil
	case bool:
		if n {
			return 1, true
		}
		return 0, true
	}
	return 0, false
}

func parseDateish(v any) time.Time {
	switch d := v.(type) {
	case float64:
		ms := d
		if d <= 1e11 {
			ms = d * 1000
		}
		return time.UnixMilli(int64(ms))
	case string:
		for _, layout := range []string{time.RFC3339Nano, time.RFC3339, "2006-01-02T15:04:05.000Z", "2006-01-02"} {
			if t, err := time.Parse(layout, d); err == nil {
				return t
			}
		}
	}
	return time.UnixMilli(0)
}

func windowLabel(seconds int) string {
	switch {
	case seconds%day == 0:
		return fmt.Sprintf("%dd", seconds/day)
	case seconds%3600 == 0:
		return fmt.Sprintf("%dh", seconds/3600)
	case seconds%60 == 0:
		return fmt.Sprintf("%dm", seconds/60)
	}
	return fmt.Sprintf("%ds", seconds)
}

func usedPercent(limit map[string]any) float64 {
	for _, key := range []string{"percent_left", "remaining_percent"} {
		if v, ok := limit[key]; ok && v != nil {
			n, _ := num(v)
			return math.Max(0, 100-n)
		}
	}
	if v, ok := limit["used_percent"]; ok && v != nil {
		n, _ := num(v)
		return n
	}
	return 0
}

func firstMap(m map[string]any, keys ...string) map[string]any {
	for _, k := range keys {
		if v, ok := m[k].(map[string]any); ok {
			return v
		}
	}
	return nil
}

func firstSet(m map[string]any, keys ...string) any {
	for _, k := range keys {
		if v, ok := m[k]; ok && v != nil {
			return v
		}
	}
	return nil
}

func codexWindow(limit map[string]any, fallback int) window {
	seconds := fallback
	if n, ok := num(limit["limit_window_seconds"]); ok && n != 0 {
		seconds = int(n)
	}
	return window{
		Label:         windowLabel(seconds),
		UsedPercent:   usedPercent(limit),
		ResetsAt:      parseDateish(firstSet(limit, "reset_at", "reset_time_ms")),
		WindowSeconds: seconds,
	}
}

func parseCodexUsage(data map[string]any) usage {
	rate := firstMap(data, "rate_limit", "rate_limits")
	if rate == nil {
		rate = map[string]any{}
	}
	u := usage{Provider: providerCodex}
	if p := firstMap(rate, "primary_window", "primary", "five_hour_limit", "five_hour"); p != nil {
		u.Windows = append(u.Windows, codexWindow(p, fiveHours))
	}
	if s := firstMap(rate, "secondary_window", "secondary", "weekly_limit", "weekly"); s != nil {
		u.Windows = append(u.Windows, codexWindow(s, week))
	}
	if c, ok := data["credits"].(map[string]any); ok {
		if has, _ := c["has_credits"].(bool); has && c["balance"] != nil {
			balance, _ := num(c["balance"])
			approx, _ := num(c["approx_local_messages"])
			u.Credits = &credits{Balance: balance, ApproxLocalMessages: approx}
		}
	}
	if sc, ok := data["spend_control"].(map[string]any); ok {
		u.SpendCapReached, _ = sc["reached"].(bool)
	}
	return u
}

func parseZenUsage(data map[string]any) (usage, error) {
	raw, ok := data["usage"].(map[string]any)
	if !ok {
		return usage{}, errors.New("Zen usage response was not an object")
	}
	u := usage{Provider: providerZen}
	for _, def := range []struct {
		key, label string
		seconds    int
	}{{"rolling", "r", fiveHours}, {"weekly", "w", week}, {"monthly", "m", month}} {
		w, ok := raw[def.key].(map[string]any)
		if !ok {
			continue
		}
		status, _ := w["status"].(string)
		if status != "ok" && status != "rate-limited" {
			continue
		}
		pct, ok := num(w["percent"])
		if !ok || math.IsNaN(pct) {
			continue
		}
		u.Windows = append(u.Windows, window{
			Label: def.label, UsedPercent: clamp(pct), ResetsAt: parseDateish(w["resetsAt"]),
			WindowSeconds: def.seconds, Limited: status == "rate-limited",
		})
	}
	if len(u.Windows) == 0 {
		return usage{}, errors.New("Zen usage endpoint returned no displayable windows")
	}
	return u, nil
}

func severity(used float64) string {
	switch {
	case used >= errorPercent:
		return "error"
	case used >= warnPercent:
		return "warning"
	}
	return "success"
}

func formatFooter(fg func(color, text string) string, u usage, now time.Time) string {
	if len(u.Windows) == 0 {
		return ""
	}
	parts := make([]string, 0, len(u.Windows))
	for _, w := range u.Windows {
		primary := w.WindowSeconds < day
		monthly := w.WindowSeconds > week
		reset := ""
		if primary && w.ResetsAt.UnixMilli() > 0 {
			minutes := max(0, int(math.Floor(float64(w.ResetsAt.Sub(now).Milliseconds())/60000)))
			hours := ""
			if minutes/60 > 0 {
				hours = fmt.Sprintf("%dh", minutes/60)
			}
			reset = fmt.Sprintf(" ⟳%s%dm", hours, minutes%60)
		}
		icon, prefix, bang := iconLongerWindow, "", ""
		if primary {
			icon = iconPrimary
		}
		if monthly {
			prefix = "m"
		}
		if w.Limited {
			bang = "!"
		}
		text := fmt.Sprintf("%s %s%d%%%s%s", icon, prefix, int(math.Floor(clamp(w.UsedPercent)+0.5)), reset, bang)
		parts = append(parts, fg(severity(w.UsedPercent), text))
	}
	return strings.Join(parts, fg("dim", " │ "))
}

func timeRemaining(at, now time.Time) string {
	ms := at.Sub(now).Milliseconds()
	if ms <= 0 {
		return "now"
	}
	totalMins := int(math.Ceil(float64(ms) / 60000))
	totalHours := totalMins / 60
	days, hours := totalHours/24, totalHours%24
	switch {
	case days >= 1:
		return fmt.Sprintf("%dd%dh", days, hours)
	case hours >= 1:
		return fmt.Sprintf("%dh", hours)
	}
	return fmt.Sprintf("%dm", totalMins)
}

func roundPct(v float64) int { return int(math.Floor(v + 0.5)) }

func warning(u usage, now time.Time) (string, string) {
	var lines []string
	level := "warning"
	for _, w := range u.Windows {
		if w.UsedPercent < warnPercent {
			continue
		}
		if w.UsedPercent >= errorPercent {
			level = "error"
		}
		lines = append(lines, fmt.Sprintf("- %s: %d%% used, resets in %s", w.Label, roundPct(w.UsedPercent), timeRemaining(w.ResetsAt, now)))
	}
	if len(lines) == 0 {
		return "", ""
	}
	return providerLabels[u.Provider] + " quota warning:\n" + strings.Join(lines, "\n"), level
}

func report(u usage, now time.Time) string {
	lines := []string{providerLabels[u.Provider]}
	for _, w := range u.Windows {
		limited := ""
		if w.Limited {
			limited = " [rate-limited]"
		}
		lines = append(lines, fmt.Sprintf("%s: %d%% used (%d%% left), resets in %s%s",
			w.Label, roundPct(w.UsedPercent), max(0, roundPct(100-w.UsedPercent)), timeRemaining(w.ResetsAt, now), limited))
	}
	if u.Credits != nil {
		approx := ""
		if u.Credits.ApproxLocalMessages != 0 {
			approx = fmt.Sprintf(" (~%s local msgs)", strconv.FormatFloat(u.Credits.ApproxLocalMessages, 'f', -1, 64))
		}
		lines = append(lines, fmt.Sprintf("Credits: $%.2f%s", u.Credits.Balance, approx))
	}
	if u.SpendCapReached {
		lines = append(lines, "Spend cap: REACHED")
	}
	return strings.Join(lines, "\n")
}

type fetcher struct {
	client  *http.Client
	authDir string
	codex   string
	zen     string
}

func (f fetcher) storedAuth() map[string]map[string]any {
	var auth map[string]map[string]any
	data, err := os.ReadFile(filepath.Join(f.authDir, "auth.json"))
	if err != nil || json.Unmarshal(data, &auth) != nil {
		return map[string]map[string]any{}
	}
	return auth
}

func (f fetcher) getJSON(ctx context.Context, url string, headers map[string]string) (map[string]any, error) {
	ctx, cancel := context.WithTimeout(ctx, fetchTimeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return nil, err
	}
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	res, err := f.client.Do(req)
	if err != nil {
		return nil, err
	}
	defer res.Body.Close()
	if res.StatusCode < 200 || res.StatusCode > 299 {
		return nil, fmt.Errorf("HTTP %d", res.StatusCode)
	}
	var data map[string]any
	if json.NewDecoder(res.Body).Decode(&data) != nil {
		return nil, errors.New("Invalid JSON response")
	}
	return data, nil
}

func (f fetcher) fetch(ctx context.Context, provider string) (usage, error) {
	auth := f.storedAuth()
	if provider == providerCodex {
		token, _ := auth[providerCodex]["access"].(string)
		account, _ := auth[providerCodex]["accountId"].(string)
		if token == "" {
			return usage{}, errors.New("No Codex access token found")
		}
		if account == "" {
			return usage{}, errors.New("No Codex account id found")
		}
		data, err := f.getJSON(ctx, f.codex, map[string]string{
			"Authorization": "Bearer " + token, "ChatGPT-Account-Id": account, "Accept": "application/json",
			"Origin": "https://chatgpt.com", "Referer": "https://chatgpt.com/", "User-Agent": "Mozilla/5.0",
		})
		if err != nil {
			return usage{}, err
		}
		return parseCodexUsage(data), nil
	}
	key, _ := auth[providerZen]["key"].(string)
	if key == "" {
		return usage{}, errors.New("No OpenCode Go API key found")
	}
	data, err := f.getJSON(ctx, f.zen, map[string]string{"Authorization": "Bearer " + key, "Accept": "application/json", "User-Agent": "pi"})
	if err != nil {
		return usage{}, err
	}
	return parseZenUsage(data)
}

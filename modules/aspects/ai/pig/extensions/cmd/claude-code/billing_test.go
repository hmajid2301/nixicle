package main

import (
	"errors"
	"strings"
	"testing"
)

func TestUsageCreditsAllowed(t *testing.T) {
	cases := map[string]bool{"": false, "0": false, "false": false, " Off ": false, "no": false, "1": true, "yes": true}
	for value, want := range cases {
		if got := usageCreditsAllowed(value); got != want {
			t.Errorf("usageCreditsAllowed(%q) = %v, want %v", value, got, want)
		}
	}
}

func TestDescribeUsageCreditsRejection(t *testing.T) {
	for _, upstream := range []string{
		"Claude Code API error: API Error: 400 Third-party apps now draw from your extra usage, not your plan limits.",
		"Incomplete Claude Code upstream response (status 400, upstream said: You're out of extra usage. Add more at claude.ai/settings/usage and keep going.)",
		"this request draws from your usage credits",
	} {
		got := describeUsageCreditsRejection(upstream)
		if !strings.HasPrefix(got, "Claude Code billing:") || !strings.HasSuffix(got, upstream) {
			t.Errorf("describeUsageCreditsRejection(%q) = %q", upstream, got)
		}
	}
	if got := describeUsageCreditsRejection("Claude Code API error: overloaded"); got != "" {
		t.Errorf("unrelated error rewritten: %q", got)
	}
}

func rateLimitLine(status string, overage bool) []byte {
	o := "false"
	if overage {
		o = "true"
	}
	return []byte(`{"type":"rate_limit_event","rate_limit_info":{"status":"` + status + `","rateLimitType":"five_hour","isUsingOverage":` + o + `,"overageStatus":"allowed"}}`)
}

func TestRelayUsageCreditsGuard(t *testing.T) {
	cases := []struct {
		name    string
		status  string
		overage bool
		allow   bool
		want    string
	}{
		{"plan limits", "allowed", false, false, "done"},
		{"charged to usage credits", "allowed_warning", true, false, "error"},
		{"usage credits allowed", "allowed_warning", true, true, "done"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			var last map[string]any
			r := newRelay(map[string]any{}, 1, func(ev map[string]any) { last = ev })
			r.allowUsageCredits = c.allow
			r.handle([]byte(`{"type":"stream_event","event":{"type":"message_delta","delta":{"stop_reason":"end_turn"}}}`))
			r.handle(rateLimitLine(c.status, c.overage))
			r.finish(false, nil, "")
			if last["type"] != c.want {
				t.Fatalf("last = %v", last)
			}
			if c.want != "error" {
				return
			}
			msg := last["error"].(map[string]any)["errorMessage"].(string)
			for _, sub := range []string{"Claude Code billing: ", "usage credits", "allowed_warning, five_hour", allowUsageCreditsEnv + "=1"} {
				if !strings.Contains(msg, sub) {
					t.Errorf("errorMessage %q missing %q", msg, sub)
				}
			}
		})
	}
}

func TestRelayGuardSkipsAbortAndErrors(t *testing.T) {
	var last map[string]any
	r := newRelay(map[string]any{}, 1, func(ev map[string]any) { last = ev })
	r.handle(rateLimitLine("allowed_warning", true))
	r.finish(true, errors.New("killed"), "")
	if last["reason"] != "aborted" {
		t.Fatalf("last = %v", last)
	}
}

func TestRelayRewritesUsageCreditRejections(t *testing.T) {
	upstream := "API Error: 400 Third-party apps now draw from your extra usage, not your plan limits."
	cases := []struct {
		name string
		feed func(*relay)
	}{
		{"result error", func(r *relay) {
			r.handle([]byte(`{"type":"result","is_error":true,"result":"` + upstream + `"}`))
			r.finish(false, errors.New("exit status 1"), "")
		}},
		{"exit stderr", func(r *relay) { r.finish(false, errors.New("exit status 1"), upstream) }},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			var last map[string]any
			r := newRelay(map[string]any{}, 1, func(ev map[string]any) { last = ev })
			c.feed(r)
			msg := last["error"].(map[string]any)["errorMessage"].(string)
			if !strings.HasPrefix(msg, "Claude Code billing:") || !strings.HasSuffix(msg, upstream) {
				t.Fatalf("errorMessage = %q", msg)
			}
		})
	}
}

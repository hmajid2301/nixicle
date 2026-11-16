package main

import (
	"fmt"
	"regexp"
	"slices"
	"strings"
)

const allowUsageCreditsEnv = "PI_CLAUDE_CODE_ALLOW_USAGE_CREDITS"

var usageCreditsRejection = regexp.MustCompile(`(?i)third-party apps now draw from your extra usage|out of extra usage|draws? from your usage credits`)

type rateLimitInfo struct {
	Status         string `json:"status"`
	RateLimitType  string `json:"rateLimitType"`
	IsUsingOverage bool   `json:"isUsingOverage"`
}

func usageCreditsAllowed(value string) bool {
	v := strings.ToLower(strings.TrimSpace(value))
	return v != "" && !slices.Contains([]string{"0", "false", "no", "off"}, v)
}

func usageCreditsChargeError(info rateLimitInfo) string {
	status := info.Status
	if status == "" {
		status = "unknown"
	}
	if info.RateLimitType != "" {
		status += ", " + info.RateLimitType
	}
	return fmt.Sprintf("Claude Code billing: this request was charged to Claude usage credits instead of your plan limits "+
		"(rate limit status %s). Pi stopped so further requests are not charged. To stay on plan limits only, turn off usage credits at "+
		"claude.ai/settings/usage. To allow usage credits, set %s=1.", status, allowUsageCreditsEnv)
}

func describeUsageCreditsRejection(message string) string {
	if !usageCreditsRejection.MatchString(message) {
		return ""
	}
	return "Claude Code billing: Anthropic did not accept this request on your Claude plan limits and wants to charge " +
		"it to usage credits. This happens when your plan limit is used up, or when Anthropic classifies the " +
		"request as third-party app usage. Pi will not retry it. Original error: " + message
}

package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
)

type buckets struct {
	Input, Output, CacheRead, CacheWrite, TotalTokens float64
	Cost                                              float64
}

func (b *buckets) add(o buckets) {
	b.Input += o.Input
	b.Output += o.Output
	b.CacheRead += o.CacheRead
	b.CacheWrite += o.CacheWrite
	b.TotalTokens += o.TotalTokens
	b.Cost += o.Cost
}

type modelUsage struct {
	Provider, Model string
	Tokens          buckets
	Messages        int
}

type aggregate struct {
	Totals   buckets
	ByModel  []modelUsage
	Sessions int
	Messages int
}

func sessionsDir(env func(string) string) string {
	if dir := env("PI_CODING_AGENT_SESSION_DIR"); dir != "" {
		return dir
	}
	agentDir := env("PI_CODING_AGENT_DIR")
	if agentDir == "" {
		agentDir = filepath.Join(env("HOME"), ".pi", "agent")
	}
	return filepath.Join(agentDir, "sessions")
}

func sessionFiles(dir string) []string {
	var files []string
	for _, pattern := range []string{"*.jsonl", "*/*.jsonl"} {
		matches, _ := filepath.Glob(filepath.Join(dir, pattern))
		files = append(files, matches...)
	}
	return files
}

type entry struct {
	Type    string `json:"type"`
	Message *struct {
		Role     string `json:"role"`
		Provider string `json:"provider"`
		Model    string `json:"model"`
		Usage    *struct {
			Input       float64 `json:"input"`
			Output      float64 `json:"output"`
			CacheRead   float64 `json:"cacheRead"`
			CacheWrite  float64 `json:"cacheWrite"`
			TotalTokens float64 `json:"totalTokens"`
			Cost        *struct {
				Total float64 `json:"total"`
			} `json:"cost"`
		} `json:"usage"`
	} `json:"message"`
}

func aggregateFiles(files []string) aggregate {
	var agg aggregate
	byModel := map[string]*modelUsage{}
	for _, path := range files {
		f, err := os.Open(path)
		if err != nil {
			continue
		}
		count := 0
		sc := bufio.NewScanner(f)
		sc.Buffer(make([]byte, 1<<20), 256<<20)
		for sc.Scan() {
			var e entry
			if json.Unmarshal(sc.Bytes(), &e) != nil || e.Type != "message" || e.Message == nil || e.Message.Role != "assistant" || e.Message.Usage == nil {
				continue
			}
			u := e.Message.Usage
			b := buckets{Input: u.Input, Output: u.Output, CacheRead: u.CacheRead, CacheWrite: u.CacheWrite, TotalTokens: u.TotalTokens}
			if u.Cost != nil {
				b.Cost = u.Cost.Total
			}
			agg.Totals.add(b)
			count++
			provider, model := e.Message.Provider, e.Message.Model
			if provider == "" {
				provider = "unknown"
			}
			if model == "" {
				model = "unknown"
			}
			key := provider + "/" + model
			m := byModel[key]
			if m == nil {
				m = &modelUsage{Provider: provider, Model: model}
				byModel[key] = m
			}
			m.Tokens.add(b)
			m.Messages++
		}
		f.Close()
		if count > 0 {
			agg.Sessions++
			agg.Messages += count
		}
	}
	for _, m := range byModel {
		agg.ByModel = append(agg.ByModel, *m)
	}
	sort.SliceStable(agg.ByModel, func(i, j int) bool {
		if agg.ByModel[i].Tokens.Cost != agg.ByModel[j].Tokens.Cost {
			return agg.ByModel[i].Tokens.Cost > agg.ByModel[j].Tokens.Cost
		}
		return agg.ByModel[i].Provider+"/"+agg.ByModel[i].Model < agg.ByModel[j].Provider+"/"+agg.ByModel[j].Model
	})
	return agg
}

func formatCost(cost float64) string {
	switch {
	case cost == 0:
		return "$0.00"
	case cost < 0.01:
		return "<$0.01"
	case cost >= 1000:
		return fmt.Sprintf("$%.1fK", cost/1000)
	}
	return fmt.Sprintf("$%.2f", cost)
}

func formatInt(f float64) string {
	s := strconv.FormatFloat(math.Round(f), 'f', 0, 64)
	neg := strings.HasPrefix(s, "-")
	s = strings.TrimPrefix(s, "-")
	var b strings.Builder
	for i, r := range s {
		if i > 0 && (len(s)-i)%3 == 0 {
			b.WriteByte(',')
		}
		b.WriteRune(r)
	}
	if neg {
		return "-" + b.String()
	}
	return b.String()
}

func report(a aggregate) string {
	t := a.Totals
	lines := []string{
		fmt.Sprintf("Token Usage: %d sessions, %d messages", a.Sessions, a.Messages),
		fmt.Sprintf("  Input: %s · Output: %s", formatInt(t.Input), formatInt(t.Output)),
		fmt.Sprintf("  Cache Read: %s · Cache Write: %s", formatInt(t.CacheRead), formatInt(t.CacheWrite)),
		fmt.Sprintf("  Total: %s tokens · %s", formatInt(t.TotalTokens), formatCost(t.Cost)),
	}
	for _, m := range a.ByModel {
		lines = append(lines, fmt.Sprintf("  %s/%s: %s (%d msgs)", m.Provider, m.Model, formatCost(m.Tokens.Cost), m.Messages))
	}
	return strings.Join(lines, "\n")
}

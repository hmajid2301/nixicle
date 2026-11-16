package main

import (
	"errors"
	"fmt"
	"os"
	"strconv"
	"strings"

	"github.com/hmajid2301/nixicle/pig-extensions/internal/toolout"
)

const preference = `[KETCH RESEARCH PREFERENCE]
Use local ketch tools for external research: web pages, OSS code, and library docs.
- Web search: use ketch_search. Use scrape=true when you want full page content from results.
- Scrape URLs: use ketch_scrape for one or more URLs; it returns clean extracted content.
- Crawl sites: use ketch_crawl for broader discovery; use sitemap/background when useful and ketch_crawl_status to poll.
- Code search: use ketch_code for public OSS code examples.
- Library docs: use ketch_docs for version-aware library/framework docs.
- Structured output: prefer JSON-style workflows when structured output would help.
- The operator already configured search/code/docs backends and browser support; do not override backends unless you have a specific reason.
- JS-rendered pages are handled by ketch automatically.
Only use these tools when external information would materially help.`

type runResult struct {
	Stdout   string
	Stderr   string
	ExitCode int
	Killed   bool
}

type runner interface {
	Run(args []string, cwd string, timeoutMs int) (runResult, error)
}

type tool struct {
	name        string
	label       string
	description string
	parameters  map[string]any
	command     string
	args        func(p map[string]any) []string
	tempCwd     string
}

func prop(kind, description string) map[string]any {
	return map[string]any{"type": kind, "description": description}
}

func enum(description string, values ...string) map[string]any {
	return map[string]any{"type": "string", "enum": values, "description": description}
}

func object(required []string, props map[string]any) map[string]any {
	if required == nil {
		required = []string{}
	}
	return map[string]any{"type": "object", "properties": props, "required": required}
}

type argBuilder struct {
	p    map[string]any
	args []string
}

func (b *argBuilder) str(key, flag string) {
	if v, _ := b.p[key].(string); v != "" {
		b.args = append(b.args, flag, v)
	}
}

func (b *argBuilder) num(key, flag string) {
	if v, ok := b.p[key].(float64); ok {
		b.args = append(b.args, flag, toolout.JSNumber(v))
	}
}

func (b *argBuilder) flag(key, flag string) {
	if v, _ := b.p[key].(bool); v {
		b.args = append(b.args, flag)
	}
}

func build(p map[string]any, first []string, fn func(b *argBuilder)) []string {
	b := &argBuilder{p: p, args: first}
	fn(b)
	return b.args
}

func str(p map[string]any, key string) string {
	s, _ := p[key].(string)
	return s
}

var tools = []tool{
	{
		name: "ketch_search", label: "ketch web search", command: "search",
		description: "Search the web with the local ketch CLI. Supports Brave, DuckDuckGo, or SearXNG via the operator's ketch config.",
		parameters: object([]string{"query"}, map[string]any{
			"query":   prop("string", "Web search query"),
			"backend": enum("Optional web search backend override", "brave", "ddg", "searxng"),
			"limit":   prop("number", "Maximum results to return"),
			"scrape":  prop("boolean", "Fetch full content from each result"),
		}),
		args: func(p map[string]any) []string {
			return build(p, []string{str(p, "query")}, func(b *argBuilder) {
				b.str("backend", "--backend")
				b.num("limit", "--limit")
				b.flag("scrape", "--scrape")
			})
		},
	},
	{
		name: "ketch_code", label: "ketch code search", command: "code",
		description: "Search open source code with the local ketch CLI using Sourcegraph or GitHub Code Search.",
		parameters: object([]string{"query"}, map[string]any{
			"query":   prop("string", "Code search query"),
			"backend": enum("Code search backend", "sourcegraph", "github"),
			"lang":    prop("string", "Optional language filter, e.g. go, ts, rust"),
			"limit":   prop("number", "Maximum results to return"),
		}),
		args: func(p map[string]any) []string {
			return build(p, []string{str(p, "query")}, func(b *argBuilder) {
				b.str("backend", "--backend")
				b.str("lang", "--lang")
				b.num("limit", "--limit")
			})
		},
	},
	{
		name: "ketch_docs", label: "ketch docs search", command: "docs",
		description: "Search library and framework docs with the local ketch CLI using Context7 or other configured docs backends.",
		parameters: object([]string{"query"}, map[string]any{
			"query":   prop("string", "Docs search query"),
			"library": prop("string", "Optional library ID like /org/repo to skip resolution"),
			"resolve": prop("boolean", "Resolve a library name instead of fetching docs"),
			"tokens":  prop("number", "Token budget for docs snippets"),
			"backend": prop("string", "Optional docs backend override"),
		}),
		args: func(p map[string]any) []string {
			return build(p, []string{str(p, "query")}, func(b *argBuilder) {
				b.str("library", "--library")
				b.flag("resolve", "--resolve")
				b.num("tokens", "--tokens")
				b.str("backend", "--backend")
			})
		},
	},
	{
		name: "ketch_scrape", label: "ketch scrape", command: "scrape", tempCwd: "pi-ketch-scrape-",
		description: "Fetch one or more URLs with the local ketch CLI and return clean markdown extracted from the page.",
		parameters: object([]string{"urls"}, map[string]any{
			"urls":    map[string]any{"type": "array", "items": prop("string", "URL to scrape"), "minItems": 1, "maxItems": 20},
			"raw":     prop("boolean", "Return raw HTML instead of cleaned markdown"),
			"noCache": prop("boolean", "Bypass ketch cache"),
		}),
		args: func(p map[string]any) []string {
			var urls []string
			list, _ := p["urls"].([]any)
			for _, u := range list {
				if s, ok := u.(string); ok {
					urls = append(urls, s)
				}
			}
			return build(p, urls, func(b *argBuilder) {
				b.flag("raw", "--raw")
				b.flag("noCache", "--no-cache")
			})
		},
	},
	{
		name: "ketch_crawl", label: "ketch crawl", command: "crawl", tempCwd: "pi-ketch-crawl-",
		description: "Crawl a site with the local ketch CLI using BFS or sitemap mode, optionally in the background.",
		parameters: object([]string{"url"}, map[string]any{
			"url":         prop("string", "Seed URL or sitemap URL"),
			"depth":       prop("number", "Maximum BFS depth"),
			"concurrency": prop("number", "Crawl worker count"),
			"sitemap":     prop("boolean", "Treat the URL as a sitemap"),
			"background":  prop("boolean", "Run in the background and return a crawl ID"),
			"noCache":     prop("boolean", "Bypass ketch cache"),
		}),
		args: func(p map[string]any) []string {
			return build(p, []string{str(p, "url")}, func(b *argBuilder) {
				b.num("depth", "--depth")
				b.num("concurrency", "--concurrency")
				b.flag("sitemap", "--sitemap")
				b.flag("background", "--background")
				b.flag("noCache", "--no-cache")
			})
		},
	},
	{
		name: "ketch_crawl_status", label: "ketch crawl status", command: "crawl",
		description: "Check status for all crawls or for a specific crawl ID using the local ketch CLI.",
		parameters: object(nil, map[string]any{
			"crawlId": prop("string", "Optional crawl ID to inspect"),
		}),
		args: func(p map[string]any) []string {
			if id := str(p, "crawlId"); id != "" {
				return []string{"status", id}
			}
			return []string{"status"}
		},
	},
	{
		name: "ketch_config", label: "ketch config", command: "config",
		description: "Show effective local ketch configuration and available backends.",
		parameters:  object(nil, map[string]any{}),
		args:        func(map[string]any) []string { return []string{} },
	},
}

func timeoutMs(env string) int {
	if n, err := strconv.ParseFloat(env, 64); err == nil && n > 0 {
		return int(n * 1000)
	}
	return 60_000
}

func run(r runner, t tool, cwd string, params map[string]any, timeout int) (string, map[string]any, error) {
	args := t.args(params)
	if t.tempCwd != "" {
		dir, err := os.MkdirTemp("", t.tempCwd)
		if err != nil {
			return "", nil, err
		}
		defer os.RemoveAll(dir)
		cwd = dir
	}
	res, err := r.Run(append([]string{t.command}, args...), cwd, timeout)
	if err != nil {
		return "", nil, err
	}
	combined := strings.TrimSpace(res.Stdout)
	if combined == "" {
		combined = strings.TrimSpace(res.Stderr)
	}
	if res.Killed {
		return "", nil, fmt.Errorf("ketch timed out after %ss", toolout.JSNumber(float64(timeout)/1000))
	}
	if res.ExitCode != 0 {
		if combined == "" {
			combined = fmt.Sprintf("ketch %s failed with exit code %d", t.command, res.ExitCode)
		}
		return "", nil, errors.New(combined)
	}
	return combined, map[string]any{"command": t.command, "args": args, "exitCode": res.ExitCode}, nil
}

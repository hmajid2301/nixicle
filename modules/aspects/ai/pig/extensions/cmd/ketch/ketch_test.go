package main

import (
	"errors"
	"os"
	"reflect"
	"strings"
	"testing"
)

type fakeRunner struct {
	result runResult
	err    error
	args   []string
	cwd    string
	ms     int
}

func (f *fakeRunner) Run(args []string, cwd string, ms int) (runResult, error) {
	f.args, f.cwd, f.ms = args, cwd, ms
	return f.result, f.err
}

func toolNamed(t *testing.T, name string) tool {
	t.Helper()
	for _, tl := range tools {
		if tl.name == name {
			return tl
		}
	}
	t.Fatalf("no tool %s", name)
	return tool{}
}

func TestToolNamesMatchTS(t *testing.T) {
	var names []string
	for _, tl := range tools {
		names = append(names, tl.name)
	}
	want := []string{"ketch_search", "ketch_code", "ketch_docs", "ketch_scrape", "ketch_crawl", "ketch_crawl_status", "ketch_config"}
	if !reflect.DeepEqual(names, want) {
		t.Fatalf("names = %v", names)
	}
}

func TestArgs(t *testing.T) {
	cases := []struct {
		tool   string
		params map[string]any
		want   []string
	}{
		{"ketch_search", map[string]any{"query": "q"}, []string{"search", "q"}},
		{"ketch_search", map[string]any{"query": "q", "backend": "ddg", "limit": 5.0, "scrape": true}, []string{"search", "q", "--backend", "ddg", "--limit", "5", "--scrape"}},
		{"ketch_search", map[string]any{"query": "q", "scrape": false, "backend": ""}, []string{"search", "q"}},
		{"ketch_code", map[string]any{"query": "q", "backend": "github", "lang": "go", "limit": 3.0}, []string{"code", "q", "--backend", "github", "--lang", "go", "--limit", "3"}},
		{"ketch_docs", map[string]any{"query": "q", "library": "/a/b", "resolve": true, "tokens": 2000.0, "backend": "context7"}, []string{"docs", "q", "--library", "/a/b", "--resolve", "--tokens", "2000", "--backend", "context7"}},
		{"ketch_scrape", map[string]any{"urls": []any{"https://a", "https://b"}, "raw": true, "noCache": true}, []string{"scrape", "https://a", "https://b", "--raw", "--no-cache"}},
		{"ketch_crawl", map[string]any{"url": "https://a", "depth": 2.0, "concurrency": 4.0, "sitemap": true, "background": true, "noCache": true}, []string{"crawl", "https://a", "--depth", "2", "--concurrency", "4", "--sitemap", "--background", "--no-cache"}},
		{"ketch_crawl_status", map[string]any{}, []string{"crawl", "status"}},
		{"ketch_crawl_status", map[string]any{"crawlId": "abc"}, []string{"crawl", "status", "abc"}},
		{"ketch_config", map[string]any{}, []string{"config"}},
	}
	for _, c := range cases {
		t.Run(strings.Join(c.want, " "), func(t *testing.T) {
			f := &fakeRunner{result: runResult{Stdout: "ok"}}
			if _, _, err := run(f, toolNamed(t, c.tool), "/work", c.params, 60_000); err != nil {
				t.Fatal(err)
			}
			if !reflect.DeepEqual(f.args, c.want) {
				t.Fatalf("args = %q, want %q", f.args, c.want)
			}
		})
	}
}

func TestScrapeAndCrawlRunInRemovedTempDir(t *testing.T) {
	for _, name := range []string{"ketch_scrape", "ketch_crawl"} {
		f := &fakeRunner{result: runResult{Stdout: "ok"}}
		if _, _, err := run(f, toolNamed(t, name), "/work", map[string]any{"urls": []any{"u"}, "url": "u"}, 1); err != nil {
			t.Fatal(err)
		}
		if f.cwd == "/work" || !strings.Contains(f.cwd, "pi-ketch-") {
			t.Fatalf("%s cwd = %s", name, f.cwd)
		}
		if _, err := os.Stat(f.cwd); !os.IsNotExist(err) {
			t.Fatalf("%s temp dir not removed: %v", name, err)
		}
	}
	f := &fakeRunner{result: runResult{Stdout: "ok"}}
	_, _, _ = run(f, toolNamed(t, "ketch_search"), "/work", map[string]any{"query": "q"}, 1)
	if f.cwd != "/work" {
		t.Fatalf("search cwd = %s", f.cwd)
	}
}

func TestRunOutcomes(t *testing.T) {
	cfg := toolNamed(t, "ketch_config")
	cases := []struct {
		name   string
		result runResult
		err    error
		out    string
		errMsg string
	}{
		{"stdout", runResult{Stdout: " ok \n"}, nil, "ok", ""},
		{"stderr fallback", runResult{Stderr: "warn"}, nil, "warn", ""},
		{"exit with output", runResult{Stderr: "bad flag", ExitCode: 2}, nil, "", "bad flag"},
		{"exit without output", runResult{ExitCode: 3}, nil, "", "ketch config failed with exit code 3"},
		{"killed", runResult{Killed: true, ExitCode: 1}, nil, "", "ketch timed out after 60s"},
		{"exec error", runResult{}, errors.New("boom"), "", "boom"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			out, details, err := run(&fakeRunner{result: c.result, err: c.err}, cfg, "/w", nil, 60_000)
			if c.errMsg != "" {
				if err == nil || err.Error() != c.errMsg {
					t.Fatalf("err = %v, want %q", err, c.errMsg)
				}
				return
			}
			if err != nil || out != c.out || details["command"] != "config" {
				t.Fatalf("out=%q details=%v err=%v", out, details, err)
			}
		})
	}
}

func TestTimeoutFromEnv(t *testing.T) {
	cases := map[string]int{"": 60_000, "abc": 60_000, "0": 60_000, "-5": 60_000, "90": 90_000, "1.5": 1500}
	for in, want := range cases {
		if got := timeoutMs(in); got != want {
			t.Errorf("timeoutMs(%q) = %d, want %d", in, got, want)
		}
	}
}

func TestSchemas(t *testing.T) {
	scrape := toolNamed(t, "ketch_scrape").parameters
	urls := scrape["properties"].(map[string]any)["urls"].(map[string]any)
	if urls["minItems"] != 1 || urls["maxItems"] != 20 || !reflect.DeepEqual(scrape["required"], []string{"urls"}) {
		t.Fatalf("scrape schema = %v", scrape)
	}
	backend := toolNamed(t, "ketch_search").parameters["properties"].(map[string]any)["backend"].(map[string]any)
	if !reflect.DeepEqual(backend["enum"], []string{"brave", "ddg", "searxng"}) {
		t.Fatalf("backend = %v", backend)
	}
}

package main

import (
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

const compose = `version: "3"
services:
  db:
    image: postgres:16
    container_name: "app-pg"
    ports:
      - "5432:5432"
  cache:
    image: redis:7
  timescale:
    image:
      timescale/timescaledb:latest-pg16
  web:
    image: nginx
volumes:
  data:
    image: postgres
`

func writeFile(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
}

func TestParseComposeServices(t *testing.T) {
	order, svcs := parseComposeServices(compose)
	if !reflect.DeepEqual(order, []string{"db", "cache", "timescale", "web"}) {
		t.Fatalf("order = %v", order)
	}
	if svcs["db"].image != "postgres:16" || svcs["db"].containerName != "app-pg" {
		t.Fatalf("db = %+v", svcs["db"])
	}
	if svcs["timescale"].image != "timescale/timescaledb:latest-pg16" {
		t.Fatalf("timescale = %+v", svcs["timescale"])
	}
}

func TestDiscover(t *testing.T) {
	root := t.TempDir()
	writeFile(t, filepath.Join(root, "my-app", "docker-compose.yml"), compose)
	writeFile(t, filepath.Join(root, "other", "compose.yaml"), "services:\n  pg:\n    image: supabase/postgres\n")
	writeFile(t, filepath.Join(root, ".hidden", "compose.yml"), compose)
	writeFile(t, filepath.Join(root, "node_modules", "x", "compose.yml"), compose)
	writeFile(t, filepath.Join(root, "a", "b", "c", "d", "compose.yml"), compose)

	dbs := discover(root)
	var got []string
	for _, d := range dbs {
		got = append(got, d.Name+"@"+d.Container)
	}
	want := []string{"myapp_db@app-pg", "myapp_timescale@myapp-timescale-1", "other_pg@other-pg-1"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got %v want %v", got, want)
	}
	if d := dbs[0]; d.Host != "localhost" || d.Port != 5432 || d.Database != "postgres" || d.User != "postgres" || d.Service != "db" {
		t.Fatalf("defaults = %+v", d)
	}
}

func TestResolve(t *testing.T) {
	a, b := database{Name: "p_a", Service: "a"}, database{Name: "p_b", Service: "b"}
	cases := []struct {
		dbs  []database
		name string
		want string
		err  string
	}{
		{nil, "", "", "No databases discovered. Run db_discover first."},
		{[]database{a}, "", "p_a", ""},
		{[]database{a, b}, "", "", "Multiple databases found. Specify one: p_a, p_b"},
		{[]database{a, b}, "b", "p_b", ""},
		{[]database{a, b}, "p_a", "p_a", ""},
		{[]database{a}, "zz", "", `Database "zz" not found. Available: p_a`},
	}
	for _, c := range cases {
		d, err := resolve(c.dbs, c.name)
		if c.err != "" {
			if err == nil || err.Error() != c.err {
				t.Errorf("resolve(%q) err = %v, want %q", c.name, err, c.err)
			}
			continue
		}
		if err != nil || d.Name != c.want {
			t.Errorf("resolve(%q) = %v, %v", c.name, d.Name, err)
		}
	}
}

type call struct {
	cmd  string
	args []string
	env  []string
}

type fakeExec struct {
	calls   []call
	results []execResult
	errs    []error
}

func (f *fakeExec) Exec(cmd string, args, env []string) (execResult, error) {
	i := len(f.calls)
	f.calls = append(f.calls, call{cmd, args, env})
	var err error
	if i < len(f.errs) {
		err = f.errs[i]
	}
	if i < len(f.results) {
		return f.results[i], err
	}
	return execResult{}, err
}

var pg = database{Name: "p_db", Host: "localhost", Port: 5432, Database: "postgres", User: "postgres", Container: "p-db-1"}

func TestRunSQLDockerTable(t *testing.T) {
	f := &fakeExec{results: []execResult{{Stdout: "rows"}}}
	out, err := runSQL(f, pg, "SELECT 1", "table")
	if err != nil || out != "rows" || len(f.calls) != 1 {
		t.Fatalf("out=%q err=%v calls=%v", out, err, f.calls)
	}
	want := []string{"exec", "p-db-1", "psql", "-U", "postgres", "-d", "postgres", "-c", "SELECT 1"}
	if f.calls[0].cmd != "docker" || !reflect.DeepEqual(f.calls[0].args, want) {
		t.Fatalf("call = %+v", f.calls[0])
	}
}

func TestRunSQLDockerJSON(t *testing.T) {
	f := &fakeExec{results: []execResult{{Stdout: "1"}, {Stdout: " null \n"}}}
	out, err := runSQL(f, pg, "SELECT 1", "json")
	if err != nil || out != "[]" {
		t.Fatalf("out=%q err=%v", out, err)
	}
	if want := []string{"exec", "p-db-1", "psql", "-U", "postgres", "-t", "-A", "-d", "postgres", "-c", "SELECT 1"}; !reflect.DeepEqual(f.calls[0].args, want) {
		t.Fatalf("first = %v", f.calls[0].args)
	}
	if last := f.calls[1].args; last[len(last)-1] != "SELECT json_agg(row_to_json(t)) FROM (SELECT 1) t" {
		t.Fatalf("json call = %v", last)
	}
}

func TestRunSQLFallsBackToHostPsql(t *testing.T) {
	t.Setenv("PGPASSWORD", "")
	f := &fakeExec{results: []execResult{{Code: 1, Stderr: "no container"}, {Stdout: "host rows"}}}
	out, err := runSQL(f, pg, "SELECT 1", "table")
	if err != nil || out != "host rows" {
		t.Fatalf("out=%q err=%v", out, err)
	}
	c := f.calls[1]
	want := []string{"-h", "localhost", "-p", "5432", "-U", "postgres", "-d", "postgres", "-c", "SELECT 1"}
	if c.cmd != "psql" || !reflect.DeepEqual(c.args, want) || !reflect.DeepEqual(c.env, []string{"PGPASSWORD=postgres"}) {
		t.Fatalf("fallback = %+v", c)
	}
}

func TestRunSQLErrors(t *testing.T) {
	noContainer := pg
	noContainer.Container = ""
	f := &fakeExec{results: []execResult{{Code: 2, Stderr: "auth failed"}}}
	if _, err := runSQL(f, noContainer, "x", "table"); err == nil || err.Error() != "psql failed: auth failed" {
		t.Fatalf("err = %v", err)
	}
	f = &fakeExec{results: []execResult{{Code: 1, Stdout: "only stdout"}}}
	if _, err := runSQL(f, noContainer, "x", "table"); err == nil || !strings.HasSuffix(err.Error(), "only stdout") {
		t.Fatalf("err = %v", err)
	}
	f = &fakeExec{results: []execResult{{Code: 1, Killed: true, Stdout: "partial"}}}
	if out, err := runSQL(f, noContainer, "x", "table"); err != nil || out != "partial" {
		t.Fatalf("killed out=%q err=%v", out, err)
	}
	f = &fakeExec{errs: []error{errors.New("docker missing"), errors.New("psql missing")}}
	if _, err := runSQL(f, pg, "x", "table"); err == nil || err.Error() != "psql missing" {
		t.Fatalf("err = %v", err)
	}
}

func TestSQLBuildersQuote(t *testing.T) {
	byName := map[string]sqlTool{}
	for _, s := range sqlTools {
		byName[s.name] = s
	}
	got := byName["db_describe"].sql(map[string]any{"table": "app.o'brien"})
	if !strings.Contains(got, "table_name = 'o''brien' AND table_schema = 'app'") {
		t.Fatalf("describe = %s", got)
	}
	if got := byName["db_indexes"].sql(map[string]any{"table": "users"}); !strings.Contains(got, "tablename = 'users' AND schemaname = 'public'") {
		t.Fatalf("indexes = %s", got)
	}
	if got := byName["db_tables"].sql(map[string]any{}); !strings.Contains(got, "NOT IN ('pg_catalog', 'information_schema')") {
		t.Fatalf("tables = %s", got)
	}
	if got := byName["db_views"].sql(map[string]any{"schema": "x'y"}); !strings.Contains(got, "WHERE schemaname = 'x''y'") {
		t.Fatalf("views = %s", got)
	}
}

func TestTexts(t *testing.T) {
	if discoverText(nil) != "No Postgres databases found in docker-compose files." {
		t.Fatal("empty text")
	}
	noc := pg
	noc.Container = ""
	got := discoverText([]database{pg, noc})
	want := "Found 2 Postgres database(s):\n  • p_db —  (localhost:5432/postgres) container=p-db-1\n  • p_db —  (localhost:5432/postgres) container=n/a"
	if got != want {
		t.Fatalf("discover =\n%q", got)
	}
	if got := commandText([]database{pg}); got != "Found 1 database(s):\n  • p_db — localhost:5432/postgres (container: p-db-1)" {
		t.Fatalf("command = %q", got)
	}
}

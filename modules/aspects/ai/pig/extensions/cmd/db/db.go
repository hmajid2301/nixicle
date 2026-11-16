package main

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
)

type database struct {
	Name        string `json:"name"`
	Project     string `json:"-"`
	ComposeFile string `json:"composeFile"`
	Service     string `json:"service"`
	Host        string `json:"host"`
	Port        int    `json:"port"`
	Database    string `json:"database"`
	User        string `json:"user"`
	Container   string `json:"container"`
}

type service struct {
	image         string
	containerName string
}

var (
	composeNames = []string{"docker-compose.yml", "docker-compose.yaml", "compose.yml", "compose.yaml"}
	pgImages     = []string{"postgres", "timescale/timescaledb", "postgis/postgis", "neondatabase/neon", "supabase/postgres"}
	nonAlnum     = regexp.MustCompile(`[^a-zA-Z0-9]`)
	quotes       = regexp.MustCompile(`^["']|["']$`)
)

func findComposeFiles(root string, maxDepth int) []string {
	var out []string
	var walk func(dir string, depth int)
	walk = func(dir string, depth int) {
		if depth > maxDepth {
			return
		}
		entries, err := os.ReadDir(dir)
		if err != nil {
			return
		}
		for _, e := range entries {
			if strings.HasPrefix(e.Name(), ".") || e.Name() == "node_modules" {
				continue
			}
			if slices.Contains(composeNames, e.Name()) {
				out = append(out, filepath.Join(dir, e.Name()))
			}
			if e.IsDir() {
				walk(filepath.Join(dir, e.Name()), depth+1)
			}
		}
	}
	walk(root, 0)
	return out
}

func indentOf(line string) int {
	return len(line) - len(strings.TrimLeft(line, " \t"))
}

func afterColon(s string) string {
	_, rest, _ := strings.Cut(s, ":")
	return quotes.ReplaceAllString(strings.TrimSpace(rest), "")
}

func parseComposeServices(content string) ([]string, map[string]*service) {
	var order []string
	services := map[string]*service{}
	inServices := false
	current, currentKey := "", ""
	for _, line := range strings.Split(content, "\n") {
		trimmed := strings.TrimSpace(line)
		if trimmed == "" || strings.HasPrefix(trimmed, "#") {
			continue
		}
		indent := indentOf(line)
		if indent == 0 {
			if trimmed == "services:" {
				inServices = true
			} else if strings.HasSuffix(trimmed, ":") {
				inServices, current = false, ""
			}
			continue
		}
		if !inServices {
			continue
		}
		if indent == 2 && strings.HasSuffix(trimmed, ":") && !strings.Contains(trimmed, " ") {
			current, currentKey = strings.TrimSuffix(trimmed, ":"), ""
			if _, ok := services[current]; !ok {
				order = append(order, current)
			}
			services[current] = &service{}
			continue
		}
		if current == "" {
			continue
		}
		svc := services[current]
		if indent == 4 && strings.HasSuffix(trimmed, ":") {
			currentKey = strings.TrimSuffix(trimmed, ":")
			continue
		}
		if indent >= 6 && currentKey == "image" {
			svc.image = quotes.ReplaceAllString(trimmed, "")
		}
		if indent == 4 && strings.HasPrefix(trimmed, "container_name:") {
			svc.containerName = afterColon(trimmed)
		}
		if indent == 4 && strings.HasPrefix(trimmed, "image:") {
			svc.image = afterColon(trimmed)
		}
	}
	return order, services
}

func discover(root string) []database {
	var dbs []database
	for _, file := range findComposeFiles(root, 3) {
		content, err := os.ReadFile(file)
		if err != nil {
			continue
		}
		project := nonAlnum.ReplaceAllString(filepath.Base(filepath.Dir(file)), "")
		order, services := parseComposeServices(string(content))
		for _, name := range order {
			svc := services[name]
			image := strings.ToLower(svc.image)
			if !slices.ContainsFunc(pgImages, func(pg string) bool { return strings.Contains(image, pg) }) {
				continue
			}
			container := svc.containerName
			if container == "" {
				container = project + "-" + name + "-1"
			}
			dbs = append(dbs, database{
				Name: project + "_" + name, Project: project, ComposeFile: file, Service: name,
				Host: "localhost", Port: 5432, Database: "postgres", User: "postgres", Container: container,
			})
		}
	}
	return dbs
}

func names(dbs []database) string {
	var n []string
	for _, d := range dbs {
		n = append(n, d.Name)
	}
	return strings.Join(n, ", ")
}

func resolve(dbs []database, name string) (database, error) {
	if name == "" {
		switch len(dbs) {
		case 0:
			return database{}, errors.New("No databases discovered. Run db_discover first.")
		case 1:
			return dbs[0], nil
		}
		return database{}, fmt.Errorf("Multiple databases found. Specify one: %s", names(dbs))
	}
	for _, d := range dbs {
		if d.Name == name || d.Service == name {
			return d, nil
		}
	}
	return database{}, fmt.Errorf("Database %q not found. Available: %s", name, names(dbs))
}

type execResult struct {
	Stdout, Stderr string
	Code           int
	Killed         bool
}

type executor interface {
	Exec(command string, args []string, env []string) (execResult, error)
}

func quote(s string) string { return strings.ReplaceAll(s, "'", "''") }

func splitTable(name string) (schema, table string) {
	parts := strings.Split(name, ".")
	if len(parts) > 1 {
		return parts[0], parts[1]
	}
	return "public", parts[0]
}

func schemaFilter(schema string) string {
	if schema != "" {
		return " WHERE schemaname = '" + quote(schema) + "'"
	}
	return " WHERE schemaname NOT IN ('pg_catalog', 'information_schema')"
}

func jsonOrEmpty(stdout string) (string, bool) {
	out := strings.TrimSpace(stdout)
	if out == "" {
		return "", false
	}
	if out == "null" {
		return "[]", true
	}
	return out, true
}

func runSQL(x executor, db database, sql, format string) (string, error) {
	if db.Container != "" {
		args := []string{"exec", db.Container, "psql", "-U", db.User, "-d", db.Database, "-c", sql}
		if format == "json" {
			args = slices.Insert(args, 5, "-t", "-A")
		}
		res, err := x.Exec("docker", args, nil)
		if err == nil && res.Code == 0 {
			if format == "json" {
				jsonArgs := []string{"exec", db.Container, "psql", "-U", db.User, "-d", db.Database, "-t", "-A", "-c", "SELECT json_agg(row_to_json(t)) FROM (" + sql + ") t"}
				if jr, err := x.Exec("docker", jsonArgs, nil); err == nil && jr.Code == 0 {
					if out, ok := jsonOrEmpty(jr.Stdout); ok {
						return out, nil
					}
				}
			}
			return res.Stdout, nil
		}
	}
	args := []string{"-h", db.Host, "-p", strconv.Itoa(db.Port), "-U", db.User, "-d", db.Database, "-c", sql}
	if format == "json" {
		args = slices.Insert(args, 1, "-t", "-A")
	}
	password := os.Getenv("PGPASSWORD")
	if password == "" {
		password = "postgres"
	}
	res, err := x.Exec("psql", args, []string{"PGPASSWORD=" + password})
	if err != nil {
		return "", err
	}
	if res.Code != 0 && !res.Killed {
		detail := res.Stderr
		if detail == "" {
			detail = res.Stdout
		}
		return "", errors.New("psql failed: " + detail)
	}
	if format == "json" {
		jsonArgs := []string{"-t", "-A", "-h", db.Host, "-p", strconv.Itoa(db.Port), "-U", db.User, "-d", db.Database, "-c", "SELECT json_agg(row_to_json(t)) FROM (" + sql + ") t"}
		if jr, err := x.Exec("psql", jsonArgs, []string{"PGPASSWORD=postgres"}); err == nil && jr.Code == 0 {
			if out, ok := jsonOrEmpty(jr.Stdout); ok {
				return out, nil
			}
		}
	}
	return res.Stdout, nil
}

func discoverText(dbs []database) string {
	if len(dbs) == 0 {
		return "No Postgres databases found in docker-compose files."
	}
	lines := []string{fmt.Sprintf("Found %d Postgres database(s):", len(dbs))}
	for _, d := range dbs {
		lines = append(lines, fmt.Sprintf("  • %s — %s (%s:%d/%s) container=%s", d.Name, d.Service, d.Host, d.Port, d.Database, orNA(d.Container)))
	}
	return strings.Join(lines, "\n")
}

func commandText(dbs []database) string {
	lines := []string{fmt.Sprintf("Found %d database(s):", len(dbs))}
	for _, d := range dbs {
		lines = append(lines, fmt.Sprintf("  • %s — %s:%d/%s (container: %s)", d.Name, d.Host, d.Port, d.Database, orNA(d.Container)))
	}
	return strings.Join(lines, "\n")
}

func orNA(s string) string {
	if s == "" {
		return "n/a"
	}
	return s
}

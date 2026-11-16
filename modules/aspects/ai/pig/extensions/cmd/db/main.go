package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"sync"
	"time"

	sdk "github.com/MichaelKinsy/PiG/extensions/sdk"
)

type osExecutor struct{ cwd string }

func (o osExecutor) Exec(command string, args []string, env []string) (execResult, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, command, args...)
	cmd.Dir = o.cwd
	cmd.Env = append(os.Environ(), env...)
	var stdout, stderr bytes.Buffer
	cmd.Stdout, cmd.Stderr = &stdout, &stderr
	err := cmd.Run()
	res := execResult{Stdout: stdout.String(), Stderr: stderr.String(), Killed: ctx.Err() != nil}
	var exitErr *exec.ExitError
	switch {
	case err == nil:
	case errors.As(err, &exitErr):
		res.Code = exitErr.ExitCode()
	default:
		return res, err
	}
	return res, nil
}

type cache struct {
	mu  sync.Mutex
	dbs []database
	ok  bool
}

func (c *cache) get(cwd string) []database {
	c.mu.Lock()
	defer c.mu.Unlock()
	if !c.ok {
		c.dbs, c.ok = discover(cwd), true
	}
	return c.dbs
}

func (c *cache) invalidate() {
	c.mu.Lock()
	c.ok = false
	c.mu.Unlock()
}

func str(p map[string]any, k string) string {
	s, _ := p[k].(string)
	return s
}

func prop(description string) map[string]any {
	return map[string]any{"type": "string", "description": description}
}

func object(required []string, props map[string]any) map[string]any {
	if required == nil {
		required = []string{}
	}
	return map[string]any{"type": "object", "properties": props, "required": required}
}

const databaseDescription = "Database name. Auto-selects if only one found."

type sqlTool struct {
	name, label, description, progress string
	params                             map[string]any
	sql                                func(p map[string]any) string
	details                            func(p map[string]any) map[string]any
}

var sqlTools = []sqlTool{
	{
		name: "db_tables", label: "Database Tables", description: "List tables in a discovered Postgres database", progress: "Listing tables...",
		params: object(nil, map[string]any{"database": prop(databaseDescription), "schema": prop("Filter by schema (default: all non-system schemas)")}),
		sql: func(p map[string]any) string {
			return "SELECT schemaname AS schema, tablename AS table, tableowner AS owner FROM pg_catalog.pg_tables" + schemaFilter(str(p, "schema")) + " ORDER BY schemaname, tablename;"
		},
	},
	{
		name: "db_describe", label: "Describe Table", description: "Show column definitions for a table in a discovered Postgres database",
		params: object([]string{"table"}, map[string]any{"table": prop("Table name (supports schema.table notation)"), "database": prop(databaseDescription)}),
		sql: func(p map[string]any) string {
			schema, table := splitTable(str(p, "table"))
			return "SELECT column_name, data_type, is_nullable, column_default, character_maximum_length FROM information_schema.columns WHERE table_name = '" + quote(table) + "' AND table_schema = '" + quote(schema) + "' ORDER BY ordinal_position;"
		},
		details: func(p map[string]any) map[string]any { return map[string]any{"table": str(p, "table")} },
	},
	{
		name: "db_views", label: "Database Views", description: "List views in a discovered Postgres database", progress: "Listing views...",
		params: object(nil, map[string]any{"database": prop(databaseDescription), "schema": prop("Filter by schema")}),
		sql: func(p map[string]any) string {
			return "SELECT schemaname AS schema, viewname AS view, viewowner AS owner FROM pg_catalog.pg_views" + schemaFilter(str(p, "schema")) + " ORDER BY schemaname, viewname;"
		},
	},
	{
		name: "db_indexes", label: "Table Indexes", description: "List indexes on a table in a discovered Postgres database",
		params: object([]string{"table"}, map[string]any{"table": prop("Table name (supports schema.table notation)"), "database": prop(databaseDescription)}),
		sql: func(p map[string]any) string {
			schema, table := splitTable(str(p, "table"))
			return "SELECT indexname AS index, indexdef AS definition FROM pg_indexes WHERE tablename = '" + quote(table) + "' AND schemaname = '" + quote(schema) + "' ORDER BY indexname;"
		},
		details: func(p map[string]any) map[string]any { return map[string]any{"table": str(p, "table")} },
	},
	{
		name: "db_info", label: "Database Info", description: "Show server info for a discovered Postgres database", progress: "Fetching database info...",
		params: object(nil, map[string]any{"database": prop("Database name. Auto-selects if only one found.")}),
		sql: func(map[string]any) string {
			return "SELECT version() AS version, current_database() AS database, current_user AS user, inet_server_addr() AS host, inet_server_port() AS port;"
		},
	},
}

func progress(ctx sdk.Context, text string) {
	_ = ctx.OnUpdate(sdk.ToolResult{Content: text})
}

func main() {
	ext := sdk.New("db")
	c := &cache{}

	ext.RegisterTool(sdk.ToolDefinition{
		Name: "db_discover", Label: "Discover Databases",
		Description: "Scan docker-compose files in the project for Postgres databases",
		Parameters:  object(nil, map[string]any{}),
		Execute: func(ctx sdk.Context, _ map[string]any) (any, error) {
			progress(ctx, "Scanning for databases...")
			c.invalidate()
			dbs := c.get(ctx.Cwd())
			if dbs == nil {
				dbs = []database{}
			}
			return sdk.ToolResult{Content: discoverText(dbs), Details: map[string]any{"databases": dbs}}, nil
		},
	})

	ext.RegisterTool(sdk.ToolDefinition{
		Name: "db_query", Label: "Database Query",
		Description: "Execute a SQL query against a discovered Postgres database",
		Parameters: object([]string{"sql"}, map[string]any{
			"sql":      prop("SQL query to execute"),
			"database": prop("Database name (from db_discover). Auto-selects if only one found."),
			"format":   map[string]any{"type": "string", "description": "Output format: table, json, or csv", "default": "table"},
		}),
		Execute: func(ctx sdk.Context, p map[string]any) (any, error) {
			name := str(p, "database")
			label := name
			if label == "" {
				label = "default"
			}
			progress(ctx, fmt.Sprintf("Executing query on %s...", label))
			db, err := resolve(c.get(ctx.Cwd()), name)
			if err != nil {
				return nil, err
			}
			format := str(p, "format")
			if format == "" {
				format = "table"
			}
			out, err := runSQL(osExecutor{ctx.Cwd()}, db, str(p, "sql"), format)
			if err != nil {
				return nil, err
			}
			return sdk.ToolResult{Content: out, Details: map[string]any{"database": db.Name, "sql": str(p, "sql"), "format": format}}, nil
		},
	})

	for _, t := range sqlTools {
		ext.RegisterTool(sdk.ToolDefinition{
			Name: t.name, Label: t.label, Description: t.description, Parameters: t.params,
			Execute: func(ctx sdk.Context, p map[string]any) (any, error) {
				msg := t.progress
				if msg == "" {
					verb := "Describing"
					if t.name == "db_indexes" {
						verb = "Listing indexes on"
					}
					msg = fmt.Sprintf("%s %s...", verb, str(p, "table"))
				}
				progress(ctx, msg)
				db, err := resolve(c.get(ctx.Cwd()), str(p, "database"))
				if err != nil {
					return nil, err
				}
				out, err := runSQL(osExecutor{ctx.Cwd()}, db, t.sql(p), "table")
				if err != nil {
					return nil, err
				}
				details := map[string]any{"database": db.Name}
				if t.details != nil {
					for k, v := range t.details(p) {
						details[k] = v
					}
				}
				return sdk.ToolResult{Content: out, Details: details}, nil
			},
		})
	}

	ext.RegisterCommand("db", sdk.CommandOptions{
		Description: "Show discovered databases from docker-compose files",
		Handler: func(ctx sdk.Context, _ string) error {
			c.invalidate()
			dbs := c.get(ctx.Cwd())
			if len(dbs) == 0 {
				ctx.Notify("No Postgres databases found in docker-compose files.", "warning")
				return nil
			}
			ctx.Notify(commandText(dbs), "info")
			return nil
		},
	})
	ext.OnSessionStart(func(sdk.Context, map[string]any) (any, error) {
		c.invalidate()
		return nil, nil
	})
	if err := ext.Run(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

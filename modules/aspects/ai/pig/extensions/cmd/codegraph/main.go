package main

import (
	"fmt"
	"os"

	sdk "github.com/MichaelKinsy/PiG/extensions/sdk"
	"github.com/hmajid2301/nixicle/pig-extensions/internal/toolout"
)

type execRunner struct{ ctx sdk.Context }

func (e execRunner) Run(args []string, cwd string, timeoutMs int) (runResult, error) {
	res, err := e.ctx.ExecWithOptions("codegraph", args, sdk.ExecOptions{Cwd: cwd, Timeout: float64(timeoutMs)})
	if err != nil {
		return runResult{}, err
	}
	return runResult{Stdout: res.Stdout, Stderr: res.Stderr, ExitCode: res.ExitCode, Killed: res.Killed}, nil
}

func main() {
	ext := sdk.New("codegraph")
	ext.OnEvent(sdk.EventBeforeAgentStart, func(ctx sdk.Context, _ map[string]any) (any, error) {
		return map[string]any{"message": map[string]any{
			"customType": "codegraph-preference",
			"content":    preferenceText(ctx.Cwd()),
			"display":    false,
		}}, nil
	})
	for _, t := range tools {
		ext.RegisterTool(sdk.ToolDefinition{
			Name:        t.name,
			Label:       t.label,
			Description: t.description,
			Parameters:  schema(t.params),
			Execute: func(ctx sdk.Context, params map[string]any) (any, error) {
				out, details, err := run(execRunner{ctx}, t, ctx.Cwd(), params)
				if err != nil {
					return nil, err
				}
				return toolout.Format(out, "pi-codegraph-", details)
			},
		})
	}
	if err := ext.Run(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

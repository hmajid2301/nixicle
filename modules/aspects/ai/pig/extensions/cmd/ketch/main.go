package main

import (
	"errors"
	"fmt"
	"os"
	"strings"

	sdk "github.com/MichaelKinsy/PiG/extensions/sdk"
	"github.com/hmajid2301/nixicle/pig-extensions/internal/toolout"
)

type execRunner struct{ ctx sdk.Context }

func (e execRunner) Run(args []string, cwd string, timeoutMs int) (runResult, error) {
	res, err := e.ctx.ExecWithOptions("ketch", args, sdk.ExecOptions{Cwd: cwd, Timeout: float64(timeoutMs)})
	if err != nil {
		if strings.Contains(err.Error(), "ENOENT") || strings.Contains(err.Error(), "executable file not found") {
			return runResult{}, errors.New("ketch binary not found on PATH. Install or expose ketch before using this extension.")
		}
		return runResult{}, err
	}
	return runResult{Stdout: res.Stdout, Stderr: res.Stderr, ExitCode: res.ExitCode, Killed: res.Killed}, nil
}

func main() {
	ext := sdk.New("ketch")
	ext.OnEvent(sdk.EventBeforeAgentStart, func(sdk.Context, map[string]any) (any, error) {
		return map[string]any{"message": map[string]any{
			"customType": "ketch-preference",
			"content":    preference,
			"display":    false,
		}}, nil
	})
	for _, t := range tools {
		ext.RegisterTool(sdk.ToolDefinition{
			Name:        t.name,
			Label:       t.label,
			Description: t.description,
			Parameters:  t.parameters,
			Execute: func(ctx sdk.Context, params map[string]any) (any, error) {
				out, details, err := run(execRunner{ctx}, t, ctx.Cwd(), params, timeoutMs(os.Getenv("KETCH_TIMEOUT")))
				if err != nil {
					return nil, err
				}
				return toolout.Format(out, "pi-ketch-", details)
			},
		})
	}
	if err := ext.Run(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

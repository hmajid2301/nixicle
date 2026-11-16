package toolout

import (
	"fmt"
	"os"
	"path/filepath"

	sdk "github.com/MichaelKinsy/PiG/extensions/sdk"
)

func Format(text, tmpPrefix string, details map[string]any) (sdk.ToolResult, error) {
	t := sdk.TruncateHead(text, sdk.TruncationOptions{})
	details["truncated"] = t.Truncated
	out := t.Content
	if out == "" {
		out = "(no output)"
	}
	if t.Truncated {
		dir, err := os.MkdirTemp("", tmpPrefix)
		if err != nil {
			return sdk.ToolResult{}, err
		}
		path := filepath.Join(dir, "output.txt")
		if err := os.WriteFile(path, []byte(text), 0o600); err != nil {
			return sdk.ToolResult{}, err
		}
		details["fullOutputPath"] = path
		details["truncation"] = t
		out += fmt.Sprintf("\n\n[Output truncated: showing %d of %d lines (%s of %s). Full output saved to: %s]",
			t.OutputLines, t.TotalLines, sdk.FormatSize(t.OutputBytes), sdk.FormatSize(t.TotalBytes), path)
	}
	return sdk.ToolResult{Content: out, Details: details}, nil
}

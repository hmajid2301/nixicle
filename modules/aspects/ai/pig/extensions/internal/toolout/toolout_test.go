package toolout

import (
	"os"
	"strings"
	"testing"
)

func TestFormatShortOutput(t *testing.T) {
	res, err := Format("hello", "t-", map[string]any{"command": "x"})
	if err != nil {
		t.Fatal(err)
	}
	d := res.Details.(map[string]any)
	if res.Content != "hello" || d["truncated"] != false || d["command"] != "x" {
		t.Fatalf("res = %+v", res)
	}
}

func TestFormatEmptyOutput(t *testing.T) {
	res, _ := Format("", "t-", map[string]any{})
	if res.Content != "(no output)" {
		t.Fatalf("content = %q", res.Content)
	}
}

func TestFormatTruncatesAndSavesFullOutput(t *testing.T) {
	full := strings.Repeat("line\n", 3000)
	res, err := Format(full, "t-", map[string]any{})
	if err != nil {
		t.Fatal(err)
	}
	d := res.Details.(map[string]any)
	path, _ := d["fullOutputPath"].(string)
	defer os.RemoveAll(strings.TrimSuffix(path, "/output.txt"))
	saved, err := os.ReadFile(path)
	if err != nil || string(saved) != full {
		t.Fatalf("saved %d bytes, err %v", len(saved), err)
	}
	if d["truncated"] != true || !strings.Contains(res.Content, "[Output truncated: showing 2000 of 3000 lines") || !strings.HasSuffix(res.Content, path+"]") {
		t.Fatalf("content tail = %q", res.Content[len(res.Content)-200:])
	}
}

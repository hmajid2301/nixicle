package main

import (
	"strings"
	"testing"
)

func TestWorkspaceLabel(t *testing.T) {
	panes := []Window{{ID: "d", Index: 4, Workspace: 1}, {ID: "b", Index: 2, Workspace: 1}, {ID: "a", Index: 1, Workspace: 1}, {ID: "c", Index: 3, Workspace: 1}, {ID: "z", Workspace: 2}}
	ws := Workspace{Number: 1}
	apps := map[string]string{"a": "pi", "b": "nvim", "c": "nvim", "d": "nh", "z": "git"}
	if got := workspaceLabel(ws, panes, apps); got != "󰚩 Pi + Neovim×2 " {
		t.Fatal(got)
	}
	if got := workspaceLabel(ws, panes, nil); got != " Terminal" {
		t.Fatal(got)
	}
}

func TestRepeatedIconCounts(t *testing.T) {
	panes := []Window{
		{ID: "d", Index: 4, Workspace: 1}, {ID: "b", Index: 2, Workspace: 1},
		{ID: "a", Index: 1, Workspace: 1}, {ID: "c", Index: 3, Workspace: 1},
		{ID: "other", Workspace: 2},
	}
	for _, tt := range []struct {
		name string
		apps map[string]string
		want string
	}{
		{"task and make share a count", map[string]string{"a": "task", "b": "task", "c": "make", "d": "make", "other": "task"}, " Terminal ×4"},
		{"editor and tool panes", map[string]string{"a": "nvim", "b": "task", "c": "make", "d": "systemctl"}, " Neovim ×3"},
		{"only eligible panes count", map[string]string{"a": "make", "other": "make"}, " Terminal "},
		{"distinct agents sharing a glyph", map[string]string{"a": "pi", "b": "claude", "c": "task", "d": "make"}, "󰚩 Pi + Claude ×2"},
		{"unknown commands share fallback glyph", map[string]string{"a": "unknown-one", "b": "unknown-two"}, " Terminal ×2"},
	} {
		t.Run(tt.name, func(t *testing.T) {
			if got := workspaceLabel(Workspace{Number: 1}, panes, tt.apps); got != tt.want {
				t.Fatalf("got %q want %q", got, tt.want)
			}
		})
	}
}

func TestMappings(t *testing.T) {
	groups := map[string]string{
		"󰚩": "ollama",
		"": "git lazygit gitui tig gh glab", "󰣀": "ssh mosh gping ping",
		"": "nix nh nix-shell home-manager nixos-rebuild", "": "go", "": "cargo",
		"": "npm pnpm node bun", "": "python python3 uv", "": "docker podman",
		"": "btop htop top", "": "yazi lf", "": "man less bat journalctl tail",
		"": "task make systemctl", "": "deploy", "󱃾": "kubectl k9s", "": "tofu terraform", "": "unknown-program",
	}
	for icon, apps := range groups {
		for _, app := range strings.Fields(apps) {
			t.Run(app, func(t *testing.T) {
				role := ""
				if busyIcons[icon] {
					role = icon
				}
				if got := workspaceLabel(Workspace{Number: 1}, []Window{{ID: "a", Workspace: 1}}, map[string]string{"a": app}); got != role+" Terminal "+icon {
					t.Fatal(got)
				}
			})
		}
	}
}

func TestCommandApp(t *testing.T) {
	for _, tt := range []struct{ text, want string }{
		{"sudo -E nvim dummy.txt", "nvim"}, {"sudo -n -- journalctl -f", "journalctl"},
		{"command -- gping example.invalid", "gping"}, {"env EXAMPLE_MODE=test tofu plan", "tofu"},
		{"sudo -u root nvim", ""}, {"'nvim' file", ""}, {"echo nvim", "echo"},
		{"nvim; echo x", ""}, {"$(touch never-created)", ""}, {"env -- nvim", ""},
		{"command -v nvim", ""}, {"sudo", ""}, {"/bin/nvim dummy.txt", "nvim"},
		{"nvim\necho bad", ""},
	} {
		t.Run(tt.text, func(t *testing.T) {
			if got := commandApp(tt.text); got != tt.want {
				t.Fatalf("got %q want %q", got, tt.want)
			}
		})
	}
}

func TestWindowApp(t *testing.T) {
	yes := true
	for _, tt := range []struct {
		w    Window
		want string
	}{
		{Window{Foreground: "/bin/nvim", Command: "echo SECRET"}, "nvim"},
		{Window{Foreground: "fish", Command: "sudo -E nvim dummy.txt"}, "nvim"},
		{Window{Foreground: "nvim", Prompt: &yes}, ""},
		{Window{}, ""}, {Window{Foreground: "node", Command: "pi"}, "pi"},
		{Window{Foreground: "bash", Command: "pi"}, "pi"},
		{Window{Foreground: "node", Command: "npm run build"}, "node"},
		{Window{Foreground: "fish"}, ""}, {Window{Command: "sudo -u root nvim"}, "?"},
	} {
		if got := windowApp(tt.w); got != tt.want {
			t.Fatalf("got %q want %q", got, tt.want)
		}
	}
}

func TestBusyRoleIconRanksBelowNamedApps(t *testing.T) {
	panes := []Window{{ID: "a", Index: 1, Workspace: 1}, {ID: "b", Index: 2, Workspace: 1}}
	for _, tt := range []struct {
		apps map[string]string
		want string
	}{
		{map[string]string{"a": "nh", "b": "nvim"}, "\uf36f Neovim \uf313"},
		{map[string]string{"a": "nvim", "b": "deploy"}, "\uf36f Neovim \uf427"},
		{map[string]string{"a": "pi", "b": "task"}, "\U000f06a9 Pi \uf085"},
		{map[string]string{"a": "git", "b": "nix"}, "\uf313 Terminal \ue702 \uf313"},
	} {
		if got := workspaceLabel(Workspace{Number: 1}, panes, tt.apps); got != tt.want {
			t.Errorf("%v: got %q want %q", tt.apps, got, tt.want)
		}
	}
}

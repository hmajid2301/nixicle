package main

import (
	"path"
	"regexp"
	"sort"
	"strconv"
	"strings"
)

type Window struct {
	ID         string  `json:"window_id"`
	Index      int     `json:"index"`
	Workspace  int     `json:"workspace"`
	PID        int     `json:"pid"`
	Sequence   *uint64 `json:"command_seq"`
	Prompt     *bool   `json:"at_prompt"`
	Foreground string  `json:"foreground_cmd"`
	Command    string  `json:"running_cmdline"`
	Exited     bool    `json:"exited"`
	Cwd        string  `json:"cwd"`
}

type Workspace struct {
	Number int    `json:"workspace"`
	Name   string `json:"name"`
}

var executable = regexp.MustCompile(`^[a-zA-Z_][a-zA-Z_0-9.+-]*$`)
var assignment = regexp.MustCompile(`^[a-zA-Z_][a-zA-Z_0-9]*=`)

func commandApp(text string) string {
	if strings.ContainsAny(text, "'\"`$;&|<>()\\\n\r") {
		return ""
	}
	words := strings.Fields(text)
	for len(words) > 0 {
		switch words[0] {
		case "sudo":
			words = words[1:]
			for len(words) > 0 && (words[0] == "-E" || words[0] == "-n" || words[0] == "--") {
				stop := words[0] == "--"
				words = words[1:]
				if stop {
					break
				}
			}
		case "command":
			words = words[1:]
			if len(words) > 0 && words[0] == "--" {
				words = words[1:]
			}
		case "env":
			words = words[1:]
			for len(words) > 0 && assignment.MatchString(words[0]) {
				words = words[1:]
			}
		default:
			app := path.Base(words[0])
			if executable.MatchString(app) {
				return app
			}
			return ""
		}
	}
	return ""
}

func windowApp(w Window) string {
	if w.Exited || (w.Prompt != nil && *w.Prompt) {
		return ""
	}
	app := path.Base(w.Foreground)
	switch app {
	case "node", "bun":
		if launched := commandApp(w.Command); appNames[launched] != "" {
			return launched
		}
		return app
	case ".", "fish", "bash", "zsh", "sh", "dash", "sudo", "env", "command":
	default:
		if executable.MatchString(app) {
			return app
		}
	}
	if strings.TrimSpace(w.Command) != "" {
		if app := commandApp(w.Command); app != "" {
			return app
		}
		return "?"
	}
	return ""
}

var appNames = map[string]string{
	"pi": "Pi", "claude": "Claude", "codex": "Codex", "opencode": "OpenCode",
	"nvim": "Neovim", "regularCats": "Neovim", "vim": "Vim", "vi": "Vim",
}

var icons = func() map[string]string {
	result := map[string]string{}
	for icon, apps := range map[string]string{
		"": "nvim vim vi regularCats", "󰚩": "claude pi codex opencode ollama",
		"": "git lazygit gitui tig gh glab", "󰣀": "ssh mosh gping ping",
		"": "nix nh nix-shell home-manager nixos-rebuild", "": "go", "": "cargo",
		"": "npm pnpm node bun", "": "python python3 uv", "": "docker podman",
		"": "btop htop top", "": "yazi lf", "": "man less bat journalctl tail",
		"": "task make systemctl", "": "deploy", "󱃾": "kubectl k9s", "": "tofu terraform",
	} {
		for _, app := range strings.Fields(apps) {
			result[app] = icon
		}
	}
	return result
}()

var busyIcons = map[string]bool{icons["nix"]: true, icons["task"]: true, icons["deploy"]: true}

func workspaceLabel(ws Workspace, windows []Window, eligible map[string]string) string {
	panes := []Window{}
	for _, w := range windows {
		if w.Workspace == ws.Number {
			panes = append(panes, w)
		}
	}
	sort.Slice(panes, func(i, j int) bool {
		if panes[i].Index == panes[j].Index {
			return panes[i].ID < panes[j].ID
		}
		return panes[i].Index < panes[j].Index
	})
	counts := map[string]int{}
	nameCounts := map[string]int{}
	names := []string{}
	roleIcon := ""
	parts := []string{}
	for _, w := range panes {
		app := eligible[w.ID]
		if app == "" {
			continue
		}
		name := appNames[app]
		if name != "" {
			if nameCounts[name] == 0 {
				names = append(names, name)
			}
			nameCounts[name]++
			if icons[app] == "󰚩" {
				roleIcon = "󰚩"
			} else if roleIcon == "" || busyIcons[roleIcon] {
				roleIcon = ""
			}
			continue
		}
		icon := icons[app]
		if icon == "" {
			icon = ""
		}
		if busyIcons[icon] && roleIcon == "" {
			roleIcon = icon
		}
		if counts[icon] == 0 {
			parts = append(parts, icon)
		}
		counts[icon]++
	}
	for i, icon := range parts {
		if counts[icon] > 1 {
			parts[i] += "×" + strconv.Itoa(counts[icon])
		}
	}
	for i, name := range names {
		if nameCounts[name] > 1 {
			names[i] += "×" + strconv.Itoa(nameCounts[name])
		}
	}
	if len(names) == 0 {
		names = []string{"Terminal"}
	}
	label := roleIcon + " " + strings.Join(names, " + ")
	if len(parts) > 0 {
		label += " " + strings.Join(parts, " ")
	}
	return label
}

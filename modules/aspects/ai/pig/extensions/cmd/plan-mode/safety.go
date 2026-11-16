package main

import "regexp"

var destructive = compileAll(
	`(?i)\brm\b`, `(?i)\brmdir\b`, `(?i)\bmv\b`, `(?i)\bcp\b`, `(?i)\bmkdir\b`, `(?i)\btouch\b`,
	`(?i)\bchmod\b`, `(?i)\bchown\b`, `(?i)\bchgrp\b`, `(?i)\bln\b`, `(?i)\btee\b`, `(?i)\btruncate\b`,
	`(?i)\bdd\b`, `(?i)\bshred\b`, `>>`,
	`(?i)\bnpm\s+(install|uninstall|update|ci|link|publish)\b`,
	`(?i)\byarn\s+(add|remove|install|publish)\b`,
	`(?i)\bpnpm\s+(add|remove|install|publish)\b`,
	`(?i)\bpip\s+(install|uninstall)\b`,
	`(?i)\bapt(-get)?\s+(install|remove|purge|update|upgrade)\b`,
	`(?i)\bbrew\s+(install|uninstall|upgrade)\b`,
	`(?i)\bgit\s+(add|commit|push|pull|merge|rebase|reset|checkout|branch\s+-[dD]|stash|cherry-pick|revert|tag|init|clone)\b`,
	`(?i)\bsudo\b`, `(?i)\bsu\b`, `(?i)\bkill\b`, `(?i)\bpkill\b`, `(?i)\bkillall\b`, `(?i)\breboot\b`,
	`(?i)\bshut`+`down\b`,
	`(?i)\bsystemctl\s+(start|stop|restart|enable|disable)\b`,
	`(?i)\bservice\s+\S+\s+(start|stop|restart)\b`,
	`(?i)\b(vim?|nano|emacs|code|subl)\b`,
)

var safePatterns = compileAll(
	`^\s*cat\b`, `^\s*head\b`, `^\s*tail\b`, `^\s*less\b`, `^\s*more\b`, `^\s*grep\b`, `^\s*find\b`,
	`^\s*ls\b`, `^\s*pwd\b`, `^\s*echo\b`, `^\s*printf\b`, `^\s*wc\b`, `^\s*sort\b`, `^\s*uniq\b`,
	`^\s*diff\b`, `^\s*file\b`, `^\s*stat\b`, `^\s*tree\b`, `^\s*which\b`, `^\s*whoami\b`, `^\s*id\b`,
	`^\s*uname\b`, `^\s*date\b`, `^\s*env\b`, `^\s*printenv\b`, `^\s*ps\b`, `^\s*top\b`, `^\s*htop\b`,
	`^\s*free\b`, `^\s*df\b`, `^\s*du\b`, `^\s*ip\b`, `^\s*ss\b`, `^\s*netstat\b`, `^\s*lsof\b`,
	`^\s*journalctl\b`, `(?i)^\s*systemctl\s+status\b`,
	`(?i)^\s*nix\s+info\b`, `(?i)^\s*nix\s+flake\s+show\b`, `(?i)^\s*nix\s+flake\s+metadata\b`,
	`(?i)^\s*nix\s+path-info\b`, `(?i)^\s*nix\s+show-derivation\b`, `(?i)^\s*nix\s+log\b`,
	`(?i)^\s*nix\s+why-depends\b`, `(?i)^\s*go\s+(env|list|version|test\s+-c)\b`,
	`(?i)^\s*cargo\s+(metadata|version)\b`, `(?i)^\s*python\s+--version\b`, `(?i)^\s*node\s+--version\b`,
	`(?i)^\s*bun\s+--version\b`, `(?i)^\s*npm\s+--version\b`, `(?i)^\s*yarn\s+--version\b`,
	`(?i)^\s*pnpm\s+--version\b`, `(?i)^\s*git\s+(status|diff|log|show|rev-parse|branch|remote\s+-v)\b`,
	`^\s*awk\b`, `^\s*rg\b`, `^\s*fd\b`, `^\s*bat\b`, `^\s*eza\b`, `(?i)^\s*docker\s+ps\b`,
	`(?i)^\s*docker\s+compose\s+ps\b`, `(?i)^\s*nix\s+build\s+--dry-run\b`, `(?i)^\s*nix\s+eval\b`,
	`(?i)^\s*cargo\s+check\b`, `(?i)^\s*cargo\s+clippy\b`, `(?i)^\s*cargo\s+test\s+--no-run\b`,
)

func compileAll(patterns ...string) []*regexp.Regexp {
	out := make([]*regexp.Regexp, len(patterns))
	for i, p := range patterns {
		out[i] = regexp.MustCompile(p)
	}
	return out
}

func stripQuoted(command string) string {
	var b []byte
	for i := 0; i < len(command); {
		q := command[i]
		if q != '"' && q != '\'' && q != '`' {
			b = append(b, q)
			i++
			continue
		}
		j := i + 1
		for j < len(command) && command[j] != q {
			if command[j] == '\\' {
				j++
			}
			j++
		}
		if j >= len(command) {
			b = append(b, q)
			i++
			continue
		}
		i = j + 1
	}
	return string(b)
}

func hasSingleRedirect(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] != '>' {
			continue
		}
		if i+1 < len(s) && s[i+1] == '>' {
			continue
		}
		if i == 0 || s[i-1] != '<' {
			return true
		}
	}
	return false
}

func isSafeCommand(command string) bool {
	normalized := stripQuoted(command)
	if hasSingleRedirect(normalized) {
		return false
	}
	for _, p := range destructive {
		if p.MatchString(normalized) {
			return false
		}
	}
	for _, p := range safePatterns {
		if p.MatchString(command) {
			return true
		}
	}
	return false
}

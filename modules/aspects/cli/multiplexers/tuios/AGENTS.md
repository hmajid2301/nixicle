# tuios

## Patches

`default.nix` applies `_*.patch` to the tuios release pinned in `flake-file.inputs.tuios`.

To change or add one:

1. Clone `Gaurav-Gosain/tuios` at the pinned tag and apply the existing patches in
   the order listed in `default.nix`.
2. Make the change, add Go tests, and regenerate the patch with `git diff`.
3. Add new test names to the `-run` pattern in `postCheck`; tests not matched there
   never run in the Nix build.

A Renovate tuios bump rebuilds against the new tag; refresh any patch that no longer
applies before merging it.

## Plugins

- `_resurrect.nix`: herdr-resurrect from the `plugins-herdr-resurrect` input, plus
  `_resurrect-npm.patch`. `_resurrect-test.sh` exercises it in an isolated `$HOME`.
- `_tab-icons/`: Go plugin `haseeb.tab-icons`, built by `_tab-icons.nix`; run its
  tests with `go test ./...` in that directory.

## Live daemon

Never restart the tuios daemon or its panes without explicit approval: every agent
session, this one included, runs inside it. Changes take effect only after the home
configuration is applied and the daemon restarted.

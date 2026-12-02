# pi-coding-agent

## Files

- `default.nix`: flake inputs for third-party extensions, Home Manager wiring, pi settings.
- `_extensions.nix`: every extension pi loads, as `{ rel; src; }`.
  `rel` is the path under `~/.config/pi/agent/extensions/`.
- `_mk-extension.nix`: wraps a third-party source; builds `node_modules` from its
  `package-lock.json` only when `package.json` has runtime `dependencies`.
- `extensions/`: local extensions (`*.ts` files or directories) and their `*.test.ts` (bun).
- `_providers.nix`, `_theme.nix`, `_ketch.nix`: providers, theme, ketch settings.

## Add a local extension

1. Create `extensions/<name>.ts` (or `extensions/<name>/index.ts`).
2. Add `{ rel = "<name>.ts"; src = extensions/<name>.ts; }` to `_extensions.nix`.
3. `git add` the new file so the flake sees it.

Import only `@earendil-works/pi-*` packages and `node:*` builtins; pi supplies its own
packages at load time. Extensions in `runtime-imports.test.ts` must not use relative imports.

## Add a third-party extension

Never use pi's `settings.packages`, `pi install`, or an unpinned source: those install
at runtime outside Nix.

1. Read the source first: runtime imports, network calls, spawned processes.
2. Add a pinned, non-flake input in `default.nix` (release tag, or a full commit if
   there are no releases):

   ```nix
   flake-file.inputs.pi-foo = {
     url = "github:owner/pi-foo/v1.2.3";
     flake = false;
   };
   ```

3. Add `{ rel = "pi-foo"; src = mkExtension "pi-foo" inputs.pi-foo; }` to `_extensions.nix`.
   pi reads the entry point from the repo's `package.json` `pi.extensions`.
4. Run `task write-flake`, then `nix flake lock`.
5. Add a regex manager in `renovate.json5` (`github-tags` for tags, `git-refs` with
   `currentDigest` for commits) and add the dep name to the
   "Review third-party pi extensions" rule so updates are never automerged.

Extensions with runtime `dependencies` but no committed `package-lock.json` fail to
evaluate; don't work around that.

## pig

`modules/aspects/ai/pig/default.nix` passes every file under the extensions directory
to pig with `-e`, except names in `replacedTsExtensions` (ported to Go).

## Verify

```sh
nix eval --json '.#homeConfigurations."haseebmajid@dell".config.programs.pi-coding-agent.settings.extensions'
```

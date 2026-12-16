# Upstream-gated restoration

The repair job checks opt-in TODO markers on green Renovate merge request
pipelines. Failed pipelines keep the existing failure-repair behavior.

Each marker sits on the line immediately before the line it changes, with
matching indentation. Fields must appear in the order shown.

## Restore a commented package

```nix
# TODO(upstream): pr=NixOS/nixpkgs#569851 input=nixpkgs package=semgrep target=homeConfigurations."haseebmajid@dell".activationPackage
# semgrep
```

- `pr`: `owner/repo#number` of any GitHub pull request.
- `input`: a direct root flake input locked to that GitHub repository.
- `package`: an attribute in that input's `legacyPackages.<system>` or
  `packages.<system>`.
- `target`: a flake output to build after restoration.

The locked input revision must contain the merge commit, and the package must
build from it. The edit uncomments the package line.

The older `# TODO(nixpkgs): pr=569851 input=... package=... target=...` form
still works and means `pr=NixOS/nixpkgs#569851`.

## Swap a flake input back to upstream

Inside a module's `flake-file.inputs`:

```nix
pam-shim = {
  # TODO(upstream): pr=Cu3PO42/pam_shim#5 input=pam-shim url=github:Cu3PO42/pam_shim target=homeConfigurations."haseebmajid@dell".activationPackage
  url = "github:SJ-Fang23/pam_shim/cb26d42e8ef3d326abf404212bb049aa73a574bc";
```

- `url`: `github:owner/repo[/ref]` for that PR's repository. Without a ref it
  tracks the default branch.

The revision `url` resolves to must contain the merge commit. The edit replaces
the `url` line. The runner then runs `nix run .#write-flake` and
`nix flake update <input>`. It checks that the new lock points at the PR's
repository and contains the merge commit. It only allows `flake.nix` and
`flake.lock` to change beyond the marker file. Markers in `flake.nix` itself
are ignored because that file is generated.

## Checks

The bot requires the PR to be merged and the merge commit to be contained in
the relevant revision. A merged PR alone is insufficient. GitHub API errors,
missing inputs, and build failures leave the marker unchanged. `GITHUB_TOKEN`
or `GH_TOKEN`, when set, authenticates GitHub API reads.

The existing CI agent receives the verified evidence and complete source. It
must approve the restoration with high confidence. The runner accepts only the
exact marker replacement, builds each affected target, and runs flake checks
before committing and pushing. Existing auto-merge and attempt limits apply. No
new MR is created, and the job does not deploy anything.

At most one eligible marker per file is offered in each pipeline. Ordinary
TODOs, follows aliases, non-GitHub inputs, multiline entries, and other workaround
forms are not processed.

Run the local checks:

```sh
bash scripts/test_ci_repair_todos.sh
bash -n scripts/ci-repair.sh scripts/ci-repair-todos.sh scripts/test_ci_repair_todos.sh
```

# aspects

Dendritic layout: `import-tree` loads every `.nix` file under `modules/` as a
flake-parts module. Files and directories starting with `_` are skipped; use that
prefix for helpers, patches, and data imported by hand.

## An aspect

```nix
{ inputs, den, ... }:
{
  flake-file.inputs.foo.url = "github:owner/foo";

  den.aspects.foo = {
    includes = [ den.aspects.bar ];
    persist.directories = [ "/var/lib/foo" ];
    nixos = { config, lib, pkgs, ... }: { };
    homeManager = { config, lib, pkgs, ... }: { };
  };
}
```

- `nixos` and `homeManager` are ordinary modules for that class.
- `persist.directories` survives reboots on impermanence hosts (`system/impermanence.nix`).
- Enable an aspect by adding it to `includes` of a profile (`profiles/`) or a host
  (`hosts/<host>/default.nix`), never by importing the file.
- Declare inputs with `flake-file.inputs` next to the code that uses them, then run
  `task write-flake`. Never edit `flake.nix` by hand.
- `lib.nixicle.*` lives in `lib/default.nix`; domains come from
  `config.nixicle.domains`, not literals.

New files are invisible to the flake until `git add`ed.

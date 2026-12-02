# neovim

Built with nix-wrapper-modules (`wrappers.neovim`); plugins load lazily through `lze`.

## Files

- `default.nix`: flake inputs for plugins not in nixpkgs (`plugins-*`), Home Manager wiring.
- `_nix/specs.nix`: plugin categories (`specs.<category>.data`) and the tools on
  neovim's PATH (`postpkgs`).
- `_nix/nvim-lib.nix`: turns every `plugins-<name>` input into
  `config.nvim-lib.neovimPlugins.<name>`.
- `init.lua`, `lua/config/`: config entry point, options, keymaps, LSP, lint, format, debug, test.
- `lua/config/plugins/*.lua`: lze specs, imported from `lua/config/plugins/init.lua`.
- `doc/nixicle.txt`: `:help nixicle`.

## Add a plugin from nixpkgs

1. Add `pkgs.vimPlugins.<plugin>` to the matching `specs.<category>.data` in
   `_nix/specs.nix`. Add any CLI tool it needs to that category's `postpkgs`.
2. Add a spec to the matching `lua/config/plugins/<file>.lua`:

   ```lua
   {
   	"<pname>",
   	for_cat = "<category>",
   	keys = { { "<leader>x", desc = "..." } },
   	after = function()
   		require("<module>").setup({})
   	end,
   },
   ```

   The spec name is the package's `pname` (`gitsigns.nvim`), not the attribute
   (`gitsigns-nvim`): `nix eval --raw nixpkgs#vimPlugins.<plugin>.pname`.

## Add a plugin not in nixpkgs

1. Add a non-flake input to `default.nix`; the `plugins-` prefix is required:

   ```nix
   plugins-foo-nvim = {
     url = "github:owner/foo.nvim";
     flake = false;
   };
   ```

2. Add `config.nvim-lib.neovimPlugins.foo-nvim` to a category in `_nix/specs.nix`.
   If its build check fails on optional modules, override `nvimSkipModule`
   (see `cmp-dbee`).
3. Add the lze spec using the name without the prefix (`"foo-nvim"`).
4. Run `task write-flake`, then `nix flake lock`.

A new Lua file under `lua/config/plugins/` also needs an `{ import = ... }` line in
`lua/config/plugins/init.lua`.

## Verify

```sh
task build
```

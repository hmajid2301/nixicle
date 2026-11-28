{ inputs, ... }:
{
  flake-file.inputs.umbriel.url = "github:noctalia-dev/umbriel/cachix";

  den.aspects.umbriel = {
    nixos = {
      imports = [ inputs.umbriel.nixosModules.default ];

      programs.umbriel.enable = true;

      nix.settings = {
        extra-substituters = [ "https://noctalia.cachix.org" ];
        extra-trusted-public-keys = [
          "noctalia.cachix.org-1:pCOR47nnMEo5thcxNDtzWpOxNFQsBRglJzxWPp3dkU4="
        ];
      };
    };

    homeManager =
      { config, lib, ... }:
      {
        imports = [ inputs.umbriel.homeModules.default ];

        programs.umbriel = {
          enable = true;
          settings = {
            general.autostart = lib.optional config.nixicle.desktop.shell.enable (
              lib.escapeShellArgs config.nixicle.desktop.shell.startup.args
            );
            input = {
              keyboard = {
                layout = "gb";
                repeat_rate = 25;
                repeat_delay = 600;
                track_layout = "global";
              };
              touchpad = {
                tap = true;
                natural_scroll = true;
              };
              cursor.size = 24;
              focus = {
                follows_mouse = "sloppy";
                follows_mouse_max_scroll = 0.0;
              };
            };
            workspaces.back_and_forth = true;
            layout = {
              mode = "scrolling";
              gap = 8;
              extent_presets = [
                0.333
                0.5
                0.667
                1.0
              ];
              scrolling = {
                default_extent_fraction = 0.5;
                center_focused = "never";
              };
            };
            output.eDP-1.scale = config.nixicle.desktop.niri.internalDisplayScale or 1.0;
          };
        };
      };
  };
}

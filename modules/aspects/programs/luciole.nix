{ inputs, ... }:
{
  flake-file.inputs.luciole.url = "github:noctalia-dev/luciole/v1.2.0";

  den.aspects.luciole = {
    nixos =
      { pkgs, ... }:
      {
        xdg.portal = {
          extraPortals = [ inputs.luciole.packages.${pkgs.stdenv.hostPlatform.system}.default ];
          config.niri."org.freedesktop.impl.portal.FileChooser" = [
            "luciole"
            "gtk"
          ];
        };
      };

    homeManager = {
      imports = [ inputs.luciole.homeModules.default ];

      programs.luciole = {
        enable = true;
        settings.browser = {
          view_mode = "grid";
          terminal_command = "ghostty";
          chooser_start_folder = "last";
          thumbnail_policy = "all";
          typing_mode = "filter";
          always_show_status_bar = true;
          keybinds = {
            move_down = [
              "Down"
              "Alt+j"
            ];
            move_up = [
              "Up"
              "Alt+k"
            ];
            move_left = [
              "Left"
              "Alt+h"
            ];
            move_right = [
              "Right"
              "Alt+l"
            ];
          };
        };
      };

      xdg.mimeApps.defaultApplications."inode/directory" = [ "dev.noctalia.luciole.desktop" ];
    };
  };
}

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

      programs.luciole.enable = true;
    };
  };
}

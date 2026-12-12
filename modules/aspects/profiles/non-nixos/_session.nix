{ config, lib, ... }:
let
  umbriel = config.programs.umbriel.package;
in
{
  home.file = {
    ".local/bin/niri-session-nix" = {
      executable = true;
      text = ''
        #!/usr/bin/env bash
        . "${config.home.profileDirectory}/etc/profile.d/hm-session-vars.sh"
        exec ${config.home.profileDirectory}/bin/nixGLIntel ${config.home.profileDirectory}/bin/niri-session
      '';
    };

    ".local/bin/umbriel-session-nix" = lib.mkIf config.programs.umbriel.enable {
      executable = true;
      text = ''
        #!/usr/bin/env bash
        . "${config.home.profileDirectory}/etc/profile.d/hm-session-vars.sh"
        exec ${config.home.profileDirectory}/bin/nixGLIntel ${umbriel}/bin/start-umbriel
      '';
    };
  };

  xdg.configFile = lib.mkIf config.programs.umbriel.enable (
    lib.listToAttrs (
      map
        (
          unit: lib.nameValuePair "systemd/user/${unit}" { source = "${umbriel}/share/systemd/user/${unit}"; }
        )
        [
          "umbriel.service"
          "umbriel-session.target"
          "umbriel-shutdown.target"
        ]
    )
  );
}

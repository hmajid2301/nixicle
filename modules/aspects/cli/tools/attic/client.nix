# Home-manager attic client: installs `attic-client` and a user `watch-store`
# service that pushes newly-built store paths to the `main` cache. Pulling
# from the cache goes through ncro on desktop hosts, so this aspect only
# handles the push side. Servers that pull substitutes should use
# `den.aspects.attic-cache` instead.
_: {
  den.aspects.attic-client = {
    homeManager =
      {
        pkgs,
        config,
        lib,
        ...
      }:
      {
        sops.secrets.attic_token.sopsFile = lib.nixicle.secretsFile;

        home.packages = [ pkgs.attic-client ];

        xdg.configFile."attic/config.toml".text = ''
          default-server = "attic"

          [servers.attic]
          endpoint = "https://attic.${lib.nixicle.domains.root}"
          token-file = "${config.sops.secrets.attic_token.path}"
        '';

        systemd.user.services.attic-watch-store = {
          Unit = {
            Description = "Watch Nix Store and push to Attic cache";
            After = [ "graphical-session.target" ];
            Requires = [ "graphical-session.target" ];
          };

          Service = {
            Type = "simple";
            ExecStart = "${pkgs.attic-client}/bin/attic watch-store --jobs 10 main";
            Restart = "on-failure";
            RestartSec = "5";
          };

          Install = {
            WantedBy = [ "graphical-session.target" ];
          };
        };
      };
  };
}

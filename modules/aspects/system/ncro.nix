# ncro: local Nix cache route optimizer. Narinfo lookups race every
# configured upstream and pick the fastest responder; NARs stream back
# through ncro itself. All substitution flows through http://localhost:8080,
# so every other substituter declaration on these hosts is redundant.
# NixOS hosts run the system service; standalone home-manager hosts
# (dell) fall back to a user service with the same upstreams.
{ inputs, ... }:
let
  makeUpstreams = domain: [
    {
      url = "https://attic.${domain}/main";
      priority = 5;
      public_key = "main:+A4BR+E8F8FNe1YR6Uq8qGO5dVj8y1kaalW3kQ0WgXo=";
    }
    {
      url = "https://cache.nixos.org";
      priority = 10;
      public_key = "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY=";
    }
    {
      url = "https://nix-community.cachix.org";
      priority = 20;
      public_key = "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs=";
    }
    {
      url = "https://niri.cachix.org";
      priority = 25;
      public_key = "niri.cachix.org-1:Wv0OmO7PsuocRKzfDoJ3mulSl7Z6oezYhGhR+3W2964=";
    }
    {
      url = "https://numtide.cachix.org";
      priority = 30;
      public_key = "numtide.cachix.org-1:2ps1kLBUWjxIneOy1Ik6cQjb41X0iXVXeHigGmycPPE=";
    }
    {
      url = "https://catppuccin.cachix.org";
      priority = 35;
      public_key = "catppuccin.cachix.org-1:noG/4HkbhJb+lUAdKrph6LaozJvAeEEZj4N732IysmU=";
    }
    {
      url = "https://herdr.cachix.org";
      priority = 40;
      public_key = "herdr.cachix.org-1:3nH7IStRsS0ASfdonA0DCRR2ZrSCeWitZ7Kwew0cR4I=";
    }
    {
      url = "https://noctalia.cachix.org";
      priority = 45;
      public_key = "noctalia.cachix.org-1:pCOR47nnMEo5thcxNDtzWpOxNFQsBRglJzxWPp3dkU4=";
    }
  ];
in
{
  flake-file.inputs.ncro.url = "github:manic-systems/ncro/v2.5.0";

  den.aspects.ncro = {
    persist.directories = [ "/var/lib/private/ncro" ];

    nixos =
      {
        config,
        lib,
        ...
      }:
      {
        imports = [ inputs.ncro.nixosModules.ncro ];

        services.ncro = {
          enable = true;
          netrcFile = config.sops.secrets.netrc.path;
          settings = {
            logging.timestamps = false;
            upstreams = makeUpstreams config.nixicle.domains.root;
          };
        };

        nix.settings.substituters = lib.mkForce [ "http://localhost:8080" ];
      };

    homeManager =
      {
        config,
        lib,
        pkgs,
        osConfig,
        ...
      }:
      let
        hasSystemNcro = osConfig.services.ncro.enable or false;
        ncro = inputs.ncro.packages.${pkgs.system}.ncro;
        settings = {
          server.listen = "localhost:8080";
          logging.timestamps = false;
          upstreams = makeUpstreams lib.nixicle.domains.root;
        };
        rawConfig = (pkgs.formats.toml { }).generate "ncro.toml" settings;
        configFile = pkgs.runCommand "ncro-user.toml" { } ''
          ${lib.getExe' ncro "ncro"} --config ${rawConfig} --check
          cp ${rawConfig} $out
        '';
      in
      {
        nix.settings.substituters = [ "http://localhost:8080" ];

        sops.secrets.netrc = lib.mkIf (!hasSystemNcro) {
          sopsFile = lib.nixicle.secretsFile;
        };

        systemd.user.services.ncro = lib.mkIf (!hasSystemNcro) {
          Unit.Description = "Nix Cache Route Optimizer";
          Service = {
            ExecStart = "${lib.getExe' ncro "ncro"} --config ${configFile}";
            ExecStartPre = "${pkgs.coreutils}/bin/mkdir -p ${config.xdg.stateHome}/ncro";
            Environment = [
              "NCRO_DB_PATH=${config.xdg.stateHome}/ncro/routes.db"
              "NETRC=${config.sops.secrets.netrc.path}"
            ];
            Restart = "on-failure";
            RestartSec = "5";
          };
          Install.WantedBy = [ "default.target" ];
        };
      };
  };
}

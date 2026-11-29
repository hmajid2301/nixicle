{
  inputs,
  ...
}:
{
  flake-file.inputs.gothreads = {
    url = "git+https://forgejo.haseebmajid.dev/hmajid2301/gothreads";
    inputs.nixpkgs.follows = "nixpkgs";
  };

  den.aspects.gothreads = {
    persist.directories = [
      {
        directory = "/var/lib/gothreads";
        user = "gothreads";
        group = "gothreads";
        mode = "0750";
      }
    ];
    nixos =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      {
        imports = [ inputs.gothreads.nixosModules.default ];

        sops.defaultSopsFile = lib.mkDefault lib.nixicle.secretsFile;

        sops.secrets.gothreads = {
          key = "gothreads";
          owner = config.services.gothreads.user;
          inherit (config.services.gothreads) group;
          mode = "0400";
        };

        systemd.services.gothreads = {
          after = [
            "garage.service"
            "postgresql.service"
          ];
          requires = [ "garage.service" ];
          environment.GOTHREADS_OLLAMA_TEXT_MODEL = lib.mkForce "llama3.2";
        };

        services = {
          gothreads = {
            enable = true;
            package = inputs.gothreads.packages.${pkgs.stdenv.hostPlatform.system}.default;
            address = "0.0.0.0";
            port = 8556;
            database.createLocally = true;
            secretsFile = config.sops.secrets.gothreads.path;
            oauth = {
              issuerUrl = "https://${config.nixicle.domains.sso}";
              clientId = "UMLLRCgGhl1ljj48lbhTVMCyulz77hMl6ELEKHUI";
            };
            s3 = {
              endpoint = "http://127.0.0.1:3900";
              region = "garage";
            };
          };

        };
      };
  };
}

{
  inputs,
  ...
}:
{
  flake-file.inputs.lettucego = {
    url = "git+https://forgejo.haseebmajid.dev/hmajid2301/lettucego";
    inputs.nixpkgs.follows = "nixpkgs";
  };

  den.aspects.lettucego = {
    persist.directories = [
      {
        directory = "/var/lib/lettucego";
        user = "lettucego";
        group = "lettucego";
        mode = "0750";
      }
      "/var/backup/lettucego"
    ];
    nixos =
      {
        config,
        pkgs,
        lib,
        ...
      }:
      {
        imports = [ inputs.lettucego.nixosModules.default ];

        nixicle.garage.buckets.lettucego = {
          keyName = "lettucego-key";
          envFile = config.sops.secrets.lettucego.path;
          accessKeyVar = "LETTUCEGO_S3_ACCESS_KEY";
          secretKeyVar = "LETTUCEGO_S3_SECRET_KEY";
          website = true;
        };

        system.backup.objects.lettucego = {
          paths = [ "/var/backup/lettucego" ];
          backupPrepareCommand = ''
            set -a
            . ${config.sops.secrets.lettucego.path}
            set +a
            export RCLONE_CONFIG_GARAGE_TYPE=s3 \
              RCLONE_CONFIG_GARAGE_PROVIDER=Other \
              RCLONE_CONFIG_GARAGE_ENDPOINT=http://127.0.0.1:3900 \
              RCLONE_CONFIG_GARAGE_REGION=garage \
              RCLONE_CONFIG_GARAGE_ACCESS_KEY_ID="$LETTUCEGO_S3_ACCESS_KEY" \
              RCLONE_CONFIG_GARAGE_SECRET_ACCESS_KEY="$LETTUCEGO_S3_SECRET_KEY"
            ${lib.getExe pkgs.rclone} sync --checksum garage:lettucego /var/backup/lettucego
          '';
        };

        sops.secrets.lettucego = {
          key = "lettucego";
          owner = config.services.lettucego.user;
          inherit (config.services.lettucego) group;
          mode = "0400";
        };

        systemd.services.lettucego = {
          after = lib.mkForce [
            "garage.service"
            "postgresql.service"
            "network-online.target"
            "pocket-id.service"
            "traefik.service"
          ];
          wants = [
            "network-online.target"
            "pocket-id.service"
            "traefik.service"
          ];
          requires = [ "pocket-id.service" ];
          environment.LETTUCEGO_S3_PUBLIC_URL = "https://lettucego.${config.nixicle.domains.root}/lettucego";
        };

        services = {
          lettucego = {
            enable = true;
            package = inputs.lettucego.packages.${pkgs.stdenv.hostPlatform.system}.default;
            port = 8236;
            host = "127.0.0.1";
            database.createLocally = true;
            s3 = {
              endpoint = "http://127.0.0.1:3900";
              region = "garage";
            };
            oauth = {
              issuerUrl = "https://${config.nixicle.domains.sso}";
              clientId = "lettucego";
              provider = "pocketid";
            };
            secretsFile = config.sops.secrets.lettucego.path;
          };

          traefik.dynamicConfigOptions.http = lib.nixicle.mkTraefikService {
            name = "lettucego";
            port = 8236;
            subdomain = "lettucego";
            domain = config.nixicle.domains.root;
          };
        };
      };
  };
}

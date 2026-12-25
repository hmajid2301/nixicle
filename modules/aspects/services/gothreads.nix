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
      "/var/backup/gothreads"
      "/var/lib/private/rembg"
    ];
    nixos =
      {
        config,
        pkgs,
        lib,
        ...
      }:
      {
        imports = [ inputs.gothreads.nixosModules.default ];

        nixicle.garage.buckets.gothreads = {
          keyName = "gothreads-key";
          envFile = config.sops.secrets.gothreads.path;
          accessKeyVar = "GOTHREADS_S3_ACCESS_KEY";
          secretKeyVar = "GOTHREADS_S3_SECRET_KEY";
        };

        system.backup.objects.gothreads = {
          paths = [ "/var/backup/gothreads" ];
          backupPrepareCommand = ''
            set -a
            . ${config.sops.secrets.gothreads.path}
            set +a
            export RCLONE_CONFIG_GARAGE_TYPE=s3 \
              RCLONE_CONFIG_GARAGE_PROVIDER=Other \
              RCLONE_CONFIG_GARAGE_ENDPOINT=http://127.0.0.1:3900 \
              RCLONE_CONFIG_GARAGE_REGION=garage \
              RCLONE_CONFIG_GARAGE_ACCESS_KEY_ID="$GOTHREADS_S3_ACCESS_KEY" \
              RCLONE_CONFIG_GARAGE_SECRET_ACCESS_KEY="$GOTHREADS_S3_SECRET_KEY"
            ${lib.getExe pkgs.rclone} sync --checksum garage:gothreads /var/backup/gothreads
          '';
        };

        sops.secrets.gothreads = {
          key = "gothreads";
          owner = config.services.gothreads.user;
          inherit (config.services.gothreads) group;
          mode = "0400";
        };

        systemd.services.gothreads = {
          environment.GOTHREADS_OTEL_LOGS_ENDPOINT = "http://127.0.0.1:3333/v1/logs";
          after = [
            "garage-bootstrap.service"
            "network-online.target"
            "ollama.service"
            "pocket-id.service"
            "traefik.service"
          ];
          wants = [
            "network-online.target"
            "ollama.service"
            "pocket-id.service"
            "traefik.service"
          ];
          requires = [
            "garage.service"
            "pocket-id.service"
          ];
        };

        services = {
          ollama.loadModels = [ "embeddinggemma-2:440m" ];

          gothreads = {
            enable = true;
            package = inputs.gothreads.packages.${pkgs.stdenv.hostPlatform.system}.default;
            address = "127.0.0.1";
            port = 8556;
            database.createLocally = true;
            ai.rembg = true;
            extraConfig = {
              GOTHREADS_AI_BASE_URL = "https://ollama.com";
              GOTHREADS_AI_TEXT_MODEL = "glm-5.3";
              GOTHREADS_AI_VISION_MODEL = "glm-5.4";
              GOTHREADS_EMBED_BASE_URL = "http://127.0.0.1:11434";
              GOTHREADS_MCP_ENABLED = "true";
              GOTHREADS_MCP_RESOURCE_URL = "https://gothreads.${config.nixicle.domains.root}/mcp";
              GOTHREADS_PRODUCT_PAGE_WEB_BOT_KEY_PATH = "/var/lib/gothreads/web-bot-auth.pem";
              GOTHREADS_PRODUCT_PAGE_WEB_BOT_DIRECTORY_URL = "https://gothreads.${config.nixicle.domains.root}/.well-known/http-message-signatures-directory";
            };
            secretsFile = config.sops.secrets.gothreads.path;
            oauth = {
              issuerUrl = "https://${config.nixicle.domains.sso}";
              clientId = "gothreads";
              provider = "pocketid";
            };
            s3 = {
              endpoint = "http://127.0.0.1:3900";
              region = "garage";
            };
          };

          traefik.dynamicConfigOptions.http = lib.nixicle.mkTraefikService {
            name = "gothreads";
            port = 8556;
            subdomain = "gothreads";
            domain = config.nixicle.domains.root;
          };
        };
      };
  };
}

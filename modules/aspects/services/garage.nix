_: {
  den.aspects.garage = {
    persist.directories = [ "/var/lib/private/garage" ];
    nixos =
      {
        lib,
        pkgs,
        config,
        ...
      }:
      let
        cfg = config.nixicle.garage;
        garage = lib.getExe config.services.garage.package;
      in
      {
        options.nixicle.garage.buckets = lib.mkOption {
          default = { };
          type = lib.types.attrsOf (
            lib.types.submodule {
              options = {
                keyName = lib.mkOption { type = lib.types.str; };
                envFile = lib.mkOption { type = lib.types.str; };
                accessKeyVar = lib.mkOption { type = lib.types.str; };
                secretKeyVar = lib.mkOption { type = lib.types.str; };
                website = lib.mkOption {
                  type = lib.types.bool;
                  default = false;
                };
              };
            }
          );
        };

        config = {
          sops.secrets.garage_rpc_secret = {
            key = "garage_rpc_secret";
            mode = "0400";
          };

          systemd.services.garage-bootstrap = {
            description = "Declare the garage layout, keys and buckets";
            after = [ "garage.service" ];
            requires = [ "garage.service" ];
            wantedBy = [ "multi-user.target" ];
            path = [ pkgs.gnused ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              EnvironmentFile = config.sops.secrets.garage_rpc_secret.path;
            };
            script = ''
              set -euo pipefail
              g() { ${garage} "$@"; }
              env_value() { sed -nE "s/^[[:space:]]*$2=\"?([^\"]*)\"?[[:space:]]*$/\1/p" "$1"; }

              for _ in $(seq 30); do g status >/dev/null 2>&1 && break; sleep 1; done

              layout=$(g layout show)
              if [[ $layout == *"No nodes currently have a role"* ]]; then
                g layout assign -z dc1 -c 56G "$(g node id -q | cut -d@ -f1)"
                g layout apply --version 1
              fi

              ensure() {
                local bucket=$1 name=$2 id=$3 secret=$4
                g key info "$id" >/dev/null 2>&1 || g key import --yes -n "$name" "$id" "$secret"
                g bucket info "$bucket" >/dev/null 2>&1 || g bucket create "$bucket"
                g bucket allow --read --write "$bucket" --key "$id"
              }
            ''
            + lib.concatStrings (
              lib.mapAttrsToList (bucket: b: ''
                ensure ${bucket} ${b.keyName} \
                  "$(env_value ${b.envFile} ${b.accessKeyVar})" \
                  "$(env_value ${b.envFile} ${b.secretKeyVar})"
                ${lib.optionalString b.website "g bucket website --allow ${bucket}"}
              '') cfg.buckets
            );
          };

          systemd.services.garage.serviceConfig = {
            Restart = "on-failure";
            RestartSec = "5s";
          };

          services.garage = {
            enable = true;
            package = pkgs.garage_2;
            environmentFile = config.sops.secrets.garage_rpc_secret.path;
            settings = {
              metadata_dir = "/var/lib/garage/meta";
              data_dir = "/var/lib/garage/data";
              db_engine = "lmdb";
              replication_factor = 1;
              rpc_bind_addr = "127.0.0.1:3901";
              rpc_public_addr = "127.0.0.1:3901";
              s3_api = {
                s3_region = "garage";
                api_bind_addr = "0.0.0.0:3900";
                root_domain = ".s3.garage.localhost";
              };
              admin = {
                api_bind_addr = "127.0.0.1:3903";
              };
            };
          };
        };
      };
  };
}

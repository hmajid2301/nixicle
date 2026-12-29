{ den, ... }:
{
  den.aspects.forgejo-runner = {
    includes = [ den.aspects.docker ];

    persist.directories = [
      {
        directory = "/var/lib/private/forgejo-runner";
        user = "root";
        group = "root";
        mode = "0700";
      }
      {
        directory = "/var/lib/forgejo-runner/go-cache";
        user = "forgejo-ci";
        group = "forgejo-ci";
        mode = "0755";
      }
      {
        directory = "/var/lib/forgejo-runner/go-cache-dind";
        user = "root";
        group = "root";
        mode = "0755";
      }
    ];

    nixos =
      {
        config,
        pkgs,
        lib,
        ...
      }:
      let
        host = config.networking.hostName;
        runners = (import ./_forgejo-runners.nix).${host};
        images = import ./_forgejo-images.nix { inherit pkgs; };
        dindCacheImages = [
          "postgres:18"
          "gomicro/goose:3.26.0"
          "dxflrs/garage:v1.3.1"
          "dxflrs/garage:v2.6.0"
          "alpine:3.25"
          "ghcr.io/navikt/mock-oauth2-server:2.3.0"
          "ghcr.io/navikt/mock-oauth2-server:8.1.0"
          "ghcr.io/smocker-dev/smocker:latest"
        ];
        isVps = host == "vps";
        url = "https://forgejo.${config.nixicle.domains.root}/";

        toUuid =
          id:
          let
            hex = lib.concatMapStrings (c: lib.toLower (lib.toHexString (lib.strings.charToInt c))) (
              lib.stringToCharacters id
            );
          in
          lib.concatStringsSep "-" [
            (lib.substring 0 8 hex)
            (lib.substring 8 4 hex)
            (lib.substring 12 4 hex)
            (lib.substring 16 4 hex)
            (lib.substring 20 12 hex)
          ];

        nixMounts = [
          "-v /nix/store:/nix/store:ro"
          "-v /nix/var/nix/daemon-socket:/nix/var/nix/daemon-socket:ro"
        ];
        goCacheMount = dir: "-v /var/lib/forgejo-runner/${dir}:/go-cache";
        desktopCaps = lib.optionals (!isVps) [
          "--cpus=3"
          "--memory=12g"
          "--memory-swap=16g"
        ];
        vpsDindCaps = lib.optionals isVps [
          "--cpus=4"
          "--memory=5g"
        ];

        labelsFor =
          name: runner:
          {
            nix = [ "${name}:docker://forgejo-nix:latest" ];
            dind = [ "${name}:docker://forgejo-dind:latest" ];
            node = [
              "${name}:docker://data.forgejo.org/oci/node:22-bookworm"
              "ubuntu-latest:docker://data.forgejo.org/oci/node:22-bookworm"
            ];
          }
          .${runner.image};

        containerFor =
          runner:
          {
            nix = {
              valid_volumes = [
                "/nix/store"
                "/nix/var/nix/daemon-socket"
                "/var/lib/forgejo-runner/go-cache"
              ];
              options = lib.concatStringsSep " " (
                [ "--user ${images.jobUid}:${images.jobUid}" ]
                ++ nixMounts
                ++ [ (goCacheMount "go-cache") ]
                ++ desktopCaps
              );
            };
            dind = {
              privileged = true;
              valid_volumes = [
                "/nix/store"
                "/nix/var/nix/daemon-socket"
                "/var/lib/forgejo-runner/go-cache-dind"
              ]
              ++ lib.optional (!isVps) images.dindCacheDir;
              options = lib.concatStringsSep " " (
                nixMounts
                ++ [
                  (goCacheMount "go-cache-dind")
                  "-v /var/lib/docker"
                ]
                ++ lib.optional (!isVps) "-v ${images.dindCacheDir}:${images.dindCacheDir}:ro"
                ++ desktopCaps
                ++ vpsDindCaps
              );
            };
            node = { };
          }
          .${runner.image};
      in
      {
        # The host store mount hides the job images' bundled store paths.
        system.extraDependencies = [
          images.nix.hostTools
          images.dind.hostTools
        ];

        users = {
          users.forgejo-ci = {
            uid = lib.toInt images.jobUid;
            group = "forgejo-ci";
            isSystemUser = true;
          };
          groups.forgejo-ci.gid = lib.toInt images.jobUid;
        };

        sops.secrets.forgejo_runner_secret.sopsFile = lib.nixicle.secretsFile;
        sops.templates = lib.mapAttrs' (
          name: runner:
          lib.nameValuePair "forgejo-runner-${name}-token" {
            content = "${runner.id}${config.sops.placeholder.forgejo_runner_secret}";
          }
        ) runners;

        systemd = {
          tmpfiles.rules = [
            "Z /var/lib/forgejo-runner/go-cache - forgejo-ci forgejo-ci -"
          ]
          ++ lib.optional (!isVps) "d ${images.dindCacheDir} 0700 root root -";

          timers.forgejo-dind-cache = lib.mkIf (!isVps) {
            wantedBy = [ "timers.target" ];
            timerConfig = {
              OnBootSec = "5min";
              OnCalendar = "daily";
              Persistent = true;
            };
          };

          services = {
            docker.restartIfChanged = !isVps;
            forgejo-runner-images = {
              description = "Load the Forgejo Actions job images";
              restartIfChanged = !isVps;
              after = [ "docker.service" ];
              requires = [ "docker.service" ];
              path = [ config.virtualisation.docker.package ];
              serviceConfig = {
                Type = "oneshot";
                RemainAfterExit = true;
              };
              script = ''
                docker load < ${images.nix}
                docker load < ${images.dind}
              '';
            };
          }
          // lib.optionalAttrs (!isVps) {
            forgejo-dind-cache = {
              description = "Refresh the Forgejo DIND image archive";
              after = [
                "docker.service"
                "network-online.target"
              ];
              requires = [ "docker.service" ];
              wants = [ "network-online.target" ];
              path = [ config.virtualisation.docker.package ];
              serviceConfig = {
                Type = "oneshot";
                TimeoutStartSec = "15min";
                CacheDirectory = builtins.baseNameOf images.dindCacheDir;
                CacheDirectoryMode = "0700";
                Nice = 10;
                CPUWeight = 20;
                IOWeight = 20;
              };
              script = ''
                images=(${lib.escapeShellArgs dindCacheImages})
                for image in "''${images[@]}"; do
                  docker image pull "$image"
                done
                archive=$(mktemp "$CACHE_DIRECTORY/images.XXXXXX")
                trap 'rm -f "$archive"' EXIT
                docker image save --output "$archive" "''${images[@]}"
                mv -f "$archive" "$CACHE_DIRECTORY/images.tar"
              '';
            };
          }
          // lib.mapAttrs' (
            name: _:
            let
              deps = [
                "forgejo-runner-images.service"
              ]
              ++ lib.optional isVps "forgejo-runner-register.service";
            in
            lib.nameValuePair "forgejo-runner-${name}" {
              restartIfChanged = !isVps;
              after = deps;
              requires = deps;
            }
          ) runners;
        };

        services.forgejo-runner.instances = lib.mapAttrs (name: runner: {
          enable = true;
          secrets.server.connections.default.token_url =
            config.sops.templates."forgejo-runner-${name}-token".path;
          settings = {
            server.connections.default = {
              inherit url;
              uuid = toUuid runner.id;
            };
            runner = {
              inherit (runner) capacity;
              labels = labelsFor name runner;
              timeout = "1h";
            }
            // lib.optionalAttrs isVps { fetch_interval = "30s"; };
            cache.enabled = true;
            container = {
              force_pull = false;
            }
            // containerFor runner;
          };
        }) runners;
      };
  };
}

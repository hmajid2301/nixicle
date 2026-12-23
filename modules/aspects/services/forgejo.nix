{ den, ... }:
{
  den.aspects.forgejo = {
    includes = [ den.aspects.forgejo-runner ];

    persist.directories = [
      {
        directory = "/var/lib/forgejo";
        user = "forgejo";
        group = "forgejo";
        mode = "0750";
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
        cfg = config.services.forgejo;
        port = 5706;
        sshPort = 2222;
        domain = config.nixicle.domains.root;
        host = "forgejo.${domain}";
        oidcName = "pocketid";
        forgejoExe = lib.getExe cfg.package;
        forgejoEnv = {
          USER = cfg.user;
          HOME = cfg.stateDir;
          FORGEJO_WORK_DIR = cfg.stateDir;
          FORGEJO_CUSTOM = cfg.customDir;
        };

        forgejoMajor = "17";
        runnerHosts = import ./_forgejo-runners.nix;
      in
      {
        assertions = [
          {
            assertion = lib.versions.major cfg.package.version == forgejoMajor;
            message = "Forgejo major version changed to ${cfg.package.version}; back up, run `forgejo manager flush-queues`, then bump forgejoMajor.";
          }
        ];

        sops.secrets = {
          forgejo_oidc_client_secret = {
            owner = cfg.user;
            restartUnits = [ "forgejo-oidc.service" ];
          };
          forgejo_runner_secret = {
            owner = cfg.user;
            restartUnits = [ "forgejo-runner-register.service" ];
          };
        };

        networking.firewall.allowedTCPPorts = [ sshPort ];

        system.backup.objects.forgejo = {
          paths = [ cfg.stateDir ];
          exclude = [ "${cfg.stateDir}/data/tmp" ];
          timerConfig = {
            OnCalendar = "daily";
            RandomizedDelaySec = "2h";
            Persistent = true;
          };
        };

        systemd.services = {
          forgejo.restartIfChanged = false;
          forgejo.preStart =
            let
              theme = pkgs.fetchzip {
                url = "https://github.com/catppuccin/gitea/releases/download/v1.0.2/catppuccin-gitea.tar.gz";
                hash = "sha256-rZHLORwLUfIFcB6K9yhrzr+UwdPNQVSadsw6rg8Q7gs=";
                stripRoot = false;
              };
              forgejoThemeSrc = pkgs.fetchFromGitHub {
                owner = "cometship";
                repo = "gitea";
                # https://github.com/catppuccin/gitea/pull/92
                rev = "2f78bfc860871b2194c9f7c242e9afef59b6090c";
                hash = "sha256-nC4ijJsf1HW3vys3lq5akVT8+Wd9YDDI36vPtX6c5HY=";
              };
              palette = pkgs.fetchurl {
                url = "https://registry.npmjs.org/@catppuccin/palette/-/palette-1.7.1.tgz";
                hash = "sha256-P+v8jjt+Lww94n4n9zHVbn8XPpF+hXBFit0qBU7GScQ=";
              };
              forgejoTheme =
                pkgs.runCommand "catppuccin-mocha-lavender-forgejo.css"
                  {
                    nativeBuildInputs = [ pkgs.dart-sass ];
                  }
                  ''
                    mkdir -p node_modules/@catppuccin/palette
                    tar -xzf ${palette} -C node_modules/@catppuccin/palette --strip-components=1
                    cat > theme.scss <<'EOF'
                    @import "@catppuccin/palette/scss/mocha";
                    $accent: $lavender;
                    $isDark: true;
                    @import "${forgejoThemeSrc}/src/theme";
                    EOF
                    sass --no-source-map --quiet --load-path=node_modules theme.scss "$out"
                  '';
              header = pkgs.writeText "forgejo-header.tmpl" ''
                <style>
                  .ui.primary.button, .ui.primary.buttons .button {
                    background: var(--color-button);
                    color: var(--color-primary);
                    border: 1px solid var(--color-primary);
                  }
                  .ui.primary.button:hover, .ui.primary.buttons .button:hover,
                  .ui.primary.button:focus, .ui.primary.buttons .button:focus {
                    background: color-mix(in srgb, var(--color-primary) 18%, var(--color-button));
                    color: var(--color-primary);
                  }
                  .ui.warning.message, .ui.attached.warning.message,
                  .ui.yellow.message, .ui.attached.yellow.message {
                    background: color-mix(in srgb, var(--color-yellow) 12%, var(--color-body));
                    color: var(--color-yellow);
                    border-color: var(--color-yellow);
                  }
                </style>
              '';
            in
            lib.mkAfter ''
              rm -rf ${cfg.customDir}/public/assets
              mkdir -p ${cfg.customDir}/public/assets/css ${cfg.customDir}/templates/custom
              ln -s ${theme}/*.css ${cfg.customDir}/public/assets/css/
              ln -s ${forgejoTheme} ${cfg.customDir}/public/assets/css/theme-catppuccin-mocha-lavender-forgejo.css
              ln -sf ${header} ${cfg.customDir}/templates/custom/header.tmpl
            '';

          forgejo-dirs = {
            description = "Create Forgejo state directories";
            unitConfig.RequiresMountsFor = [ cfg.stateDir ];
            before = [
              "forgejo-secrets.service"
              "forgejo.service"
            ];
            requiredBy = [
              "forgejo-secrets.service"
              "forgejo.service"
            ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
            };
            script = ''
              install -d -m 0750 -o ${cfg.user} -g ${cfg.group} ${cfg.stateDir} ${cfg.customDir} ${cfg.customDir}/conf
            '';
          };

          forgejo-oidc = {
            description = "Configure the Pocket ID login source for Forgejo";
            after = [
              "forgejo.service"
              "pocket-id.service"
            ];
            requires = [ "forgejo.service" ];
            wantedBy = [ "multi-user.target" ];
            environment = forgejoEnv;
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              User = cfg.user;
              Group = cfg.group;
              WorkingDirectory = cfg.stateDir;
            };
            script = ''
              set -euo pipefail
              ${lib.getExe pkgs.curl} --fail --silent --show-error --retry 60 --retry-all-errors --retry-delay 2 --max-time 5 \
                https://${config.nixicle.domains.sso}/.well-known/openid-configuration >/dev/null
              secret="$(cat ${config.sops.secrets.forgejo_oidc_client_secret.path})"
              args=(
                --name ${oidcName}
                --provider openidConnect
                --key forgejo
                --secret "$secret"
                --auto-discover-url https://${config.nixicle.domains.sso}/.well-known/openid-configuration
                --scopes profile
                --scopes email
                --scopes groups
                --group-claim-name groups
                --admin-group forgejo_admins
                --skip-local-2fa
              )
              id="$(${forgejoExe} admin auth list | ${lib.getExe pkgs.gawk} -v n=${oidcName} '$2 == n { print $1 }')"
              if [ -n "$id" ]; then
                ${forgejoExe} admin auth update-oauth --id "$id" "''${args[@]}"
              else
                ${forgejoExe} admin auth add-oauth "''${args[@]}"
              fi
            '';
          };

          forgejo-runner-register = {
            description = "Register the Forgejo Actions runner";
            restartIfChanged = false;
            after = [ "forgejo.service" ];
            requires = [ "forgejo.service" ];
            environment = forgejoEnv;
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              User = cfg.user;
              Group = cfg.group;
              WorkingDirectory = cfg.stateDir;
              UMask = "0077";
            };
            script = ''
              secret="$(cat ${config.sops.secrets.forgejo_runner_secret.path})"
              ${lib.concatStrings (
                lib.concatLists (
                  lib.mapAttrsToList (
                    runnerHost: runners:
                    lib.mapAttrsToList (name: runner: ''
                      ${forgejoExe} forgejo-cli actions register \
                        --name ${runnerHost}-${name} \
                        --labels ${name} \
                        --secret "${runner.id}$secret"
                    '') runners
                  ) runnerHosts
                )
              )}
            '';
          };
        };
        services = {
          forgejo = {
            enable = true;
            package = pkgs.forgejo;
            database = {
              type = "postgres";
              socket = "/run/postgresql";
            };
            lfs.enable = true;
            settings = {
              DEFAULT.APP_NAME = "Forgejo";
              server = {
                HTTP_ADDR = "127.0.0.1";
                HTTP_PORT = port;
                DOMAIN = host;
                ROOT_URL = "https://${host}/";
                START_SSH_SERVER = true;
                BUILTIN_SSH_SERVER_USER = "git";
                SSH_DOMAIN = "git.${domain}";
                SSH_PORT = sshPort;
                SSH_LISTEN_PORT = sshPort;
              };
              session.COOKIE_SECURE = true;
              service = {
                DISABLE_REGISTRATION = false;
                ALLOW_ONLY_EXTERNAL_REGISTRATION = true;
                SHOW_REGISTRATION_BUTTON = false;
                ENABLE_INTERNAL_SIGNIN = false;
                ENABLE_BASIC_AUTHENTICATION = false;
              };
              openid = {
                ENABLE_OPENID_SIGNIN = false;
                ENABLE_OPENID_SIGNUP = false;
              };
              oauth2_client = {
                ENABLE_AUTO_REGISTRATION = true;
                USERNAME = "preferred_username";
                ACCOUNT_LINKING = "auto";
                UPDATE_AVATAR = true;
              };
              actions.ENABLED = true;
              "cron.delete_repo_archives" = {
                ENABLED = true;
                RUN_AT_START = true;
                SCHEDULE = "@every 24h";
              };
              "repository.pull-request".DEFAULT_MERGE_STYLE = "rebase";
              ui = {
                DEFAULT_THEME = "catppuccin-mocha-lavender";
                THEMES = "forgejo-auto,forgejo-light,forgejo-dark,catppuccin-latte-lavender,catppuccin-frappe-lavender,catppuccin-macchiato-lavender,catppuccin-mocha-lavender,catppuccin-mocha-lavender-forgejo";
              };
            };
          };

          postgresql = {
            ensureDatabases = [ "forgejo" ];
            ensureUsers = [
              {
                name = "forgejo";
                ensureDBOwnership = true;
              }
            ];
          };

          traefik.dynamicConfigOptions.http = lib.nixicle.mkTraefikService {
            name = "forgejo";
            inherit port domain;
          };
        };
      };
  };
}

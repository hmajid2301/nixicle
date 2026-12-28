_: {
  den.aspects.crowdsec = {
    persist.directories = [
      {
        directory = "/var/lib/crowdsec";
        user = "crowdsec";
        group = "crowdsec";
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
      let
        cfg = config.nixicle.crowdsec;
        yaml = pkgs.formats.yaml { };

        allowlistYaml = yaml.generate "nixicle-allowlist.yaml" {
          name = "nixicle/allowlist";
          description = "Whitelist own host and private ranges";
          whitelist = {
            reason = "trusted self and private traffic";
            ip = lib.filter (e: !lib.hasInfix "/" e) cfg.allowlist;
            cidr = [
              "127.0.0.0/8"
              "10.0.0.0/8"
              "172.16.0.0/12"
              "192.168.0.0/16"
              "100.64.0.0/10"
            ]
            ++ (lib.filter (e: lib.hasInfix "/" e) cfg.allowlist);
          }
          // lib.optionalAttrs (cfg.allowlistUris != [ ]) {
            expression = map (uri: "evt.Parsed.request == '${uri}'") cfg.allowlistUris;
          };
        };

        atticCacheRequest = "(evt.Parsed.traefik_router_name == 'attic@file' && (evt.Meta.http_path matches '^/main/[0-9abcdfghijklmnpqrsvwxyz]{32}[.]narinfo$' || evt.Meta.http_path matches '^/main/nar/[0-9abcdfghijklmnpqrsvwxyz]{32}[.]nar$'))";

        httpProbing = {
          type = "leaky";
          name = "crowdsecurity/http-probing";
          description = "Detect site scanning/probing from a single ip";
          filter = "evt.Meta.service == 'http' && evt.Meta.http_status in ['404', '403', '400'] && evt.Parsed.static_ressource == 'false' && !(evt.Meta.http_path startsWith '/api/document')";
          groupby = "evt.Meta.source_ip + '/' + evt.Parsed.target_fqdn";
          distinct = "evt.Meta.http_path";
          capacity = 100;
          reprocess = true;
          leakspeed = "10s";
          blackhole = "5m";
          labels = {
            remediation = true;
            classification = [ "attack.T1595" ];
            behavior = "http:scan";
            label = "HTTP Probing";
            spoofable = 0;
            service = "http";
            confidence = 1;
          };
        };

        httpCrawl = {
          type = "leaky";
          name = "crowdsecurity/http-crawl-non_statics";
          description = "Detect aggressive crawl on non static resources";
          filter = "evt.Meta.log_type in ['http_access-log', 'http_error-log'] && evt.Parsed.static_ressource == 'false' && evt.Parsed.verb in ['GET', 'HEAD']";
          distinct = "evt.Parsed.file_name";
          leakspeed = "1s";
          capacity = 200;
          cache_size = 5;
          groupby = "evt.Meta.source_ip + '/' + evt.Parsed.target_fqdn";
          blackhole = "1m";
          labels = {
            confidence = 1;
            spoofable = 0;
            classification = [ "attack.T1595" ];
            behavior = "http:crawl";
            service = "http";
            label = "Aggressive Crawl";
            remediation = true;
          };
        };

        mcpRequest = "evt.Meta.http_path matches '^/mcp([/?]|$)'";

        authBf = status: {
          type = "leaky";
          name = "LePresidente/http-generic-${status}-bf";
          description = "Detect generic ${status} authorization error brute force";
          filter = "evt.Meta.log_type == 'http_access-log' && evt.Parsed.verb == 'POST' && evt.Meta.http_status == '${status}'";
          groupby = "evt.Meta.source_ip";
          capacity = 5;
          leakspeed = "10s";
          blackhole = "1m";
          labels = {
            confidence = 3;
            spoofable = 0;
            classification = [ "attack.T1110" ];
            behavior = "http:bruteforce";
            label = "HTTP Bruteforce";
            service = "http";
            remediation = true;
          };
        };

        tunedHttpGenericBf = pkgs.writeText "http-generic-bf.yaml" (
          lib.concatMapStringsSep "\n---\n" builtins.toJSON [
            (
              authBf "401"
              // {
                name = "crowdsecurity/http-generic-bf";
                description = "Detect generic http brute force";
                filter = "evt.Meta.service == 'http' && evt.Meta.sub_type == 'auth_fail'";
              }
            )
            (authBf "401" // { filter = "${(authBf "401").filter} && !(${mcpRequest})"; })
            (authBf "403" // { filter = "${(authBf "403").filter} && !(${mcpRequest})"; })
          ]
        );
        mcpAuthBf = yaml.generate "mcp-auth-bf.yaml" (
          authBf "401"
          // {
            name = "nixicle/mcp-auth-bf";
            description = "Detect MCP authorization brute force, allowing OAuth handshake bursts";
            filter = "evt.Meta.log_type == 'http_access-log' && evt.Parsed.verb == 'POST' && evt.Meta.http_status in ['401', '403'] && ${mcpRequest}";
            capacity = 50;
            leakspeed = "1s";
          }
        );

        tunedHttpProbing = yaml.generate "http-probing.yaml" (
          httpProbing // { filter = "${httpProbing.filter} && !${atticCacheRequest}"; }
        );
        tunedHttpCrawl = yaml.generate "http-crawl-non_statics.yaml" (
          httpCrawl // { filter = "${httpCrawl.filter} && !${atticCacheRequest}"; }
        );
        atticHttpProbing = yaml.generate "attic-probing.yaml" (
          httpProbing
          // {
            name = "nixicle/attic-probing";
            description = "Detect excessive Attic cache misses";
            filter = "${httpProbing.filter} && ${atticCacheRequest}";
            capacity = 1000;
            leakspeed = "100ms";
          }
        );
        atticHttpCrawl = yaml.generate "attic-crawl.yaml" (
          httpCrawl
          // {
            name = "nixicle/attic-crawl";
            description = "Detect excessive Attic cache downloads";
            filter = "${httpCrawl.filter} && ${atticCacheRequest}";
            capacity = 2000;
            leakspeed = "50ms";
          }
        );
      in
      {
        options.nixicle.crowdsec.allowlist = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = ''
            Extra IPs or CIDRs CrowdSec should never ban (private and CGNAT
            ranges are always whitelisted).
          '';
          example = [ "82.165.193.60" ];
        };

        options.nixicle.crowdsec.allowlistUris = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = ''
            URL paths CrowdSec should never alert on, regardless of source
            IP. Useful for endpoints that legitimately return 403s to
            dynamic-IP clients, e.g. attic pushes with stale credentials.
          '';
          example = [ "/api/add" ];
        };

        config = {
          sops.secrets.crowdsec_enroll_key = { };
          sops.secrets.crowdsec_bouncer_key = { };

          environment.etc = {
            # Stable filenames prevent duplicate parsers after updates.
            "crowdsec/parsers/s02-enrich/nixicle-allowlist.yaml".source = allowlistYaml;
            "crowdsec/scenarios/nixicle-attic-probing.yaml".source = atticHttpProbing;
            "crowdsec/scenarios/nixicle-attic-crawl.yaml".source = atticHttpCrawl;
            "crowdsec/scenarios/nixicle-mcp-auth-bf.yaml".source = mcpAuthBf;
          };
          systemd = {
            services = {
              crowdsec = {
                restartTriggers = [
                  allowlistYaml
                  tunedHttpProbing
                  tunedHttpCrawl
                  atticHttpProbing
                  atticHttpCrawl
                  tunedHttpGenericBf
                  mcpAuthBf
                ];
                serviceConfig = {
                  NoNewPrivileges = true;
                  PrivateTmp = true;
                  PrivateDevices = true;
                  ProtectHome = true;
                  ProtectKernelTunables = true;
                  ProtectKernelModules = true;
                  RestrictSUIDSGID = true;
                  LockPersonality = true;
                  RestrictNamespaces = true;
                  RestrictRealtime = true;
                  SystemCallArchitectures = "native";
                  ExecStartPre = lib.mkAfter [
                    (pkgs.writeShellScript "crowdsec-tune-scenarios" ''
                      set -euo pipefail
                      ${lib.getExe' pkgs.coreutils "install"} -m 600 \
                        ${tunedHttpProbing} /var/lib/crowdsec/state/hub/scenarios/crowdsecurity/http-probing.yaml
                      ${lib.getExe' pkgs.coreutils "install"} -m 600 \
                        ${tunedHttpCrawl} /var/lib/crowdsec/state/hub/scenarios/crowdsecurity/http-crawl-non_statics.yaml
                      ${lib.getExe' pkgs.coreutils "install"} -m 600 \
                        ${tunedHttpGenericBf} /var/lib/crowdsec/state/hub/scenarios/crowdsecurity/http-generic-bf.yaml
                    '')
                  ];
                };
              };

              crowdsec-firewall-bouncer = {
                serviceConfig = {
                  DynamicUser = lib.mkForce false;
                  NoNewPrivileges = true;
                  PrivateTmp = true;
                  PrivateDevices = true;
                  ProtectHome = true;
                  ProtectKernelLogs = true;
                  ProtectKernelTunables = true;
                  ProtectControlGroups = true;
                  ProtectKernelModules = true;
                  RestrictSUIDSGID = true;
                  LockPersonality = true;
                  RestrictNamespaces = true;
                  RestrictRealtime = true;
                  SystemCallArchitectures = "native";
                  ExecStartPre = lib.mkBefore [
                    (pkgs.writeShellScript "wait-for-crowdsec-lapi" ''
                      set -euo pipefail
                      for i in $(seq 1 60); do
                        if ${lib.getExe pkgs.curl} -fsS http://127.0.0.1:8081/health >/dev/null 2>&1; then
                          exit 0
                        fi
                        sleep 1
                      done
                      echo "CrowdSec local API not ready" >&2
                      exit 1
                    '')
                  ];
                };
                after = [ "crowdsec-register-firewall-bouncer.service" ];
                requires = [ "crowdsec-register-firewall-bouncer.service" ];
              };

              crowdsec-register-firewall-bouncer = {
                description = "Register the CrowdSec firewall bouncer API key";
                wantedBy = [ "multi-user.target" ];
                after = [ "crowdsec.service" ];
                wants = [ "crowdsec.service" ];
                serviceConfig = {
                  Type = "oneshot";
                  NoNewPrivileges = true;
                  PrivateTmp = true;
                  ProtectHome = true;
                  ProtectKernelLogs = true;
                  ProtectKernelTunables = true;
                  ProtectControlGroups = true;
                  ProtectKernelModules = true;
                  RestrictSUIDSGID = true;
                  LockPersonality = true;
                  RestrictNamespaces = true;
                  RestrictRealtime = true;
                  SystemCallArchitectures = "native";
                };
                path = [ config.services.crowdsec.package ];
                script = ''
                  set -euo pipefail
                  name="crowdsec-firewall-bouncer"
                  key="$(cat ${config.sops.secrets.crowdsec_bouncer_key.path})"
                  cscli -c /etc/crowdsec/config.yaml bouncers delete "$name" --ignore-missing >/dev/null
                  cscli -c /etc/crowdsec/config.yaml bouncers add "$name" --key "$key" --output raw >/dev/null
                '';
              };
            };
          };

          services.crowdsec-firewall-bouncer = {
            enable = true;
            registerBouncer.enable = false;
            secrets.apiKeyPath = config.sops.secrets.crowdsec_bouncer_key.path;
          };

          services.crowdsec = {
            enable = true;
            hub.collections = [
              "crowdsecurity/linux"
              "crowdsecurity/sshd"
              "crowdsecurity/traefik"
            ];
            settings = {
              config = {
                config_paths.data_dir = "/var/lib/crowdsec/state";
                api = {
                  server = {
                    enable = true;
                    listen_uri = "127.0.0.1:8081";
                    online_client.credentials_path = "/var/lib/crowdsec/state/online_api_credentials.yaml";
                  };
                  client.credentials_path = "/var/lib/crowdsec/state/lapi-secrets.yaml";
                };
              };
              console.enrollKeyFile = config.sops.secrets.crowdsec_enroll_key.path;
              acquisitions = [
                {
                  source = "journalctl";
                  journalctl_filter = [ "_SYSTEMD_UNIT=sshd.service" ];
                  labels.type = "syslog";
                }
                {
                  source = "journalctl";
                  journalctl_filter = [ "_SYSTEMD_UNIT=traefik.service" ];
                  labels.type = "traefik";
                }
              ];
            };
          };
        };
      };
  };
}

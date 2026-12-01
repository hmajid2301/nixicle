_: {
  den.aspects.postgresql = {
    persist.directories = [
      "/var/lib/postgresql"
      "/var/backup/postgresql"
    ];
    nixos =
      {
        config,
        pkgs,
        ...
      }:
      {
        system.backup.objects.postgresql-dumps = {
          paths = [ "/var/backup/postgresql" ];
          backupPrepareCommand = "systemctl start postgresqlBackup.service";
        };
        sops = {
          secrets.postgres_terraform_password = { };

          templates."terraform-password.sql" = {
            content = ''
              ALTER ROLE terraform WITH PASSWORD '${config.sops.placeholder.postgres_terraform_password}';
            '';
            owner = "postgres";
            restartUnits = [ "postgresql-terraform-password.service" ];
          };

          templates."init.sql" = {
            content = ''
              CREATE USER terraform WITH PASSWORD '${config.sops.placeholder.postgres_terraform_password}';
              CREATE DATABASE terraform;
              GRANT ALL PRIVILEGES ON DATABASE terraform TO terraform;
              ALTER DATABASE terraform OWNER TO terraform;
              \c terraform;
              GRANT ALL ON SCHEMA public TO terraform;
              GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA public TO terraform;
            '';
            owner = "postgres";
          };
        };

        systemd.services.postgresql-terraform-password = {
          description = "Sync the terraform role password from sops";
          after = [ "postgresql-setup.service" ];
          requires = [ "postgresql.service" ];
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            User = "postgres";
          };
          script = ''
            ${config.services.postgresql.package}/bin/psql -v ON_ERROR_STOP=1 -q -f ${
              config.sops.templates."terraform-password.sql".path
            }
          '';
        };

        systemd.targets.postgresql-ready = {
          description = "PostgreSQL is ready";
          after = [ "postgresql.service" ];
          requires = [ "postgresql.service" ];
          wantedBy = [ "multi-user.target" ];
        };

        services = {
          traefik.dynamicConfigOptions.tcp = {
            middlewares.tailnet-only.ipAllowList.sourceRange = [
              "100.64.0.0/10"
              "fd7a:115c:a1e0::/48"
            ];
            routers.tofu-state = {
              entryPoints = [ "websecure" ];
              rule = "HostSNI(`tofu-state.${config.nixicle.domains.homelab}`)";
              middlewares = [ "tailnet-only" ];
              service = "tofu-state";
              tls.certResolver = "letsencrypt";
            };
            services.tofu-state.loadBalancer.servers = [ { address = "127.0.0.1:5432"; } ];
          };

          postgresql = {
            enable = true;
            package = pkgs.postgresql_18;
            authentication = pkgs.lib.mkOverride 10 ''
              #type database DBuser origin-address auth-method
              local all       all                     peer
              host  all       all     127.0.0.1/32   scram-sha-256
              host  all       all     ::1/128        scram-sha-256
            '';
            initialScript = config.sops.templates."init.sql".path;
          };

          postgresqlBackup = {
            enable = true;
            backupAll = true;
            startAt = [ ];
          };
        };

      };
  };
}

# services

Use `atuin.nix` (minimal) and `gotify.nix` or `hister.nix` (secrets, backups) as templates.
A service is only deployed once its aspect is in a host's `includes`
(`hosts/vps/default.nix`, `hosts/nas/default.nix`).

## Checklist

- Routing: `services.traefik.dynamicConfigOptions.http = lib.nixicle.mkTraefikService { name; port; ... };`
  - The default domain is `homelab` and gets the `tailnet-only` middleware.
    Pass `domain = config.nixicle.domains.root;` only for public services.
  - `auth = true` puts it behind tinyauth.
- State: list data directories in `persist.directories`.
- Backups: `system.backup.objects.<name>.paths = [ ... ];` (`system/backup.nix`).
  Postgres databases are dumped before the restic run by `postgresql.nix`.
- Database: `services.postgresql.ensureDatabases` / `ensureUsers` in the service's aspect.
- Secrets: `sops.secrets.<name>` with `sopsFile = lib.nixicle.secretsFile` (or the
  host's `secrets.yaml`), referenced via `config.sops.secrets.<name>.path`. Set
  `owner`/`group`/`mode` for the service user. Edit with `sops <file>`; after changing
  `.sops.yaml` recipients run `task sops:update`. Never print secrets.
- SSO: OIDC clients are OpenTofu resources in `infra/opentofu/pocketid.tf`
  (`oidc_apps`), applied separately from the NixOS deploy.

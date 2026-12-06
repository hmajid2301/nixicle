{ lib, inputs }:
let
  inherit (inputs) deploy-rs;

  extendedLib = lib.extend (
    self: _super: {
      nixicle = import ./. {
        inherit inputs;
        lib = self;
      };
    }
  );
in
rec {
  inherit extendedLib;

  secretsFile = ../modules/secrets.yaml;

  authorizedKeys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKuM4bCeJq0XQ1vd/iNK650Bu3wPVKQTSB0k2gsMKhdE hello@haseebmajid.dev"
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINP5gqbEEj+pykK58djSI1vtMtFiaYcygqhHd3mzPbSt hello@haseebmajid.dev"
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDwAamg3cSHP+91grc7qmrwNoPpbxD/IMi8MhqpptuM2 hello@haseebmajid.dev"
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBZsm7CzZ50x8eaUrXaMmNRE2J9qK9E9X9vFHuv04E1V hello@haseebmajid.dev"
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICLrECFz5PQ5D2+QXomsLK9HcZhHzcBUIDGkiI94c6Ux hello@haseebmajid.dev"
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDuNpCUillp0oM7vFWpEf+EARQusfdOH2Sy1RlSDdDxr hello@haseebmajid.dev"
  ];

  deployKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILu/7YsjNoEsT6kP4wpSmkz+UutAfl3vkRleVfKv8lRk forgejo-actions-deploy@nixicle";

  nixicleOverlay = final: _prev: {
    nixicle =
      importPackages final "${inputs.nixicle-assets}/packages" // importPackages final ../packages;
  };

  overlays = {
    nur = inputs.nur.overlays.default;
    niri = inputs.niri.overlays.niri;
    nix-topology = inputs.nix-topology.overlays.default;
    zjstatus = _final: prev: {
      zjstatus = inputs.zjstatus.packages.${prev.stdenv.hostPlatform.system}.default;
    };
    nixicle = nixicleOverlay;
    haskell-fixes = _final: prev: {
      haskellPackages = prev.haskellPackages.override (old: {
        overrides = lib.composeExtensions (old.overrides or (_: _: { })) (
          _: hsuper: {
            spdx = prev.haskell.lib.compose.doJailbreak hsuper.spdx;
            language-docker = prev.haskell.lib.compose.doJailbreak hsuper.language-docker;
          }
        );
      });
    };
  };

  allowUnfreePredicate = pkg: builtins.elem (lib.getName pkg) (import ./unfree-packages.nix);

  importPackages =
    pkgs: dir:
    let
      entries = builtins.readDir dir;
      processEntry =
        name: type:
        if type == "directory" && builtins.pathExists (dir + "/${name}/default.nix") then
          { ${name} = pkgs.callPackage (dir + "/${name}") { inherit inputs; }; }
        else
          { };
    in
    lib.foldl' (acc: entry: acc // entry) { } (lib.mapAttrsToList processEntry entries);

  mkDeploy =
    {
      self,
      overrides ? { },
    }:
    let
      hosts = self.nixosConfigurations or { };
      names = builtins.attrNames hosts;
      nodes = lib.foldl (
        result: name:
        let
          host = hosts.${name};
          normalUsers = lib.filterAttrs (_: u: u.isNormalUser or false) (host.config.users.users or { });
          user = if normalUsers == { } then null else builtins.head (builtins.attrNames normalUsers);
          inherit (host.pkgs.stdenv.hostPlatform) system;
        in
        result
        // {
          ${name} = (overrides.${name} or { }) // {
            hostname = overrides.${name}.hostname or "${name}";
            profiles = (overrides.${name}.profiles or { }) // {
              system = {
                path = deploy-rs.lib.${system}.activate.nixos host;
              }
              // lib.optionalAttrs (user != null) {
                user = "root";
                sshUser = user;
              }
              // (overrides.${name}.profiles.system or { });
            };
          };
        }
      ) { } names;
    in
    {
      inherit nodes;
    };

  domains = {
    root = "haseebmajid.dev";
    homelab = "homelab.haseebmajid.dev";
    sso = "id.haseebmajid.dev";
  };

  adminEmail = "hello@haseebmajid.dev";

  mkTraefikService =
    {
      name,
      port,
      subdomain ? name,
      domain ? domains.homelab,
      entryPoints ? [ "websecure" ],
      certResolver ? "letsencrypt",
      auth ? false,
      host ? null,
      middlewares ? [ ],
      extraRouterConfig ? { },
      extraServiceConfig ? { },
    }:
    let
      homelabOnly = domain == domains.homelab && !(extraRouterConfig ? rule);
      allMiddlewares = lib.unique (
        (lib.optional homelabOnly "tailnet-only") ++ (lib.optional auth "tinyauth") ++ middlewares
      );
      serverHost = if host == null then "localhost" else host;
    in
    {
      routers.${name} = lib.mkMerge [
        {
          inherit entryPoints;
          rule = lib.mkDefault "Host(`${subdomain}.${domain}`)";
          service = name;
          tls.certResolver = certResolver;
          middlewares = lib.mkDefault allMiddlewares;
        }
        extraRouterConfig
      ];
      services.${name} = lib.mkMerge [
        {
          loadBalancer.servers = lib.mkDefault [ { url = "http://${serverHost}:${toString port}"; } ];
        }
        extraServiceConfig
      ];
    };

  # Convenience wrapper kept for existing callers; equivalent to
  # mkTraefikService with auth = true (prepends the tinyauth middleware).
  mkAuthenticatedTraefikService = args: mkTraefikService (args // { auth = true; });
}

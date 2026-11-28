_: {
  den.aspects.docker = {
    persist.directories = [
      {
        directory = "/var/lib/docker";
        user = "root";
        group = "root";
        mode = "0755";
      }
    ];

    nixos =
      { pkgs, ... }:
      let
        # Rootful containers egress as this host's tailnet identity, so Tailscale
        # SSH would let any CI job into other hosts. Jobs that need the tailnet
        # run their own tailscaled. raw PREROUTING runs before Docker's and
        # Tailscale's forward chains.
        tailnetSsh = op: suffix: ''
          for i in docker0 'br-+'; do
            iptables -t raw ${op} PREROUTING -i "$i" -d 100.64.0.0/10 -p tcp --dport 22 -j DROP${suffix}
            ip6tables -t raw ${op} PREROUTING -i "$i" -d fd7a:115c:a1e0::/48 -p tcp --dport 22 -j DROP${suffix}
          done
        '';
        removeTailnetSsh = tailnetSsh "-D" " 2>/dev/null || true";
      in
      {
        virtualisation = {
          docker = {
            enable = true;
            enableOnBoot = true;
            autoPrune.enable = true;
            storageDriver = "btrfs";
            daemon.settings = {
              default-address-pools = [
                {
                  base = "172.16.0.0/12";
                  size = 24;
                }
              ];
            };
            rootless = {
              enable = true;
              setSocketVariable = true;
              daemon.settings = {
                default-address-pools = [
                  {
                    base = "172.16.0.0/12";
                    size = 24;
                  }
                ];
              };
            };
          };
          oci-containers.backend = "docker";
        };

        networking.firewall = {
          trustedInterfaces = [
            "docker0"
            "docker_gwbridge"
          ];
          extraCommands = removeTailnetSsh + tailnetSsh "-I" "";
          extraStopCommands = removeTailnetSsh;
        };

        environment.systemPackages = with pkgs; [
          docker-compose
        ];
      };
  };
}

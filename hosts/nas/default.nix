{
  den,
  inputs,
  ...
}:
{
  flake-file.inputs.nixos-facter-modules.url = "github:numtide/nixos-facter-modules";

  den.aspects.nas = {
    includes = [
      den.aspects.performance-base
      den.aspects.server
      den.aspects.server-admin
      den.aspects.boot-secure # LUKS+TPM2 secure boot (includes den.aspects.boot)
      den.aspects.impermanence # ephemeral btrfs root, /persist for state
      den.aspects.attic-cache
      den.aspects.backup-restic
      den.aspects.fish
      den.aspects.tailscale
      den.aspects.nixflix
      den.aspects.otel-collector-forwarder
    ];

    persist.directories = [
      "/var/lib/samba"
      "/var/lib/nfs"
      "/var/lib/docker" # stash image + container state
    ];

    homeManager = _: {
      home.stateVersion = "26.05";
    };

    nixos =
      {
        lib,
        pkgs,
        ...
      }:
      {
        imports = [
          ./hardware-configuration.nix
          ./disks.nix
          ./storage.nix
          ./nfs.nix
          ./samba.nix
          ./health.nix
          ./backup.nix
          inputs.nixos-facter-modules.nixosModules.facter
          { config.facter.reportPath = ./facter.json; }
        ];

        sops.defaultSopsFile = ./secrets.yaml;

        nix.settings = {
          trusted-users = [
            "root"
            "@wheel"
          ];
          experimental-features = [
            "nix-command"
            "flakes"
          ];
        };

        nixicle.serverAdmin = {
          enable = true;
          extraGroups = [
            "wheel"
            "media"
            "docker"
          ];
          uid = 1000;
          mediaGid = 3000;
          shell = pkgs.fish;
          sudo = {
            execWheelOnly = true;
            wheelNeedsPassword = false;
          };
        };

        networking = {
          hostName = "nas";
          useDHCP = lib.mkDefault true;

          hostId = "5e0a6087";
          firewall.allowedTCPPorts = [ 22 ];
        };

        boot = {
          supportedFilesystems = [ "zfs" ];
          zfs = {
            extraPools = [ "main" ];

            forceImportRoot = false;
            forceImportAll = false;
          };
        };

        hardware.graphics = {
          enable = true;
          extraPackages = [ pkgs.intel-media-driver ];
        };

        virtualisation.docker = {
          enable = true;
          enableOnBoot = true;
        };

        services.openssh = {
          enable = true;
          settings = {
            PasswordAuthentication = false;
            PermitRootLogin = "prohibit-password";
          };
        };

        services.zfs = {
          autoScrub = {
            enable = true;
            pools = [ "main" ];
            interval = "monthly";
          };
          trim.enable = false;
        };

        nixflix = {
          globals.gids = {
            media = 3000;
            autobrr = 188;
            cross-seed = 183;
            jellyfin = 146;
            prowlarr = 287;
            recyclarr = 269;
            seerr = 250;
          };
          mediaDir = lib.mkForce "/mnt/main/main-encrypted/homelab/media";
          stateDir = lib.mkForce "/persist/nixflix";
          downloadsDir = lib.mkForce "/persist/nixflix/downloads";
          maintainerr.enable = true;
        };

        environment.etc = {
          "tmpfiles.d/10-nixflix.conf" = lib.mkForce {
            text = ''
              d /persist/nixflix 0775 root media - -
              d /persist/nixflix/downloads 0775 root media - -
            '';
          };
          "tmpfiles.d/10-sonarr.conf" = lib.mkForce {
            text = "d /persist/nixflix/sonarr 0775 root media - -\n";
          };
          "tmpfiles.d/10-radarr.conf" = lib.mkForce {
            text = "d /persist/nixflix/radarr 0775 root media - -\n";
          };
        };

        systemd = {
          sockets.jellyfin-tailnet = {
            wantedBy = [ "sockets.target" ];
            socketConfig = {
              ListenStream = "100.67.1.66:8096";
              BindToDevice = "tailscale0";
              FreeBind = true;
              IPAddressDeny = "any";
              IPAddressAllow = "100.96.71.17/32";
            };
          };

          services.jellyfin-tailnet.serviceConfig = {
            ExecStart = "${pkgs.systemd}/lib/systemd/systemd-socket-proxyd 127.0.0.1:8096";
            DynamicUser = true;
          };

          sockets.prowlarr-tailnet = {
            wantedBy = [ "sockets.target" ];
            socketConfig = {
              ListenStream = "100.67.1.66:19696";
              BindToDevice = "tailscale0";
              FreeBind = true;
              IPAddressDeny = "any";
              IPAddressAllow = "100.96.71.17/32";
            };
          };

          services.prowlarr-tailnet.serviceConfig = {
            ExecStart = "${pkgs.systemd}/lib/systemd/systemd-socket-proxyd 127.0.0.1:9696";
            DynamicUser = true;
          };

          tmpfiles.rules = [
            "d /mnt/main/main-encrypted 0770 root media - -"
            "d /mnt/main/main-encrypted/homelab 0770 root media - -"
          ];
        };

        environment.systemPackages = with pkgs; [
          docker-compose
          git
          hdparm
          jq
          lsof
          rsync
          tmux
          vim
          zfs
        ];

        users.users.haseeb = {
          extraGroups = [ "docker" ];
          openssh.authorizedKeys.keys = [ lib.nixicle.deployKey ];
        };

        home-manager.users.haseeb.home.stateVersion = "26.05";
        system.stateVersion = "26.05";
      };
  };
}

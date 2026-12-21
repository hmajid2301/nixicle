{ pkgs }:
let
  jobUid = "2000";
  dindCacheDir = "/var/cache/forgejo-runner-dind";

  baseTools = with pkgs; [
    bashInteractive
    coreutils
    findutils
    gnugrep
    gnused
    gawk
    gnutar
    gzip
    xz
    zstd
    curl
    jq
    git
    openssh
    nix
    nodejs
    cacert
    skopeo
  ];

  dindStart = pkgs.writeShellScriptBin "dind-start" ''
    set -eu
    mountpoint -q /sys/kernel/security || mount -t securityfs none /sys/kernel/security || true
    if [ -f /sys/fs/cgroup/cgroup.controllers ]; then
      mkdir -p /sys/fs/cgroup/init
      xargs -rn1 < /sys/fs/cgroup/cgroup.procs > /sys/fs/cgroup/init/cgroup.procs || true
      sed -e 's/ / +/g' -e 's/^/+/' < /sys/fs/cgroup/cgroup.controllers \
        > /sys/fs/cgroup/cgroup.subtree_control || true
    fi
    mount --make-rshared /
    mkdir -p /var/run
    setsid dockerd --host unix:///var/run/docker.sock > /tmp/dockerd.log 2>&1 < /dev/null &
    for _ in $(seq 60); do
      if docker info > /dev/null 2>&1; then
        archive=${dindCacheDir}/images.tar
        if [ -r "$archive" ] && [ -n "$(find "$archive" -mtime -2 -print)" ]; then
          timeout --kill-after=5s 30s docker image load --quiet --input "$archive" \
            || echo 'DIND image cache unavailable; using normal pulls' >&2
        fi
        exit 0
      fi
      sleep 1
    done
    cat /tmp/dockerd.log
    exit 1
  '';

  mkJobImage =
    {
      name,
      tools,
      user,
      home,
    }:
    let
      env = pkgs.buildEnv {
        name = "${name}-job-tools";
        paths = tools;
        pathsToLink = [
          "/bin"
          "/etc/ssl"
        ];
      };
    in
    (pkgs.dockerTools.buildImage {
      inherit name;
      tag = "latest";
      extraCommands = ''
        mkdir -p etc/nix usr/bin root var/lib/docker
        mkdir -m 1777 tmp workspace
        ln -s ${env}/bin bin
        ln -s ${env}/bin sbin
        ln -s ${env}/bin/env usr/bin/env
        ln -s ${env}/etc/ssl etc/ssl
        echo "root:x:0:0::/root:/bin/sh" > etc/passwd
        echo "ci:x:${jobUid}:${jobUid}::/tmp:/bin/sh" >> etc/passwd
        echo "root:x:0:" > etc/group
        echo "ci:x:${jobUid}:" >> etc/group
        echo "docker:x:998:" >> etc/group
        echo "hosts: files dns" > etc/nsswitch.conf
        echo "experimental-features = nix-command flakes" > etc/nix/nix.conf
      '';
      config = {
        User = user;
        WorkingDir = "/tmp";
        Env = [
          "PATH=/bin"
          "HOME=${home}"
          "NIX_REMOTE=daemon"
          "GOMODCACHE=/go-cache/pkg/mod"
          "GOCACHE=/go-cache/build"
          "SSL_CERT_FILE=/etc/ssl/certs/ca-bundle.crt"
          "NIX_SSL_CERT_FILE=/etc/ssl/certs/ca-bundle.crt"
        ];
      };
    })
    // {
      hostTools = env;
    };
in
{
  inherit jobUid dindCacheDir;

  nix = mkJobImage {
    name = "forgejo-nix";
    tools = baseTools;
    user = "${jobUid}:${jobUid}";
    home = "/tmp";
  };

  dind = mkJobImage {
    name = "forgejo-dind";
    tools =
      baseTools
      ++ (with pkgs; [
        docker
        iptables
        iproute2
        util-linux
        procps
        dindStart
      ]);
    user = "0:0";
    home = "/root";
  };
}

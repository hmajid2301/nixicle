_: {
  den.aspects.devTools = {
    homeManager =
      { pkgs, lib, ... }:
      {
        home.packages = [
          pkgs.nixicle.glci
        ]
        ++ (with pkgs; [
          gh-dash
          gum
          broot
          erdtree
          fd
          xcp
          entr
          choose
          ripgrep
          sd
          grex
          yq-go
          jq
          duf
          dust
          dysk
          gdu
          procs
          gping
          # TODO: drop on next nixpkgs bump (upstream added sqlite to buildInputs)
          (viddy.overrideAttrs (old: {
            buildInputs = (old.buildInputs or [ ]) ++ [ sqlite ];
          }))
          hexyl
          delta
          chafa
          ouch
          jqp
          jnv
          curlie
          doggo
          hyperfine
          tokei
          gomi
          tailspin
          sshx
          glow
          (lib.hiPrio parallel)
          moreutils
          unzip
          gnupg
          optinix
          gcx
          gnumake
          imagemagick
          ffmpegthumbnailer
          fontpreview
          unar
          poppler
        ]);
      };
  };
}

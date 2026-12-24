_: {
  den.aspects.worktrunk = {
    homeManager =
      { pkgs, lib, ... }:
      {
        programs.worktrunk = {
          enable = true;
          package = pkgs.worktrunk;
          enableFishIntegration = false;
          settings = {
            worktree-path = "~/.local/share/worktrunk/worktrees/{{ repo }}/{{ branch | sanitize }}";
            pre-start.copy-ignored = "wt step copy-ignored --require-include && { [ ! -f .envrc ] || direnv allow; }";
          };
        };

        programs.fish.interactiveShellInit = ''
          source ${
            pkgs.runCommand "worktrunk-init.fish" { } ''
              ${lib.getExe pkgs.worktrunk} config shell init fish > $out
            ''
          }
        '';
      };
  };
}

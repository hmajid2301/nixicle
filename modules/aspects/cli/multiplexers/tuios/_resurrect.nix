{
  lib,
  pkgs,
  src,
}:
let
  toml = pkgs.formats.toml { };
  upstream = builtins.fromTOML (builtins.readFile "${src}/herdr-plugin.toml");
  pinCommand =
    entry:
    entry
    // {
      command = map (
        arg:
        if arg == "node" then
          lib.getExe pkgs.nodejs
        else if arg == "bash" then
          lib.getExe pkgs.bash
        else
          arg
      ) entry.command;
    };
  autosave = pkgs.writeShellApplication {
    name = "tuios-resurrect-autosave";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.findutils
      pkgs.gawk
      pkgs.procps
      pkgs.nodejs
    ];
    text = ''
      cd "$HERDR_PLUGIN_ROOT"
      daemon=$(ps -o ppid= -p "$PPID" | tr -d ' ')
      state=''${HERDR_PLUGIN_STATE_DIR:-$HOME/.local/state/herdr-resurrect}

      fingerprint() {
        local shell child
        for shell in $(ps -o pid=,comm= --ppid "$daemon" | awk '$2 != "exe" { print $1 }'); do
          echo "$shell $(readlink "/proc/$shell/cwd")"
          for child in $(pgrep -P "$shell"); do
            echo "$child $(tr '\0' ' ' < "/proc/$child/cmdline") $(readlink "/proc/$child/cwd")"
          done
        done 2>/dev/null | md5sum
      }

      saved() {
        find "$state/sessions" -name last.json -printf '%T@\n' 2>/dev/null | sort | tail -n1 || true
      }

      last=
      while true; do
        current=$(fingerprint)
        recent=$(find "$state/sessions" -name last.json -mmin -10 2>/dev/null || true)
        if [[ $current != "$last" || -z $recent ]]; then
          before=$(saved)
          node bin/on-event.js || true
          [[ $(saved) != "$before" ]] && last=$current
        fi
        sleep 30
      done
    '';
  };
  manifest = toml.generate "herdr-plugin.toml" (
    upstream
    // {
      actions = map pinCommand upstream.actions;
      events = map pinCommand upstream.events;
      panes = map pinCommand upstream.panes;
      startup = [
        {
          command = [ (lib.getExe autosave) ];
        }
      ];
    }
  );
  native = toml.generate "tuios-plugin.toml" {
    schema = 1;
    inherit (upstream) id;
    herdr.manifest = "herdr-plugin.toml";
    permissions.grants = [ "admin" ];
  };
in
pkgs.runCommand "tuios-plugin-herdr-resurrect" { } ''
  mkdir -p "$out"
  cp -r ${src}/. "$out/"
  chmod -R u+w "$out"
  ${lib.getExe pkgs.patch} -d "$out" -p1 < ${./_resurrect-npm.patch}
  cp ${manifest} "$out/herdr-plugin.toml"
  cp ${native} "$out/tuios-plugin.toml"
''

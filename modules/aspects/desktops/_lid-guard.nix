{
  pkgs,
  lib,
  outputsJsonCmd,
  externalFilter,
  lockSuspendArgs,
  ...
}:
pkgs.writeShellScript "desktop-shell-lid-guard" ''
  for f in /sys/class/power_supply/A*/online; do
    [ -r "$f" ] || continue
    read -r ac < "$f"
    [ "$ac" = "1" ] && exit 0
  done

  external=$(${outputsJsonCmd} | ${pkgs.jq}/bin/jq '${externalFilter}')
  [ "$external" -gt 0 ] && exit 0

  exec ${lib.escapeShellArgs lockSuspendArgs}
''

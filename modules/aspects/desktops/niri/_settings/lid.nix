{
  pkgs,
  config,
  hostIsLaptop,
  lib,
  ...
}:
let
  shell = config.nixicle.desktop.shell;
  lidGuard = import ../../_lid-guard.nix {
    inherit pkgs lib;
    outputsJsonCmd = "${pkgs.niri}/bin/niri msg --json outputs";
    externalFilter = ''[.[] | select(.name != "eDP-1" and .current_mode != null)] | length'';
    lockSuspendArgs = shell.lockSuspend.args;
  };
in
if hostIsLaptop && shell.lockSuspend.args != null then
  {
    _children = lib.mkAfter [
      {
        "switch-events" = {
          _children = [
            {
              "lid-close".spawn = [ "${lidGuard}" ];
            }
          ];
        };
      }
    ];
  }
else
  {
  }

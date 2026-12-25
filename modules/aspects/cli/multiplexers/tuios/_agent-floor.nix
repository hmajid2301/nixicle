{
  pkgs,
  lib,
  src,
}:
let
  toml = pkgs.formats.toml { };
  manifest = toml.generate "tuios-plugin.toml" {
    api = 1;
    id = "haseeb.agent-floor";
    name = "Office";
    version = "0.2.0";
    description = "Your agents as people working in an office; click one to go to its pane";
    min_tuios = "0.13.3";
    platforms = [
      "linux"
      "macos"
    ];
    permissions.grants = [
      "admin"
      "ui"
    ];
    process = [
      {
        id = "office";
        run = "pane";
        title = "Open the office";
        placement = "split";
        command = [ "bin/tuios-agent-floor" ];
      }
      {
        id = "open";
        run = "action";
        title = "Open the office from the dock";
        command = [
          "bin/tuios-agent-floor"
          "--open"
        ];
      }
      {
        id = "dock";
        run = "startup";
        command = [
          "bin/tuios-agent-floor"
          "--dock"
        ];
      }
    ];
    cell = [
      {
        id = "office";
        side = "right";
      }
    ];
  };
in
pkgs.buildGoModule {
  pname = "tuios-agent-floor";
  version = "0.2.0";
  inherit src;
  patches = [ ./_agent-floor-catppuccin.patch ];
  vendorHash = "sha256-68em/Y+FaIKllgsG22FC3exY++3lEfT61j7RDJVgwCo=";
  subPackages = [ "cmd/tuios-agent-floor" ];
  doCheck = false;
  postInstall = ''
    cp ${manifest} "$out/tuios-plugin.toml"
  '';
  meta = {
    description = "Animated pixel office for tuios: one figure per agent pane";
    mainProgram = "tuios-agent-floor";
    license = lib.licenses.mit;
  };
}

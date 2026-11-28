{ pkgs }:
let
  toml = pkgs.formats.toml { };
  manifest = toml.generate "tuios-plugin.toml" {
    api = 1;
    id = "haseeb.tab-icons";
    name = "Tab icons";
    version = "0.2.0";
    description = "Application labels and long-running command icons across workspace panes";
    permissions.grants = [ "admin" ];
    process = [
      {
        id = "watch";
        run = "startup";
        command = [ "bin/tab-icons" ];
      }
    ];
  };
in
pkgs.buildGoModule {
  pname = "tuios-tab-icons";
  version = "0.2.0";
  src = pkgs.lib.cleanSource ./_tab-icons;
  vendorHash = null;
  postInstall = ''
    cp ${manifest} $out/tuios-plugin.toml
  '';
  meta.mainProgram = "tab-icons";
}

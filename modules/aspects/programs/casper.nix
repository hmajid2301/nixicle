{ inputs, ... }:
{
  flake-file.inputs.casper = {
    url = "git+https://forgejo.haseebmajid.dev/hmajid2301/casper?ref=real-desktop-poc";
    inputs.nixpkgs.follows = "nixpkgs";
  };

  den.aspects.casper.homeManager =
    { pkgs, ... }:
    let
      extension = inputs.casper.packages.${pkgs.stdenv.hostPlatform.system}.firefox-extension;
    in
    {
      imports = [ inputs.casper.homeManagerModules.default ];
      services.casper.enable = true;

      # Tags each Firefox window as [c:xxxxxxxx] so Casper can place it on
      # restore. Signed unlisted on AMO, so release Firefox accepts it.
      programs.firefox.policies.ExtensionSettings.${extension.addonId} = {
        installation_mode = "force_installed";
        install_url = "file://${extension}/casper.xpi";
      };
    };
}

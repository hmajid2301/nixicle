{ inputs, ... }:
{
  flake-file.inputs.casper = {
    url = "git+https://forgejo.haseebmajid.dev/hmajid2301/casper?ref=real-desktop-poc";
    inputs.nixpkgs.follows = "nixpkgs";
  };

  den.aspects.casper.homeManager = {
    imports = [ inputs.casper.homeManagerModules.default ];
    services.casper.enable = true;
  };
}

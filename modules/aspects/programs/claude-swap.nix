_: {
  den.aspects.claude-swap = {
    homeManager = { pkgs, ... }: {
      home.packages = [ pkgs.nixicle.claude-swap ];
    };
  };
}

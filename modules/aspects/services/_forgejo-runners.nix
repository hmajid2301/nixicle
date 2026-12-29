{
  vps = {
    nix = {
      id = "6e697869636c6e78";
      image = "nix";
      capacity = 1;
    };
    dind = {
      id = "6e697869636c6464";
      image = "dind";
      capacity = 1;
    };
    docker = {
      id = "6e697869636c6463";
      image = "node";
      capacity = 1;
    };
  };
  desktop = {
    nix = {
      id = "6465736b6e697830";
      image = "nix";
      capacity = 4;
    };
    dind = {
      id = "6465736b64696e64";
      image = "dind";
      capacity = 3;
    };
    docker = {
      id = "6465736b646f636b";
      image = "node";
      capacity = 1;
    };
    deploy = {
      id = "6465736b64706c79";
      image = "nix";
      capacity = 1;
    };
  };
}

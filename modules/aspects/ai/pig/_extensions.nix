{
  buildGoModule,
  extensionNames,
}:
buildGoModule {
  pname = "pig-extensions";
  version = "0.1.0";

  src = ./extensions;

  subPackages = map (n: "cmd/${n}") extensionNames;

  env.CGO_ENABLED = "0";

  vendorHash = "sha256-053AIy517pyhHW4GvH/1btizaXiirK/w0wh6bvOxq1w=";
}

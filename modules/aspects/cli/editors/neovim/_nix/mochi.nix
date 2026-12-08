{ pkgs, inputs }:
let
  src = inputs.mochi-nvim;
  version = "0.13.0";

  core = pkgs.rustPlatform.buildRustPackage {
    pname = "mochi-core";
    inherit version src;
    cargoLock.lockFile = "${src}/Cargo.lock";
    nativeBuildInputs = [ pkgs.pkg-config ];
    buildInputs = [ pkgs.luajit ];
    cargoBuildFlags = [ "--lib" ];
    doCheck = false;
    installPhase = ''
      runHook preInstall
      install -Dm755 target/*/release/libmochi_core.so $out/lib/libmochi_core.so \
        || install -Dm755 target/release/libmochi_core.so $out/lib/libmochi_core.so
      runHook postInstall
    '';
  };
in
pkgs.vimUtils.buildVimPlugin {
  pname = "mochi.nvim";
  inherit version src;
  postInstall = ''
    install -Dm755 ${core}/lib/libmochi_core.so $out/target/release/libmochi_core.so
    rm -rf $out/tests $out/scripts $out/media
  '';
  doCheck = false;
}

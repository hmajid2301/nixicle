{ lib, pkgs }:
name: src:
let
  manifest = lib.importJSON "${src}/package.json";
in
if (manifest.dependencies or { }) == { } then
  src
else
  pkgs.buildNpmPackage {
    pname = name;
    version = manifest.version or "0";
    inherit src;
    npmDeps = pkgs.importNpmLock { npmRoot = src; };
    inherit (pkgs.importNpmLock) npmConfigHook;
    npmFlags = [
      "--omit=dev"
      "--omit=peer"
      "--ignore-scripts"
    ];
    dontNpmBuild = true;
    installPhase = ''
      runHook preInstall
      cp -r . $out
      runHook postInstall
    '';
  }

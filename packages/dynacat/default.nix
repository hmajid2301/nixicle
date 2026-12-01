{
  lib,
  buildGoModule,
  fetchFromGitHub,
  ...
}:
buildGoModule rec {
  pname = "dynacat";
  version = "3.0.4";

  src = fetchFromGitHub {
    owner = "Panonim";
    repo = "dynacat";
    tag = version;
    hash = "sha256-qeiD6PO88WRl1VWhDNFfQGvk5PdDhZ02bf6jaZS4V+g=";
  };

  vendorHash = "sha256-/ksmji8K/qUw8XjCJjPHO+79YbHZMQEZpm82CSOmRss=";

  ldflags = [
    "-s"
    "-w"
    "-X github.com/Panonim/dynacat/internal/dynacat.buildVersion=${version}"
  ];

  meta = with lib; {
    description = "Self-hosted dashboard focused on dynamic updates and integrations, forked from Glance";
    homepage = "https://github.com/Panonim/dynacat";
    license = licenses.agpl3Only;
    mainProgram = "dynacat";
    platforms = platforms.linux ++ platforms.darwin;
  };
}

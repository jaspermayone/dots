# phial: a memory server for coding agents (server `phial` + `phial-client`).
# Replaces lard. Source: github.com/jaspermayone/phial.
# To bump: tag v<version> in the phial repo, set version below, then
# `nix flake prefetch github:jaspermayone/phial/v<version> --json` for the
# src hash. The vendorHash changes only when go.mod changes.
{
  buildGoModule,
  fetchFromGitHub,
}:
let
  version = "0.1.15";
in
buildGoModule {
  pname = "phial";
  inherit version;

  src = fetchFromGitHub {
    owner = "jaspermayone";
    repo = "phial";
    rev = "v${version}";
    hash = "sha256-88UI1YizDAfmP/NgLZ4uqBWVElM/NGt9Zexxd8juoGA=";
  };

  vendorHash = "sha256-qPYZXnThbw5akMqXLETU6iooHlKhAsNeGMo+1fdpOu4=";

  subPackages = [
    "cmd/phial"
    "cmd/phial-client"
  ];

  ldflags = [
    "-s"
    "-w"
    "-X github.com/jaspermayone/phial/internal/mcpserver.Version=${version}"
    "-X main.version=${version}"
  ];

  meta.mainProgram = "phial";
}

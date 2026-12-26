# krater-relay: the way out to the internet for jobs on partner compute.
# Source: relay/ in github.com/patchworklabsorg/krater, manual docs/compute/relay.md there.
# To bump: set rev to a reviewed commit on main, then
# `nix flake prefetch github:patchworklabsorg/krater/<rev> --json` for the hash.
{
  buildGoModule,
  fetchFromGitHub,
}:
buildGoModule {
  pname = "krater-relay";
  version = "0-unstable-2026-12-22";

  src = fetchFromGitHub {
    owner = "patchworklabsorg";
    repo = "krater";
    rev = "369a2cf431ccf7f7a8276d2d06427537b0935d40";
    hash = "sha256-OVmZOovI6+hsrnrAWfYTiXRovkfXn6OJ1QZ5keanWIE=";
  };
  sourceRoot = "source/relay";

  vendorHash = null; # standard library only
  env.CGO_ENABLED = 0;

  postInstall = "mv $out/bin/relay $out/bin/krater-relay";

  meta.mainProgram = "krater-relay";
}

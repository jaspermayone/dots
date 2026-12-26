{
  lib,
  buildGoModule,
  fetchFromGitHub,
  git,
  variant,
  vendorHash,
}:

# gh-teacher / gh-student — the two `gh` CLI extensions of foundation50's
# classroom50 (https://github.com/foundation50/classroom50), a free alternative
# to GitHub Classroom. Not to be confused with nixpkgs' `gh-classroom`, which is
# GitHub's own extension for driving GitHub Classroom itself.
#
# One file builds both: they are two modules of the same monorepo, cut in the
# same `cli-v*` tag, so the version and the source hash stay together.
#
# The foundation50/gh-teacher and foundation50/gh-student repos hold only a
# README, a LICENSE and the release workflow. The source lives in classroom50
# under cli/, so build from there rather than fetching the release binary.
#
# Upstreaming to nixpkgs is in progress. Drop this file and the overlay entries
# when the packages land there.
buildGoModule (finalAttrs: {
  pname = "gh-${variant}";
  version = "1.47.0";

  src = fetchFromGitHub {
    owner = "foundation50";
    repo = "classroom50";
    tag = "cli-v${finalAttrs.version}";
    hash = "sha256-tHv8jgzp6oFbUMpiFQR6iKnuN0/Vq+CGdTLrvGx5xkU=";
  };

  modRoot = "cli/gh-${variant}";
  inherit vendorHash;

  # The repo root carries a go.work covering both CLIs and their shared module.
  # It is dev-only, and workspace mode makes `go mod vendor` fail. Each module
  # also carries a relative `replace` for the shared module, so building one
  # module on its own works with the workspace off.
  env.GOWORK = "off";

  # The accept tests shell out to git.
  nativeCheckInputs = [ git ];

  # Matches the upstream release workflow, minus the commit and build date,
  # which would make the build unreproducible.
  ldflags = [
    "-s"
    "-w"
    "-X main.version=v${finalAttrs.version}"
  ];

  meta = {
    description = "gh CLI extension for classroom50, a free alternative to GitHub Classroom (${variant} side)";
    homepage = "https://github.com/foundation50/gh-${variant}";
    license = lib.licenses.gpl3Only;
    mainProgram = "gh-${variant}";
    platforms = lib.platforms.unix;
  };
})

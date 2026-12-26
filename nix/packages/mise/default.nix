{
  lib,
  stdenv,
  fetchurl,
  installShellFiles,
}:

# Upstream release binary. nixpkgs lags behind mise releases (26.05 has
# 2026.5.12, unstable 2026.8.6), and `mise bootstrap` needs 2026.9.0+.
# Bump: change version, then copy the four sums from the release's
# SHASUMS256.txt (convert hex to SRI).
stdenv.mkDerivation rec {
  pname = "mise";
  version = "2026.9.6";

  src =
    let
      platform =
        if stdenv.isDarwin && stdenv.isAarch64 then
          {
            name = "macos-arm64";
            hash = "sha256-R9k0KatCGkfnyhWM3Jeq1cEkdcezBuYAWDtbANaSK48=";
          }
        else if stdenv.isDarwin then
          {
            name = "macos-x64";
            hash = "sha256-msqoNuCrj0dqrbXR7pDZLAi/QWPjrU6eS6jiIjzO7R8=";
          }
        else if stdenv.isLinux && stdenv.isAarch64 then
          {
            # musl builds are static, so they need no patchelf.
            name = "linux-arm64-musl";
            hash = "sha256-B1ZxKru4VaOME0tRROsf3AhtQjETiLknsTayFehHQYM=";
          }
        else if stdenv.isLinux then
          {
            name = "linux-x64-musl";
            hash = "sha256-RRvUdzvSrPnAadO8Qwl+1TJhue2Ny8zsyoJUcvsGgRI=";
          }
        else
          throw "Unsupported platform";
    in
    fetchurl {
      url = "https://github.com/jdx/mise/releases/download/v${version}/mise-v${version}-${platform.name}.tar.gz";
      inherit (platform) hash;
    };

  nativeBuildInputs = [ installShellFiles ];

  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 bin/mise $out/bin/mise
    installManPage man/man1/mise.1
    # Same marker nixpkgs uses: `mise self-update` must not touch the store.
    mkdir -p $out/lib/mise
    touch $out/lib/mise/.disable-self-update
    runHook postInstall
  '';

  meta = {
    description = "Dev tools, env vars, and task runner";
    homepage = "https://mise.jdx.dev";
    license = lib.licenses.mit;
    platforms = lib.platforms.unix;
    mainProgram = "mise";
  };
}

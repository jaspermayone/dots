{
  lib,
  stdenvNoCC,
  fetchFromGitHub,
  makeWrapper,
  python3,
  curl,
}:

# satmux (https://github.com/Th0rgal/satmux): a TCP multiplexer for GEO
# inflight Wi-Fi. One Python file (stdlib only) plus helper scripts. Upstream
# has no tags, so this pins a commit.
#
# Installs:
#   satmux        the client and the server (`satmux client|server ...`)
#   satmux-macos  turns the macOS Wi-Fi proxy, git proxy and launchd env on/off
#   satmux-get    parallel range downloads through the 1-RTT gate
#   satmux-bench  raw Wi-Fi against satmux
#
# Known gap on the Macs: `satmux-macos on` runs `gh config set http_unix_socket`,
# but ~/.config/gh/config.yml is a Home Manager store link, so that step fails
# silently. gh still follows HTTPS_PROXY, which the script sets in launchd.
stdenvNoCC.mkDerivation {
  pname = "satmux";
  version = "0-unstable-2026-11-07";

  src = fetchFromGitHub {
    owner = "Th0rgal";
    repo = "satmux";
    rev = "2922ebb835d0eb939ddbdfa3b5e7e0f247a0dc0c";
    hash = "sha256-/Etyyw/cCh4bl9lUWWR2qdGMkNUdw77fO+MERedJh5A=";
  };

  nativeBuildInputs = [ makeWrapper ];
  buildInputs = [ python3 ];

  dontBuild = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 satmux.py $out/bin/satmux
    install -Dm755 bin/satmux-get $out/bin/satmux-get
    install -Dm755 bin/satmux-bench $out/bin/satmux-bench
    install -Dm755 bin/satmux-macos $out/bin/satmux-macos
    runHook postInstall
  '';

  # patchShebangs (fixupPhase) points the Python scripts at python3.
  postFixup = ''
    for p in satmux-get satmux-bench; do
      wrapProgram $out/bin/$p --prefix PATH : ${lib.makeBinPath [ curl ]}
    done
  '';

  meta = {
    description = "TCP multiplexer and 1-RTT relay for GEO inflight Wi-Fi";
    homepage = "https://github.com/Th0rgal/satmux";
    license = lib.licenses.mit;
    platforms = lib.platforms.unix;
    mainProgram = "satmux";
  };
}

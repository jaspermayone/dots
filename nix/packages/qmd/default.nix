# qmd, the on-device search engine over the Obsidian vault (tobi/qmd).
# Built the way upstream's flake.nix builds it: a fixed-output derivation runs
# `bun install` from bun.lock, then better-sqlite3 is compiled against our
# Node. Upstream's flake pins its own nixpkgs and bun; this one uses ours, so
# the node_modules hash is our own. After a version bump or a bun update, set
# the outputHash to lib.fakeHash, build, and copy the hash from the error.
#
# 2.x serves MCP over HTTP itself (`qmd mcp --http`): one long-lived process
# keeps the models loaded for every client. dippet uses that, see
# nix/hosts/dippet/default.nix.
{
  lib,
  stdenv,
  stdenvNoCC,
  fetchFromGitHub,
  bun,
  makeWrapper,
  nodejs,
  node-gyp,
  python3,
  sqlite,
  darwin,
}:

let
  version = "2.9.0";

  src = fetchFromGitHub {
    owner = "tobi";
    repo = "qmd";
    rev = "v${version}";
    hash = "sha256-EMBy/6UJQhp0C/kTwnxc0eXnb4iDH6TEK/FaZH4fhRU=";
  };

  nodeModules = stdenvNoCC.mkDerivation {
    pname = "qmd-node-modules";
    inherit version src;

    impureEnvVars = lib.fetchers.proxyImpureEnvVars ++ [
      "GIT_PROXY_COMMAND"
      "SOCKS_SERVER"
    ];

    nativeBuildInputs = [ bun ];
    dontConfigure = true;

    # --ignore-scripts: node-llama-cpp takes its prebuilt llama.cpp (Metal on
    # macOS) from an optional dependency, so its download script is not needed.
    buildPhase = ''
      export HOME=$(mktemp -d)
      bun install \
        --backend copyfile \
        --frozen-lockfile \
        --ignore-scripts \
        --no-progress \
        --production
    '';

    installPhase = ''
      mkdir -p $out
      cp -R node_modules $out/
    '';

    dontFixup = true;

    outputHash = "sha256-qQHOGudhNNgQM10JHEWqz8lXG27g7F3bPReLQLpMRK0=";
    outputHashAlgo = "sha256";
    outputHashMode = "recursive";
  };
in
stdenv.mkDerivation {
  pname = "qmd";
  inherit version src;

  nativeBuildInputs = [
    bun
    makeWrapper
    nodejs
    node-gyp
    python3
  ]
  ++ lib.optionals stdenv.hostPlatform.isDarwin [ darwin.cctools ];

  buildInputs = [ sqlite ];

  buildPhase = ''
    runHook preBuild
    export HOME=$(mktemp -d)
    cp -R ${nodeModules}/node_modules ./
    chmod -R u+w node_modules
    (cd node_modules/better-sqlite3 && node-gyp rebuild --release)
    runHook postBuild
  '';

  # The wrapper sets the same environment as upstream's bin/qmd: quiet llama
  # and ggml logs for `qmd mcp`, and no Metal residency sets on macOS, so ggml
  # does not print a stack trace at exit (ggml-org/llama.cpp#22593).
  installPhase = ''
    runHook preInstall
    mkdir -p $out/lib/qmd $out/bin
    cp -r node_modules src skills package.json $out/lib/qmd/

    makeWrapper ${bun}/bin/bun $out/bin/qmd \
      --add-flags "$out/lib/qmd/src/cli/qmd.ts" \
      --set DYLD_LIBRARY_PATH "${sqlite.out}/lib" \
      --set LD_LIBRARY_PATH "${sqlite.out}/lib" \
      --run 'if [ "$1" = mcp ]; then export LLAMA_LOG_LEVEL="''${LLAMA_LOG_LEVEL:-error}"; export GGML_LOG_LEVEL="''${GGML_LOG_LEVEL:-error}"; export GGML_BACKEND_SILENT="''${GGML_BACKEND_SILENT:-1}"; fi'${lib.optionalString stdenv.hostPlatform.isDarwin " \\\n      --run 'if [ \"\${QMD_METAL_KEEP_RESIDENCY:-}\" != 1 ]; then export GGML_METAL_NO_RESIDENCY=\"\${GGML_METAL_NO_RESIDENCY:-1}\"; fi'"}
    runHook postInstall
  '';

  meta = {
    description = "On-device search engine for markdown notes and knowledge bases";
    homepage = "https://github.com/tobi/qmd";
    license = lib.licenses.mit;
    mainProgram = "qmd";
    platforms = lib.platforms.unix;
  };
}

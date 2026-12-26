{
  lib,
  stdenv,
  fetchFromGitHub,
  zlib,
}:

# Replaces the bramstein/webfonttools Homebrew formula. That tap has had no
# commits since 2021, and its formula does `require "base64"`, which the Ruby
# in Homebrew 7 no longer ships. The load error aborts `brew bundle` during
# darwin activation.
stdenv.mkDerivation (finalAttrs: {
  pname = "sfnt2woff-zopfli";
  version = "1.1.0";

  src = fetchFromGitHub {
    owner = "bramstein";
    repo = "sfnt2woff-zopfli";
    rev = "v${finalAttrs.version}";
    hash = "sha256-fYZpSZutWZIWfdDISAYo+XpBMxQwPK+AqppC893DR3I=";
  };

  buildInputs = [ zlib ];

  installPhase = ''
    runHook preInstall
    install -Dm755 sfnt2woff-zopfli woff2sfnt-zopfli -t $out/bin
    runHook postInstall
  '';

  meta = {
    description = "WOFF utilities with Zopfli compression";
    homepage = "https://github.com/bramstein/sfnt2woff-zopfli";
    license = with lib.licenses; [
      mpl11
      asl20
    ];
    platforms = lib.platforms.unix;
    mainProgram = "sfnt2woff-zopfli";
  };
})

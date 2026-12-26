# Ghidra, as the official release zip, with its native tools built for Apple silicon.
#
# REA (nix/modules/home/rea.nix) needs Ghidra 12.1.x at GHIDRA_INSTALL_DIR, the
# root of an extracted official release. nixpkgs has only 12.0.x, and the
# release ships native tools for linux_x86_64 and win_x86_64 only. So this keeps
# the release as it is and adds os/mac_arm_64 builds from the native sources
# that the release itself carries:
#   decompile and sleigh (Decompiler), demangler_gnu_v2_41 (DemanglerGnu), lzfse (FileFormats).
# demangler_gnu_v2_24 is not built: Ghidra uses it only when the deprecated
# demangler option is on.
{
  lib,
  stdenv,
  fetchurl,
  unzip,
  zlib,
}:

stdenv.mkDerivation (finalAttrs: {
  pname = "ghidra-release";
  version = "12.1.4";

  src = fetchurl {
    url = "https://github.com/NationalSecurityAgency/ghidra/releases/download/Ghidra_${finalAttrs.version}_build/ghidra_${finalAttrs.version}_PUBLIC_20260921.zip";
    # The release notes publish this SHA-256 (ddac49f9...d2d4db).
    hash = "sha256-3axJ+QPanVusgz5cx5OVCYucM8/TJ5vl8xvQA4fS1Ns=";
  };

  sourceRoot = "ghidra_${finalAttrs.version}_PUBLIC";

  nativeBuildInputs = [ unzip ];
  buildInputs = [ zlib ];

  dontConfigure = true;

  buildPhase = ''
    runHook preBuild

    # One goal per make call. With two goals the Makefile builds dependency
    # files for every source, including the BFD loader, which needs binutils.
    # ARCH_TYPE and ADDITIONAL_FLAGS are cleared because the Darwin defaults
    # target x86_64.
    pushd Ghidra/Features/Decompiler/src/decompile/cpp
    for goal in ghidra_opt sleigh_opt; do
      make -j"$NIX_BUILD_CORES" "$goal" ARCH_TYPE= ADDITIONAL_FLAGS= "CXX=$CXX -std=c++11"
    done
    popd

    # libiberty: macOS has alloca, so alloca.c is left out.
    pushd GPL/DemanglerGnu/src/demangler_gnu_v2_41
    $CC -O2 -w -DHAVE_STDLIB_H -DHAVE_STRING_H -DHAVE_LIMITS_H -Iheaders \
      $(ls c/*.c | grep -v '/alloca\.c$') -o demangler_gnu_v2_41
    popd

    pushd Ghidra/Features/FileFormats/src/lzfse/c
    $CC -O2 -w *.c -o lzfse
    popd

    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall

    os=mac_arm_64
    cpp=Ghidra/Features/Decompiler/src/decompile/cpp
    install -Dm755 $cpp/ghidra_opt Ghidra/Features/Decompiler/os/$os/decompile
    install -Dm755 $cpp/sleigh_opt Ghidra/Features/Decompiler/os/$os/sleigh
    install -Dm755 GPL/DemanglerGnu/src/demangler_gnu_v2_41/demangler_gnu_v2_41 \
      GPL/DemanglerGnu/os/$os/demangler_gnu_v2_41
    install -Dm755 Ghidra/Features/FileFormats/src/lzfse/c/lzfse Ghidra/Features/FileFormats/os/$os/lzfse

    # Leave the source folders as the release has them.
    rm -rf $cpp/ghi_opt $cpp/sla_opt $cpp/ghidra_opt $cpp/sleigh_opt
    rm -f GPL/DemanglerGnu/src/demangler_gnu_v2_41/demangler_gnu_v2_41
    rm -f Ghidra/Features/FileFormats/src/lzfse/c/lzfse

    mkdir -p $out
    cp -R . $out/

    runHook postInstall
  '';

  meta = {
    description = "Ghidra ${finalAttrs.version} release with native tools built for macOS arm64";
    homepage = "https://github.com/NationalSecurityAgency/ghidra";
    license = lib.licenses.asl20;
    platforms = [ "aarch64-darwin" ];
  };
})

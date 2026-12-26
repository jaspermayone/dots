# bore-auth — the tunnel status API and the per-tunnel authentication gate.
#
# Vendored from taciturnaxolotl/dots and reworked. Upstream's version is an
# OAuth client for Indiko; this one delegates every sign-in to the Authentik
# outpost alastor already runs. See nix/packages/bore-auth/src/main.go for why.
{
  lib,
  buildGoModule,
}:

buildGoModule {
  pname = "bore-auth";
  version = "0.2.0";

  # builtins.path keeps the store name "bore-auth" from before the source moved into src/.
  src = builtins.path {
    path = ./src;
    name = "bore-auth";
  };

  # Dropping the OAuth code dropped the only dependency, so there is nothing
  # to vendor. null tells buildGoModule to skip the fetch step entirely.
  vendorHash = null;

  meta = {
    description = "Tunnel status API and Authentik gate for bore";
    homepage = "https://tun.hogwarts.channel";
    mainProgram = "bore-auth";
    license = lib.licenses.mit;
    # Deployed only on alastor, but it is pure Go with no dependencies, so it
    # builds anywhere. Keeping it unix means the tests run on a laptop too.
    platforms = lib.platforms.unix;
  };
}

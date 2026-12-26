# Trust the Ansible lab's private certificate authorities on a Mac.
#
# WHY THIS EXISTS. The three lab forests each run their own two-tier Windows
# PKI (hogwarts: Hogwarts-Root-CA offline, Hogwarts-Issuing-CA on wormtail).
# Every domain member trusts it already. A Mac is not a domain member, so it
# trusts nothing the lab issues, and every lab service that speaks TLS —
# NetBox, the Wazuh dashboard, the Technitium consoles, AD FS — fails to
# verify. There is no ACME and no public DNS for *.hogwarts.internal, so a
# public CA cannot issue here and this is not a workaround.
#
# WHY BOTH HALVES ARE NEEDED. macOS has two trust stores and they do not talk
# to each other:
#
#   security.pki.certificateFiles  ->  /etc/ssl/certs/ca-certificates.crt
#                                      curl, git, python, openssl, ansible
#   the System keychain            ->  Safari, Chrome, and everything else
#                                      built on the Security framework
#
# Only the first is declarative in nix-darwin. The second is what a person
# actually signs in with, so the activation script below covers it.
#
# WHAT THIS REPLACES. Before this module, remus held the hogwarts certificates
# in the System keychain with NO trust settings, and the browser worked only
# because two `moony.hogwarts.internal` LEAF certificates had been trusted by
# hand in the login keychain. That breaks the day either leaf is re-issued.
# Being in a keychain is not the same as being trusted: check with
# `security dump-trust-settings -d`, not `security find-certificate`.
#
# THE CHAIN FILE IS THE ANSIBLE TREE'S. `ansible/roles/ad` exports it with
# `ad.yml -t ca-chain`. Nothing is duplicated here on purpose: a CA certificate
# is public material, this module only reads it, and a second copy would be a
# second thing to update. This is the one place the Nix side reads a file the
# Ansible side owns.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.castle.labCaTrust;

  # Only the self-signed certificates out of each chain file.
  #
  # Two reasons. `security add-trusted-cert -r trustRoot` declares a trust
  # ANCHOR, and an intermediate is not one — trusting the issuing CA as an
  # anchor works today and breaks the day it is re-issued from the root. And
  # `security add-trusted-cert` reads only the first certificate out of a
  # multi-certificate PEM, so a two-tier chain has to be split either way.
  #
  # Self-signed is decided on subject_hash == issuer_hash rather than on the
  # printed strings, because openssl has changed the spacing in `-subject`
  # output between releases.
  roots =
    pkgs.runCommand "lab-ca-roots"
      {
        nativeBuildInputs = [ pkgs.openssl ];
        chains = cfg.certificateFiles;
      }
      ''
        mkdir -p "$out"
        tmp=$(mktemp -d)
        n=0
        for chain in $chains; do
          rm -f "$tmp"/part-*.pem
          csplit -s -z -f "$tmp/part-" -b '%02d.pem' \
            "$chain" '/-----BEGIN CERTIFICATE-----/' '{*}'
          for part in "$tmp"/part-*.pem; do
            # csplit's first chunk is whatever precedes the first BEGIN line,
            # and the exported chains carry a `# CN=...` label above each
            # certificate. That chunk is not empty, so -z does not drop it.
            # Skip anything openssl cannot read, or its two empty hashes
            # compare equal and the label is copied out as a root.
            subject=$(openssl x509 -noout -subject_hash -in "$part" 2>/dev/null) || continue
            issuer=$(openssl x509 -noout -issuer_hash -in "$part" 2>/dev/null) || continue
            if [ "$subject" = "$issuer" ]; then
              cp "$part" "$out/root-$n.pem"
              n=$((n + 1))
            fi
          done
        done
        if [ "$n" -eq 0 ]; then
          echo "no self-signed certificate found in: $chains" >&2
          exit 1
        fi
      '';
in
{
  options.castle.labCaTrust = {
    enable = lib.mkEnableOption "trust for the Ansible lab's private CAs";

    certificateFiles = lib.mkOption {
      type = lib.types.listOf lib.types.path;
      default = [ ./hogwarts.internal-ca-chain.pem ];
      defaultText = lib.literalExpression ''
        [ ./hogwarts.internal-ca-chain.pem ]
      '';
      description = ''
        PEM chain files for the lab certificate authorities. Each may hold a
        whole chain; only the self-signed certificate in it becomes a trust
        anchor, and the rest go into the OpenSSL bundle so that clients which
        are not sent an intermediate can still build a chain.

        Add singlefeather and patchwork here once
        `ansible-playbook ad.yml -t ca-chain` has exported their chains.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    # The command-line half. Concatenated into
    # /etc/ssl/certs/ca-certificates.crt, which nix-darwin also points
    # NIX_SSL_CERT_FILE at. The whole chain goes in, intermediate included.
    security.pki.certificateFiles = cfg.certificateFiles;

    # The browser half. There is no declarative option for the System
    # keychain, so this is imperative, and it is guarded so that it is a no-op
    # on every rebuild after the first.
    #
    # The guard is exact rather than approximate: `security verify-cert -p ssl`
    # on a self-signed certificate succeeds only when that certificate is a
    # trusted anchor. It is the same question the browser asks.
    #
    # Activation already runs as root, so writing to /Library/Keychains/
    # System.keychain needs no prompt and cannot hang a rebuild. Adding to a
    # user keychain would prompt; do not change -k to one.
    system.activationScripts.postActivation.text = lib.mkAfter ''
      echo "trusting the lab certificate authorities..." >&2
      for root in ${roots}/root-*.pem; do
        if /usr/bin/security verify-cert -c "$root" -p ssl -q >/dev/null 2>&1; then
          continue
        fi
        echo "  adding $(${pkgs.openssl}/bin/openssl x509 -noout -subject -in "$root")" >&2
        /usr/bin/security add-trusted-cert -d -r trustRoot -p ssl \
          -k /Library/Keychains/System.keychain "$root"
      done
    '';
  };
}

# Post-quantum age identity for agenix, on NixOS and nix-darwin.
#
# WHY THIS EXISTS. agenix encrypted every secret to ssh-ed25519 recipients,
# which is classical X25519. The .age files sit on GitHub and travel over
# classical TLS, so anyone who records them today can open them once X25519
# falls ("harvest now, decrypt later"). age 1.3 has a hybrid ML-KEM-768 +
# X25519 recipient type (`age-keygen -pq`, public keys start with age1pq1).
# SSH keys have no post-quantum form, so each machine needs a separate age key.
#
# WHAT IT DOES. On activation, if the identity file is missing or empty, it
# generates one with `age-keygen -pq` and writes the public key next to it as
# <path>.pub. It never replaces an existing key. A new host therefore needs no
# step before its first deploy: deploy, read <path>.pub, add it to
# secrets/secrets.nix, run `agenix -r`, deploy again.
#
# age REFUSES TO MIX post-quantum and classic recipients in one file ("can't
# mix post-quantum and classic recipients"). A secret is either all PQ or all
# classical. During the move, keepSshIdentities keeps the SSH host keys in
# age.identityPaths, so a host decrypts both kinds of file. Turn it off only
# after every secret in secrets/secrets.nix has PQ recipients only.
#
# ORDER. NixOS: the key is made in an activation script that agenixInstall
# depends on, so it exists before the first decrypt. nix-darwin: it is made in
# preActivation, before launchd (re)loads the activate-agenix daemon.
{
  config,
  lib,
  options,
  pkgs,
  ...
}:
let
  cfg = config.castle.ageIdentity;
  isDarwin = options ? launchd;

  ownerUser = lib.head (lib.splitString ":" cfg.owner);

  # A non-root owner (the Macs: a key in ~/.config) gets the script run as that
  # user. Root must never write or chown by path in a directory the user owns:
  # a process running as the user could swap a file there for a symlink to
  # /etc/sudoers, and root would then truncate it and give it to the user.
  # Running as the user also makes mkdir -p create missing parents (a fresh
  # ~/.config) owned by the user, not by root.
  runAs =
    if ownerUser == "root" then
      ""
    else if isDarwin then
      "/usr/bin/sudo -u ${ownerUser} -H "
    else
      "${pkgs.util-linux}/bin/runuser -u ${ownerUser} -- ";

  p = lib.escapeShellArg cfg.path;
  pub = lib.escapeShellArg "${cfg.path}.pub";

  # A separate script, so that set -e works: inside a "( ... ) || warn" list,
  # bash ignores set -e, and a failed age-keygen would go on to "succeed".
  generateScript = pkgs.writeShellScript "age-identity" ''
    set -euo pipefail
    [ -s ${p} ] && exit 0
    dir=$(dirname ${p})
    if [ ! -d "$dir" ]; then
      mkdir -p "$dir"
      chmod 0700 "$dir"
    fi
    umask 077
    tmp=$(mktemp "$dir/.age-identity.XXXXXX")
    trap 'rm -f "$tmp" "$tmp.pub"' EXIT
    # With stdout not a terminal, age-keygen writes the key to stdout and the
    # public key to stderr, which is fine to log. Write to a temp file and
    # rename, so a failure never leaves an empty or half-written identity.
    ${pkgs.age}/bin/age-keygen -pq > "$tmp"
    ${pkgs.age}/bin/age-keygen -y "$tmp" > "$tmp.pub"
    # Only root needs this: as the owner, the files are already the owner's.
    if [ "$(id -u)" = 0 ]; then chown ${cfg.owner} "$tmp" "$tmp.pub"; fi
    chmod 0644 "$tmp.pub"
    mv -f "$tmp.pub" ${pub}
    mv -f "$tmp" ${p}
    echo "[age-identity] created ${cfg.path}; public key in ${cfg.path}.pub"
  '';

  # A failure only warns: activation goes on, and agenix still decrypts with
  # the SSH identities. nix-darwin's activate script runs with set -e, so a
  # bare failure there would stop the whole switch.
  generate = ''
    ${runAs}${generateScript} || echo "[age-identity] WARNING: could not create ${cfg.path}" >&2
  '';

  # The SSH ed25519 host key. Setting age.identityPaths at all replaces the
  # agenix default, so the module lists it itself. Only ed25519: every host
  # recipient in secrets/secrets.nix is an ssh-ed25519 key, so the RSA host key
  # would be an unused identity.
  sshHostKeys = map (k: k.path) (
    lib.filter (k: k.type == "ed25519") (config.services.openssh.hostKeys or [ ])
  );
in
{
  options.castle.ageIdentity = {
    enable = lib.mkEnableOption "a post-quantum age identity for agenix";

    path = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/agenix/identity.pq";
      description = ''
        The identity file. On a Mac, put it in the user's home so that the
        same key can edit secrets with `agenix -i`.
      '';
    };

    owner = lib.mkOption {
      type = lib.types.str;
      default = "root";
      description = ''
        Owner of the identity file, as user or user:group. When the user is not
        root, the key is generated as that user (sudo on macOS, runuser on
        NixOS), so root never writes in a directory the user owns. The files
        then get the user's primary group, and the group part is ignored.
      '';
    };

    keepSshIdentities = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Also keep the SSH host keys as agenix identities (NixOS only; a Mac
        lists its SSH key in age.identityPaths itself). Set to false once
        every secret has post-quantum recipients only.
      '';
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        age.identityPaths = lib.mkBefore [ cfg.path ];
      }

      (lib.optionalAttrs isDarwin {
        system.activationScripts.preActivation.text = lib.mkBefore generate;
      })

      (lib.optionalAttrs (!isDarwin) {
        age.identityPaths = lib.mkIf cfg.keepSshIdentities sshHostKeys;

        assertions = [
          {
            assertion = !(config.systemd.sysusers.enable || config.services.userborn.enable);
            message = "castle.ageIdentity orders itself before the agenixInstall activation script, which agenix does not use with sysusers or userborn.";
          }
        ];

        system.activationScripts.ageIdentity = {
          text = generate;
          deps = [ "specialfs" ];
        };
        # agenix defines agenixInstall only when the host has a secret. A new
        # host can have none yet (it needs this key first), and a dangling
        # deps entry would leave the option with no text and fail the build.
        system.activationScripts.agenixInstall = lib.mkIf (config.age.secrets != { }) {
          deps = [ "ageIdentity" ];
        };
      })
    ]
  );
}

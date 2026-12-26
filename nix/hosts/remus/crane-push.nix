# Git access to the two Crane repos that does not need 1Password.
#
# Why: the 1Password agent locks when the Mac is idle. On 2026-12-23 it locked at
# about 05:33 in an unattended Crane run, and four finished branches waited five
# hours for a push. Runs on 2026-10-05, 10-08 and 10-13 lost their pushes too.
#
# What it does: `crane-push git [-C <dir>] <push|fetch|ls-remote> ...` runs that
# git command with its own SSH config. The hooks of the command get the same
# config. It refuses every other command, and everything else on remus keeps the
# 1Password agent. The hook shell-guard.py knows the name as a wrapper
# (configs/claude/hooks), so its rules also hold behind it.
#
# The keys are GitHub deploy keys with write access. A deploy key opens one repo
# only, and GitHub refuses the same key on a second repo, so there are two:
# cranebrowser/crane, and cranebrowser/crane-checkpoints, where the pre-push hook
# of Entire sends its checkpoints. Any program that runs as jsp can read them.
# They can push to every branch of these repos, main too: the GitHub plan of the
# organization has no branch protection for private repos.
#
# Limit: the config offers the crane key to all of github.com. A fetch of a public
# repo works, and another private repo fails with "Repository not found".
#
# To revoke: `gh repo deploy-key delete <id> --repo cranebrowser/<repo>`.
{ pkgs, ... }:

let
  dir = "/Users/jsp/.config/crane-push";

  sshConfig = pkgs.writeText "crane-push-ssh-config" ''
    Host github.com
      IdentityFile ${dir}/crane

    Host github-crane-checkpoints
      IdentityFile ${dir}/crane-checkpoints

    Host github.com github-crane-checkpoints
      HostName github.com
      HostKeyAlias github.com
      User git
      # Only the key above. Without both lines ssh asks the 1Password agent
      # first, which opens its unlock window.
      IdentitiesOnly yes
      IdentityAgent none
      BatchMode yes
      # ssh -F skips ~/.ssh/config, so repeat its post-quantum key exchange.
      KexAlgorithms ^mlkem768x25519-sha256,sntrup761x25519-sha512
  '';

  # Git picks the longest insteadOf match, so these win over the owner rule in
  # nix/modules/home/git.nix.
  crane-push = pkgs.writeShellApplication {
    name = "crane-push";
    text = ''
      usage() {
        echo "usage: crane-push git [-C <dir>] <push|fetch|ls-remote> [args...]" >&2
        exit 64
      }
      [ "''${1-}" = git ] || usage
      shift
      repo=.
      if [ "''${1-}" = -C ]; then
        [ "$#" -ge 2 ] || usage
        repo=$2
        shift 2
      fi
      case "''${1-}" in
        push | fetch | ls-remote) ;;
        *) usage ;;
      esac
      # These options run a command on this Mac when the remote is a local path.
      # Git accepts a short form of each, so match the first letters.
      for arg in "$@"; do
        case "$arg" in
          --exit-code | --update-*) ;;
          --e* | --u* | --rece*)
            echo "crane-push: the option $arg is not allowed" >&2
            exit 64
            ;;
        esac
      done
      for key in crane crane-checkpoints; do
        if [ ! -r "${dir}/$key" ]; then
          echo "crane-push: cannot read ${dir}/$key. agenix writes it during a rebuild and at boot: wait a minute, then try again." >&2
          exit 69
        fi
      done
      export GIT_SSH_COMMAND="/usr/bin/ssh -F ${sshConfig}"
      # Add to the config that the caller passes this way, if any.
      n=''${GIT_CONFIG_COUNT:-0}
      for url in git@github.com: https://github.com/ ssh://git@github.com/; do
        export "GIT_CONFIG_KEY_$n=url.git@github-crane-checkpoints:cranebrowser/crane-checkpoints.insteadOf"
        export "GIT_CONFIG_VALUE_$n=''${url}cranebrowser/crane-checkpoints"
        n=$((n + 1))
      done
      export GIT_CONFIG_COUNT=$n
      exec git -C "$repo" "$@"
    '';
  };

  # symlink = false: macOS clears /run/agenix at boot (see bore-token in
  # ./default.nix).
  deployKey = name: {
    file = ../../../secrets + "/${name}-deploy-key.age";
    path = "${dir}/${name}";
    symlink = false;
    owner = "jsp";
    mode = "400";
  };
in
{
  age.secrets.crane-deploy-key = deployKey "crane";
  age.secrets.crane-checkpoints-deploy-key = deployKey "crane-checkpoints";

  environment.systemPackages = [ crane-push ];
}

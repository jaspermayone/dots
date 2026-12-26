{ pkgs, ... }:

# `git worktree-clean`: git runs any `git-<name>` found on PATH as a subcommand.
pkgs.writeShellApplication {
  name = "git-worktree-clean";

  runtimeInputs = [ pkgs.git ];

  text = builtins.readFile ./git-worktree-clean.sh;
}

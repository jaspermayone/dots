# Keep Spotlight and Time Machine away from code and agent state (nix-darwin).
#
# Agents write to ~/dev, ~/.claude and friends all day. Each write wakes
# mds_stores to re-index the file and adds a change for Time Machine to copy.
# This module stops both, without a trip to System Settings.
#
# Spotlight: every top-level entry of the home directory is excluded, except
# the ones in `spotlight.keep`. Spotlight exclusions cannot re-include a child,
# so "exclude ~ but keep ~/Library/Mail" has to be written as "exclude each
# sibling". Library stays so that Mail and Messages search still work, and
# Applications stays so that Home Manager apps still show up in the launcher.
# The list is computed at activation, so a new top-level folder is picked up
# at the next rebuild.
#
# Time Machine: only the paths in `timeMachine.exclude`. restic-darwin still
# backs all of them up to B2 every night, so Time Machine is the second copy,
# not the only one.
{
  config,
  lib,
  ...
}:
let
  cfg = config.castle.quietIndexing;
  q = lib.escapeShellArg;
  plist = "/System/Volumes/Data/.Spotlight-V100/VolumeConfiguration.plist";
in
{
  options.castle.quietIndexing = {
    enable = lib.mkEnableOption "Spotlight and Time Machine exclusions for code and agent state";

    home = lib.mkOption {
      type = lib.types.str;
      default = "/Users/jsp";
      description = "Home directory whose top-level entries Spotlight skips.";
    };

    spotlight.keep = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "Applications"
        "Library"
      ];
      description = "Top-level entries of `home` that Spotlight still indexes.";
    };

    spotlight.extraExclude = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "Library/Caches"
        "Library/pnpm"
        "Library/Developer"
        "Library/Application Support/Claude"
        "Library/Application Support/Codex"
        "Library/Application Support/Cursor"
        "Library/Application Support/Antigravity"
      ];
      description = "Paths inside the kept entries, relative to `home`, that Spotlight skips.";
    };

    timeMachine.exclude = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "dev"
        "src"
        "Library/Caches"
        "Library/pnpm"
        "Library/Application Support/Claude"
        "Library/Application Support/Codex"
        "Library/Application Support/Cursor"
        "Library/Application Support/Antigravity"
        ".claude"
        ".codex"
        ".cursor"
        ".gemini"
        ".grok"
      ];
      description = "Paths relative to `home` that Time Machine skips (fixed-path exclusions).";
    };
  };

  config = lib.mkIf cfg.enable {
    system.activationScripts.postActivation.text = lib.mkAfter ''
      echo "quiet-indexing: Spotlight and Time Machine exclusions" >&2
      home=${q cfg.home}
      pb=/usr/libexec/PlistBuddy
      plist=${q plist}
      changed=0

      spotlight_exclude() {
        # Exact-line match on the current list, so a rebuild adds nothing twice.
        if ! "$pb" -c 'Print :Exclusions' "$plist" 2>/dev/null | sed 's/^ *//' | grep -qxF -- "$1"; then
          # A failure here must not stop the rest of the activation.
          if "$pb" -c "Add :Exclusions: string $1" "$plist"; then
            changed=1
          else
            echo "quiet-indexing: could not exclude $1 from Spotlight" >&2
          fi
        fi
      }

      if [ -f "$plist" ]; then
        "$pb" -c 'Print :Exclusions' "$plist" >/dev/null 2>&1 \
          || "$pb" -c 'Add :Exclusions array' "$plist"
        for entry in "$home"/* "$home"/.[!.]*; do
          # Folders only: Spotlight does not follow symlinks, and the loose
          # dotfiles at the top level are not worth an entry each.
          [ -d "$entry" ] && [ ! -L "$entry" ] || continue
          case "''${entry##*/}" in
            ${lib.concatMapStringsSep "|" q cfg.spotlight.keep}) continue ;;
          esac
          spotlight_exclude "$entry"
        done
        for rel in ${lib.concatMapStringsSep " " q cfg.spotlight.extraExclude}; do
          [ -e "$home/$rel" ] && spotlight_exclude "$home/$rel"
        done
        if [ "$changed" = 1 ]; then
          # mds reads the exclusions at start, and drops the excluded entries
          # from the index once it sees them.
          launchctl kickstart -k system/com.apple.metadata.mds || true
        fi
      else
        echo "quiet-indexing: $plist is missing, Spotlight exclusions skipped" >&2
      fi

      for rel in ${lib.concatMapStringsSep " " q cfg.timeMachine.exclude}; do
        p="$home/$rel"
        [ -e "$p" ] || continue
        tmutil isexcluded "$p" | grep -q '^\[Excluded\]' || tmutil addexclusion -p "$p" \
          || echo "quiet-indexing: could not exclude $p from Time Machine" >&2
      done
    '';
  };
}

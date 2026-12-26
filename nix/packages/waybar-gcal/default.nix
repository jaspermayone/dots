{ pkgs, ... }:

# The `custom/gcal` module in nix/modules/home/desktop/bar.nix. gcalcli is
# baked in by store path, not put on PATH: waybar's own PATH is the user
# service's, which is not the login shell's.
pkgs.writers.writePython3Bin "waybar-gcal"
  {
    flakeIgnore = [ "E501" ];
  }
  (
    builtins.replaceStrings [ "@gcalcli@" ] [ "${pkgs.gcalcli}/bin/gcalcli" ] (
      builtins.readFile ./waybar-gcal.py
    )
  )

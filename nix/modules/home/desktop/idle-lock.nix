# Lock screen and idle handling. Stylix themes hyprlock.
#
#   5 min idle   dim the panel
#  10 min idle   lock
#  11 min idle   screen off
#  30 min idle   suspend
# The lid suspends at once (services.logind on the host); hypridle locks
# before every sleep, so the session is always locked on wake.
{
  config,
  lib,
  ...
}:

let
  cfg = config.jsp.desktop;
in
{
  config = lib.mkIf cfg.enable {
    programs.hyprlock = {
      enable = true;
      # No general:grace here. hyprlock 0.9 dropped the config option and kept
      # only the `--grace N` flag, which defaults to 0 (a password at once),
      # so the old `grace = 0` was both a config error and a no-op. Pass
      # `--grace N` in lock_cmd below if a grace period is ever wanted.
      settings.general.hide_cursor = true;
    };

    services.hypridle = {
      enable = true;
      settings = {
        general = {
          lock_cmd = "pidof hyprlock || hyprlock";
          before_sleep_cmd = "loginctl lock-session";
          after_sleep_cmd = "hyprctl dispatch dpms on";
        };
        listener = [
          {
            timeout = 300;
            on-timeout = "brightnessctl -s set 10%";
            on-resume = "brightnessctl -r";
          }
          {
            timeout = 600;
            on-timeout = "loginctl lock-session";
          }
          {
            timeout = 660;
            on-timeout = "hyprctl dispatch dpms off";
            on-resume = "hyprctl dispatch dpms on";
          }
          {
            timeout = 1800;
            on-timeout = "systemctl suspend";
          }
        ];
      };
    };
  };
}

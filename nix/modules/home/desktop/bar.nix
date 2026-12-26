# The top bar. Day one is waybar; Stylix colors it. Quickshell takes over
# when jsp.desktop.bar = "quickshell" (see ../quickshell).
#
# One rule for the right side: each thing shows once. These modules own
# network, bluetooth, audio, backlight and battery, so the matching applets
# run without a tray icon (see ./default.nix). The tray is for real apps.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.jsp.desktop;

  withCalendar = cfg.calendar == "gcalcli";

  # The calendar replaces the clock instead of sitting beside it: waybar's
  # clock tooltip renders its own month grid and takes no outside data, so the
  # only way to put real events behind the time is to draw the time too.
  # pkgs.waybar-gcal prints both, and the month grid with it.
  #
  # optionalAttrs, not an mkIf inside the settings attrset: the key has to be
  # absent, not false, or pkgs.waybar-gcal stays referenced and pulls gcalcli
  # and its Python dependencies into the closure with the calendar off.
  #
  # See ./calendar.nix for the OAuth token this needs, which a rebuild cannot
  # provide.
  calendarModules = lib.optionalAttrs withCalendar {
    "custom/clock" = {
      exec = lib.getExe pkgs.waybar-gcal;
      return-type = "json";
      # The clock is drawn by this script, so the poll sets how late the
      # minute can flip: 5 s at worst. The agenda behind it is cached for two
      # minutes, so this is not an API call every 5 s.
      interval = 5;
      # `pkill -SIGRTMIN+9 waybar` skips the cache's wait, for right after an
      # event is added.
      signal = 9;
      on-click = "xdg-open https://calendar.google.com/calendar/r/day";
    };
  };
in
{
  config = lib.mkIf (cfg.enable && cfg.bar == "waybar") {
    programs.waybar = {
      enable = true;
      systemd.enable = true; # starts with hyprland-session.target
      settings.main = {
        layer = "top";
        position = "top";
        height = 30;
        spacing = 0; # each module pads itself, see style below
        modules-left = [
          "hyprland/workspaces"
          "hyprland/window"
        ];
        modules-center = [ (if withCalendar then "custom/clock" else "clock") ];
        modules-right = [
          "tray"
          "power-profiles-daemon"
          "backlight"
          "pulseaudio"
          "bluetooth"
          "network"
          "battery"
        ];

        "hyprland/window" = {
          max-length = 60; # keep the title off the centre clock
          separate-outputs = true;
        };
        # The fallback clock, for calendar = "none". pkgs.waybar-gcal draws
        # its own time, including the hour with no leading zero that the date
        # library cannot do here.
        clock = {
          format = "{:%a %d %b  %I:%M %p}";
          tooltip-format = "<tt>{calendar}</tt>";
        };
        battery = {
          states = {
            warning = 25;
            critical = 10;
          };
          format = "{icon} {capacity}%";
          format-charging = "󰂄 {capacity}%";
          format-icons = [
            "󰁺"
            "󰁼"
            "󰁾"
            "󰂀"
            "󰁹"
          ];
        };
        backlight = {
          format = "󰃠 {percent}%";
          on-scroll-up = "brightnessctl set 5%+";
          on-scroll-down = "brightnessctl set 5%-";
        };
        pulseaudio = {
          format = "{icon} {volume}%";
          format-muted = "󰝟";
          format-icons.default = [
            "󰕿"
            "󰖀"
            "󰕾"
          ];
          on-click = "pavucontrol";
        };
        # The SSID stays on the bar. The signal and the address are in the
        # tooltip.
        network = {
          format-wifi = "󰖩 {essid}";
          format-ethernet = "󰈀";
          format-disconnected = "󰖪";
          tooltip-format-wifi = "{essid}  {signalStrength}%\n{ifname}  {ipaddr}";
          tooltip-format-ethernet = "{ifname}  {ipaddr}";
          tooltip-format-disconnected = "disconnected";
          on-click = "nm-connection-editor";
        };
        bluetooth = {
          format = "󰂯";
          format-off = "󰂲";
          format-connected = "󰂱 {num_connections}";
          tooltip-format-connected = "{device_enumerate}";
          on-click = "blueman-manager";
        };
        power-profiles-daemon = {
          format = "{icon}";
          format-icons = {
            default = "󰾅";
            performance = "󰓅";
            balanced = "󰾅";
            power-saver = "󰾆";
          };
        };
        tray = {
          icon-size = 16; # app icons arrive at mixed sizes; pin them
          spacing = 10;
        };
      }
      // calendarModules;

      # Stylix writes the colors and the font. This only sets the rhythm:
      # one padding for every module, so nothing crowds its neighbour.
      style = lib.mkAfter ''
        #workspaces button {
          padding: 0 7px;
        }
        #window {
          padding: 0 10px;
        }
        #clock,
        #custom-clock,
        #battery,
        #backlight,
        #pulseaudio,
        #network,
        #bluetooth,
        #power-profiles-daemon {
          padding: 0 9px;
        }
        #tray {
          padding: 0 6px;
        }
        #tray > widget {
          padding: 0 4px;
        }
        /* No colour on the calendar states: Stylix owns the palette here, and
           weight is enough to pull the eye to a meeting that is about to
           start. */
        #custom-clock.now,
        #custom-clock.soon {
          font-weight: bold;
        }
      '';
    };
  };
}

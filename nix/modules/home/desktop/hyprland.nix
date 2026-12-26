# Hyprland settings. The compositor package and portal come from the NixOS
# module (programs.hyprland), so home-manager only writes hyprland.conf.
# Colors and the cursor come from Stylix.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.jsp.desktop;

  launcherCmd =
    {
      fuzzel = "fuzzel";
      none = "";
    }
    .${cfg.launcher};

  # SUPER+1..9 to switch, SUPER+SHIFT+1..9 to move a window.
  workspaceBinds = lib.concatMap (
    n:
    let
      k = toString n;
    in
    [
      "$mod, ${k}, workspace, ${k}"
      "$mod SHIFT, ${k}, movetoworkspace, ${k}"
    ]
  ) (lib.range 1 9);

  osd = "${config.services.swayosd.package}/bin/swayosd-client";
in
{
  config = lib.mkIf cfg.enable {
    # The on-screen meter for volume and brightness (the binds below).
    services.swayosd.enable = true;

    # grimblast needs the target directory to exist.
    home.file."Pictures/Screenshots/.keep".text = "";

    wayland.windowManager.hyprland = {
      enable = true;
      # Use the NixOS module's Hyprland and portal, so the two never differ.
      package = null;
      portalPackage = null;
      # Starts hyprland-session.target, which the bar, mako, hypridle and the
      # applets hang off.
      systemd.enable = true;
      # The settings below are hyprlang. home-manager 26.05 switches the
      # default to Lua for new installs only.
      configType = "hyprlang";

      settings = {
        "$mod" = "SUPER";
        "$terminal" = "ghostty";

        monitor = [
          "eDP-1, preferred, auto, ${cfg.monitorScale}"
          # Anything else plugged in: native mode, to the right, scale 1.
          ", preferred, auto-right, 1"
        ];

        exec-once = [ "systemctl --user start hyprpolkitagent" ];

        # grimblast falls back to $HOME without this, so a saved
        # screenshot lands loose in the home directory.
        env = [ "XDG_SCREENSHOTS_DIR,${config.home.homeDirectory}/Pictures/Screenshots" ];

        input = {
          kb_layout = "us";
          follow_mouse = 1;
          # Natural scrolling on every pointer, as macOS does with the single
          # "com.apple.swipescrolldirection" switch (nix/darwin/default.nix).
          # The top-level value covers an external mouse; the touchpad block
          # below covers the built-in trackpad.
          natural_scroll = true;
          touchpad = {
            natural_scroll = true;
            tap-to-click = true;
            disable_while_typing = true;
          };
        };

        # Three-finger horizontal swipe changes workspace (0.51+ syntax).
        gesture = [ "3, horizontal, workspace" ];

        general = {
          gaps_in = 4;
          gaps_out = 8;
          border_size = 2;
          layout = "dwindle";
        };

        decoration = {
          rounding = 8;
        };

        misc = {
          disable_hyprland_logo = true;
          disable_splash_rendering = true;
          # Follow xdg-activation requests. Without this, a link clicked in
          # Ghostty opens the tab in Firefox but the focus stays in Ghostty,
          # so the page looks like it never opened (2026-11-24).
          focus_on_activate = true;
        };

        xwayland.force_zero_scaling = true;

        bind = [
          "$mod, Return, exec, $terminal"
          "$mod, Q, killactive"
          "$mod SHIFT, E, exit"
          "$mod, F, fullscreen"
          "$mod, V, togglefloating"
          "$mod, E, exec, nautilus"
          "$mod, L, exec, loginctl lock-session"
          "$mod SHIFT, V, exec, cliphist list | fuzzel --dmenu | cliphist decode | wl-copy"

          # espanso's search bar. espanso can detect its own shortcut, but
          # its key set has no punctuation (letters, digits, F-keys, arrows
          # and SPACE only), so semicolon has to come from here. The config
          # sets search_shortcut: OFF to stop espanso binding ALT+SPACE,
          # which is its default when the key is absent.
          "$mod, semicolon, exec, espanso cmd search"

          # Screenshots: SUPER+S is the everyday one, because the Razer
          # keyboard has no usable Print key. Area or monitor to the
          # clipboard, to paste straight into a chat or an editor.
          "$mod, S, exec, grimblast --notify copy area"
          "$mod SHIFT, S, exec, grimblast --notify copy output"

          # The same on Print, for a keyboard that has the key. The
          # copysave pair also writes a file to XDG_SCREENSHOTS_DIR.
          ", Print, exec, grimblast --notify copy area"
          "SHIFT, Print, exec, grimblast --notify copysave area"
          "$mod, Print, exec, grimblast --notify copysave output"

          "$mod, left, movefocus, l"
          "$mod, right, movefocus, r"
          "$mod, up, movefocus, u"
          "$mod, down, movefocus, d"
        ]
        ++ lib.optional (launcherCmd != "") "$mod, Space, exec, ${launcherCmd}"
        ++ workspaceBinds;

        # Mouse: SUPER+drag to move, SUPER+right-drag to resize.
        bindm = [
          "$mod, mouse:272, movewindow"
          "$mod, mouse:273, resizewindow"
        ];

        # Media and brightness keys, through swayosd so each press shows an
        # on-screen meter, as macOS does. bindel repeats while held and works
        # on the lock screen; bindl works on the lock screen.
        bindel = [
          ", XF86AudioRaiseVolume, exec, ${osd} --output-volume raise"
          ", XF86AudioLowerVolume, exec, ${osd} --output-volume lower"
          ", XF86MonBrightnessUp, exec, ${osd} --brightness raise"
          ", XF86MonBrightnessDown, exec, ${osd} --brightness lower"
        ];
        bindl = [
          ", XF86AudioMute, exec, ${osd} --output-volume mute-toggle"
          ", XF86AudioMicMute, exec, ${osd} --input-volume mute-toggle"
          ", XF86AudioPlay, exec, playerctl play-pause"
          ", XF86AudioNext, exec, playerctl next"
          ", XF86AudioPrev, exec, playerctl previous"
        ];
      };
    };
  };
}

# App launcher on SUPER+Space. Stylix colors fuzzel.
{
  config,
  lib,
  ...
}:

let
  cfg = config.jsp.desktop;
in
{
  config = lib.mkIf (cfg.enable && cfg.launcher == "fuzzel") {
    programs.fuzzel = {
      enable = true;
      settings.main = {
        terminal = "ghostty -e";
        layer = "overlay";
      };
    };
  };
}

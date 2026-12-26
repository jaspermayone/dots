# Notification daemon. Stylix colors mako.
{
  config,
  lib,
  ...
}:

let
  cfg = config.jsp.desktop;
in
{
  config = lib.mkIf (cfg.enable && cfg.notifications == "mako") {
    services.mako = {
      enable = true;
      settings = {
        default-timeout = 5000;
        border-radius = 8;
        layer = "overlay";
        anchor = "top-right";
      };
    };
  };
}

# bore client (home-manager).
#
# This used to be a 490-line shell script built with gum and jq. It is now a
# thin wrapper around the Go client in ../../../packages/bore/src, which is the same
# program upstream ships. The option surface has not changed, so
# nix/home/bore.nix needs no edit.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.atelier.bore;

  # The server address, port and domain are compiled in, so the binary needs no
  # config file to work. authTokenFile is a path the binary reads at run time;
  # the token itself stays in agenix and never reaches the store.
  bore = pkgs.callPackage ../../../packages/bore {
    inherit (cfg) serverAddr serverPort domain;
    authTokenFile = toString cfg.authTokenFile;
  };
in
{
  options.atelier.bore = {
    enable = lib.mkEnableOption "bore tunneling service";

    serverAddr = lib.mkOption {
      type = lib.types.str;
      default = "tun.hogwarts.channel";
      description = "bore server address";
    };

    serverPort = lib.mkOption {
      type = lib.types.port;
      default = 7000;
      description = "bore server port";
    };

    domain = lib.mkOption {
      type = lib.types.str;
      default = "tun.hogwarts.channel";
      description = "Domain for public tunnel URLs";
    };

    authTokenFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Path to file containing the frps authentication token";
    };
  };

  config = lib.mkIf cfg.enable {
    # frpc does the tunnelling; bore only writes its config and runs it. The
    # package bakes in the frpc path, so this is here for the user's own use.
    home.packages = [
      pkgs.frp
      bore
    ];
  };
}

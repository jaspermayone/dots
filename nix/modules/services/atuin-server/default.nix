# nix/modules/services/atuin-server/default.nix
# NixOS module for self-hosted Atuin sync server
{
  lib,
  config,
  pkgs,
  ...
}:
let
  cfg = config.atelier.services.atuin-server;

  # Upstream moved the sync server out of the `atuin` binary at 18.12.0. It is
  # now its own crate, built as the `atuin-server` binary — see the upstream
  # Dockerfile, which runs `cargo build --release --bin atuin-server`. There is
  # no "server" feature to enable any more, and no `atuin server` subcommand.
  #
  # Pinned to 18.15.2 to match the atuin client that nixpkgs 26.05 ships, so
  # client and server stay on the same sync protocol. Do not jump to 18.19.0
  # without care: it added a vendored [patch.crates-io] axoasset dependency
  # that needs the repo's `vendor/` tree, which 18.15.2 does not have.
  atuinServer = pkgs.rustPlatform.buildRustPackage {
    pname = "atuin-server";
    version = "18.15.2";

    src = pkgs.fetchFromGitHub {
      owner = "atuinsh";
      repo = "atuin";
      tag = "v18.15.2";
      hash = "sha256-EzN42LMe21XqxlAwhAdk1bO4nsV2WumuBKjazHcoe+4=";
    };

    cargoHash = "sha256-QMLEbki3QhAxEd0Wuzfs7UN1O/MaEQ/ggxA6cFGDL6U=";

    # Build only the server binary. Without this the whole workspace builds,
    # including the client and the daemon, which this host does not need.
    cargoBuildFlags = [
      "--bin"
      "atuin-server"
    ];

    nativeBuildInputs = [ pkgs.pkg-config ];
    buildInputs = [ pkgs.openssl ];

    # The workspace test suite covers the client and needs network and a live
    # database. Only the server binary is built here, so skip it.
    doCheck = false;

    meta.mainProgram = "atuin-server";
  };
in
{
  options.atelier.services.atuin-server = {
    enable = lib.mkEnableOption "Atuin sync server";

    hostname = lib.mkOption {
      type = lib.types.str;
      example = "atuin.example.com";
      description = "Hostname for the Atuin server.";
    };

    port = lib.mkOption {
      type = lib.types.int;
      default = 8888;
      description = "Internal port for the Atuin server.";
    };

    openRegistration = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Whether to allow new user registrations.";
    };

    dataDir = lib.mkOption {
      type = lib.types.path;
      default = "/var/lib/atuin-server";
      description = "Directory for Atuin server data (SQLite database).";
    };
  };

  config = lib.mkIf cfg.enable {
    # Probed and alerted on from nymphadora (nix/modules/system/probes).
    atelier.probes = [
      {
        url = "https://${cfg.hostname}/";
        service = "atuin";
      }
    ];

    # Systemd service for Atuin server
    systemd.services.atuin-server = {
      description = "Atuin Sync Server";
      after = [ "network.target" ];
      wantedBy = [ "multi-user.target" ];

      environment = {
        ATUIN_HOST = "127.0.0.1";
        ATUIN_PORT = toString cfg.port;
        ATUIN_OPEN_REGISTRATION = lib.boolToString cfg.openRegistration;
        # `Settings.db_settings` is `#[serde(flatten)]`, so `db_uri` stays a
        # top-level key even though it lives in a nested struct. The env name
        # is therefore the flat ATUIN_DB_URI. Do not "correct" this to
        # ATUIN_DB_SETTINGS__DB_URI — the server then fails to start with
        # `missing configuration field "db_uri"`.
        ATUIN_DB_URI = "sqlite://${cfg.dataDir}/atuin.db";
      };

      serviceConfig = {
        Type = "simple";
        ExecStart = "${atuinServer}/bin/atuin-server start";
        Restart = "on-failure";
        User = "atuin";
        Group = "atuin";
        WorkingDirectory = cfg.dataDir;

        # Hardening
        CapabilityBoundingSet = "";
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectControlGroups = true;
        LockPersonality = true;
        ReadWritePaths = [ cfg.dataDir ];
      };
    };

    # System user for Atuin
    users.users.atuin = {
      isSystemUser = true;
      group = "atuin";
      home = cfg.dataDir;
      createHome = true;
    };
    users.groups.atuin = { };

    # Traefik dynamic config fragment (file provider)
    environment.etc."traefik/conf.d/atuin.toml" = {
      source = (pkgs.formats.toml { }).generate "atuin.toml" {
        http = {
          routers.atuin = {
            rule = "Host(`${cfg.hostname}`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "atuin";
          };
          services.atuin.loadBalancer.servers = [
            { url = "http://127.0.0.1:${toString cfg.port}"; }
          ];
        };
      };
    };
  };
}

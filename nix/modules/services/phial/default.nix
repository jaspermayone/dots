# nix/modules/services/phial/default.nix
# NixOS module for phial, the memory server for coding agents (MCP + web UI).
{
  lib,
  config,
  pkgs,
  ...
}:
let
  cfg = config.atelier.services.phial;
  phial = pkgs.phial;
  settingsFormat = pkgs.formats.toml { };
in
{
  options.atelier.services.phial = {
    enable = lib.mkEnableOption "phial memory server";

    hostname = lib.mkOption {
      type = lib.types.str;
      example = "phial.example.com";
      description = "Public hostname phial is served on.";
    };

    port = lib.mkOption {
      type = lib.types.int;
      default = 7480;
      description = "Internal port for the phial server.";
    };

    dataDir = lib.mkOption {
      type = lib.types.path;
      default = "/var/lib/phial";
      description = "Directory for every store: users/<id>/ and pools/<name>/.";
    };

    primaryUser = lib.mkOption {
      type = lib.types.str;
      description = "Identity the CLI and a token sign-in act as (an OAuth sub).";
    };

    issuer = lib.mkOption {
      type = lib.types.str;
      example = "https://auth.example.com/application/o/phial/";
      description = "OAuth authorization server (OIDC issuer) URL.";
    };

    introspectionURL = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "RFC 7662 introspection endpoint. Empty means discovery.";
    };

    clientID = lib.mkOption {
      type = lib.types.str;
      description = ''
        OAuth client id phial uses to introspect tokens and to sign the UI in.
        The secret goes in environmentFile as PHIAL_OAUTH_CLIENT_SECRET.
      '';
    };

    acceptedAudiences = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        Token audiences accepted besides https://<hostname>/mcp. Authentik
        ignores the RFC 8707 resource indicator and sets aud to the client
        id, so name that client here.
      '';
    };

    allowedUsers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Identities (OAuth sub) that may use phial. Each gets its own store.";
    };

    requiredScopes = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "openid"
        "profile"
        "offline_access"
      ];
      description = ''
        Scopes every token must carry. They are also advertised as
        scopes_supported, which is what MCP clients request. Without openid
        Authentik puts no sub on the token; without offline_access it issues
        no refresh token and sessions end after 30 minutes.
      '';
    };

    uiLogin = lib.mkOption {
      type = lib.types.enum [
        "token"
        "oauth"
      ];
      default = "token";
      description = ''
        How the browser UI signs in. "oauth" needs https://<hostname>/auth/callback
        registered as a redirect URI on the provider; "token" uses PHIAL_TOKEN
        from environmentFile and acts as primaryUser.
      '';
    };

    proxyRegistration = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Make phial its own OAuth authorization server for MCP clients, so that
        a client can register itself (RFC 7591) even though Authentik cannot.
        Without it a hosted client (Executor) reads the metadata, finds no
        registration_endpoint, and cannot sign in at all.

        It needs https://<hostname>/oauth/callback registered as a redirect URI
        on the clientID client, which is a change in the Authentik UI, not here.
        clientID is accepted as an audience automatically, because every
        proxied token carries it in aud.

        Needs uiLogin = "oauth", which an assertion enforces.

        Needs phial 0.1.10 or newer. An older binary ignores the key without a
        word, so bump nix/packages/phial before turning this on.
      '';
    };

    firstPartyClients = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "phial-clients" ];
      description = ''
        Upstream client ids the operator owns, besides clientID. With
        proxyRegistration on, a client configured with a pasted id reaches
        phial's /oauth/authorize instead of the provider's, so phial has to
        know these ids. They get a consent page without the "registered
        itself" warning, a loopback redirect URI they could not register
        first, and the device grant that phial-client signs in with. They
        still authenticate, and they are never approved without a click.

        This is not acceptedAudiences: that answers which tokens to accept,
        and an id there must not thereby gain client privileges. An id here
        that uses the device grant gets a token with that id in aud, so it
        usually belongs in acceptedAudiences too.
      '';
    };

    pools = lib.mkOption {
      type = lib.types.listOf (
        lib.types.submodule {
          options = {
            name = lib.mkOption { type = lib.types.str; };
            members = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
            };
            readers = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
            };
            subjects = lib.mkOption { type = lib.types.listOf lib.types.str; };
          };
        }
      );
      default = [ ];
      description = "Shared pools: a store that several identities read and write, owning the listed subjects.";
    };

    llm = {
      provider = lib.mkOption {
        type = lib.types.enum [
          "anthropic"
          "openai"
        ];
        default = "anthropic";
        description = "anthropic: the Claude API through its SDK. openai: any OpenAI-compatible endpoint (baseURL).";
      };
      model = lib.mkOption {
        type = lib.types.str;
        default = "";
        example = "claude-haiku-5-5";
        description = "Model for extraction; empty disables extraction. The key goes in environmentFile as PHIAL_LLM_API_KEY.";
      };
      baseURL = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = "Endpoint for provider openai (empty means OpenRouter); optional override for anthropic.";
      };
    };

    environmentFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = ''
        Env file with secrets: PHIAL_OAUTH_CLIENT_SECRET, PHIAL_TOKEN (the UI
        token, 32+ chars) and, for extraction, PHIAL_LLM_API_KEY.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    # proxy_registration is a hard startup error without ui_login = oauth:
    # the consent page approves as the signed-in subject, and a token sign-in
    # acts as primaryUser, which the provider's sub will not match. Caught
    # here so a rebuild fails instead of the service crash-looping.
    assertions = [
      {
        assertion = !cfg.proxyRegistration || cfg.uiLogin == "oauth";
        message = "atelier.services.phial: proxyRegistration needs uiLogin = \"oauth\".";
      }
    ];

    environment.etc."phial/config.toml".source = settingsFormat.generate "phial-config.toml" {
      addr = "127.0.0.1:${toString cfg.port}";
      data_dir = cfg.dataDir;
      public_url = "https://${cfg.hostname}";
      primary_user = cfg.primaryUser;
      auth = {
        mode = "oauth";
        issuer = cfg.issuer;
        introspection_url = cfg.introspectionURL;
        client_id = cfg.clientID;
        accepted_audiences = cfg.acceptedAudiences;
        allowed_users = cfg.allowedUsers;
        required_scopes = cfg.requiredScopes;
        ui_login = cfg.uiLogin;
        proxy_registration = cfg.proxyRegistration;
        first_party_clients = cfg.firstPartyClients;
      };
      pools = cfg.pools;
      llm = {
        provider = cfg.llm.provider;
        model = cfg.llm.model;
        base_url = cfg.llm.baseURL;
      };
    };

    systemd.services.phial = {
      description = "phial memory server";
      after = [ "network.target" ];
      wantedBy = [ "multi-user.target" ];
      restartTriggers = [ config.environment.etc."phial/config.toml".source ];

      environment = {
        PHIAL_CONFIG = "/etc/phial/config.toml";
      };

      serviceConfig = {
        Type = "simple";
        ExecStart = "${lib.getExe phial} serve";
        Restart = "on-failure";
        User = "phial";
        Group = "phial";
        WorkingDirectory = cfg.dataDir;
      }
      // lib.optionalAttrs (cfg.environmentFile != null) {
        EnvironmentFile = cfg.environmentFile;
      }
      // {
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

    users.users.phial = {
      isSystemUser = true;
      group = "phial";
      home = cfg.dataDir;
      createHome = true;
    };
    users.groups.phial = { };

    environment.systemPackages = [ phial ];

    # Traefik dynamic config fragment (file provider), like lard's.
    environment.etc."traefik/conf.d/phial.toml" = {
      source = settingsFormat.generate "phial.toml" {
        http = {
          routers.phial = {
            rule = "Host(`${cfg.hostname}`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "phial";
          };
          services.phial.loadBalancer.servers = [
            { url = "http://127.0.0.1:${toString cfg.port}"; }
          ];
        };
      };
    };
  };
}

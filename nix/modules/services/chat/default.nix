# nix/modules/services/chat/default.nix
# Open WebUI as a Claude chat for guests (roommates), so they do not use
# Jasper's own claude.ai account. Each guest signs in through Authentik and
# gets their own Open WebUI account and chat history.
#
#   browser ─HTTPS─> alastor Traefik ─tailnet─> rosmerta:<port> ─> api.anthropic.com
#                                                       └─> shared MCP servers
#
# Claude comes from the API of the Console org that gets $200 of credit a
# month. The key in environmentFile belongs to a separate Console workspace
# with its own monthly spend limit, so guests cannot use the whole credit.
# Set that limit in the Console, not here: Open WebUI has no spend cap.
#
# Open WebUI speaks the OpenAI API. Anthropic's OpenAI-compatible endpoint
# (https://api.anthropic.com/v1/) is the connection.
#
# Who gets in: Authentik binds the application to allowedGroup and
# adminGroup, and Open WebUI checks the same groups at every sign-in
# (OAUTH_ALLOWED_ROLES). A new account with no groups claim waits as
# "pending" until an admin approves it.
#
# The Open WebUI admin can read every chat. The guests know this.
#
# Open Terminal (terminal.enable) gives Claude a Linux machine: a podman
# container on this host with Python, LaTeX, pandoc and LibreOffice. Claude
# runs commands there, and the guest downloads what it makes from the file
# browser in the chat. The in-browser code interpreter cannot do this: it
# has no LaTeX, and a file it makes stays in the browser.
#
#   Open WebUI ─127.0.0.1:8000─> open-terminal container ─> internet only
#
# Multi-user mode gives each guest a Linux account and home of their own,
# from the X-User-Id that Open WebUI sends. Upstream says it is not a
# security boundary between users: one guest who tries can read another's
# files. All guests are roommates, trusted the same, so that is accepted.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.atelier.services.chat;
  tcfg = cfg.terminal;
  podman = "${config.virtualisation.podman.package}/bin/podman";
  bridge = "oterm0";
  terminalId = "open-terminal";
  # The key is made on the host at the first start and never leaves it, so
  # it needs no agenix secret.
  keyDir = "/var/lib/open-terminal";

  # As in the wrapvm module: the container reaches the public internet and
  # nothing else. No LAN (the hogwarts DCs share VLAN 20), no tailnet, no
  # host ports. IPv4 only: the podman network has no IPv6.
  privateRanges = lib.concatStringsSep ", " [
    "0.0.0.0/8"
    "10.0.0.0/8"
    "100.64.0.0/10" # CGNAT: the tailnet
    "127.0.0.0/8"
    "169.254.0.0/16"
    "172.16.0.0/12"
    "192.168.0.0/16"
    "224.0.0.0/4"
  ];

  # The connection without its key. open-terminal-key adds the key and
  # writes the result to an env file that only root reads.
  terminalConnection = {
    id = terminalId;
    name = "Linux machine";
    url = "http://127.0.0.1:${toString tcfg.port}";
    # Where Open WebUI reads the tool list. Never "": Open WebUI falls back
    # to /openapi.json only when the key is missing, and an empty path
    # makes the terminal "unavailable" in every chat.
    path = "/openapi.json";
    auth_type = "bearer";
    key = "";
    enabled = true;
    config.access_grants = [
      {
        principal_type = "user";
        principal_id = "*";
        permission = "read";
      }
    ];
  };
  # The image with tcfg.packages added, built on the host. Installing them at
  # each container start (OPEN_TERMINAL_PACKAGES) takes minutes, and every
  # chat fails with "Terminal unavailable" until it ends. The tag changes
  # with the base image and the package list, so a change builds again.
  localImage = "localhost/open-terminal-local:${
    builtins.substring 0 12 (
      builtins.hashString "sha256" (tcfg.image + lib.concatStringsSep " " tcfg.packages)
    )
  }";
  containerfile = pkgs.writeText "open-terminal.Containerfile" ''
    FROM ${tcfg.image}
    USER root
    RUN apt-get update \
      && apt-get install -y --no-install-recommends ${lib.concatStringsSep " " tcfg.packages} \
      && rm -rf /var/lib/apt/lists/*
    USER user
  '';
  connectionsFile = pkgs.writeText "open-terminal-connections.json" (
    builtins.toJSON [ terminalConnection ]
  );
in
{
  options.atelier.services.chat = {
    enable = lib.mkEnableOption "Open WebUI Claude chat for guests, behind Authentik";

    hostname = lib.mkOption {
      type = lib.types.str;
      example = "chat.hogwarts.dev";
      description = "Public hostname. alastor's Traefik routes it here over the tailnet.";
    };

    authentikHostname = lib.mkOption {
      type = lib.types.str;
      example = "a.hogwarts.dev";
    };

    authentikSlug = lib.mkOption {
      type = lib.types.str;
      default = "open-webui";
      description = "Slug of the Authentik application.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 3000;
      description = ''
        Port on all interfaces, open on tailscale0 only. tag:ingress -> tag:app
        allows tcp:3000 in the tailnet policy (jaspermayone/infra). Another port needs a grant.
      '';
    };

    defaultModel = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "claude-sonnet-5-5";
      description = ''
        Model of a new chat for a user who never picked one. A model that a
        user picked is saved in their settings and wins over this.
      '';
    };

    mcpServers = lib.mkOption {
      description = ''
        Shared MCP servers (Streamable HTTP), for every user. Only servers that
        need no credential: a guest's tool call runs with whatever the server
        can reach. Never Executor, which holds Jasper's accounts.
      '';
      default = [ ];
      type = lib.types.listOf (
        lib.types.submodule {
          options = {
            id = lib.mkOption { type = lib.types.str; };
            name = lib.mkOption { type = lib.types.str; };
            url = lib.mkOption { type = lib.types.str; };
            description = lib.mkOption {
              type = lib.types.str;
              default = "";
            };
          };
        }
      );
    };

    allowedGroup = lib.mkOption {
      type = lib.types.str;
      default = "claude-guests";
      description = "Authentik group whose members get the Open WebUI role user.";
    };

    adminGroup = lib.mkOption {
      type = lib.types.str;
      default = "claude-admins";
      description = "Authentik group whose members get the Open WebUI role admin.";
    };

    syncedGroups = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "dorm" ];
      description = ''
        Authentik groups, besides allowedGroup and adminGroup, that Open WebUI
        copies as its own groups at each sign-in, to share chats, skills and
        models with. Every other Authentik group of a user is skipped.
      '';
    };

    terminal = {
      enable = lib.mkEnableOption "Open Terminal, a Linux container where Claude runs commands and makes files";

      image = lib.mkOption {
        type = lib.types.str;
        # v0.19.2 (6a33b6f), 2026-12-14. Upstream publishes only `latest`, so
        # the image is pinned by digest. To upgrade: read the changelog, take
        # the new index digest of ghcr.io/open-webui/open-terminal:latest,
        # change this, deploy.
        default = "ghcr.io/open-webui/open-terminal@sha256:edde57e1dc558e97d5585dc6ffa01a697fc4ed3f8dee49c097ef74979933bc5c";
      };

      port = lib.mkOption {
        type = lib.types.port;
        default = 8000;
        description = "Port on 127.0.0.1 only. Open WebUI proxies every request.";
      };

      subnet = lib.mkOption {
        type = lib.types.str;
        default = "10.89.0.0/24";
      };

      gateway = lib.mkOption {
        type = lib.types.str;
        default = "10.89.0.1";
      };

      packages = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        # The image has texlive-latex-base only. These add geometry, enumitem,
        # multicol, tcolorbox and the fonts that study guides use.
        default = [
          "texlive-latex-recommended"
          "texlive-latex-extra"
          "texlive-fonts-recommended"
        ];
        description = ''
          Debian packages added to the image. open-terminal-image builds the
          image on the host once for each image and package list.
        '';
      };
    };

    environmentFile = lib.mkOption {
      type = lib.types.path;
      description = ''
        Env file with the secrets, one KEY=VALUE a line:
          OPENAI_API_KEYS=<Anthropic API key of the guest workspace>
          OAUTH_CLIENT_ID=<Authentik client ID>
          OAUTH_CLIENT_SECRET=<Authentik client secret>
          WEBUI_SECRET_KEY=<random, signs the sessions>
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    services.open-webui = {
      enable = true;
      # All interfaces so the tailnet reaches it. The firewall below opens the
      # port on tailscale0 only.
      host = "0.0.0.0";
      inherit (cfg) port;
      inherit (cfg) environmentFile;
      environment = {
        SCARF_NO_ANALYTICS = "True";
        DO_NOT_TRACK = "True";
        ANONYMIZED_TELEMETRY = "False";

        # Nix is the source of truth. With persistent config on, Open WebUI
        # copies these into its database at the first start and ignores later
        # changes here.
        ENABLE_PERSISTENT_CONFIG = "False";

        # The module sets http://localhost:<port>. OAuth redirects and links
        # need the public URL.
        WEBUI_URL = "https://${cfg.hostname}";
        # The default is "*", which Open WebUI warns about at start.
        CORS_ALLOW_ORIGIN = "https://${cfg.hostname}";

        DEFAULT_MODELS = lib.mkIf (cfg.defaultModel != null) cfg.defaultModel;

        # Claude only.
        ENABLE_OLLAMA_API = "False";
        ENABLE_OPENAI_API = "True";
        OPENAI_API_BASE_URLS = "https://api.anthropic.com/v1";

        # Sign-in through Authentik only. No local accounts, no sign-up form.
        ENABLE_SIGNUP = "False";
        ENABLE_LOGIN_FORM = "False";
        ENABLE_OAUTH_SIGNUP = "True";
        # Off: a match by email lets whoever controls an Authentik email take
        # over an Open WebUI account.
        OAUTH_MERGE_ACCOUNTS_BY_EMAIL = "False";
        OAUTH_PROVIDER_NAME = "Authentik";
        OPENID_PROVIDER_URL = "https://${cfg.authentikHostname}/application/o/${cfg.authentikSlug}/.well-known/openid-configuration";
        OPENID_REDIRECT_URI = "https://${cfg.hostname}/oauth/oidc/callback";
        OAUTH_SCOPES = "openid email profile groups";

        # Authentik groups decide the role at every sign-in. A user in neither
        # group is refused.
        ENABLE_OAUTH_ROLE_MANAGEMENT = "True";
        OAUTH_ROLES_CLAIM = "groups";
        OAUTH_ALLOWED_ROLES = cfg.allowedGroup;
        OAUTH_ADMIN_ROLES = cfg.adminGroup;
        # The fallback when no groups claim comes: an admin must approve.
        DEFAULT_USER_ROLE = "pending";

        # Copy Authentik groups into Open WebUI groups at each sign-in, and
        # make the missing ones. The block list is one regex that matches
        # every group name except ours, so a user's other Authentik groups
        # (grafana-admins and the rest) do not show up here.
        ENABLE_OAUTH_GROUP_MANAGEMENT = "True";
        ENABLE_OAUTH_GROUP_CREATION = "True";
        OAUTH_GROUPS_CLAIM = "groups";
        OAUTH_BLOCKED_GROUPS = builtins.toJSON [
          "^(?!(?:${
            lib.concatMapStringsSep "|" lib.escapeRegex (
              [
                cfg.allowedGroup
                cfg.adminGroup
              ]
              ++ cfg.syncedGroups
            )
          })$)"
        ];

        # Every model starts its chats with the shared MCP servers on. A
        # per-model setting in Workspace > Models still wins. Function calling
        # needs no default: 0.12 uses native calling unless a model says
        # "legacy".
        #
        # The code interpreter is on in every new chat too. It is the only
        # way the model makes a file: Python in the user's browser (Pyodide)
        # writes to /mnt/uploads, and the user downloads it from there. Off,
        # Claude says that it cannot make files. With native calling it is an
        # execute_code tool that Claude calls only when it needs it. The chat
        # turns the feature on only when the model's capabilities include
        # code_interpreter, so both keys are needed. Defaults merge under the
        # per-model capabilities, so a model can still turn it off.
        DEFAULT_MODEL_METADATA = builtins.toJSON (
          {
            toolIds = map (s: "server:mcp:${s.id}") cfg.mcpServers;
            capabilities.code_interpreter = true;
            defaultFeatureIds = [ "code_interpreter" ];
          }
          # With a terminal, every new chat starts with it selected. The chat
          # then turns the code interpreter off: the two are exclusive.
          // lib.optionalAttrs tcfg.enable { inherit terminalId; }
        );

        # Shared MCP servers. Persistent config is off, so an access change in
        # the UI is lost at the next restart: access_grants here makes each
        # server readable by every user.
        TOOL_SERVER_CONNECTIONS = builtins.toJSON (
          map (s: {
            type = "mcp";
            inherit (s) url;
            spec_type = "url";
            spec = "";
            path = "";
            auth_type = "none";
            key = "";
            config = {
              enable = true;
              access_grants = [
                {
                  principal_type = "user";
                  principal_id = "*";
                  permission = "read";
                }
              ];
            };
            info = {
              inherit (s) id name description;
            };
          }) cfg.mcpServers
        );
      };
    };

    networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ cfg.port ];

    # wants, not requires: with requires, a deploy that changes
    # open-terminal-key stops Open WebUI and never starts it again (it took
    # chat down on 2026-12-14). restartTriggers restarts Open WebUI when the
    # connection changes, because the env file path stays the same.
    systemd.services.open-webui = lib.mkIf tcfg.enable {
      after = [ "open-terminal-key.service" ];
      wants = [ "open-terminal-key.service" ];
      restartTriggers = [ connectionsFile ];
      # TERMINAL_SERVER_CONNECTIONS, with the key.
      serviceConfig.EnvironmentFile = [ "${keyDir}/open-webui.env" ];
    };

    systemd.services.open-terminal-key = lib.mkIf tcfg.enable {
      description = "API key for Open Terminal";
      path = [
        pkgs.jq
        pkgs.openssl
      ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        UMask = "0077";
      };
      script = ''
        mkdir -p ${keyDir}
        if [ ! -s ${keyDir}/api-key ]; then
          openssl rand -hex 32 > ${keyDir}/api-key
        fi
        key=$(cat ${keyDir}/api-key)
        printf 'OPEN_TERMINAL_API_KEY=%s\n' "$key" > ${keyDir}/container.env
        # Single quotes: systemd then keeps the JSON's double quotes.
        conns=$(jq -c --arg key "$key" '.[0].key = $key' ${connectionsFile})
        printf "TERMINAL_SERVER_CONNECTIONS='%s'\n" "$conns" > ${keyDir}/open-webui.env
      '';
    };

    virtualisation.podman.enable = lib.mkIf tcfg.enable true;
    virtualisation.oci-containers.backend = lib.mkIf tcfg.enable "podman";

    # The network must exist before the container, with this bridge name and
    # subnet, because the egress table matches the bridge name.
    systemd.services.open-terminal-network = lib.mkIf tcfg.enable {
      description = "podman network for Open Terminal";
      before = [ "podman-open-terminal.service" ];
      requiredBy = [ "podman-open-terminal.service" ];
      path = [ pkgs.jq ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        want="${bridge} ${tcfg.subnet}"
        if ${podman} network exists open-terminal; then
          got=$(${podman} network inspect open-terminal | jq -r '.[0].network_interface + " " + .[0].subnets[0].subnet')
          if [ "$got" != "$want" ]; then
            echo "podman network open-terminal is '$got', want '$want'."
            echo "Stop podman-open-terminal, run 'podman network rm open-terminal', deploy again."
            exit 1
          fi
        else
          ${podman} network create --disable-dns --interface-name ${bridge} \
            --subnet ${tcfg.subnet} --gateway ${tcfg.gateway} open-terminal
        fi
      '';
    };

    systemd.services.open-terminal-image = lib.mkIf tcfg.enable {
      description = "Build the Open Terminal image with the extra packages";
      before = [ "podman-open-terminal.service" ];
      requiredBy = [ "podman-open-terminal.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        # The first build pulls about 2 GB and installs TeX.
        TimeoutStartSec = 1800;
      };
      script = ''
        if ! ${podman} image exists ${localImage}; then
          ${podman} build --pull=missing -t ${localImage} -f ${containerfile} /var/empty
        fi
      '';
    };

    systemd.services.podman-open-terminal = lib.mkIf tcfg.enable {
      after = [ "open-terminal-key.service" ];
      wants = [ "open-terminal-key.service" ];
    };

    # Every chat fails while the terminal does not answer, because it is
    # selected by default. podman restarts a container that exits; this
    # restarts one that runs but hangs. It skips a unit that is not active,
    # so it never fights a start or a deploy, and it waits out two retries.
    systemd.services.open-terminal-watchdog = lib.mkIf tcfg.enable {
      description = "Restart Open Terminal when it stops answering";
      path = [ pkgs.curl ];
      serviceConfig.Type = "oneshot";
      script = ''
        systemctl is-active --quiet podman-open-terminal.service || exit 0
        if ! curl -fsS -m 10 --retry 2 --retry-delay 10 --retry-all-errors \
          http://127.0.0.1:${toString tcfg.port}/health > /dev/null; then
          echo "Open Terminal does not answer /health; restarting it"
          systemctl restart podman-open-terminal.service
        fi
      '';
    };
    systemd.timers.open-terminal-watchdog = lib.mkIf tcfg.enable {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "5min";
        OnUnitActiveSec = "1min";
      };
    };

    virtualisation.oci-containers.containers.open-terminal = lib.mkIf tcfg.enable {
      image = localImage;
      # Built by open-terminal-image, never pulled.
      pull = "never";
      ports = [ "127.0.0.1:${toString tcfg.port}:8000" ];
      # Multi-user mode keeps each guest's home under /home.
      volumes = [ "open-terminal-home:/home" ];
      environmentFiles = [ "${keyDir}/container.env" ];
      environment = {
        OPEN_TERMINAL_MULTI_USER = "true";
        # No coding agent CLIs: they would need accounts of their own.
        OPEN_TERMINAL_ENABLE_AGENTS = "false";
      };
      extraOptions = [
        "--network=open-terminal"
        # Public resolvers, not the hogwarts DCs, which would list every
        # internal name. The egress table blocks the DCs anyway.
        "--dns=1.1.1.1"
        "--dns=9.9.9.9"
        # rosmerta has 2 cores and 8 GB, and Open WebUI needs about 2 GB.
        "--cpus=1.5"
        "--memory=3g"
        "--pids-limit=1024"
      ];
    };

    # From the wrapvm module. Priority -10 runs before the NixOS firewall and
    # netavark's own rules, and a drop here is final. Replies to the
    # connections that Open WebUI opens through the loopback publish are
    # established, so they pass.
    networking.nftables.enable = lib.mkIf tcfg.enable true;
    networking.nftables.tables.open-terminal-egress = lib.mkIf tcfg.enable {
      family = "inet";
      content = ''
        chain forward {
          type filter hook forward priority filter - 10; policy accept;
          iifname "${bridge}" ip daddr { ${privateRanges} } drop
          iifname "${bridge}" meta nfproto ipv6 drop
        }
        chain input {
          type filter hook input priority filter - 10; policy accept;
          iifname "${bridge}" ct state established,related accept
          iifname "${bridge}" drop
        }
      '';
    };
  };
}

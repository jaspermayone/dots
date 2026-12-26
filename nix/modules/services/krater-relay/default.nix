# nix/modules/services/krater-relay/default.nix
#
# krater-relay: the way out to the internet for jobs on partner compute (patchworklabsorg/krater, docs/compute/relay.md).
# Job traffic is hostile by assumption. It stays in a network namespace of its own, and may leave by the uplink only.
#
# To stop it at once and keep it off, also after a deploy or a reboot:
# `touch /var/lib/krater-relay-off && systemctl stop krater-relay`. Remove the file and start the service to undo it.
# After a limit stopped it or cut a slot off, `krater-relay resume` (relay.md, "Watch and stop"). To remove it: `enable = false`, deploy, then delete /var/lib/krater-relay and
# /var/log/krater-relay.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.atelier.services.krater-relay;
  json = pkgs.formats.json { };
  link = "krater-up";
  tools = with pkgs; [
    iptables
    iproute2
    nftables
    procps
    util-linux
    wireguard-tools
  ];
  relay = lib.getExe cfg.package;
  # Everything but the peers, which are in a secret: krater-relay-config puts the two together.
  settingsFile = json.generate "krater-relay.json" (
    cfg.settings
    // {
      listen_port = cfg.port;
      private_key_file = cfg.privateKeyFile;
      iptables = config.virtualisation.docker.enable;
      inherit (cfg) uplink;
    }
  );
  configFile = "/run/krater-relay-config/config.json";
  flags = "-config ${configFile} -state /var/lib/krater-relay -logs /var/log/krater-relay -run /run/krater-relay -host-socket /run/krater-relay-host/socket";
  # A person's command for `krater-relay check` and `krater-relay resume`, with the right files.
  wrapper = pkgs.writeShellScriptBin "krater-relay" ''
    PATH=${lib.makeBinPath tools}
    exec ${relay} ${flags} "$@"
  '';
  # After a limit stopped the relay, a start is skipped until a person runs `krater-relay resume`. The relay refuses to
  # start by itself too, but as a failed unit: each later deploy of this host would then fail and be rolled back.
  notStopped = pkgs.writeShellScript "krater-relay-not-stopped" ''
    state=/var/lib/krater-relay/state.json
    if [ -s "$state" ] && [ -n "$(${lib.getExe pkgs.jq} -r '.stopped // ""' "$state")" ]; then
      echo "a limit stopped the relay: see \`krater-relay resume\`"
      exit 1
    fi
  '';
  alert = lib.optional (cfg.ntfyUrl != null) "krater-relay-alert.service";
in
{
  options.atelier.services.krater-relay = {
    enable = lib.mkEnableOption "the krater relay";
    package = lib.mkOption {
      type = lib.types.package;
      description = "The program, from a reviewed commit by hash (package.nix). This host builds nothing itself.";
    };
    uplink = lib.mkOption {
      type = lib.types.str;
      description = "The interface to the internet. No default: check it on the host.";
    };
    port = lib.mkOption {
      type = lib.types.port;
      default = 51820;
      description = "UDP port for the machines. It is open on the tailnet's interface only.";
    };
    privateKeyFile = lib.mkOption {
      type = lib.types.str;
      description = "The relay's WireGuard key, an agenix secret with mode 0400 that root owns.";
    };
    peersFile = lib.mkOption {
      type = lib.types.str;
      description = ''
        An agenix secret with one line for each slot (a GPU of a machine): `198.18.0.2 <public key>`. That is what
        `krater-runner agent --keys` prints on the machine. The slot's name in the log and the metrics comes from the
        address: 198.18.0.2 is slot-0-2.
      '';
    };
    settings = lib.mkOption {
      inherit (json) type;
      description = ''
        The rest of the configuration: docs/compute/relay.md in the krater repo. Everyone on the host can read it in the
        Nix store, so a site's addresses go to `blocked_file`, never to `blocked`.
      '';
    };
    secretFiles = lib.mkOption {
      type = lib.types.listOf lib.types.path;
      default = [ ];
      description = "The encrypted files of the secrets above. A change to one of them restarts the relay on a deploy, which ends the open connections of all jobs.";
    };
    ntfyUrl = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Topic that gets a message when the relay fails, stops itself or cuts a slot off.";
    };
    ntfyTokenFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "An agenix secret with one line: `header = \"Authorization: Bearer ...\"`. The token may only write to that topic.";
    };
    metricsPort = lib.mkOption {
      type = lib.types.port;
      default = 9169;
      description = "Port on the tailnet for the relay's own metrics. An exporter that the host has already stays as it is.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = config.boot.kernel.sysctl."net.ipv4.ip_forward" or null != 0;
        message = "krater-relay needs IPv4 forwarding on the uplink. `krater-relay check` reads the live value.";
      }
      {
        assertion = !(cfg.settings ? blocked) && !(cfg.settings ? peers);
        message = "krater-relay: the store is readable by all users. Use a secret: blocked_file for networks, peersFile for peers.";
      }
    ];

    environment.systemPackages = [ wrapper ];
    boot.kernelModules = [
      "wireguard"
      "nf_conntrack_netlink"
      "nfnetlink_cttimeout"
    ];

    users.users.krater-relay = {
      isSystemUser = true;
      group = "krater-relay";
    };
    users.groups.krater-relay = { };

    # A DHCP client would look for a server on the relay's link.
    networking.dhcpcd.denyInterfaces = [ link ];
    # Neither port is open to the internet: only the tailnet's interface is listed here.
    networking.firewall.interfaces.${config.services.tailscale.interfaceName} = {
      allowedUDPPorts = [ cfg.port ];
      allowedTCPPorts = [ cfg.metricsPort ];
    };

    systemd.services.krater-relay-config = {
      description = "Krater relay, its configuration with the peers";
      restartTriggers = cfg.secretFiles;
      onFailure = alert; # the relay then doesn't start, which isn't a failure of its own unit
      path = [ pkgs.jq ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        Group = "krater-relay";
        UMask = "0027";
        RuntimeDirectory = "krater-relay-config";
        RuntimeDirectoryMode = "0750";
        CapabilityBoundingSet = "";
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateNetwork = true;
        PrivateTmp = true;
      };
      # A line that isn't an address and a key ends it, and the relay doesn't start. The message doesn't quote the line.
      script = ''
        jq -n --rawfile peers ${lib.escapeShellArg cfg.peersFile} --slurpfile settings ${settingsFile} '
          $settings[0] + { peers: [
            $peers | split("\n")[] | select(test("\\S"))
            | (capture("^\\s*(?<address>198\\.1[89]\\.(?<a>[0-9]+)\\.(?<b>[0-9]+))\\s+(?<public_key>[A-Za-z0-9+/]{43}=)\\s*$")
               // error("a line of the peers file is not an address and a public key"))
            | { name: "slot-\(.a)-\(.b)", address, public_key }
          ] }' >/run/krater-relay-config/new
        mv /run/krater-relay-config/new ${configFile}
      '';
    };

    systemd.services.krater-relay = {
      description = "Krater relay";
      restartTriggers = cfg.secretFiles;
      wants = [ "network-online.target" ];
      after = [
        "network-online.target"
        "docker.service"
        "krater-relay-config.service"
        "krater-relay-host.service"
      ];
      requires = [
        "krater-relay-config.service"
        "krater-relay-host.service"
      ];
      wantedBy = [ "multi-user.target" ];
      onFailure = alert;
      path = tools;
      unitConfig = {
        StartLimitIntervalSec = "10min";
        StartLimitBurst = 5;
        ConditionPathExists = "!/var/lib/krater-relay-off";
      };
      serviceConfig = {
        Type = "notify";
        User = "krater-relay";
        NotifyAccess = "all";
        ExecCondition = notStopped;
        ExecStart = "${relay} ${flags} run";
        ExecStartPost = "+${relay} ${flags} up $MAINPID";
        ExecStopPost = [
          "-${relay} ${flags} ended" # first: a cleanup that fails ends the list
          "+${relay} ${flags} down"
        ];
        Restart = "on-failure";
        RestartSec = 10;
        RestartPreventExitStatus = 3; # a limit stopped it: a person decides
        # No right on the host: it makes a user namespace, and has rights over the network inside that.
        CapabilityBoundingSet = "";
        RestrictNamespaces = "user net";
        MemoryMax = "128M";
        MemorySwapMax = 0;
        CPUQuota = "25%";
        TasksMax = 64;
        StateDirectory = "krater-relay";
        StateDirectoryMode = "0700";
        LogsDirectory = "krater-relay";
        LogsDirectoryMode = "0700";
        RuntimeDirectory = "krater-relay";
        RuntimeDirectoryPreserve = true;
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectControlGroups = true;
        RestrictSUIDSGID = true;
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_INET"
          "AF_NETLINK"
        ];
        SystemCallArchitectures = "native";
        SystemCallFilter = "@system-service";
      };
    };

    # Ends a slot's connections in the host's own table when the relay asks. It is apart, so that the program that handles
    # what jobs send has no right on the host.
    systemd.services.krater-relay-host = {
      description = "Krater relay, the host's table of connections";
      partOf = [ "krater-relay.service" ];
      onFailure = alert;
      requires = [ "krater-relay-config.service" ];
      after = [ "krater-relay-config.service" ];
      serviceConfig = {
        Type = "notify";
        Group = "krater-relay";
        ExecStart = "${relay} ${flags} host";
        Restart = "on-failure";
        RestartSec = 2;
        CapabilityBoundingSet = "CAP_NET_ADMIN";
        RuntimeDirectory = "krater-relay-host";
        RuntimeDirectoryMode = "0750";
        MemoryMax = "64M";
        MemorySwapMax = 0;
        CPUQuota = "10%";
        TasksMax = 32;
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectControlGroups = true;
        ProtectProc = "invisible";
        RestrictNamespaces = true;
        RestrictSUIDSGID = true;
        RestrictRealtime = true;
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_NETLINK"
        ];
        SystemCallArchitectures = "native";
        SystemCallFilter = "@system-service";
      };
    };

    # What the relay wrote to its alert file (a slot that was cut off, or why it stopped), and any other failure.
    systemd.paths.krater-relay-alert = lib.mkIf (cfg.ntfyUrl != null) {
      wantedBy = [ "multi-user.target" ];
      pathConfig.PathChanged = "/run/krater-relay/alert";
    };
    systemd.services.krater-relay-alert = lib.mkIf (cfg.ntfyUrl != null) {
      description = "Send what the krater relay says";
      serviceConfig = {
        Type = "oneshot";
        DynamicUser = true;
        LoadCredential = lib.optional (cfg.ntfyTokenFile != null) "token:${cfg.ntfyTokenFile}";
      };
      # The token is in a file for curl, so it isn't in the list of processes.
      script = ''
        state=$(${pkgs.systemd}/bin/systemctl is-active krater-relay || true)
        text=$(head -c 4000 /run/krater-relay/alert 2>/dev/null || echo "no reason given: see the journal")
        printf 'service: %s. at the last alert:\n%s\n' "$state" "$text" | ${lib.getExe pkgs.curl} -fsS -m 10 --retry 3 \
          ${lib.optionalString (cfg.ntfyTokenFile != null) ''--config "$CREDENTIALS_DIRECTORY/token"''} \
          -H "Title: krater relay" --data-binary @- ${lib.escapeShellArg cfg.ntfyUrl}
      '';
    };

    # /run/krater-relay/metrics.prom and nothing else of the host, in an exporter of its own.
    systemd.services.krater-relay-metrics = {
      description = "Metrics of the krater relay";
      after = [ "krater-relay.service" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        ExecStart = lib.concatStringsSep " " [
          (lib.getExe pkgs.prometheus-node-exporter)
          "--web.listen-address=:${toString cfg.metricsPort}"
          "--web.disable-exporter-metrics"
          "--collector.disable-defaults"
          "--collector.textfile"
          "--collector.textfile.directory=/run/krater-relay"
        ];
        DynamicUser = true;
        Restart = "on-failure";
        MemoryMax = "64M";
        CPUQuota = "5%";
        CapabilityBoundingSet = "";
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateDevices = true;
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_UNIX"
        ];
        SystemCallFilter = "@system-service";
      };
    };
  };
}

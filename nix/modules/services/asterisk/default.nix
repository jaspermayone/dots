# Asterisk PBX for the desk phones. PJSIP over UDP, no trunk yet.
#
# This module owns pjsip.conf, extensions.conf and rtp.conf, plus
# websocket_client.conf when a voice line is defined. Every other file
# stays the sample that ships with the package (services.asterisk
# useTheseDefaultConfFiles), so ARI and the HTTP server are off until a host
# turns them on.
#
# Passwords never go in the Nix store. Each extension points at an auth
# section named "<ext>-auth", and those sections live in the agenix file given
# as pjsipSecretsFile:
#
#   [100-auth]
#   type=auth
#   auth_type=userpass
#   username=100
#   password=<openssl rand -base64 24>
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.atelier.services.asterisk;

  endpoints = lib.concatStringsSep "\n" (
    lib.mapAttrsToList (ext: e: ''
      [${ext}](phone)
      auth=${ext}-auth
      aors=${ext}
      callerid="${e.callerId}" <${ext}>

      [${ext}](phone-aor)
    '') cfg.extensions
  );

  # One section per voice line. per_call_config: Asterisk opens a new
  # websocket for each call and closes it at hangup. chan_websocket does not
  # take media on a persistent connection.
  voiceClients = lib.concatStringsSep "\n" (
    lib.mapAttrsToList (name: v: ''
      [${name}]
      type = websocket_client
      connection_type = per_call_config
      uri = ${v.uri}
      protocols = media
      connection_timeout = ${toString v.connectTimeoutMs}
      reconnect_interval = 500
      reconnect_attempts = 2
    '') cfg.voiceLines
  );

  # v() takes comma-separated parameters, and Asterisk joins them with "&" in
  # the URI. A literal "&" would make Dial ring a second channel.
  # Dial() returns only when the websocket did not connect or the far end
  # dropped the call. Either way the caller hears a short apology, not dead
  # air, so a sleeping voice service is obvious from the handset.
  voiceDialplan = lib.concatStringsSep "\n" (
    lib.mapAttrsToList (name: v: ''
      ; ${v.extension}: voice line "${name}", audio to ${v.uri}
      exten => ${v.extension},1,Answer()
       same => n,Dial(WebSocket/${name}/c(${v.codec})f(json)v(caller=''${URIENCODE(''${CALLERID(num)})},exten=''${URIENCODE(''${EXTEN})}),20)
       same => n,Playback(im-sorry&please-try-again)
       same => n,Hangup()
    '') cfg.voiceLines
  );
in
{
  imports = [ ./polycom.nix ];

  options.atelier.services.asterisk = {
    enable = lib.mkEnableOption "Asterisk PBX (PJSIP over UDP) for the desk phones";

    bindAddress = lib.mkOption {
      type = lib.types.str;
      default = "0.0.0.0";
      description = "Address the SIP transport binds to.";
    };

    sipPort = lib.mkOption {
      type = lib.types.port;
      default = 5060;
      description = "UDP port for SIP signalling.";
    };

    rtpPortRange = {
      from = lib.mkOption {
        type = lib.types.port;
        default = 10000;
        description = "First UDP port for RTP media.";
      };
      to = lib.mkOption {
        type = lib.types.port;
        default = 10199;
        description = "Last UDP port for RTP media. One call uses two ports.";
      };
    };

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Open the SIP port and the RTP range in the host firewall.";
    };

    pjsipSecretsFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/run/agenix/asterisk-pjsip-auth";
      description = ''
        File with the PJSIP auth sections, readable by the asterisk user.
        pjsip.conf includes it. With null no extension can register, because
        every endpoint names an auth section that does not exist.
      '';
    };

    extensions = lib.mkOption {
      default = { };
      example = {
        "100".callerId = "Jasper";
      };
      description = "Phones that register here, keyed by extension number.";
      type = lib.types.attrsOf (
        lib.types.submodule {
          options.callerId = lib.mkOption {
            type = lib.types.str;
            description = "Caller ID name shown on the other phone.";
          };
        }
      );
    };

    voiceLines = lib.mkOption {
      default = { };
      example = {
        claude = {
          extension = "700";
          uri = "ws://dippet.example.ts.net:7860/ws";
        };
      };
      description = ''
        Extensions that hand the call audio to a program over a websocket
        (chan_websocket, Asterisk 22.6 and later). Asterisk is the client: it
        connects out to the URI when someone dials the extension. The key is
        the connection name in websocket_client.conf.

        The program gets the caller's extension as the `caller` query
        parameter and the dialed number as `exten`, a MEDIA_START message in JSON, then raw audio in binary
        frames. See docs.asterisk.org, Configuration, Channel Drivers,
        WebSocket.
      '';
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            extension = lib.mkOption {
              type = lib.types.str;
              description = ''
                Number to dial for this line, or a dialplan pattern that
                starts with `_` (for example `_7XXX`). The voice service gets
                the dialed number as the `exten` query parameter.
              '';
            };
            uri = lib.mkOption {
              type = lib.types.str;
              description = "Websocket URI of the voice service, ws:// or wss://.";
            };
            codec = lib.mkOption {
              type = lib.types.str;
              default = "slin16";
              description = ''
                Audio format on the websocket. slin16 is 16 kHz signed linear
                PCM: it keeps the G.722 wideband audio from the phones and is
                what speech recognition wants. ulaw is the 8 kHz fallback.
              '';
            };
            connectTimeoutMs = lib.mkOption {
              type = lib.types.ints.positive;
              default = 2000;
              description = ''
                How long one connection attempt may take. The module default
                in Asterisk is 500, which is too short across the tailnet.
              '';
            };
          };
        }
      );
    };

    extraDialplan = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = "Lines appended to the [internal] context of extensions.conf.";
    };
  };

  config = lib.mkIf cfg.enable {
    services.asterisk = {
      enable = true;

      # asterisk/asterisk#2194: chan_websocket stored the v() parameters on the
      # shared websocket_client object, so a later call to the same connection
      # got the last call's parameters, and two calls at once could swap them.
      # mirror routes each call by the exten and reminder id in v(), so a call
      # to 7000 could reach it as an 800 call. The patch passes the parameters
      # with each connection. Remove it when the Asterisk in nixpkgs has an
      # upstream fix for #2194 (open on 2026-12-14, no fix in 22.9.0).
      package = pkgs.asterisk.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [ ./websocket-uri-params-per-call.patch ];
      });

      confFiles = {
        "pjsip.conf" = ''
          [global]
          type=global
          user_agent=${config.networking.hostName}

          [transport-udp]
          type=transport
          protocol=udp
          bind=${cfg.bindAddress}:${toString cfg.sipPort}

          ; Media always goes through Asterisk (direct_media=no), and replies go
          ; back to the address and port the phone sent from (force_rport,
          ; rewrite_contact, rtp_symmetric). A phone at the dorm needs this: the
          ; gateway blocks new connections from H-Servers to the Site Magic
          ; tunnel, so Asterisk can only answer down a flow the phone opened.
          [phone](!)
          type=endpoint
          context=internal
          disallow=all
          allow=g722,ulaw
          dtmf_mode=rfc4733
          direct_media=no
          rtp_symmetric=yes
          force_rport=yes
          rewrite_contact=yes

          ; qualify_frequency sends an OPTIONS ping every 30 seconds. It also
          ; keeps the firewall state for the phone's flow alive, so a call to
          ; the phone still gets through between registrations.
          [phone-aor](!)
          type=aor
          max_contacts=1
          remove_existing=yes
          qualify_frequency=30

          ${endpoints}
          ${lib.optionalString (cfg.pjsipSecretsFile != null) "#include ${cfg.pjsipSecretsFile}"}
        '';

        "extensions.conf" = ''
          [general]
          static=yes
          writeprotect=yes

          [internal]
          ; The 600 echo test and 601 "hello world" were removed on 2026-12-14.
          ; For a quick audio test, add them back through extraDialplan:
          ;   exten => 600,1,Answer()
          ;    same => n,Echo()

          ; 1XX: ring another extension for 20 seconds.
          exten => _1XX,1,Dial(PJSIP/''${EXTEN},20)
           same => n,Hangup()

          ${voiceDialplan}
          ${cfg.extraDialplan}
        '';

        "rtp.conf" = ''
          [general]
          rtpstart=${toString cfg.rtpPortRange.from}
          rtpend=${toString cfg.rtpPortRange.to}
        '';
      }
      // lib.optionalAttrs (cfg.voiceLines != { }) {
        "websocket_client.conf" = voiceClients;
      };
    };

    # The upstream unit sets restartIfChanged = false so a rebuild never drops
    # a call. These triggers make a rebuild run "core reload" instead when
    # pjsip.conf or extensions.conf changes. rtp.conf is read only at start:
    # after a change to the RTP range, run `systemctl restart asterisk`. The
    # same goes for a new Asterisk package (a nixpkgs bump or a patch): the
    # unit changes, so switch skips it and does not reload either. Seen on
    # 2026-12-14: the deploy of the #2194 patch left the old binary running
    # with the old dial plan until a restart.
    systemd.services.asterisk.reloadTriggers = map (f: config.environment.etc."asterisk/${f}".source) (
      [
        "pjsip.conf"
        "extensions.conf"
      ]
      ++ lib.optional (cfg.voiceLines != { }) "websocket_client.conf"
    );

    networking.firewall = lib.mkIf cfg.openFirewall {
      allowedUDPPorts = [ cfg.sipPort ];
      allowedUDPPortRanges = [ { inherit (cfg.rtpPortRange) from to; } ];
    };
  };
}

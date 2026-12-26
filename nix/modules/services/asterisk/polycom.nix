# Provisioning server for the Polycom phones (UC Software, VVX).
#
# The phone gets its config over plain HTTP from this host, so the line,
# dial plan and speed dials live here and not in the phone's web UI.
#
# The SIP password is NOT in these files. Anyone who can reach port 80 can
# read them. Type the password once on the phone (web UI, Settings > Lines >
# Line 1 > Auth Password). The phone keeps it as a local override, and a local
# override wins over the server files for that one parameter. Every other
# line field comes from here.
#
# Files, per phone:
#   <mac>.cfg              master file: which config files to load
#   site.cfg               shared: dial plan, clock
#   phone-<mac>.cfg        the line (reg.1.*) and per-phone settings
#   <mac>-directory.xml    contacts; a contact with a speed dial gets a line key
#
# A phone with mac = null uses 000000000000 in place of its MAC. That is the
# file a phone falls back to when it finds no file for its own MAC, so it
# suits the first phone. Only one extension can leave mac unset.
#
# Nothing is writable. A phone also tries to upload logs and its override
# file. nginx refuses the PUT and the phone keeps them in its own flash.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  asteriskCfg = config.atelier.services.asterisk;
  cfg = asteriskCfg.polycom;

  phones = lib.filterAttrs (_: e: e.polycom.enable) asteriskCfg.extensions;
  macOf = e: if e.polycom.mac == null then "000000000000" else e.polycom.mac;

  # One element, one attribute per parameter: the PHONE_CONFIG format that
  # UC Software reads from any config file.
  toPolycomCfg =
    settings:
    let
      attrs = lib.concatStringsSep "\n    " (
        lib.mapAttrsToList (k: v: ''${k}="${lib.escapeXML (toString v)}"'') settings
      );
    in
    ''
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <PHONE_CONFIG>
        <ALL
          ${attrs}
        />
      </PHONE_CONFIG>
    '';

  masterCfg = mac: ''
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <APPLICATION APP_FILE_PATH="sip.ld" CONFIG_FILES="phone-${mac}.cfg, site.cfg" MISC_FILES="" LOG_FILE_DIRECTORY="" OVERRIDES_DIRECTORY="" CONTACTS_DIRECTORY="" LICENSE_DIRECTORY="" USER_PROFILES_DIRECTORY="" CALL_LISTS_DIRECTORY="" COREFILE_DIRECTORY=""/>
  '';

  # Files earlier in CONFIG_FILES win, so phone-<mac>.cfg comes first and can
  # override a site setting for one phone.
  siteCfg = toPolycomCfg (
    {
      # Send the number the moment it matches: no wait for a timeout.
      "dialplan.digitmap" = cfg.digitMap;
      "dialplan.digitmap.timeOut" = "3";
      # Without a time server the phone shows "Time and date out of sync"
      # after every boot (seen 2026-12-14), unless DHCP gives one (option 42).
      "tcpIpApp.sntp.address" = cfg.ntpServer;
      "tcpIpApp.sntp.gmtOffset" = toString cfg.gmtOffset;
      "tcpIpApp.sntp.daylightSavings.enable" = "1";
    }
    // cfg.settings
  );

  phoneCfg =
    ext: e:
    toPolycomCfg (
      {
        "reg.1.address" = ext;
        "reg.1.label" = ext;
        "reg.1.displayName" = e.callerId;
        "reg.1.auth.userId" = ext;
        "reg.1.server.1.address" = cfg.sipServer;
        "reg.1.server.1.port" = toString asteriskCfg.sipPort;
        "reg.1.server.1.transport" = "UDPOnly";
      }
      // e.polycom.settings
    );

  # sd is the speed dial index. The phone puts every contact with one on a
  # free line key, in sd order, after the line key. The rest of the
  # directory is every other extension and every voice line, with no key:
  # they show under Directories > Contact Directory. A number that is
  # already a speed dial is not listed twice.
  directoryXml =
    ext: e:
    let
      speedDials = lib.imap1 (i: c: {
        inherit (c) name number;
        sd = i;
      }) e.polycom.speedDials;
      taken = map (c: c.number) e.polycom.speedDials;
      others = lib.filter (c: !(lib.elem c.number taken)) (
        lib.mapAttrsToList (n: x: {
          name = x.callerId;
          number = n;
        }) (lib.removeAttrs asteriskCfg.extensions [ ext ])
        ++ lib.mapAttrsToList (n: v: {
          name = n;
          number = v.extension;
        }) asteriskCfg.voiceLines
      );
      item =
        c:
        "<item><fn>${lib.escapeXML c.name}</fn><ct>${lib.escapeXML c.number}</ct>"
        + lib.optionalString (c ? sd) "<sd>${toString c.sd}</sd>"
        + "</item>\n";
      items = map item (speedDials ++ lib.sort (a: b: a.number < b.number) others);
    in
    ''
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <directory>
        <item_list>
          ${lib.concatStrings items}
        </item_list>
      </directory>
    '';

  root = pkgs.linkFarm "polycom-provisioning" (
    [
      {
        name = "site.cfg";
        path = pkgs.writeText "site.cfg" siteCfg;
      }
    ]
    ++ lib.concatLists (
      lib.mapAttrsToList (
        ext: e:
        let
          mac = macOf e;
        in
        [
          {
            name = "${mac}.cfg";
            path = pkgs.writeText "${mac}.cfg" (masterCfg mac);
          }
          {
            name = "phone-${mac}.cfg";
            path = pkgs.writeText "phone-${mac}.cfg" (phoneCfg ext e);
          }
          {
            name = "${mac}-directory.xml";
            path = pkgs.writeText "${mac}-directory.xml" (directoryXml ext e);
          }
        ]
      ) phones
    )
  );
in
{
  options.atelier.services.asterisk = {
    polycom = {
      enable = lib.mkEnableOption "an HTTP provisioning server for the Polycom phones";

      port = lib.mkOption {
        type = lib.types.port;
        default = 80;
        description = "TCP port for the provisioning server. The phone's server address must name it if it is not 80.";
      };

      openFirewall = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Open the provisioning port in the host firewall.";
      };

      sipServer = lib.mkOption {
        type = lib.types.str;
        default = config.networking.fqdnOrHostName;
        defaultText = lib.literalExpression "config.networking.fqdnOrHostName";
        description = "Registrar address the phones get, as the phones resolve it.";
      };

      digitMap = lib.mkOption {
        type = lib.types.str;
        default = "1xx|7xxx|8xx";
        description = ''
          Dial plan on the phone (MGCP digit map, RFC 3435). The default sends
          extensions 1XX, the 7XXX voice lines and the 8XX
          services (800 is the calendar briefing) as soon as the last digit is
          typed.
        '';
      };

      ntpServer = lib.mkOption {
        type = lib.types.str;
        default = "pool.ntp.org";
        description = "SNTP server for the phone's clock.";
      };

      gmtOffset = lib.mkOption {
        type = lib.types.int;
        default = -18000;
        description = "Clock offset from UTC in seconds, before daylight saving time. -18000 is US Eastern.";
      };

      settings = lib.mkOption {
        type = lib.types.attrsOf (lib.types.either lib.types.str lib.types.int);
        default = { };
        example = {
          "up.backlight.idleIntensity" = "1";
        };
        description = "More UC Software parameters for site.cfg, for every phone.";
      };
    };

    extensions = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options.polycom = {
            enable = lib.mkEnableOption "provisioning files for this extension's Polycom phone";

            mac = lib.mkOption {
              type = lib.types.nullOr (lib.types.strMatching "[0-9a-f]{12}");
              default = null;
              example = "64167f0a1b2c";
              description = ''
                The phone's MAC address, lower case, no separators. null serves
                the files as 000000000000, the fallback for any phone.
              '';
            };

            speedDials = lib.mkOption {
              default = [ ];
              example = [
                {
                  name = "Claude";
                  number = "7000";
                }
              ];
              description = "Contacts with a speed dial, one line key each, in this order.";
              type = lib.types.listOf (
                lib.types.submodule {
                  options = {
                    name = lib.mkOption {
                      type = lib.types.str;
                      description = "Label on the line key.";
                    };
                    number = lib.mkOption {
                      type = lib.types.str;
                      description = "Number the key dials.";
                    };
                  };
                }
              );
            };

            settings = lib.mkOption {
              type = lib.types.attrsOf (lib.types.either lib.types.str lib.types.int);
              default = { };
              example = {
                "lineKey.reassignment.enabled" = "1";
              };
              description = "More UC Software parameters for this phone only. They win over site.cfg.";
            };
          };
        }
      );
    };
  };

  config = lib.mkIf (asteriskCfg.enable && cfg.enable) {
    assertions = [
      {
        assertion = lib.count (e: e.polycom.mac == null) (lib.attrValues phones) <= 1;
        message = "atelier.services.asterisk: only one Polycom phone can leave polycom.mac unset.";
      }
    ];

    services.nginx = {
      enable = true;
      virtualHosts.polycom-provisioning = {
        default = true;
        listen = [
          {
            addr = "0.0.0.0";
            inherit (cfg) port;
          }
        ];
        locations."/" = {
          inherit root;
          extraConfig = ''
            limit_except GET HEAD { deny all; }
          '';
        };
      };
    };

    networking.firewall.allowedTCPPorts = lib.mkIf cfg.openFirewall [ cfg.port ];
  };
}

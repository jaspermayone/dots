# The IPv6 ULA of a NixOS host in the lab (docs/designs/ipv6.md in jaspermayone/infra).
#
# 10.BB.SS.x becomes fd95:b75f:395d:BBSS::x: the digits are copied, not
# converted. The rule lives in unifi/addresses.py, and ansible/ipv6.yml uses
# the same rule for the Ubuntu and Windows hosts. The host gets the address
# as a static /64 and a route to fd95:b75f:395d::/48 via ::1 of its network.
# There is no IPv6 default route: the ULA is for lab traffic only.
#
# The gateway must hold the prefix first (unifi/README.md, "IPv6 ULA"). The
# AAAA and PTR records are made by `ansible-playbook ipv6.yml -t dns`.
{ config, lib, ... }:
let
  cfg = config.atelier.labUla;
  octets = lib.splitString "." cfg.ipv4;
  pad = s: if lib.stringLength s == 1 then "0${s}" else s;
  net = "fd95:b75f:395d:${pad (lib.elemAt octets 1)}${pad (lib.elemAt octets 2)}";
  valid =
    lib.length octets == 4
    && lib.head octets == "10"
    && lib.all (s: builtins.match "[0-9]{1,2}" s != null) [
      (lib.elemAt octets 1)
      (lib.elemAt octets 2)
    ]
    && lib.toInt (lib.elemAt octets 1) >= 10
    && lib.elemAt octets 3 != "0";
in
{
  options.atelier.labUla = {
    enable = lib.mkEnableOption "the lab IPv6 ULA";
    ipv4 = lib.mkOption {
      type = lib.types.str;
      example = "10.20.3.74";
      description = "The host's lab IPv4 address. The ULA is built from it.";
    };
    interface = lib.mkOption {
      type = lib.types.str;
      default = "ens18";
      description = "The interface that holds the lab IPv4 address.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = valid;
        message = "atelier.labUla.ipv4 = ${cfg.ipv4}: must be 10.BB.SS.x with BB 10..99, SS 0..99 and x not 0.";
      }
    ];

    networking.interfaces.${cfg.interface}.ipv6 = {
      addresses = [
        {
          address = "${net}::${lib.elemAt octets 3}";
          prefixLength = 64;
        }
      ];
      routes = [
        {
          address = "fd95:b75f:395d::";
          prefixLength = 48;
          via = "${net}::1";
        }
      ];
    };
  };
}

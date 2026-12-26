# Fail the build when two services on one host claim the same port.
#
# Without this the second service fails to bind at runtime, after the deploy.
#
# An enabled `atelier.services.<name>` is covered by itself: its `port` and each
# top-level option that ends in `Port`. Everything else (upstream modules, docker
# port mappings, extra listeners) is covered only when the host lists it in
# `atelier.ports`. The check knows port numbers, not protocols or addresses, so
# TCP and UDP on one number count as a conflict.
#
# The idea is from taciturnaxolotl/dots
# (modules/nixos/services/port-conflicts.nix).
{ config, lib, ... }:

let
  # Ports that a service connects to, not ports that it opens.
  notListeners = [ "img.authentikPort" ];

  isPortOption = n: v: (n == "port" || lib.hasSuffix "Port" n) && lib.isInt v;

  fromServices = lib.concatLists (
    lib.mapAttrsToList (
      service: cfg:
      lib.optionals (cfg.enable or false) (
        lib.mapAttrsToList (option: port: {
          name = "${service}.${option}";
          inherit port;
        }) (lib.filterAttrs isPortOption cfg)
      )
    ) (config.atelier.services or { })
  );

  claims =
    lib.filter (c: !(lib.elem c.name notListeners)) fromServices
    ++ lib.mapAttrsToList (name: port: { inherit name port; }) config.atelier.ports;

  conflicts = lib.filterAttrs (_: group: lib.length group > 1) (
    lib.groupBy (c: toString c.port) claims
  );
in
{
  options.atelier.ports = lib.mkOption {
    type = lib.types.attrsOf lib.types.port;
    default = { };
    example = {
      docuseal = 3200;
    };
    description = "Ports in use on this host by services outside `atelier.services`, by name.";
  };

  config.assertions = [
    {
      assertion = conflicts == { };
      message = "Two services claim the same port:\n${
        lib.concatStringsSep "\n" (
          lib.mapAttrsToList (
            port: group: "  ${port}: ${lib.concatMapStringsSep ", " (c: c.name) group}"
          ) conflicts
        )
      }";
    }
  ];
}

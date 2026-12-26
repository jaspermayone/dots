# atelier.probes: black-box HTTP probes, declared on the host that serves the
# URL, next to its Traefik router.
#
# Imported by mkNixos and mkNixosServer in flake.nix, so every NixOS host has
# the option. A host only declares targets here. It runs no prober. The
# telemetry module on nymphadora collects `atelier.probes` from every
# nixosConfiguration in the flake and adds them to its blackbox job and its
# "Service probe failed" alert. A new router and its probe then go in one
# change, on one host, and nymphadora's probe list cannot fall behind.
#
# A change here reaches Prometheus only when nymphadora is deployed, because
# nymphadora's closure holds the scrape config.
#
# Adapted from ImLunaHey/nixos-configs (modules/uptime-kuma.nix), which makes
# one monitor per Caddy virtual host. Here each probe is explicit, because many
# routers sit behind Authentik forward auth and answer 302, not 2xx.
{ lib, ... }:

{
  options.atelier.probes = lib.mkOption {
    type = lib.types.listOf (import ./target-type.nix lib);
    default = [ ];
    example = [
      {
        url = "https://chat.hogwarts.dev/health";
        service = "chat";
        labels.org = "hogwarts";
      }
    ];
    description = ''
      URLs that nymphadora probes and alerts on. Use a health endpoint that
      answers 2xx without a sign-in.
    '';
  };
}

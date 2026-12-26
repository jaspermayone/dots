# Tailnet addresses. nix/tailnet.json is a copy of tailscale/hosts.json in
# the private jaspermayone/infra repo, which also holds the tailnet policy.
# Change both in one step: infra CI compares the two files. Use these in place of a raw
# 100.x address in a host's config, so `nix flake check` and
# tailscale/bin/check-hosts catch a device that came back on a new address.
#
#   let tailnet = import ../../tailnet.nix; in tailnet.hosts.remus
builtins.fromJSON (builtins.readFile ./tailnet.json)

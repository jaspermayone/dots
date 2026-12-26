# One black-box probe target. Shared by atelier.probes (./default.nix) and
# atelier.services.telemetry.probes.targets, so the two cannot disagree.
lib:

lib.types.submodule {
  options = {
    url = lib.mkOption {
      type = lib.types.str;
      example = "https://weave.patchworklabs.org/up";
    };
    service = lib.mkOption {
      type = lib.types.str;
      example = "weave";
      description = "The `service` label, which the alert names.";
    };
    env = lib.mkOption {
      type = lib.types.str;
      default = "production";
      description = "The `env` label: production or staging.";
    };
    module = lib.mkOption {
      type = lib.types.enum [
        "http_2xx"
        "http_up"
      ];
      default = "http_2xx";
      description = ''
        http_2xx: the URL must answer 2xx, for a health endpoint.
        http_up: 200, 204 or 403 passes, for a URL with no health
        endpoint that answers 403 when it is up (an S3 gateway). A
        redirect or a 404 fails: either can mean that the route went
        to another place.
      '';
    };
    labels = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      description = "More labels, for example org.";
    };
  };
}

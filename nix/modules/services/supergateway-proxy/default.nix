# Public front door for MCP servers that run on the tailnet: Traefik routes
# with a Python forward-auth that checks a bearer key.
#
# Brought back on 2026-12-14 for one server only: the Obsidian vault search
# on dippet (qmd's own HTTP server, see nix/hosts/dippet), so that Executor
# Cloud can add it as a remote MCP app. The 2026-12-14 dippet reset had
# removed the older obsidian, obsidian-search and mbta proxies.
#
# The host names are first-level names under hogwarts.dev and not proxied by
# Cloudflare, for the same reason as phial: the proxy cuts MCP streams that
# stay open for more than about 100 seconds, and Universal SSL does not cover
# a second-level name such as obsidian.mcp.hogwarts.dev.
{
  config,
  pkgs,
  lib,
  ...
}:

let
  # name: the key in mcp-api-keys.age. The forward-auth matches a request to
  # the keys of the entry whose name starts its host name ("obsidian." here).
  mcpProxies = {
    obsidian = {
      domain = "obsidian.hogwarts.dev";
      # Read-only qmd search over the vault, port from nix/hosts/dippet.
      upstream = "http://dippet.wildebeest-stargazer.ts.net:8766";
    };
  };

  mcpNames = builtins.attrNames mcpProxies;

  # Python forward-auth service: validates Bearer tokens from mcp-api-keys JSON
  mcpAuthServer = pkgs.writeText "mcp-auth-server.py" ''
    import hmac
    import http.server
    import json
    import os

    KEYS_FILE = os.environ["KEYS_FILE"]

    def load_keys():
        with open(KEYS_FILE) as f:
            return json.load(f)

    class AuthHandler(http.server.BaseHTTPRequestHandler):
        def log_message(self, fmt, *args):
            pass

        def send_status(self, code, body=""):
            encoded = body.encode()
            self.send_response(code)
            self.send_header("Content-Length", len(encoded))
            self.end_headers()
            if encoded:
                self.wfile.write(encoded)

        def do_GET(self):
            host = self.headers.get("X-Forwarded-Host", "")
            auth = self.headers.get("Authorization", "")

            try:
                keys = load_keys()
            except Exception as e:
                # The detail goes to the journal, not to the client.
                print(f"key load error: {e}", flush=True)
                self.send_status(500, "key load error")
                return

            matched_keys = None
            for key_name, key_list in keys.items():
                if host.startswith(key_name + "."):
                    matched_keys = key_list
                    break

            if matched_keys is None:
                self.send_status(403, "unknown host")
                return

            if not auth.startswith("Bearer "):
                self.send_status(401, "missing Authorization header")
                return

            # A list of non-empty strings only: with a bare string, `in`
            # would accept any substring of the key, the empty one included.
            # compare_digest keeps the check constant-time.
            token = auth[len("Bearer "):].encode()
            valid = [k.encode() for k in matched_keys if isinstance(k, str) and k] if isinstance(matched_keys, list) else []
            if token and any(hmac.compare_digest(token, k) for k in valid):
                self.send_status(200)
            else:
                self.send_status(403, "invalid token")

    if __name__ == "__main__":
        server = http.server.HTTPServer(("127.0.0.1", 8094), AuthHandler)
        server.serve_forever()
  '';

  # Build routers attrset for all MCPs
  mcpRouters = lib.foldl' (
    acc: name:
    let
      mcpCfg = mcpProxies.${name};
    in
    acc
    // {
      "mcp-${name}-public" = {
        rule = "Host(`${mcpCfg.domain}`) && Path(`/health`)";
        entryPoints = [ "websecure" ];
        tls.certResolver = "cloudflare";
        service = "mcp-${name}";
        priority = 20;
      };
      "mcp-${name}" = {
        rule = "Host(`${mcpCfg.domain}`)";
        entryPoints = [ "websecure" ];
        tls.certResolver = "cloudflare";
        middlewares = [
          "hsts"
          "mcp-auth"
        ];
        service = "mcp-${name}";
        priority = 10;
      };
    }
  ) { } mcpNames;

  # Build services attrset for all MCPs
  mcpServices = lib.foldl' (
    acc: name:
    let
      mcpCfg = mcpProxies.${name};
    in
    acc
    // {
      "mcp-${name}".loadBalancer = {
        servers = [ { url = mcpCfg.upstream; } ];
        responseForwarding.flushInterval = "-1"; # SSE streaming
      };
    }
  ) { } mcpNames;

in
{
  # Python forward-auth service
  systemd.services.mcp-auth = {
    description = "MCP bearer-token forward-auth service";
    # agenix decrypts the keys at activation, before services start.
    after = [ "network.target" ];
    wantedBy = [ "multi-user.target" ];
    environment.KEYS_FILE = config.age.secrets.mcp-api-keys.path;
    serviceConfig = {
      Type = "simple";
      ExecStart = "${pkgs.python3}/bin/python3 ${mcpAuthServer}";
      Restart = "on-failure";
      User = "mcp-auth";
      Group = "mcp-auth";
      NoNewPrivileges = true;
      PrivateTmp = true;
    };
  };

  users.users.mcp-auth = {
    isSystemUser = true;
    group = "mcp-auth";
  };
  users.groups.mcp-auth = { };

  # Traefik dynamic config fragment (file provider)
  environment.etc."traefik/conf.d/mcp.toml" = {
    source = (pkgs.formats.toml { }).generate "mcp.toml" {
      http = {
        middlewares.mcp-auth.forwardAuth = {
          address = "http://127.0.0.1:8094";
          authRequestHeaders = [
            "Authorization"
            "X-Forwarded-Host"
          ];
        };
        routers = mcpRouters;
        services = mcpServices;
      };
    };
  };

  # Agenix secret for MCP API keys (JSON format)
  age.secrets.mcp-api-keys = {
    file = ../../../../secrets/mcp-api-keys.age;
    mode = "400";
    owner = "mcp-auth";
    group = "mcp-auth";
  };
}

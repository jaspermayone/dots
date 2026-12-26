"""Build the homelab status payload and post it to the TRMNL webhook.

The NixOS module (default.nix) runs this from a systemd timer. It reads a JSON
config file (argv[1]) and the secrets from $CREDENTIALS_DIRECTORY. It only
reads: Prometheus, the Proxmox API, the TrueNAS API and the DNS log views.
The one write is the POST to TRMNL.

The payload has names, states and numbers only: no IP addresses and no host
inventory. The plugin markup is in trmnl/homelab-status/ in this repo, and
its README describes every field.

States: ok, warn, down, na (no data). The template shows na as "n/a" and does
not count it. Exit status: 0 when the push worked, 1 when it did not. When
Prometheus does not answer, nothing is pushed, so the screen goes stale
(45 minutes) and says so.
"""

import json
import os
import socket
import ssl
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

TIMEOUT = 20
# Cloudflare in front of trmnl.com refuses the default "Python-urllib/3.x"
# agent with 403 (error code 1010), so the request names itself.
USER_AGENT = "trmnl-homelab/1.0"
TRMNL_API = "https://trmnl.com/api"
# A target that has never answered is "na", not "down": it was never
# reachable (no DNS record or no firewall pinhole yet). A target that worked
# once and then fails is "down". "Worked once" is Prometheus history (30 days
# kept) plus seen.json in the state directory, so an outage longer than the
# retention stays red.
SEEN_WINDOW = "30d"
DC_SERVICES = ("ntds", "dns", "kdc", "netlogon")
MAX_ISSUES = 8


def log(msg):
    print(msg, file=sys.stderr, flush=True)


def credential(name):
    """Read one systemd credential, or None when the module did not load it."""
    directory = os.environ.get("CREDENTIALS_DIRECTORY")
    if not directory:
        return None
    path = os.path.join(directory, name)
    if not os.path.exists(path):
        return None
    with open(path, encoding="utf-8") as handle:
        return handle.read().strip()


def env_file(text):
    """Parse KEY=VALUE lines, the format of the pve exporter env file."""
    values = {}
    for line in (text or "").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        values[key.strip()] = value.strip().strip('"').strip("'")
    return values


def get_json(url, headers=None, verify=True):
    context = None
    if url.startswith("https://") and not verify:
        context = ssl.create_default_context()
        context.check_hostname = False
        context.verify_mode = ssl.CERT_NONE
    request = urllib.request.Request(url, headers=headers or {})
    with urllib.request.urlopen(request, timeout=TIMEOUT, context=context) as response:
        return json.load(response)


def short(host):
    return host.split(".", 1)[0]


# --- Prometheus ---------------------------------------------------------------


class Prometheus:
    def __init__(self, base):
        self.base = base.rstrip("/")

    def query(self, expr):
        """Instant query: a list of (labels, float value)."""
        url = f"{self.base}/api/v1/query?" + urllib.parse.urlencode({"query": expr})
        body = get_json(url)
        if body.get("status") != "success":
            raise RuntimeError(f"Prometheus query failed: {expr}")
        return [(r["metric"], float(r["value"][1])) for r in body["data"]["result"]]

    def by_host(self, expr, label="instance"):
        """Map the host part of a label (before ':') to the value.

        Two series for one host (an old label set, a port change) merge to
        the highest value.
        """
        result = {}
        for labels, value in self.query(expr):
            host = labels.get(label, "").split(":", 1)[0]
            result[host] = max(value, result.get(host, value))
        return result

    def scalar(self, expr):
        result = self.query(expr)
        return result[0][1] if result else None


class Seen:
    """Keys of the targets that have answered at least once, kept on disk."""

    def __init__(self, path):
        self.path = path
        self.keys = set()
        if path:
            try:
                with open(path, encoding="utf-8") as handle:
                    self.keys = set(json.load(handle))
            except (OSError, ValueError, TypeError):
                pass

    def add_up(self, prefix, values):
        self.keys |= {f"{prefix}:{k}" for k, v in values.items() if v == 1}

    def has(self, prefix, key):
        return f"{prefix}:{key}" in self.keys

    def save(self):
        if not self.path:
            return
        tmp = self.path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as handle:
            json.dump(sorted(self.keys), handle)
        os.replace(tmp, self.path)


def tcp_open(host, port):
    try:
        with socket.create_connection((host, port), timeout=5):
            return True
    except OSError:
        return False


# --- checks --------------------------------------------------------------------


def dc_states(prom, tenants, seen):
    up = prom.by_host('up{job="windows"}')
    seen.add_up("dc", up)
    seen.add_up("dc", prom.by_host(
        f'max by (instance) (max_over_time(up{{job="windows"}}[{SEEN_WINDOW}]))'))
    running = {}
    services = prom.query(
        'windows_service_state{job="windows",state="running",'
        'name=~"(?i)' + "|".join(DC_SERVICES) + '"}'
    )
    for labels, value in services:
        host = labels.get("instance", "").split(":", 1)[0]
        running.setdefault(host, {})[labels.get("name", "").lower()] = value
    states = {}
    for tenant in tenants:
        for host in tenant["dcs"]:
            values = [running.get(host, {}).get(s) for s in DC_SERVICES]
            if host not in up or not seen.has("dc", host):
                states[host] = "na"
            elif up[host] != 1 or 0 in values:
                states[host] = "down"
            elif None in values:
                # Up, but a service series is missing: the collector config
                # changed, or the host lost a role. Not proof of an outage.
                states[host] = "warn"
            else:
                states[host] = "ok"
    return states


def resolver_states(prom, tenants, seen):
    """Pair state per tenant, and the names of the resolvers that fail."""
    probes = prom.by_host('probe_success{job="blackbox_dns"}')
    seen.add_up("dns", probes)
    seen.add_up("dns", prom.by_host(
        f'max by (instance) (max_over_time(probe_success{{job="blackbox_dns"}}[{SEEN_WINDOW}]))'))
    result = {}
    for tenant in tenants:
        known = [h for h in tenant["resolvers"] if h in probes and seen.has("dns", h)]
        failed = [short(h) for h in known if probes[h] != 1]
        if not known:
            state = "na"
        elif len(failed) == len(known):
            state = "down"
        elif failed:
            state = "warn"
        else:
            state = "ok"
        result[tenant["name"]] = (state, failed)
    return result


def pve_state(prom, node, host, ram_warn, seen):
    """State of the hypervisor. "warn" with ram_s "na" means: no data, host up."""
    target = f'id="node/{node}"'
    empty = {"ram": None, "ram_s": "na", "cpu": None, "up_d": None}
    scrape = prom.scalar('max(up{job="pve"})')
    window = prom.scalar(f'max(max_over_time(up{{job="pve"}}[{SEEN_WINDOW}]))')
    seen.add_up("pve", {node: scrape, f"{node}-window": window})
    if scrape is None or not (seen.has("pve", node) or seen.has("pve", f"{node}-window")):
        return {"s": "na", **empty}
    up = prom.scalar(f"pve_up{{{target}}}")
    if up == 0:
        return {"s": "down", **empty}
    if scrape != 1:
        # The scrape also fails when the exporter or its token breaks. The
        # API port tells a dead host from a broken exporter.
        return {"s": "warn" if tcp_open(host, 8006) else "down", **empty}
    if up is None:
        return {"s": "na", **empty}
    ram = prom.scalar(
        f"100 * pve_memory_usage_bytes{{{target}}} / pve_memory_size_bytes{{{target}}}"
    )
    cpu = prom.scalar(f"100 * pve_cpu_usage_ratio{{{target}}}")
    uptime = prom.scalar(f"pve_uptime_seconds{{{target}}}")
    ram_s = "na" if ram is None else ("warn" if ram > ram_warn else "ok")
    return {
        "s": "warn" if ram_s == "warn" else "ok",
        "ram": None if ram is None else round(ram),
        "ram_s": ram_s,
        "cpu": None if cpu is None else round(cpu),
        "up_d": None if uptime is None else int(uptime // 86400),
    }


def wireguard_state(prom, cfg, seen):
    """Active peers on the WireGuard edge, and the state of the data.

    talon writes wireguard_peers_active and a write timestamp into the node
    exporter textfile collector every minute (vyos/talon). talon counts the
    active peers with its own clock, so a clock offset does not change the
    count. Returns (peer count or None, state).
    """
    job = cfg["job"]
    # min: one failed target of the job fails the row. The job has one target.
    scrape = prom.scalar(f'min(up{{job="{job}"}})')
    window = prom.scalar(f'max(max_over_time(up{{job="{job}"}}[{SEEN_WINDOW}]))')
    seen.add_up("wg", {job: scrape, f"{job}-window": window})
    if scrape is None or not (seen.has("wg", job) or seen.has("wg", f"{job}-window")):
        return None, "na"
    if scrape != 1:
        return None, "down"
    written = prom.scalar(f'min(wireguard_textfile_timestamp_seconds{{job="{job}"}})')
    if written is None:
        # The exporter answers but the file is gone: the task stopped, or wg
        # failed after a reboot. A file that existed before is a fault.
        return None, ("warn" if seen.has("wg", f"{job}-file") else "na")
    seen.add_up("wg", {f"{job}-file": 1})
    # Stale when the timestamp did not change in the window. This compares
    # samples with each other, so the clock of talon does not matter.
    changes = prom.scalar(
        f'min(changes(wireguard_textfile_timestamp_seconds{{job="{job}"}}[{cfg["staleSeconds"]}s]))'
    )
    if changes is not None and changes == 0:
        # An old file has an old count. Show no number rather than a wrong one.
        return None, "warn"
    peers = prom.scalar(f'sum(wireguard_peers_active_all{{job="{job}"}})')
    if peers is None:
        # The file has no total: an old script on talon. Not a real 0.
        return None, "warn"
    return int(peers), "ok"


def wan_state(prom):
    rows = prom.query('unpoller_wan_interface_state{job="unpoller"}')
    if not rows:
        return "na"
    active = {m.get("wan_networkgroup") for m, v in rows if v == 1}
    if "WAN" in active:
        return "ok"
    return "warn" if active else "down"


def pool_state(name, role, size, used, health, pool_warn):
    pct = round(100 * used / size) if size and used is not None else None
    if health != "ONLINE":
        state = "down"
    elif pct is None:
        state = "na"
    elif pct > pool_warn:
        state = "warn"
    else:
        state = "ok"
    return {"n": name, "pct": pct, "h": health, "s": state, "r": role}


def proxmox_api(cfg, token):
    base = f"https://{cfg['host']}:8006/api2/json/nodes/{cfg['node']}"
    auth = (
        f"PVEAPIToken={token['PVE_USER']}!{token['PVE_TOKEN_NAME']}"
        f"={token['PVE_TOKEN_VALUE']}"
    )
    headers = {"Authorization": auth}
    verify = cfg["verifyTls"]
    return (
        lambda path: get_json(base + path, headers=headers, verify=verify)["data"]
    )


def proxmox_pools(api, cfg, pool_warn):
    by_name = {p["name"]: p for p in api("/disks/zfs")}
    pools = []
    for want in cfg["pools"]:
        found = by_name.get(want["name"])
        if found is None:
            pools.append({"n": want["name"], "pct": None, "h": "MISSING", "s": "down",
                          "r": want["role"]})
            continue
        pools.append(pool_state(want["name"], want["role"], found.get("size"),
                                found.get("alloc"), found.get("health", "UNKNOWN"),
                                pool_warn))
    return pools


def proxmox_backup(api, max_age_h):
    tasks = api("/tasks?typefilter=vzdump&limit=200&source=archive")
    done = [
        t.get("endtime") or t.get("starttime")
        for t in tasks
        if str(t.get("status", "")).startswith(("OK", "WARNINGS"))
    ]
    if not done:
        return {"age_h": None, "s": "warn"}
    age_h = int((time.time() - max(done)) // 3600)
    return {"age_h": age_h, "s": "warn" if age_h > max_age_h else "ok"}


def truenas_pools(cfg, key, pool_warn):
    pools = get_json(
        f"https://{cfg['host']}/api/v2.0/pool",
        headers={"Authorization": f"Bearer {key}"},
        verify=cfg["verifyTls"],
    )
    result = []
    for pool in pools:
        size = pool.get("size")
        used = pool.get("allocated")
        result.append(pool_state(pool["name"], cfg["role"], size, used,
                                 pool.get("status", "UNKNOWN"), pool_warn))
    return result


# The 11.4 client verifies the server certificate by default, and quibbler
# has no certificate in this repo. "no-verify" keeps TLS and skips the check.
# "off" is plain TCP, like the Grafana datasource on the same account: use it
# only when the server has no TLS at all.
TLS_FLAGS = {"no-verify": "--skip-ssl-verify-server-cert", "off": "--skip-ssl"}


def option_file(password):
    """A [client] option file. Quoted, so '#' and quotes stay in the password."""
    quoted = password.replace("\\", "\\\\").replace('"', '\\"')
    return f'[client]\npassword="{quoted}"\n'


def dns_volume(cfg, password, cache_path, cache_s):
    """Queries and blocked share over 24 h, from the dnslogs views.

    The query scans a day of rows and takes about 12 s, so the result is kept
    for cache_s seconds and the timer runs reuse it.
    """
    try:
        with open(cache_path, encoding="utf-8") as handle:
            cached = json.load(handle)
        if time.time() - cached["at"] < cache_s:
            return cached["dns"]
    except (OSError, ValueError, KeyError):
        pass
    host, _, port = cfg["host"].partition(":")
    # The password goes in an option file (mode 0600), not on the command
    # line, where every local account could read it in /proc.
    with tempfile.NamedTemporaryFile("w", suffix=".cnf", delete=True) as opts:
        os.chmod(opts.name, 0o600)
        opts.write(option_file(password))
        opts.flush()
        out = subprocess.run(
            [
                "mariadb", f"--defaults-extra-file={opts.name}",
                "--host", host, "--port", port or "3306", "--user", cfg["user"],
                "--database", cfg["database"], "--batch", "--skip-column-names",
                TLS_FLAGS[cfg["tls"]],
                "--connect-timeout", "10", "--execute",
                "SELECT COUNT(*), COALESCE(SUM(blocked), 0) FROM dns_volume "
                "WHERE timestamp > UTC_TIMESTAMP() - INTERVAL 1 DAY",
            ],
            capture_output=True, text=True, timeout=90, check=True,
        )
    queries, blocked = (int(float(x)) for x in out.stdout.split())
    dns = {
        "q": queries,
        "blk": round(100 * blocked / queries, 1) if queries else 0,
        "s": "ok",
    }
    with open(cache_path, "w", encoding="utf-8") as handle:
        json.dump({"at": time.time(), "dns": dns}, handle)
    return dns


# --- payload -------------------------------------------------------------------


def guarded(name, func, fallback):
    """Run one part. A failure marks that part na and does not stop the push."""
    try:
        return func()
    except Exception as err:  # noqa: BLE001 (each part fails on its own)
        log(f"{name}: {type(err).__name__}: {err}")
        return fallback


def build(cfg, prom):
    issues = []

    def issue(text, state):
        if state in ("warn", "down"):
            issues.append({"t": text, "s": state})

    tenants = cfg["tenants"]
    # Prometheus answers here or the run stops: an empty screen with "n/a"
    # everywhere would look like data. The stale banner is the honest result.
    prom.query("up")
    seen = Seen(cfg.get("seenPath"))
    dcs = guarded("dcs", lambda: dc_states(prom, tenants, seen), {})
    resolvers = guarded("resolvers", lambda: resolver_states(prom, tenants, seen), {})

    tenant_rows = []
    for tenant in tenants:
        rows = []
        for host in tenant["dcs"]:
            state = dcs.get(host, "na")
            rows.append({"n": short(host), "s": state, "r": "DC"})
            issue(f"{short(host)} DC ({tenant['name']})", state)
        rs, failed = resolvers.get(tenant["name"], ("na", []))
        # When the resolvers are the DCs (patchwork), a DC that is down is
        # already one issue. Do not list the same host twice.
        down_dcs = {short(h) for h in tenant["dcs"] if dcs.get(h) == "down"}
        if failed and set(failed) <= down_dcs:
            pass
        elif rs == "down":
            issue(f"{tenant['name']} DNS resolvers", rs)
        else:
            issue(f"{tenant['name']} DNS: {', '.join(failed)}", rs)
        tenant_rows.append({"n": tenant["name"], "dc": rows, "rs": rs})

    pve_cfg = cfg["proxmox"]
    pve = guarded(
        "pve", lambda: pve_state(prom, pve_cfg["node"], pve_cfg["host"], cfg["ramWarn"], seen),
        {"s": "na", "ram": None, "ram_s": "na", "cpu": None, "up_d": None},
    )
    if pve["s"] == "down":
        issue(f"{pve_cfg['node']} down", "down")
    elif pve["s"] == "warn" and pve["ram_s"] == "na":
        issue(f"{pve_cfg['node']} no data", "warn")
    issue(f"{pve_cfg['node']} RAM {pve['ram']}%", pve["ram_s"])

    pools, backup = [], {"age_h": None, "s": "na"}
    token = env_file(credential("pve-env"))
    if token.get("PVE_TOKEN_VALUE"):
        api = proxmox_api(pve_cfg, token)
        pools += guarded(
            "pve pools", lambda: proxmox_pools(api, pve_cfg, cfg["poolWarn"]),
            [{"n": p["name"], "pct": None, "h": "?", "s": "na", "r": p["role"]}
             for p in pve_cfg["pools"]],
        )
        backup = guarded("vzdump", lambda: proxmox_backup(api, pve_cfg["backupMaxAgeHours"]),
                         backup)
    nas_key = credential("truenas-key")
    if nas_key:
        nas = cfg["truenas"]
        pools += guarded("truenas", lambda: truenas_pools(nas, nas_key, cfg["poolWarn"]),
                         [{"n": short(nas["host"]), "pct": None, "h": "?", "s": "na",
                           "r": nas["role"]}])
    for pool in pools:
        if pool["s"] == "down":
            issue(f"{pool['n']} {pool['h']}", "down")
        elif pool["s"] == "warn":
            issue(f"{pool['n']} {pool['pct']}%", "warn")
    if backup["s"] == "warn":
        issue("no vzdump found" if backup["age_h"] is None
              else f"vzdump {backup['age_h']} h ago", "warn")

    wan = guarded("wan", lambda: wan_state(prom), "na")
    issue("WAN down" if wan == "down" else "WAN on backup", wan)
    wg, wg_s = None, "na"
    if cfg.get("wireguard"):
        wg, wg_s = guarded("wireguard", lambda: wireguard_state(prom, cfg["wireguard"], seen),
                           (None, "na"))
    name = (cfg.get("wireguard") or {}).get("name", "WireGuard")
    issue(f"{name} down" if wg_s == "down" else f"{name} data stale", wg_s)
    clients = guarded(
        "clients", lambda: prom.scalar('sum(unpoller_topology_clients_total{job="unpoller"})'),
        None,
    )

    guarded("seen", seen.save, None)

    dns = {"q": None, "blk": None, "s": "na"}
    db_password = credential("dnslogs-password")
    if db_password:
        dns = guarded(
            "dns",
            lambda: dns_volume(cfg["dnsLogs"], db_password, cfg["cachePath"], cfg["dnsCacheSeconds"]),
            dns,
        )

    # Red first, so the list that the half layouts cut short keeps the worst.
    issues.sort(key=lambda i: 0 if i["s"] == "down" else 1)
    now = time.time()
    return {
        "v": 1,
        "ts": int(now),
        "at": time.strftime("%a %H:%M", time.localtime(now)),
        "tenants": tenant_rows,
        "pve": pve,
        "pools": pools,
        "backup": backup,
        "edge": {
            "wan": wan,
            "wg": wg,
            "wg_s": wg_s,
            "clients": None if clients is None else int(clients),
        },
        "dns": dns,
        "red": sum(1 for i in issues if i["s"] == "down"),
        "yellow": sum(1 for i in issues if i["s"] == "warn"),
        "issues": issues[:MAX_ISSUES],
    }


def push(url, payload):
    body = json.dumps({"merge_variables": payload}, separators=(",", ":")).encode()
    request = urllib.request.Request(
        url,
        data=body,
        method="POST",
        headers={"Content-Type": "application/json", "User-Agent": USER_AGENT},
    )
    try:
        with urllib.request.urlopen(request, timeout=TIMEOUT) as response:
            return response.status, len(body)
    except urllib.error.HTTPError as err:
        # The status only: the URL holds the plugin's secret UUID.
        return err.code, len(body)


class NoRedirect(urllib.request.HTTPRedirectHandler):
    """Refuse redirects, so the API key never goes to another host."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise urllib.error.HTTPError(req.full_url, code, "redirect refused", headers, fp)


API_OPENER = urllib.request.build_opener(NoRedirect)


def trmnl_api(method, path, key, body=None):
    """One call to the TRMNL account API. Returns the parsed JSON body."""
    data = json.dumps(body).encode() if body is not None else None
    request = urllib.request.Request(
        TRMNL_API + path,
        data=data,
        method=method,
        headers={
            "Authorization": f"Bearer {key}",
            "Content-Type": "application/json",
            "User-Agent": USER_AGENT,
        },
    )
    with API_OPENER.open(request, timeout=TIMEOUT) as response:
        return json.load(response)


def load_hidden(path):
    """The item ids this job hid. A missing file is an empty record."""
    try:
        with open(path, encoding="utf-8") as handle:
            return [int(i) for i in json.load(handle)]
    except FileNotFoundError:
        return []
    except (OSError, ValueError, TypeError) as err:
        # The record is lost. Items that the job hid stay hidden until a
        # person shows them, so say so.
        log(f"takeover: cannot read {path} ({type(err).__name__}), record reset")
        return []


def save_hidden(path, hidden):
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as handle:
        json.dump(hidden, handle)
        handle.flush()
        os.fsync(handle.fileno())
    os.replace(tmp, path)


def error_text(err):
    """An error for the log: the type, and the HTTP status when there is one.

    Never the message: a request error can hold the URL or the API key.
    """
    code = getattr(err, "code", None)
    return f"{type(err).__name__} {code}" if code else type(err).__name__


def takeover(cfg, alerting, key, api=trmnl_api):
    """Give the screen to this plugin while it has red alerts.

    With red alerts, hide each item of hideItems that is visible now.
    Without them, show again only the items that this job hid, so an item that
    someone hid by hand stays hidden. The id goes into the record before
    the hide call, so a call that the server applies but that fails on the
    way back still leaves a record. A show call is safe to repeat.
    Returns the changes and the errors, each a short text.
    """
    path = cfg["statePath"]
    hidden = load_hidden(path)
    changed, errors = [], []
    if alerting:
        listing = api("GET", f"/devices/{cfg['deviceId']}/playlist_items", key)
        items = listing.get("data") if isinstance(listing, dict) else listing
        if not isinstance(items, list):
            raise ValueError("playlist listing has no item list")
        state = {item["id"]: bool(item.get("visible")) for item in items}
        for item_id in cfg["hideItems"]:
            if item_id not in state:
                errors.append(f"item {item_id} not in the playlist")
                continue
            if not state[item_id]:
                continue
            if item_id not in hidden:
                hidden.append(item_id)
                save_hidden(path, hidden)
            api("PATCH", f"/playlists/items/{item_id}", key, {"visible": False})
            changed.append(f"hid {item_id}")
    else:
        for item_id in list(hidden):
            try:
                api("PATCH", f"/playlists/items/{item_id}", key, {"visible": True})
                changed.append(f"showed {item_id}")
            except Exception as err:  # noqa: BLE001 (one item fails on its own)
                if getattr(err, "code", None) != 404:
                    # Keep it in the record and try the next run.
                    errors.append(f"show {item_id}: {error_text(err)}")
                    continue
                # The item was deleted from the playlist. Forget it.
                changed.append(f"forgot {item_id}")
            hidden.remove(item_id)
            save_hidden(path, hidden)
    return changed, errors


def main():
    with open(sys.argv[1], encoding="utf-8") as handle:
        cfg = json.load(handle)
    payload = build(cfg, Prometheus(cfg["prometheusUrl"]))
    if "--dry-run" in sys.argv:
        print(json.dumps(payload, indent=2))
        return 0
    url = credential("webhook-url")
    if not url:
        log("no webhook-url credential")
        return 1
    try:
        status, size = push(url, payload)
    except Exception as err:  # noqa: BLE001
        # The type only: the message of a bad-URL error holds the URL.
        log(f"push failed: {type(err).__name__}")
        return 1
    log(f"push: HTTP {status}, {size} bytes, red {payload['red']}, yellow {payload['yellow']}")
    if not 200 <= status < 300:
        return 1
    if cfg.get("takeover"):
        # Only after a good push, so the screen that takes over has this data.
        key = credential("trmnl-api-key")
        if not key:
            log("takeover: no trmnl-api-key credential")
            return 1
        # Red only. A yellow issue can last for weeks (a full pool, no
        # backup job), and it shows on this screen in the rotation anyway.
        alerting = payload["red"] > 0
        try:
            changed, errors = takeover(cfg["takeover"], alerting, key)
        except Exception as err:  # noqa: BLE001
            log(f"takeover failed: {error_text(err)}")
            return 1
        if changed:
            log("takeover: " + ", ".join(changed))
        if errors:
            log("takeover errors: " + ", ".join(errors))
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

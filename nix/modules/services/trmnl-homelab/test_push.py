"""Tests for push.py. Run: python3 -m unittest discover nix/modules/services/trmnl-homelab"""

import json
import os
import subprocess
import tempfile
import unittest
from unittest import mock

import push

TENANTS = [
    {"name": "hogwarts", "dcs": ["prongs.h", "padfoot.h"], "resolvers": ["mm.h", "rb.h"]},
]


class FakeProm(push.Prometheus):
    """Answers each query from a dict: expression prefix -> result rows."""

    def __init__(self, answers):
        super().__init__("http://fake")
        self.answers = answers

    def query(self, expr):
        for prefix, rows in self.answers.items():
            if expr.startswith(prefix):
                return rows
        return []


def windows(up, window, services=None):
    """Answers for the windows job. services: host -> {name: value}."""
    rows = []
    for host, names in (services or {}).items():
        for name, value in names.items():
            rows.append(({"instance": f"{host}:9182", "name": name}, value))
    return {
        'up{job="windows"}': [({"instance": f"{h}:9182"}, v) for h, v in up.items()],
        "max by (instance) (max_over_time(up{": [
            ({"instance": f"{h}:9182"}, v) for h, v in window.items()
        ],
        "windows_service_state": rows,
    }


ALL_RUNNING = {"NTDS": 1, "DNS": 1, "Kdc": 1, "Netlogon": 1}


class SeenTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.path = os.path.join(self.dir.name, "seen.json")

    def tearDown(self):
        self.dir.cleanup()

    def test_never_seen_is_na(self):
        prom = FakeProm(windows({"prongs.h": 0, "padfoot.h": 0}, {"prongs.h": 0, "padfoot.h": 0}))
        states = push.dc_states(prom, TENANTS, push.Seen(self.path))
        self.assertEqual(states, {"prongs.h": "na", "padfoot.h": "na"})

    def test_seen_in_window_then_down_is_down(self):
        prom = FakeProm(windows({"prongs.h": 0, "padfoot.h": 1}, {"prongs.h": 1, "padfoot.h": 1},
                                {"padfoot.h": ALL_RUNNING}))
        states = push.dc_states(prom, TENANTS, push.Seen(self.path))
        self.assertEqual(states, {"prongs.h": "down", "padfoot.h": "ok"})

    def test_down_longer_than_retention_stays_down(self):
        # Seen once, saved to disk, then gone from the 30 d window.
        seen = push.Seen(self.path)
        push.dc_states(FakeProm(windows({"prongs.h": 1}, {"prongs.h": 1})), TENANTS, seen)
        seen.save()
        later = FakeProm(windows({"prongs.h": 0}, {"prongs.h": 0}))
        states = push.dc_states(later, TENANTS, push.Seen(self.path))
        self.assertEqual(states["prongs.h"], "down")

    def test_old_series_does_not_hide_a_live_host(self):
        # Two series for one host in the window: the old one never reached 1.
        answers = windows({"prongs.h": 1}, {}, {"prongs.h": ALL_RUNNING})
        answers["max by (instance) (max_over_time(up{"] = [
            ({"instance": "prongs.h:9182"}, 1),
            ({"instance": "prongs.h:9999"}, 0),
        ]
        states = push.dc_states(FakeProm(answers), TENANTS, push.Seen(self.path))
        self.assertEqual(states["prongs.h"], "ok")

    def test_missing_service_series_is_warn_and_stopped_is_down(self):
        services = {"prongs.h": {"NTDS": 1, "DNS": 1, "Kdc": 1},
                    "padfoot.h": dict(ALL_RUNNING, Kdc=0)}
        prom = FakeProm(windows({"prongs.h": 1, "padfoot.h": 1}, {"prongs.h": 1, "padfoot.h": 1},
                                services))
        states = push.dc_states(prom, TENANTS, push.Seen(self.path))
        self.assertEqual(states, {"prongs.h": "warn", "padfoot.h": "down"})


class ResolverTest(unittest.TestCase):
    def probes(self, now, window):
        return FakeProm({
            'probe_success{job="blackbox_dns"}': [({"instance": h}, v) for h, v in now.items()],
            "max by (instance) (max_over_time(probe_success": [
                ({"instance": h}, v) for h, v in window.items()
            ],
        })

    def test_pair_states(self):
        cases = [
            ({"mm.h": 1, "rb.h": 1}, {"mm.h": 1, "rb.h": 1}, ("ok", [])),
            ({"mm.h": 1, "rb.h": 0}, {"mm.h": 1, "rb.h": 1}, ("warn", ["rb"])),
            ({"mm.h": 0, "rb.h": 0}, {"mm.h": 1, "rb.h": 1}, ("down", ["mm", "rb"])),
            ({"mm.h": 0, "rb.h": 0}, {"mm.h": 0, "rb.h": 0}, ("na", [])),
        ]
        for now, window, want in cases:
            with self.subTest(now=now):
                result = push.resolver_states(self.probes(now, window), TENANTS, push.Seen(None))
                self.assertEqual(result["hogwarts"], want)


class PveTest(unittest.TestCase):
    def prom(self, scrape, window, pve_up=None):
        answers = {
            'max(up{job="pve"})': [] if scrape is None else [({}, scrape)],
            "max(max_over_time(up{": [({}, window)],
            "pve_up{": [] if pve_up is None else [({}, pve_up)],
            "100 * pve_memory": [({}, 93.4)],
            "100 * pve_cpu": [({}, 12.0)],
            "pve_uptime_seconds": [({}, 3 * 86400 + 5)],
        }
        return FakeProm(answers)

    def test_ok_with_ram_warn(self):
        state = push.pve_state(self.prom(1, 1, pve_up=1), "pve01", "pve01.h", 90, push.Seen(None))
        self.assertEqual(state, {"s": "warn", "ram": 93, "ram_s": "warn", "cpu": 12, "up_d": 3})

    def test_never_scraped_is_na(self):
        state = push.pve_state(self.prom(0, 0), "pve01", "pve01.h", 90, push.Seen(None))
        self.assertEqual(state["s"], "na")

    def test_scrape_fails_host_dead_is_down(self):
        with mock.patch.object(push, "tcp_open", return_value=False):
            state = push.pve_state(self.prom(0, 1), "pve01", "pve01.h", 90, push.Seen(None))
        self.assertEqual(state["s"], "down")

    def test_scrape_fails_host_alive_is_warn(self):
        with mock.patch.object(push, "tcp_open", return_value=True):
            state = push.pve_state(self.prom(0, 1), "pve01", "pve01.h", 90, push.Seen(None))
        self.assertEqual((state["s"], state["ram_s"]), ("warn", "na"))


class WireguardTest(unittest.TestCase):
    CFG = {"job": "talon", "staleSeconds": 300}

    def prom(self, scrape, window, written=True, active=2, changes=4):
        return FakeProm({
            'min(up{job="talon"})': [] if scrape is None else [({}, scrape)],
            "max(max_over_time(up{": [({}, window)],
            "min(wireguard_textfile_timestamp_seconds": [({}, 1.0)] if written else [],
            "sum(wireguard_peers_active_all": [] if active is None else [({}, active)],
            "min(changes(wireguard_textfile": [({}, changes)],
        })

    def state(self, prom, seen=None):
        return push.wireguard_state(prom, self.CFG, seen or push.Seen(None))

    def test_states(self):
        self.assertEqual(self.state(self.prom(1, 1)), (2, "ok"))
        self.assertEqual(self.state(self.prom(1, 1, active=0)), (0, "ok"))
        self.assertEqual(self.state(self.prom(1, 1, active=None)), (None, "warn"))
        self.assertEqual(self.state(self.prom(1, 1, changes=0)), (None, "warn"))
        self.assertEqual(self.state(self.prom(0, 1)), (None, "down"))
        self.assertEqual(self.state(self.prom(0, 0)), (None, "na"))
        self.assertEqual(self.state(self.prom(None, None)), (None, "na"))
        self.assertEqual(self.state(self.prom(1, 1, written=False)), (None, "na"))

    def test_file_gone_after_it_worked_is_warn(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "seen.json")
            seen = push.Seen(path)
            self.assertEqual(self.state(self.prom(1, 1), seen), (2, "ok"))
            seen.save()
            # A later run reads seen.json from disk.
            later = self.state(self.prom(1, 1, written=False), push.Seen(path))
            self.assertEqual(later, (None, "warn"))


class PoolTest(unittest.TestCase):
    def test_states(self):
        self.assertEqual(push.pool_state("p", "r", 100, 72, "DEGRADED", 80)["s"], "down")
        self.assertEqual(push.pool_state("p", "r", 100, 81, "ONLINE", 80)["s"], "warn")
        self.assertEqual(push.pool_state("p", "r", 100, 80, "ONLINE", 80)["s"], "ok")
        self.assertEqual(push.pool_state("p", "r", 100, None, "ONLINE", 80)["s"], "na")
        self.assertEqual(push.pool_state("p", "r", 0, 5, "ONLINE", 80)["s"], "na")


class OptionFileTest(unittest.TestCase):
    def test_escaping_round_trips(self):
        # my_print_defaults reads the file the way the client does.
        tool = subprocess.run(["sh", "-c", "command -v my_print_defaults"],
                              capture_output=True, text=True, check=False).stdout.strip()
        if not tool:
            self.skipTest("my_print_defaults is not installed")
        # MySQL prints the password as ***** unless --show is given. MariaDB
        # prints it and does not know --show.
        usage = subprocess.run([tool, "--help"], capture_output=True, text=True, check=False).stdout
        show = ["--show"] if "--show" in usage else []
        for password in ['abc#def', 'a"b', "a'b", 'end\\', '"wrapped"', 'a\\"#b']:
            with self.subTest(password=password), tempfile.NamedTemporaryFile("w", suffix=".cnf") as f:
                f.write(push.option_file(password))
                f.flush()
                out = subprocess.run([tool, f"--defaults-file={f.name}", *show, "client"],
                                     capture_output=True, text=True, check=True).stdout
                self.assertEqual(out.strip(), f"--password={password}")


class PatchworkIssueTest(unittest.TestCase):
    def test_dc_that_is_also_the_resolver_is_listed_once(self):
        tenants = [{"name": "patchwork", "dcs": ["loom.p", "spindle.p"],
                    "resolvers": ["loom.p", "spindle.p"]}]
        answers = windows({"loom.p": 0, "spindle.p": 1}, {"loom.p": 1, "spindle.p": 1},
                          {"spindle.p": ALL_RUNNING})
        answers.update({
            'probe_success{job="blackbox_dns"}': [({"instance": "loom.p"}, 0),
                                                  ({"instance": "spindle.p"}, 1)],
            "max by (instance) (max_over_time(probe_success": [
                ({"instance": "loom.p"}, 1), ({"instance": "spindle.p"}, 1)],
            "up": [({}, 1)],
        })
        prom = FakeProm({k: answers[k] for k in sorted(answers, key=len, reverse=True)})
        cfg = {
            "tenants": tenants, "ramWarn": 90, "poolWarn": 80, "dnsCacheSeconds": 3600,
            "proxmox": {"host": "pve01.h", "node": "pve01", "pools": [], "backupMaxAgeHours": 36},
            "truenas": {}, "dnsLogs": {}, "cachePath": "/nonexistent", "seenPath": None,
        }
        os.environ.pop("CREDENTIALS_DIRECTORY", None)
        payload = push.build(cfg, prom)
        self.assertEqual(payload["tenants"][0]["rs"], "warn")
        self.assertEqual([i["t"] for i in payload["issues"]], ["loom DC (patchwork)"])


class BuildTest(unittest.TestCase):
    def test_issue_counts_and_order(self):
        answers = windows({"prongs.h": 0, "padfoot.h": 1}, {"prongs.h": 1, "padfoot.h": 1},
                          {"padfoot.h": ALL_RUNNING})
        answers.update({
            "up": [({}, 1)],
            'probe_success{job="blackbox_dns"}': [({"instance": "mm.h"}, 1), ({"instance": "rb.h"}, 0)],
            "max by (instance) (max_over_time(probe_success": [
                ({"instance": "mm.h"}, 1), ({"instance": "rb.h"}, 1)],
            'unpoller_wan_interface_state{job="unpoller"}': [
                ({"wan_networkgroup": "WAN"}, 0), ({"wan_networkgroup": "WAN2"}, 1)],
        })
        # "up" must not answer the longer up{...} queries.
        prom = FakeProm({k: answers[k] for k in sorted(answers, key=len, reverse=True)})
        cfg = {
            "tenants": TENANTS, "ramWarn": 90, "poolWarn": 80, "dnsCacheSeconds": 3600,
            "proxmox": {"host": "pve01.h", "node": "pve01", "pools": [], "backupMaxAgeHours": 36},
            "truenas": {}, "dnsLogs": {}, "cachePath": "/nonexistent", "seenPath": None,
        }
        with mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop("CREDENTIALS_DIRECTORY", None)
            payload = push.build(cfg, prom)
        self.assertEqual((payload["red"], payload["yellow"]), (1, 2))
        self.assertEqual(payload["issues"][0], {"t": "prongs DC (hogwarts)", "s": "down"})
        self.assertIn({"t": "hogwarts DNS: rb", "s": "warn"}, payload["issues"])
        self.assertIn({"t": "WAN on backup", "s": "warn"}, payload["issues"])
        self.assertLess(len(json.dumps({"merge_variables": payload})), 2048)


class PushTest(unittest.TestCase):
    def test_request_names_its_own_user_agent(self):
        seen = {}

        class Response:
            status = 200

            def __enter__(self):
                return self

            def __exit__(self, *exc):
                return False

        def fake_urlopen(request, timeout):
            seen["agent"] = request.get_header("User-agent")
            return Response()

        with mock.patch.object(push.urllib.request, "urlopen", fake_urlopen):
            self.assertEqual(push.push("https://example.invalid/hook", {"a": 1})[0], 200)
        self.assertEqual(seen["agent"], push.USER_AGENT)
        self.assertNotIn("Python-urllib", seen["agent"])


class FakeApi:
    def __init__(self, visible, missing=(), forbidden=(), lost_reply=()):
        self.visible = dict(visible)
        self.missing = set(missing)
        self.forbidden = set(forbidden)
        self.lost_reply = set(lost_reply)
        self.calls = []

    def __call__(self, method, path, key, body=None):
        self.calls.append((method, path, body))
        if method == "GET":
            return {"data": [{"id": i, "visible": v} for i, v in self.visible.items()]}
        item_id = int(path.rsplit("/", 1)[1])
        if item_id in self.missing:
            raise push.urllib.error.HTTPError(path, 404, "Not Found", {}, None)
        if item_id in self.forbidden:
            raise push.urllib.error.HTTPError(path, 403, "Forbidden", {}, None)
        self.visible[item_id] = body["visible"]
        if item_id in self.lost_reply:
            # The server applied the change, but the reply did not arrive.
            raise TimeoutError("read timed out")
        return {"data": {"id": item_id, "visible": body["visible"]}}


class TakeoverTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.cfg = {
            "deviceId": 47660,
            "hideItems": [1, 2],
            "statePath": os.path.join(self.dir.name, "takeover.json"),
        }

    def tearDown(self):
        self.dir.cleanup()

    def test_alert_hides_visible_items_and_clear_shows_them(self):
        api = FakeApi({1: True, 2: True, 9: True})
        self.assertEqual(push.takeover(self.cfg, True, "k", api), (["hid 1", "hid 2"], []))
        self.assertEqual(api.visible, {1: False, 2: False, 9: True})
        # A second alert run changes nothing.
        self.assertEqual(push.takeover(self.cfg, True, "k", api), ([], []))
        self.assertEqual(push.takeover(self.cfg, False, "k", api), (["showed 1", "showed 2"], []))
        self.assertEqual(api.visible, {1: True, 2: True, 9: True})
        self.assertEqual(push.load_hidden(self.cfg["statePath"]), [])

    def test_item_hidden_by_hand_stays_hidden(self):
        api = FakeApi({1: True, 2: False})
        self.assertEqual(push.takeover(self.cfg, True, "k", api), (["hid 1"], []))
        self.assertEqual(push.takeover(self.cfg, False, "k", api), (["showed 1"], []))
        self.assertEqual(api.visible, {1: True, 2: False})

    def test_healthy_without_record_makes_no_calls(self):
        api = FakeApi({1: True, 2: True})
        self.assertEqual(push.takeover(self.cfg, False, "k", api), ([], []))
        self.assertEqual(api.calls, [])

    def test_deleted_item_is_forgotten(self):
        api = FakeApi({1: True, 2: True})
        push.takeover(self.cfg, True, "k", api)
        api.missing.add(2)
        self.assertEqual(push.takeover(self.cfg, False, "k", api), (["showed 1", "forgot 2"], []))
        self.assertEqual(push.load_hidden(self.cfg["statePath"]), [])

    def test_failure_keeps_the_record_of_hidden_items(self):
        api = FakeApi({1: True, 2: True})
        push.takeover(self.cfg, True, "k", api)

        def broken(method, path, key, body=None):
            raise OSError("network down")

        changed, errors = push.takeover(self.cfg, False, "k", broken)
        self.assertEqual(changed, [])
        self.assertEqual(errors, ["show 1: OSError", "show 2: OSError"])
        self.assertEqual(push.load_hidden(self.cfg["statePath"]), [1, 2])

    def test_hide_applied_but_reply_lost_is_still_recorded(self):
        api = FakeApi({1: True, 2: True}, lost_reply={1})
        with self.assertRaises(TimeoutError):
            push.takeover(self.cfg, True, "k", api)
        self.assertEqual(push.load_hidden(self.cfg["statePath"]), [1])
        api.lost_reply.clear()
        push.takeover(self.cfg, True, "k", api)
        push.takeover(self.cfg, False, "k", api)
        self.assertEqual(api.visible, {1: True, 2: True})

    def test_show_error_keeps_item_and_goes_on(self):
        api = FakeApi({1: True, 2: True})
        push.takeover(self.cfg, True, "k", api)
        api.forbidden.add(1)
        changed, errors = push.takeover(self.cfg, False, "k", api)
        self.assertEqual(changed, ["showed 2"])
        self.assertEqual(errors, ["show 1: HTTPError 403"])
        self.assertEqual(push.load_hidden(self.cfg["statePath"]), [1])

    def test_item_not_in_playlist_is_reported(self):
        api = FakeApi({1: True})
        self.assertEqual(push.takeover(self.cfg, True, "k", api), (["hid 1"], ["item 2 not in the playlist"]))

    def test_listing_without_item_list_fails(self):
        with self.assertRaises(ValueError):
            push.takeover(self.cfg, True, "k", lambda *a, **k: {"error": "nope"})

    def test_corrupt_record_is_logged_and_reset(self):
        with open(self.cfg["statePath"], "w", encoding="utf-8") as handle:
            handle.write("{not json")
        with mock.patch.object(push, "log") as log:
            self.assertEqual(push.load_hidden(self.cfg["statePath"]), [])
        self.assertIn("record reset", log.call_args[0][0])


class NoRedirectTest(unittest.TestCase):
    def test_api_opener_refuses_redirects(self):
        handlers = [h for h in push.API_OPENER.handlers if isinstance(h, push.urllib.request.HTTPRedirectHandler)]
        self.assertEqual([type(h) for h in handlers], [push.NoRedirect])
        request = push.urllib.request.Request("https://trmnl.com/api/x", headers={"Authorization": "Bearer k"})
        with self.assertRaises(push.urllib.error.HTTPError) as caught:
            handlers[0].redirect_request(request, None, 302, "Found", {}, "https://evil.example/x")
        self.assertEqual(caught.exception.code, 302)

    def test_show_timeout_goes_on_to_next_item(self):
        with tempfile.TemporaryDirectory() as d:
            cfg = {"deviceId": 1, "hideItems": [1, 2], "statePath": os.path.join(d, "t.json")}
            push.save_hidden(cfg["statePath"], [1, 2])

            def api(method, path, key, body=None):
                if path.endswith("/1"):
                    raise TimeoutError("read timed out")
                return {}

            changed, errors = push.takeover(cfg, False, "k", api)
            self.assertEqual((changed, errors), (["showed 2"], ["show 1: TimeoutError"]))
            self.assertEqual(push.load_hidden(cfg["statePath"]), [1])


class MainTakeoverTest(unittest.TestCase):
    def run_main(self, status, key="trmnl_secretkey", takeover_result=None, takeover_error=None,
                 counts=(1, 0)):
        cfg = {"prometheusUrl": "http://x", "takeover": {"deviceId": 1, "hideItems": [2], "statePath": "/nonexistent"}}
        creds = {"webhook-url": "https://example.invalid/hook", "trmnl-api-key": key}
        calls = []

        def fake_takeover(tcfg, alerting, k):
            calls.append((alerting, k))
            if takeover_error:
                raise takeover_error
            return takeover_result or ([], [])

        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as handle:
            json.dump(cfg, handle)
        try:
            with mock.patch.object(push, "build", return_value={"red": counts[0], "yellow": counts[1]}), \
                    mock.patch.object(push, "push", return_value=(status, 10)), \
                    mock.patch.object(push, "credential", side_effect=creds.get), \
                    mock.patch.object(push, "takeover", fake_takeover), \
                    mock.patch.object(push, "log") as log, \
                    mock.patch.object(push.sys, "argv", ["push", handle.name]):
                code = push.main()
        finally:
            os.unlink(handle.name)
        return code, calls, " ".join(c[0][0] for c in log.call_args_list)

    def test_failed_push_skips_takeover(self):
        code, calls, _ = self.run_main(403)
        self.assertEqual((code, calls), (1, []))

    def test_good_push_runs_takeover_with_alert(self):
        code, calls, _ = self.run_main(200)
        self.assertEqual((code, calls), (0, [(True, "trmnl_secretkey")]))

    def test_yellow_alone_does_not_take_over(self):
        # Yellow issues show on the screen in the rotation, but only red
        # takes the device. A known warn (a full pool) must not hold it.
        code, calls, _ = self.run_main(200, counts=(0, 3))
        self.assertEqual((code, calls), (0, [(False, "trmnl_secretkey")]))

    def test_red_with_yellow_takes_over(self):
        code, calls, _ = self.run_main(200, counts=(1, 2))
        self.assertEqual((code, calls), (0, [(True, "trmnl_secretkey")]))

    def test_missing_key_fails(self):
        code, calls, logged = self.run_main(200, key=None)
        self.assertEqual((code, calls), (1, []))
        self.assertIn("no trmnl-api-key", logged)

    def test_error_log_has_no_key(self):
        err = RuntimeError("Authorization: Bearer trmnl_secretkey")
        code, _, logged = self.run_main(200, takeover_error=err)
        self.assertEqual(code, 1)
        self.assertNotIn("trmnl_secretkey", logged)
        self.assertIn("takeover failed: RuntimeError", logged)

    def test_takeover_errors_fail_the_run(self):
        code, _, logged = self.run_main(200, takeover_result=(["showed 2"], ["show 3: HTTPError 403"]))
        self.assertEqual(code, 1)
        self.assertIn("HTTPError 403", logged)


if __name__ == "__main__":
    unittest.main()

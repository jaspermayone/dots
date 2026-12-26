"""Receive TechSpot kiosk rows from Power Automate and store them in Postgres.

The kiosk writes one Dataverse row per check-in (srv_kioskvisit) and one per
feedback tap (srv_kioskfeedback). The flow "[QK2] Telemetry sync" (in the
techspot-kiosk repo, flows/telemetry-sync) reads the new rows every 15 minutes
and posts them here. Grafana reads the tables through its Postgres datasource.

  GET  /ingest/kiosk/healthz  no auth. 200 when the database answers.
  GET  /ingest/kiosk/since    the createdon filter the flow should use next.
  POST /ingest/kiosk          {"visits": [...], "feedback": [...], "categories": [...]}

Rows arrive in Dataverse's own shape and are upserted by their Dataverse id, so
the flow can send the same row twice. /since answers one hour before the newest
row, which covers a row that Dataverse commits late.

Environment:
  KIOSK_LISTEN       host:port to listen on
  KIOSK_DSN          libpq connection string
  KIOSK_TOKEN_FILE   file holding the bearer token the flow sends
"""

import datetime
import hmac
import json
import os
import sys
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PREFIX = "/ingest/kiosk"
MAX_BODY = 16 * 1024 * 1024
OVERLAP = datetime.timedelta(hours=1)
EPOCH = datetime.datetime(2000, 1, 1, tzinfo=datetime.timezone.utc)

SCHEMA = """
CREATE TABLE IF NOT EXISTS visit (
  id             uuid PRIMARY KEY,
  created_at     timestamptz NOT NULL,
  ticket_number  text,
  category       text,
  ticket_created boolean,
  queue_joined   boolean
);
CREATE INDEX IF NOT EXISTS visit_created_at ON visit (created_at);
-- Added after the first deploy. Kiosk app version, from srv_kioskvisit.srv_appversion.
ALTER TABLE visit ADD COLUMN IF NOT EXISTS app_version text;

CREATE TABLE IF NOT EXISTS feedback (
  id            uuid PRIMARY KEY,
  created_at    timestamptz NOT NULL,
  rating        smallint,
  had_problem   boolean,
  ticket_number text
);
CREATE INDEX IF NOT EXISTS feedback_created_at ON feedback (created_at);

-- The kiosk menu, keyed by the Tempo service id that visit.category holds.
-- Rows are never deleted, so a category taken off the menu keeps its name.
CREATE TABLE IF NOT EXISTS category (
  tempo_id   text PRIMARY KEY,
  kiosk_id   integer,
  name       text NOT NULL,
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- One row per POST, so the dashboard can show when the flow last ran.
CREATE TABLE IF NOT EXISTS sync (
  at         timestamptz PRIMARY KEY DEFAULT clock_timestamp(),
  visits     integer NOT NULL,
  feedback   integer NOT NULL,
  categories integer NOT NULL
);

-- Dropped first: v.* gains a column when visit does, and CREATE OR REPLACE VIEW
-- cannot move category_name. The GRANT below runs again after it.
DROP VIEW IF EXISTS visit_named;
CREATE VIEW visit_named AS
  SELECT v.*, coalesce(c.name, v.category, 'Unknown') AS category_name
  FROM visit v LEFT JOIN category c ON c.tempo_id = v.category;

GRANT USAGE ON SCHEMA public TO grafana;
GRANT SELECT ON visit, feedback, category, sync, visit_named TO grafana;
"""


# ── Parsing ─────────────────────────────────────────────────────────────────
# Pure functions, so test_ingest.py can check them without a database.


def parse_time(value):
    """Dataverse sends UTC as 2026-09-22T17:12:28Z."""
    if not isinstance(value, str):
        raise ValueError("createdon is missing")
    parsed = datetime.datetime.fromisoformat(value.replace("Z", "+00:00"))
    if parsed.tzinfo is None:
        raise ValueError("createdon has no time zone")
    return parsed


def text(value, limit):
    if value is None:
        return None
    if not isinstance(value, str):
        raise ValueError("expected text")
    return value.strip()[:limit] or None


def flag(value):
    if value is None or isinstance(value, bool):
        return value
    raise ValueError("expected true or false")


def parse_visit(row):
    return (
        str(uuid.UUID(row["srv_kioskvisitid"])),
        parse_time(row.get("createdon")),
        text(row.get("srv_ticketnumber"), 40),
        text(row.get("srv_category"), 100),
        flag(row.get("srv_ticketcreated")),
        flag(row.get("srv_queuejoined")),
        text(row.get("srv_appversion"), 20),
    )


def parse_feedback(row):
    rating = row.get("srv_rating")
    if rating is not None and (isinstance(rating, bool) or not isinstance(rating, int)):
        raise ValueError("rating is not a number")
    if rating is not None and not 0 <= rating <= 5:
        raise ValueError("rating is out of range")
    return (
        str(uuid.UUID(row["srv_kioskfeedbackid"])),
        parse_time(row.get("createdon")),
        rating,
        flag(row.get("srv_hadproblem")),
        text(row.get("srv_ticketnumber"), 40),
    )


def parse_category(row):
    """A row of [QK] Static-qlsnmappings: {"id": 940, "description": ..., "tempo_id": ...}.

    Returns None for a row with no Tempo service, which no visit can refer to.
    """
    tempo_id = text(row.get("tempo_id"), 100)
    name = text(row.get("description"), 100)
    if not tempo_id or not name:
        return None
    kiosk_id = row.get("id")
    if isinstance(kiosk_id, bool) or not isinstance(kiosk_id, int):
        kiosk_id = None
    return (tempo_id, kiosk_id, name)


def parse_payload(payload):
    """Split a POST body into rows for each table. Raises ValueError on a bad row."""
    if not isinstance(payload, dict):
        raise ValueError("body must be a JSON object")

    def rows(key):
        value = payload.get(key) or []
        if not isinstance(value, list) or not all(isinstance(r, dict) for r in value):
            raise ValueError(key + " must be a list of objects")
        return value

    try:
        visits = [parse_visit(r) for r in rows("visits")]
        feedback = [parse_feedback(r) for r in rows("feedback")]
    except KeyError as err:
        raise ValueError(f"row has no {err.args[0]}") from None
    categories = [c for c in (parse_category(r) for r in rows("categories")) if c]
    return visits, feedback, categories


def since(newest):
    """The lower bound the flow filters createdon with, as Dataverse wants it."""
    start = newest - OVERLAP if newest else EPOCH
    return start.astimezone(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def authorized(header, token):
    if not token or not header or not header.startswith("Bearer "):
        return False
    return hmac.compare_digest(header[len("Bearer "):].encode(), token.encode())


# ── Database ────────────────────────────────────────────────────────────────


def connect():
    import psycopg

    return psycopg.connect(os.environ["KIOSK_DSN"])


def migrate():
    with connect() as db:
        db.execute(SCHEMA)


def store(visits, feedback, categories):
    with connect() as db, db.cursor() as cur:
        cur.executemany(
            """INSERT INTO visit (id, created_at, ticket_number, category, ticket_created,
                 queue_joined, app_version) VALUES (%s, %s, %s, %s, %s, %s, %s)
               ON CONFLICT (id) DO UPDATE SET created_at = EXCLUDED.created_at,
                 ticket_number = EXCLUDED.ticket_number, category = EXCLUDED.category,
                 ticket_created = EXCLUDED.ticket_created, queue_joined = EXCLUDED.queue_joined,
                 app_version = EXCLUDED.app_version""",
            visits,
        )
        cur.executemany(
            """INSERT INTO feedback VALUES (%s, %s, %s, %s, %s)
               ON CONFLICT (id) DO UPDATE SET created_at = EXCLUDED.created_at,
                 rating = EXCLUDED.rating, had_problem = EXCLUDED.had_problem,
                 ticket_number = EXCLUDED.ticket_number""",
            feedback,
        )
        cur.executemany(
            """INSERT INTO category (tempo_id, kiosk_id, name) VALUES (%s, %s, %s)
               ON CONFLICT (tempo_id) DO UPDATE SET kiosk_id = EXCLUDED.kiosk_id,
                 name = EXCLUDED.name, updated_at = now()""",
            categories,
        )
        cur.execute(
            "INSERT INTO sync (visits, feedback, categories) VALUES (%s, %s, %s)",
            (len(visits), len(feedback), len(categories)),
        )


def newest():
    with connect() as db:
        return db.execute(
            "SELECT (SELECT max(created_at) FROM visit), (SELECT max(created_at) FROM feedback)"
        ).fetchone()


# ── HTTP ────────────────────────────────────────────────────────────────────


class Handler(BaseHTTPRequestHandler):
    token = ""

    def reply(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def guard(self):
        if authorized(self.headers.get("Authorization"), self.token):
            return True
        self.reply(401, {"error": "unauthorized"})
        return False

    def do_GET(self):
        path = self.path.split("?", 1)[0].rstrip("/")
        if path == PREFIX + "/healthz":
            try:
                newest()
            except Exception as err:  # noqa: BLE001 - any failure means unhealthy
                return self.reply(503, {"error": type(err).__name__})
            return self.reply(200, {"ok": True})
        if path == PREFIX + "/since":
            if not self.guard():
                return
            visit, feedback = newest()
            return self.reply(200, {"visits": since(visit), "feedback": since(feedback)})
        self.reply(404, {"error": "not found"})

    def do_POST(self):
        if self.path.split("?", 1)[0].rstrip("/") != PREFIX:
            return self.reply(404, {"error": "not found"})
        if not self.guard():
            return
        length = int(self.headers.get("Content-Length") or 0)
        if length > MAX_BODY:
            return self.reply(413, {"error": "body too large"})
        try:
            visits, feedback, categories = parse_payload(json.loads(self.rfile.read(length)))
        except (ValueError, TypeError) as err:
            return self.reply(400, {"error": str(err)})
        store(visits, feedback, categories)
        self.reply(200, {"visits": len(visits), "feedback": len(feedback), "categories": len(categories)})

    def log_message(self, fmt, *args):
        sys.stderr.write("%s %s\n" % (self.headers.get("X-Forwarded-For", self.client_address[0]), fmt % args))


def main():
    with open(os.environ["KIOSK_TOKEN_FILE"]) as f:
        Handler.token = f.read().strip()
    if len(Handler.token) < 32:
        sys.exit("KIOSK_TOKEN_FILE must hold a token of 32 characters or more")
    migrate()
    host, port = os.environ.get("KIOSK_LISTEN", "127.0.0.1:9481").rsplit(":", 1)
    ThreadingHTTPServer((host, int(port)), Handler).serve_forever()


if __name__ == "__main__":
    main()

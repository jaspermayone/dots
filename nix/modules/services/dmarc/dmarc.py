"""Collect DMARC aggregate reports, store them in Postgres, and mail a summary.

Receivers send aggregate (rua) reports to the dmarc_reports@ Google Groups. A
Gmail account that is a member of the groups gets a copy of each one. `fetch`
reads that account over IMAP, read-only, and stores every report. Grafana reads
the tables through its Postgres datasource ("DMARC" dashboard).

  dmarc.py fetch            new report mail from Gmail into Postgres
  dmarc.py import FILE...   report files (.xml, .xml.gz, .zip, .eml) into Postgres
  dmarc.py digest [--dry-run]   weekly summary mail, with a p=reject check per domain
  dmarc.py alert [--dry-run]    mail only when a new source fails DMARC

fetch never changes the mailbox. It remembers each Gmail message id it read,
and a report is stored once per (org_name, report_id), so a report that comes
through both groups, or a run that stops half way, does no harm.

Environment:
  DMARC_DSN             libpq connection string
  DMARC_IMAP_USER       the Gmail address that reads the groups (also the SMTP login)
  DMARC_PASSWORD_VAR    name of the variable that holds its app password
  DMARC_IMAP_FOLDER     IMAP folder to search, default "[Gmail]/All Mail"
  DMARC_QUERY           Gmail search that finds report mail (X-GM-RAW)
  DMARC_MAIL_TO         where digest and alert mail goes
  DMARC_SMTP_HOST       host:port, default smtp.gmail.com:587
"""

import datetime
import email
import email.policy
import gzip
import html
import imaplib
import io
import ipaddress
import os
import re
import smtplib
import socket
import sys
import xml.etree.ElementTree as ET
import zipfile
import zlib
from concurrent.futures import ThreadPoolExecutor
from email.message import EmailMessage

UTC = datetime.timezone.utc

# A report is a few kilobytes of XML. Big providers send a few megabytes. Refuse
# anything that grows past this when it is unpacked: it is a zip bomb or junk.
MAX_XML = 50 * 1024 * 1024
MAX_TOTAL = 100 * 1024 * 1024  # all documents of one message together
# Every byte inflated for one mail, XML or not. Without it, archives of junk
# that yield no XML could keep the job busy past its timeout.
MAX_INFLATE = 200 * 1024 * 1024
MAX_RANGE = datetime.timedelta(days=31)  # longest date_range a report may claim
MAX_MEMBERS = 50  # zip members per attachment
MAX_DEPTH = 3  # zip or gzip inside zip or gzip
MAX_COUNT = 2**31 - 1  # record.count is a Postgres integer
SCHEMA_LOCK = 0x646D61726300  # pg_advisory_xact_lock key, "dmarc"
FETCH_LIMIT = 500  # messages per fetch run; the next run takes the rest
PTR_LIMIT = 500  # reverse lookups per run
PTR_MAX_AGE = datetime.timedelta(days=30)

# p=reject check (digest). A domain is ready when the reports cover enough days
# and almost no mail fails from a source that also sends mail that passes.
READY_WINDOW_DAYS = 28
READY_MIN_DAYS = 14
READY_MAX_FAIL = 0.005
# Forwarding is a small share of normal mail. More than this can be a service
# of yours with a broken DKIM signature, which the forwarded test cannot tell
# apart, so the check asks for a review.
READY_MAX_FORWARDED = 0.02

# alert: a source counts as new when its base domain (or its IP, with no PTR)
# sent nothing for the domain in this many days before.
ALERT_LOOKBACK_DAYS = 30
ALERT_MIN_MESSAGES = 1
ALERT_RECENT_DAYS = 3  # report periods older than this never alert

SCHEMA = """
CREATE TABLE IF NOT EXISTS message (
  gm_msgid   numeric PRIMARY KEY,
  fetched_at timestamptz NOT NULL DEFAULT now(),
  reports    integer NOT NULL,
  error      text
);

CREATE TABLE IF NOT EXISTS report (
  id          bigserial PRIMARY KEY,
  org_name    text NOT NULL,
  report_id   text NOT NULL,
  domain      text NOT NULL,
  begin_at    timestamptz NOT NULL,
  end_at      timestamptz NOT NULL,
  policy_p    text,
  policy_sp   text,
  policy_np   text,
  adkim       text,
  aspf        text,
  received_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (org_name, report_id)
);
CREATE INDEX IF NOT EXISTS report_begin_at ON report (begin_at);
CREATE INDEX IF NOT EXISTS report_received_at ON report (received_at);

-- One row per <record>. dkim_aligned and spf_aligned are the receiver's
-- policy_evaluated results: DMARC passes when either one is pass.
CREATE TABLE IF NOT EXISTS record (
  report        bigint NOT NULL REFERENCES report (id) ON DELETE CASCADE,
  source_ip     inet NOT NULL,
  count         integer NOT NULL,
  disposition   text,
  dkim_aligned  text,
  spf_aligned   text,
  reasons       text[],
  header_from   text,
  envelope_from text,
  dkim_domains  text[],
  dkim_results  text[],
  spf_domain    text,
  spf_result    text
);
CREATE INDEX IF NOT EXISTS record_report ON record (report);
CREATE INDEX IF NOT EXISTS record_source_ip ON record (source_ip);

-- Reverse DNS for each source, refreshed every 30 days. base is the
-- registrable part of the PTR name (outbound.protection.outlook.com ->
-- outlook.com), so one provider's many IPs group together.
CREATE TABLE IF NOT EXISTS source (
  ip           inet PRIMARY KEY,
  ptr          text,
  base         text,
  looked_up_at timestamptz
);

CREATE TABLE IF NOT EXISTS state (
  key   text PRIMARY KEY,
  value timestamptz NOT NULL
);

-- Sources the alert already mailed about, so the overlap window in
-- NEW_FAILURES does not mail the same source twice.
CREATE TABLE IF NOT EXISTS alerted (
  domain      text NOT NULL,
  source_name text NOT NULL,
  alerted_at  timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (domain, source_name)
);

CREATE OR REPLACE VIEW record_full AS
  SELECT r.org_name, r.report_id, r.domain AS policy_domain, r.policy_p,
         r.begin_at, r.end_at, r.received_at,
         coalesce(lower(c.header_from), r.domain) AS domain,
         c.source_ip, c.count, c.disposition, c.dkim_aligned, c.spf_aligned,
         (c.dkim_aligned = 'pass' OR c.spf_aligned = 'pass') AS dmarc_pass,
         c.reasons, c.envelope_from, c.dkim_domains, c.dkim_results,
         c.spf_domain, c.spf_result,
         s.ptr, coalesce(s.base, host(c.source_ip)) AS source_name
  FROM record c
  JOIN report r ON r.id = c.report
  LEFT JOIN source s ON s.ip = c.source_ip;

GRANT USAGE ON SCHEMA public TO grafana;
GRANT SELECT ON message, report, record, source, state, alerted, record_full TO grafana;
"""


# ── Parsing ─────────────────────────────────────────────────────────────────
# Pure functions, so test_dmarc.py can check them without a database.


class Budget:
    """Bytes one mail may still inflate."""

    def __init__(self, limit=None):
        self.left = MAX_INFLATE if limit is None else limit

    def spend(self, n):
        self.left -= n
        if self.left < 0:
            raise ValueError("mail inflates to more than the size limit")


def unpack(data, depth=0, budget=None):
    """Return the report XML documents inside one attachment.

    Receivers send plain XML, gzip or zip, and do not always label which. Look
    at the bytes, not the file name or the content type. Anyone can mail the
    groups, so the nesting, the member count and the total size are capped.
    """
    budget = budget or Budget()
    if data[:4] == b"PK\x03\x04" or data[:2] == b"\x1f\x8b":
        if depth >= MAX_DEPTH:
            raise ValueError("archive is nested too deep")
    if data[:4] == b"PK\x03\x04":
        out = []
        with zipfile.ZipFile(io.BytesIO(data)) as zf:
            members = [i for i in zf.infolist() if not i.is_dir()]
            if len(members) > MAX_MEMBERS:
                raise ValueError(f"zip has {len(members)} members")
            for info in members:
                if info.file_size > MAX_XML:
                    raise ValueError(f"{info.filename} unpacks to {info.file_size} bytes")
                with zf.open(info) as fh:
                    out.extend(unpack(read_capped(fh, budget), depth + 1, budget))
                check_total(out)
        return out
    if data[:2] == b"\x1f\x8b":
        with gzip.GzipFile(fileobj=io.BytesIO(data)) as fh:
            return unpack(read_capped(fh, budget), depth + 1, budget)
    head = data[:1024].lstrip(b"\xef\xbb\xbf \t\r\n")
    if head.startswith(b"<?xml") or head.startswith(b"<feedback"):
        return [data]
    return []


def check_total(docs):
    if sum(len(d) for d in docs) > MAX_TOTAL:
        raise ValueError("reports unpack to more than the total size limit")


def read_capped(fh, budget):
    data = fh.read(min(MAX_XML, budget.left) + 1)
    budget.spend(len(data))
    if len(data) > MAX_XML:
        raise ValueError("report unpacks to more than the size limit")
    return data


def reports_in_message(raw):
    """Return the report XML documents attached to one raw email."""
    msg = email.message_from_bytes(raw, policy=email.policy.compat32)
    out, budget = [], Budget()
    for part in msg.walk():
        if part.is_multipart():
            continue
        ctype = part.get_content_type()
        # Forensic (ruf) reports are message/feedback-report. Few receivers
        # send them and they hold copies of real mail, so they are not kept.
        if ctype.startswith("message/") or ctype == "text/plain" and not part.get_filename():
            continue
        payload = part.get_payload(decode=True)
        if payload:
            out.extend(unpack(payload, budget=budget))
            check_total(out)
    return out


def strip_ns(root):
    # DMARCbis reports carry a namespace, older ones do not.
    for el in root.iter():
        if isinstance(el.tag, str) and "}" in el.tag:
            el.tag = el.tag.split("}", 1)[1]
    return root


def txt(el, path, limit=255):
    if el is None:
        return None
    found = el.find(path)
    if found is None or found.text is None:
        return None
    value = found.text.strip()
    return value[:limit] or None


def lower(value):
    return value.lower() if value else value


def epoch(value):
    if value is None:
        raise ValueError("date_range is missing")
    try:
        return datetime.datetime.fromtimestamp(int(value), tz=UTC)
    except (OverflowError, OSError) as exc:
        raise ValueError(f"date {value} is out of range") from exc


def parse_report(xml):
    """Parse one aggregate report into (report dict, list of record dicts)."""
    # ElementTree never fetches external entities, and expat limits entity
    # growth. A report has no reason to carry a DTD, so refuse one outright.
    if b"<!DOCTYPE" in xml[:4096].upper() or b"<!ENTITY" in xml.upper():
        raise ValueError("report has a DTD")
    root = strip_ns(ET.fromstring(xml))
    if root.tag != "feedback":
        raise ValueError(f"root element is {root.tag}, not feedback")
    meta = root.find("report_metadata")
    pol = root.find("policy_published")
    report = {
        "org_name": txt(meta, "org_name"),
        "report_id": txt(meta, "report_id"),
        "domain": lower(txt(pol, "domain")),
        "begin_at": epoch(txt(meta, "date_range/begin")),
        "end_at": epoch(txt(meta, "date_range/end")),
        "policy_p": lower(txt(pol, "p", 20)),
        "policy_sp": lower(txt(pol, "sp", 20)),
        "policy_np": lower(txt(pol, "np", 20)),
        "adkim": lower(txt(pol, "adkim", 5)),
        "aspf": lower(txt(pol, "aspf", 5)),
    }
    for key in ("org_name", "report_id", "domain"):
        if not report[key]:
            raise ValueError(f"report has no {key}")
    # Anyone can mail the groups. A forged report dated in the future would
    # stay inside every time window for good.
    if report["begin_at"] > datetime.datetime.now(tz=UTC) + datetime.timedelta(days=1):
        raise ValueError(f"report begins in the future ({report['begin_at']:%Y-%m-%d})")
    if not datetime.timedelta(0) <= report["end_at"] - report["begin_at"] <= MAX_RANGE:
        raise ValueError("report date_range is negative or longer than 31 days")

    records = []
    for rec in root.findall("record"):
        row = rec.find("row")
        ev = row.find("policy_evaluated") if row is not None else None
        ip = txt(row, "source_ip", 64)
        if ip is None:
            raise ValueError("record has no source_ip")
        addr = ipaddress.ip_address(ip)
        # Python accepts fe80::1%eth0, Postgres inet does not.
        if getattr(addr, "scope_id", None):
            raise ValueError(f"source_ip {ip} has a scope id")
        ip = str(addr)
        count = int(txt(row, "count", 12) or "0")
        if not 0 <= count <= MAX_COUNT:
            raise ValueError(f"record count {count} is out of range")
        auth = rec.find("auth_results")
        dkim = auth.findall("dkim") if auth is not None else []
        spf = auth.find("spf") if auth is not None else None
        records.append(
            {
                "source_ip": ip,
                "count": count,
                "disposition": lower(txt(ev, "disposition", 20)),
                "dkim_aligned": lower(txt(ev, "dkim", 20)),
                "spf_aligned": lower(txt(ev, "spf", 20)),
                "reasons": [lower(r.text.strip()) for r in ev.findall("reason/type") if r.text]
                if ev is not None
                else [],
                "header_from": lower(txt(rec, "identifiers/header_from")),
                "envelope_from": lower(txt(rec, "identifiers/envelope_from")),
                "dkim_domains": [lower(txt(d, "domain")) or "" for d in dkim],
                "dkim_results": [lower(txt(d, "result", 20)) or "" for d in dkim],
                "spf_domain": lower(txt(spf, "domain")),
                "spf_result": lower(txt(spf, "result", 20)),
            }
        )
    return report, records


# Second-level labels under which registries sell names (example.co.uk).
SLD = {"co", "com", "net", "org", "ac", "gov", "edu", "ne", "or"}


def base_domain(name):
    """mail-yw1-f169.google.com -> google.com, a.b.example.co.uk -> example.co.uk."""
    if not name:
        return None
    labels = name.rstrip(".").lower().split(".")
    if len(labels) < 2:
        return None
    if len(labels) >= 3 and len(labels[-1]) == 2 and labels[-2] in SLD:
        return ".".join(labels[-3:])
    return ".".join(labels[-2:])


# ── Analysis ────────────────────────────────────────────────────────────────


def readiness(policy, days, total, blocking_fail, unknown_fail, forwarded_fail=0):
    """Say whether a domain can move to p=reject. Returns (verdict, reason).

    forwarded_fail counts failing mail that looks forwarded (see
    DOMAIN_SUMMARY). No change on the sending side can fix real forwarding, so
    a small share does not block the move. The test is a guess: a service of
    yours with a broken DKIM signature and its own envelope domain also
    matches it. Above READY_MAX_FORWARDED the verdict is "review".

    blocking_fail counts failing mail from sources that also send mail that
    passes: forwarders, or a service where only some streams are signed.
    Rejecting that mail loses real mail. unknown_fail counts failing mail from
    sources that never pass. That is most likely spoofing, which p=reject is
    for, but it can also be a service of yours that was never set up. The
    verdict cannot tell the two apart, so it asks for a review when there is
    much of it.
    """
    if policy == "reject":
        return "at reject", "reports show p=reject"
    if days < READY_MIN_DAYS:
        return "wait", f"only {days} of the {READY_MIN_DAYS} days of reports needed"
    if total == 0:
        return "wait", "no mail in the window"
    # Forwarded mail leaves the base of the other rates, so a flood of it
    # cannot dilute a real failure.
    own = total - forwarded_fail
    rate = blocking_fail / own if own else 0.0
    if rate > READY_MAX_FAIL:
        return "not ready", f"{rate:.1%} of mail fails from senders that also pass"
    unknown = unknown_fail / own if own else 0.0
    if unknown > READY_MAX_FAIL:
        return "review", (
            f"{unknown:.1%} of mail fails from senders that never pass;"
            " ready if none of them are yours"
        )
    forwarded = forwarded_fail / total
    if forwarded > READY_MAX_FORWARDED:
        return "review", (
            f"{forwarded:.1%} of mail looks forwarded;"
            " ready if none of it is a service of yours with broken DKIM"
        )
    why = f"{rate:.2%} fails from senders that also pass, {unknown:.2%} from others"
    if forwarded_fail:
        why += f", {forwarded:.2%} forwarded"
    return "ready", why


# ── Database ────────────────────────────────────────────────────────────────


def connect():
    import psycopg

    # Autocommit, so each conn.transaction() block commits when it ends and a
    # crash later in the run loses nothing that was already stored.
    conn = psycopg.connect(os.environ["DMARC_DSN"], autocommit=True)
    # fetch, alert and digest can start at the same time. Concurrent GRANT or
    # CREATE on the same objects can fail, so one job at a time runs the DDL.
    with conn.transaction():
        conn.execute("SELECT pg_advisory_xact_lock(%s)", (SCHEMA_LOCK,))
        conn.execute(SCHEMA)
    return conn


def is_bad_mail(exc):
    """True when the mail itself is at fault, so a retry would fail the same way.

    Only these are recorded against the mail. Anything else (a lost database,
    a deadlock, a schema or code bug) fails the run, and the mail is tried
    again next time.
    """
    try:
        import psycopg

        data_errors = (psycopg.DataError, psycopg.IntegrityError)
    except ImportError:  # the build-time tests run without psycopg
        data_errors = ()
    return isinstance(exc, data_errors) or isinstance(
        exc,
        (
            ET.ParseError,
            ValueError,  # includes UnicodeError
            EOFError,
            zipfile.BadZipFile,
            zlib.error,
            gzip.BadGzipFile,
            NotImplementedError,  # zip compression method
            RuntimeError,  # encrypted zip member
        ),
    )


def store(conn, report, records):
    """Store one report. Returns False when it was already stored."""
    with conn.transaction():
        row = conn.execute(
            """INSERT INTO report (org_name, report_id, domain, begin_at, end_at,
                 policy_p, policy_sp, policy_np, adkim, aspf)
               VALUES (%(org_name)s, %(report_id)s, %(domain)s, %(begin_at)s, %(end_at)s,
                 %(policy_p)s, %(policy_sp)s, %(policy_np)s, %(adkim)s, %(aspf)s)
               ON CONFLICT (org_name, report_id) DO NOTHING
               RETURNING id""",
            report,
        ).fetchone()
        if row is None:
            return False
        with conn.cursor() as cur:
            cur.executemany(
                """INSERT INTO record (report, source_ip, count, disposition,
                     dkim_aligned, spf_aligned, reasons, header_from, envelope_from,
                     dkim_domains, dkim_results, spf_domain, spf_result)
                   VALUES (%(report)s, %(source_ip)s::inet, %(count)s, %(disposition)s,
                     %(dkim_aligned)s, %(spf_aligned)s, %(reasons)s, %(header_from)s,
                     %(envelope_from)s, %(dkim_domains)s, %(dkim_results)s,
                     %(spf_domain)s, %(spf_result)s)""",
                [dict(r, report=row[0]) for r in records],
            )
    return True


def store_documents(conn, docs, label):
    """Store each document. Returns (new reports, error text or None).

    A bad report is skipped and named in the error, so the other reports in
    the same mail are still stored and the "did not parse" panel shows it.
    """
    stored, errors = 0, []
    if not docs:
        errors.append("no report found in the mail")
    for xml in docs:
        try:
            report, records = parse_report(xml)
            if store(conn, report, records):
                stored += 1
        except Exception as exc:  # noqa: BLE001 - anyone can mail the groups
            if not is_bad_mail(exc):
                raise
            errors.append(f"{type(exc).__name__}: {exc}")
            print(f"{label}: skipped a report: {errors[-1]}", file=sys.stderr)
    return stored, ("; ".join(errors)[:500] or None)


def lookup_ptr(ip):
    """PTR name of ip, only when that name resolves back to ip.

    The owner of an IP sets its PTR. Without the forward check, a spoofer
    could name their server mail.google.com and hide among Google's mail.
    """
    try:
        name = socket.gethostbyaddr(ip)[0].lower()
        addrs = {a[4][0] for a in socket.getaddrinfo(name, None)}
    except (OSError, UnicodeError):
        return None
    return name if ipaddress.ip_address(ip) in {ipaddress.ip_address(a.split("%")[0]) for a in addrs} else None


def refresh_sources(conn):
    rows = conn.execute(
        """SELECT DISTINCT host(c.source_ip) FROM record c
           LEFT JOIN source s ON s.ip = c.source_ip
           WHERE s.ip IS NULL OR s.looked_up_at < now() - %s
              -- A failed lookup may be a DNS timeout. Try it again the next day.
              OR (s.ptr IS NULL AND s.looked_up_at < now() - interval '1 day')
           LIMIT %s""",
        (PTR_MAX_AGE, PTR_LIMIT),
    ).fetchall()
    ips = [r[0] for r in rows]
    if not ips:
        return
    with ThreadPoolExecutor(max_workers=16) as pool:
        ptrs = list(pool.map(lookup_ptr, ips))
    with conn.transaction(), conn.cursor() as cur:
        cur.executemany(
            """INSERT INTO source (ip, ptr, base, looked_up_at) VALUES (%s::inet, %s, %s, now())
               ON CONFLICT (ip) DO UPDATE
               SET ptr = excluded.ptr, base = excluded.base, looked_up_at = now()""",
            [(ip, ptr, base_domain(ptr)) for ip, ptr in zip(ips, ptrs)],
        )


# ── Commands ────────────────────────────────────────────────────────────────


def password():
    return os.environ[os.environ.get("DMARC_PASSWORD_VAR", "GF_SMTP_PASSWORD")]


def imap_quote(value):
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


MSGID = re.compile(rb"X-GM-MSGID (\d+)")
UID = re.compile(rb"UID (\d+)")


def cmd_fetch(conn):
    imap = imaplib.IMAP4_SSL("imap.gmail.com")
    imap.login(os.environ["DMARC_IMAP_USER"], password())
    folder = os.environ.get("DMARC_IMAP_FOLDER", "[Gmail]/All Mail")
    typ, _ = imap.select(imap_quote(folder), readonly=True)
    if typ != "OK":
        raise SystemExit(f"cannot open IMAP folder {folder}")
    typ, data = imap.uid("SEARCH", "X-GM-RAW", imap_quote(os.environ["DMARC_QUERY"]))
    if typ != "OK":
        # Fail the unit. An empty result here would look like "no new mail".
        raise SystemExit(f"IMAP search failed: {typ} {data!r}")
    uids = data[0].split() if data and data[0] else []

    # Map UID -> Gmail message id, which stays the same across folders and time.
    msgids = {}
    for i in range(0, len(uids), 500):
        typ, data = imap.uid("FETCH", b",".join(uids[i : i + 500]).decode(), "(X-GM-MSGID)")
        if typ != "OK":
            raise SystemExit(f"IMAP fetch of message ids failed: {typ} {data!r}")
        for item in data:
            line = item[0] if isinstance(item, tuple) else item
            m, u = MSGID.search(line or b""), UID.search(line or b"")
            if m and u:
                msgids[u.group(1)] = int(m.group(1))
    seen = {
        int(r[0])
        for r in conn.execute(
            "SELECT gm_msgid FROM message WHERE gm_msgid = ANY(%s)", (list(msgids.values()),)
        ).fetchall()
    }
    todo = [(u, g) for u, g in msgids.items() if g not in seen][:FETCH_LIMIT]

    stored, failed = 0, 0
    for uid, gm in todo:
        typ, data = imap.uid("FETCH", uid.decode(), "(BODY.PEEK[])")
        raw = next((d[1] for d in data if isinstance(d, tuple)), None) if typ == "OK" else None
        if raw is None:
            # An IMAP problem, not a bad mail: leave it unrecorded, so the
            # next run tries it again.
            print(f"message {gm}: IMAP fetch failed: {typ}", file=sys.stderr)
            failed += 1
            continue
        error, count = None, 0
        # Any error short of a lost database is recorded against the mail, so
        # one bad mail cannot block every later one. Parsing is deterministic,
        # so a retry would fail the same way.
        try:
            count, error = store_documents(conn, reports_in_message(raw), f"message {gm}")
        except Exception as exc:  # noqa: BLE001 - anyone can mail the groups
            if not is_bad_mail(exc):
                raise
            error = f"{type(exc).__name__}: {exc}"[:500]
            print(f"message {gm}: {error}", file=sys.stderr)
        stored += count
        with conn.transaction():
            conn.execute(
                "INSERT INTO message (gm_msgid, reports, error) VALUES (%s, %s, %s)"
                " ON CONFLICT DO NOTHING",
                (gm, count, error),
            )
    imap.logout()
    refresh_sources(conn)
    print(f"{len(uids)} matching messages, {len(todo)} new, {stored} new reports")
    if failed:
        raise SystemExit(f"{failed} messages could not be fetched; the next run tries them again")


def cmd_import(conn, paths):
    stored = 0
    for path in paths:
        with open(path, "rb") as fh:
            data = fh.read()
        try:
            docs = unpack(data) or reports_in_message(data)
        except Exception as exc:  # noqa: BLE001
            print(f"{path}: {type(exc).__name__}: {exc}", file=sys.stderr)
            continue
        stored += store_documents(conn, docs, path)[0]
    refresh_sources(conn)
    print(f"{len(paths)} files, {stored} new reports")


def table(headers, rows):
    rows = [[("" if v is None else str(v)) for v in r] for r in rows]
    widths = [max(len(h), *(len(r[i]) for r in rows)) if rows else len(h) for i, h in enumerate(headers)]
    fmt = "  ".join(f"{{:<{w}}}" for w in widths)
    return "\n".join([fmt.format(*headers), fmt.format(*("-" * w for w in widths))] + [fmt.format(*r) for r in rows])


DOMAIN_SUMMARY = """
WITH win AS (
  SELECT *,
         -- Failing mail that a forwarder or a list passed on. The receiver
         -- says so in a reason, or a forwarder changed the envelope sender to
         -- another organization's and broke the domain's own DKIM signature.
         -- p=reject cannot fix this mail, and Gmail and Outlook often let it
         -- through on ARC, so it does not block the move.
         coalesce(dmarc_pass IS NOT TRUE AND (
           reasons && ARRAY['forwarded', 'mailing_list', 'trusted_forwarder']
           OR (spf_domain IS NOT NULL
               AND NOT (spf_domain = domain OR right(spf_domain, length(domain) + 1) = '.' || domain
                        OR right(domain, length(spf_domain) + 1) = '.' || spf_domain)
               AND EXISTS (
                 SELECT 1 FROM unnest(dkim_domains, dkim_results) AS s(d, res)
                 WHERE res = 'fail'
                   AND (d = domain OR right(d, length(domain) + 1) = '.' || domain
                        OR right(domain, length(d) + 1) = '.' || d)))
         ), false) AS forwarded
  FROM record_full WHERE begin_at >= now() - make_interval(days => %(days)s)
),
-- A source "also passes" when the same source name sent passing mail for
-- the same domain in the window.
passers AS (SELECT DISTINCT domain, source_name FROM win WHERE dmarc_pass),
-- The policy most reports in the window show. Not the newest report: anyone
-- can mail the groups, and one forged report must not set the verdict.
pol AS (
  SELECT domain, mode() WITHIN GROUP (ORDER BY policy_p) AS policy_p
  FROM report WHERE begin_at >= now() - make_interval(days => %(days)s)
  GROUP BY domain
)
SELECT w.domain,
       coalesce(l.policy_p, mode() WITHIN GROUP (ORDER BY w.policy_p)) AS policy,
       count(DISTINCT w.begin_at::date) AS days,
       sum(w.count) AS total,
       sum(w.count) FILTER (WHERE w.dmarc_pass) AS pass,
       sum(w.count) FILTER (WHERE w.dmarc_pass IS NOT TRUE AND NOT w.forwarded AND p.source_name IS NOT NULL) AS blocking,
       sum(w.count) FILTER (WHERE w.dmarc_pass IS NOT TRUE AND NOT w.forwarded AND p.source_name IS NULL) AS unknown,
       sum(w.count) FILTER (WHERE w.forwarded) AS forwarded
FROM win w
LEFT JOIN passers p ON p.domain = w.domain AND p.source_name = w.source_name
LEFT JOIN pol l ON l.domain = w.domain
GROUP BY w.domain, l.policy_p
ORDER BY total DESC
"""

FAILING_SOURCES = """
SELECT domain, source_name, sum(count) AS messages,
       string_agg(DISTINCT host(source_ip), ' ') FILTER (WHERE ptr IS NULL) AS ips,
       string_agg(DISTINCT coalesce(spf_result, '-') || '/'
         || coalesce(nullif(array_to_string(dkim_results, ','), ''), '-'), ' ') AS spf_dkim
FROM record_full
WHERE begin_at >= now() - make_interval(days => %(days)s) AND dmarc_pass IS NOT TRUE
GROUP BY domain, source_name
ORDER BY messages DESC
LIMIT 15
"""


def cmd_digest(conn, dry_run):
    days = 7
    week = conn.execute(DOMAIN_SUMMARY, {"days": days}).fetchall()
    ready = {r[0]: r for r in conn.execute(DOMAIN_SUMMARY, {"days": READY_WINDOW_DAYS}).fetchall()}
    fails = conn.execute(FAILING_SOURCES, {"days": days}).fetchall()
    last = conn.execute("SELECT max(fetched_at) FROM message").fetchone()[0]

    rows = []
    for domain, policy, _, total, passed, _, _, _ in week:
        r = ready.get(domain)
        verdict, why = readiness(r[1], r[2], r[3], r[5] or 0, r[6] or 0, r[7] or 0) if r else ("wait", "no data")
        pct = f"{(passed or 0) / total:.1%}" if total else "-"
        rows.append((domain, policy, total, pct, f"{verdict}: {why}"))

    text = [f"DMARC digest, last {days} days", ""]
    text.append(table(["domain", "policy", "messages", "pass", f"p=reject check ({READY_WINDOW_DAYS} days)"], rows))
    text += ["", "Sources that fail DMARC (not aligned by SPF or DKIM):", ""]
    text.append(table(["domain", "source", "messages", "spf/dkim", "ips (no PTR)"], [(a, b, c, e, d) for a, b, c, d, e in fails]) if fails else "None.")
    text += [
        "",
        "A failing source that also sends passing mail is usually a forwarder or a",
        "service with part of its mail unsigned. A source that never passes is",
        "usually spoofing, unless it is a service you use that is not set up yet.",
        "",
        f"Last mailbox fetch: {last:%Y-%m-%d %H:%M %Z}" if last else "The mailbox has not been fetched yet.",
    ]
    body = "\n".join(text)
    if not week:
        body = "No DMARC reports arrived in the last 7 days. Check dmarc-fetch.service.\n\n" + body
    send(f"[dmarc-digest] {datetime.date.today():%Y-%m-%d}", body, dry_run)


NEW_FAILURES = """
WITH fresh AS (
  SELECT * FROM record_full
  -- The overlap catches a report that fetch committed after the last alert
  -- run read the table. The alerted table stops a second mail for it.
  WHERE received_at > %(since)s - interval '1 hour'
    -- Only recent report periods. Old reports from an import never alert.
    AND begin_at >= %(since)s - make_interval(days => %(recent)s)
    AND dmarc_pass IS NOT TRUE
),
firsts AS (
  SELECT domain, source_name, min(begin_at) AS first FROM fresh GROUP BY domain, source_name
)
SELECT f.domain, f.source_name, sum(f.count) AS messages,
       string_agg(DISTINCT host(f.source_ip), ' ') AS ips,
       string_agg(DISTINCT f.org_name, ', ') AS reporters
FROM fresh f
JOIN firsts x ON x.domain = f.domain AND x.source_name = f.source_name
WHERE NOT EXISTS (
  SELECT 1 FROM record_full o
  WHERE o.domain = f.domain AND o.source_name = f.source_name
    AND o.begin_at < x.first
    AND o.begin_at >= x.first - make_interval(days => %(lookback)s)
)
AND NOT EXISTS (
  SELECT 1 FROM alerted a
  WHERE a.domain = f.domain AND a.source_name = f.source_name
    AND a.alerted_at >= now() - make_interval(days => %(lookback)s)
)
GROUP BY f.domain, f.source_name
HAVING sum(f.count) >= %(min)s
ORDER BY messages DESC
"""


def cmd_alert(conn, dry_run):
    # The database clock, so it matches received_at.
    now = conn.execute("SELECT now()").fetchone()[0]
    row = conn.execute("SELECT value FROM state WHERE key = 'alert'").fetchone()
    if row is None:
        # The first run only sets the baseline. Every source is new to an
        # empty history, and a backfill would otherwise mail all of them.
        print("first run: alert baseline set, no mail")
        if not dry_run:
            set_state(conn, "alert", now)
        return
    since = row[0]
    rows = conn.execute(
        NEW_FAILURES,
        {
            "since": since,
            "recent": ALERT_RECENT_DAYS,
            "lookback": ALERT_LOOKBACK_DAYS,
            "min": ALERT_MIN_MESSAGES,
        },
    ).fetchall()
    if rows:
        body = "\n".join(
            [
                f"These sources failed DMARC in reports received since {since:%Y-%m-%d %H:%M %Z},",
                f"and sent no mail for the domain in the {ALERT_LOOKBACK_DAYS} days before.",
                "",
                table(["domain", "source", "messages", "ips", "reported by"], rows),
                "",
                "If a source is a service you use, set up SPF or DKIM for it.",
                "If it is not yours, it is spoofing and the DMARC policy handles it.",
            ]
        )
        send(f"[dmarc-alert] {len(rows)} new failing source(s)", body, dry_run)
    else:
        print("no new failing sources")
    if not dry_run:
        with conn.transaction(), conn.cursor() as cur:
            cur.executemany(
                "INSERT INTO alerted (domain, source_name) VALUES (%s, %s)"
                " ON CONFLICT (domain, source_name) DO UPDATE SET alerted_at = now()",
                [(r[0], r[1]) for r in rows],
            )
        set_state(conn, "alert", now)


def set_state(conn, key, value):
    with conn.transaction():
        conn.execute(
            "INSERT INTO state (key, value) VALUES (%s, %s)"
            " ON CONFLICT (key) DO UPDATE SET value = excluded.value",
            (key, value),
        )


def send(subject, body, dry_run):
    if dry_run:
        print(f"Subject: {subject}\n\n{body}")
        return
    user = os.environ["DMARC_IMAP_USER"]
    msg = EmailMessage()
    msg["Subject"] = subject
    msg["From"] = user
    msg["To"] = os.environ["DMARC_MAIL_TO"]
    msg.set_content(body)
    msg.add_alternative(f"<pre style=\"font-family:monospace\">{html.escape(body)}</pre>", subtype="html")
    host, _, port = os.environ.get("DMARC_SMTP_HOST", "smtp.gmail.com:587").partition(":")
    with smtplib.SMTP(host, int(port or 587), timeout=60) as smtp:
        smtp.starttls()
        smtp.login(user, password())
        smtp.send_message(msg)
    print(f"sent {subject!r}")


def main(argv):
    if not argv or argv[0] not in {"fetch", "import", "digest", "alert"}:
        raise SystemExit(__doc__)
    cmd, args = argv[0], argv[1:]
    dry_run = "--dry-run" in args
    with connect() as conn:
        if cmd == "fetch":
            cmd_fetch(conn)
        elif cmd == "import":
            cmd_import(conn, args)
        elif cmd == "digest":
            cmd_digest(conn, dry_run)
        else:
            cmd_alert(conn, dry_run)


if __name__ == "__main__":
    main(sys.argv[1:])

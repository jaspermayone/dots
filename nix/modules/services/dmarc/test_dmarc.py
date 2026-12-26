"""Tests for dmarc.py. Run: python3 -m unittest discover nix/modules/services/dmarc"""

import datetime
import gzip
import io
import unittest
import zipfile
from email.message import EmailMessage

import dmarc

UTC = datetime.timezone.utc

# The shape Google sends, trimmed to two records.
GOOGLE = b"""<?xml version="1.0" encoding="UTF-8" ?>
<feedback>
  <report_metadata>
    <org_name>google.com</org_name>
    <email>noreply-dmarc-support@google.com</email>
    <report_id>1234567890123456789</report_id>
    <date_range><begin>1764460800</begin><end>1764547199</end></date_range>
  </report_metadata>
  <policy_published>
    <domain>JasperMayone.com</domain>
    <adkim>s</adkim><aspf>s</aspf><p>quarantine</p><sp>quarantine</sp><pct>100</pct><np>reject</np>
  </policy_published>
  <record>
    <row>
      <source_ip>209.85.220.41</source_ip>
      <count>3</count>
      <policy_evaluated><disposition>none</disposition><dkim>pass</dkim><spf>pass</spf></policy_evaluated>
    </row>
    <identifiers><header_from>jaspermayone.com</header_from></identifiers>
    <auth_results>
      <dkim><domain>jaspermayone.com</domain><result>pass</result><selector>google</selector></dkim>
      <spf><domain>jaspermayone.com</domain><result>pass</result></spf>
    </auth_results>
  </record>
  <record>
    <row>
      <source_ip>2001:db8::1</source_ip>
      <count>1</count>
      <policy_evaluated>
        <disposition>quarantine</disposition><dkim>fail</dkim><spf>fail</spf>
        <reason><type>forwarded</type></reason>
      </policy_evaluated>
    </row>
    <identifiers><header_from>jaspermayone.com</header_from></identifiers>
    <auth_results><spf><domain>example.net</domain><result>softfail</result></spf></auth_results>
  </record>
</feedback>
"""

# DMARCbis reports carry a namespace and envelope_from.
BIS = b"""<?xml version="1.0"?>
<feedback xmlns="urn:ietf:params:xml:ns:dmarc-2.0">
  <report_metadata><org_name>Example Org</org_name><report_id>r-1</report_id>
    <date_range><begin>1764460800</begin><end>1764547199</end></date_range></report_metadata>
  <policy_published><domain>hogwarts.dev</domain><p>reject</p></policy_published>
  <record>
    <row><source_ip>192.0.2.7</source_ip><count>5</count>
      <policy_evaluated><disposition>reject</disposition><dkim>fail</dkim><spf>fail</spf></policy_evaluated></row>
    <identifiers><envelope_from>spoof.example</envelope_from><header_from>hogwarts.dev</header_from></identifiers>
    <auth_results/>
  </record>
</feedback>
"""


class ParseTest(unittest.TestCase):
    def test_google_report(self):
        report, records = dmarc.parse_report(GOOGLE)
        self.assertEqual(report["org_name"], "google.com")
        self.assertEqual(report["domain"], "jaspermayone.com")
        self.assertEqual(report["policy_p"], "quarantine")
        self.assertEqual(report["policy_np"], "reject")
        self.assertEqual(report["begin_at"], datetime.datetime(2025, 11, 30, tzinfo=UTC))
        self.assertEqual(len(records), 2)
        first, second = records
        self.assertEqual(first["source_ip"], "209.85.220.41")
        self.assertEqual(first["count"], 3)
        self.assertEqual(first["dkim_domains"], ["jaspermayone.com"])
        self.assertEqual(first["dkim_results"], ["pass"])
        self.assertEqual(second["source_ip"], "2001:db8::1")
        self.assertEqual(second["reasons"], ["forwarded"])
        self.assertEqual(second["dkim_domains"], [])
        self.assertEqual(second["spf_result"], "softfail")

    def test_namespaced_report(self):
        report, records = dmarc.parse_report(BIS)
        self.assertEqual(report["domain"], "hogwarts.dev")
        self.assertEqual(records[0]["envelope_from"], "spoof.example")
        self.assertIsNone(records[0]["spf_result"])

    def test_refuses_dtd(self):
        evil = b'<?xml version="1.0"?><!DOCTYPE x [<!ENTITY a "aaaa">]><feedback/>'
        with self.assertRaises(ValueError):
            dmarc.parse_report(evil)

    def test_refuses_bad_ip(self):
        with self.assertRaises(ValueError):
            dmarc.parse_report(GOOGLE.replace(b"209.85.220.41", b"not-an-ip"))

    def test_refuses_out_of_range_values(self):
        cases = [
            GOOGLE.replace(b"<begin>1764460800</begin>", b"<begin>100000000000000000000</begin>"),
            GOOGLE.replace(b"<count>3</count>", b"<count>99999999999</count>"),
            GOOGLE.replace(b"<count>3</count>", b"<count>-1</count>"),
            GOOGLE.replace(b"2001:db8::1", b"fe80::1%eth0"),
        ]
        for xml in cases:
            with self.assertRaises(ValueError):
                dmarc.parse_report(xml)

    def test_refuses_bad_date_ranges(self):
        future = GOOGLE.replace(b"<begin>1764460800</begin><end>1764547199</end>",
                                b"<begin>253402214400</begin><end>253402300799</end>")
        backwards = GOOGLE.replace(b"<end>1764547199</end>", b"<end>1764374400</end>")
        too_long = GOOGLE.replace(b"<end>1764547199</end>", b"<end>1767225600</end>")
        for xml in (future, backwards, too_long):
            with self.assertRaises(ValueError):
                dmarc.parse_report(xml)

    def test_refuses_missing_report_id(self):
        with self.assertRaises(ValueError):
            dmarc.parse_report(GOOGLE.replace(b"<report_id>1234567890123456789</report_id>", b""))


class UnpackTest(unittest.TestCase):
    def test_plain_gzip_zip(self):
        self.assertEqual(dmarc.unpack(GOOGLE), [GOOGLE])
        self.assertEqual(dmarc.unpack(gzip.compress(GOOGLE)), [GOOGLE])
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as zf:
            zf.writestr("google.com!jaspermayone.com!1!2.xml", GOOGLE)
        self.assertEqual(dmarc.unpack(buf.getvalue()), [GOOGLE])

    def test_not_a_report(self):
        self.assertEqual(dmarc.unpack(b"%PDF-1.7"), [])

    def test_size_cap(self):
        old = dmarc.MAX_XML
        dmarc.MAX_XML = 100
        try:
            with self.assertRaises(ValueError):
                dmarc.unpack(gzip.compress(GOOGLE))
        finally:
            dmarc.MAX_XML = old

    def test_corrupt_gzip_is_a_bad_mail(self):
        bad = gzip.compress(GOOGLE)
        bad = bad[:20] + b"\x00" * 20 + bad[40:]
        with self.assertRaises(Exception) as ctx:
            dmarc.unpack(bad)
        self.assertTrue(dmarc.is_bad_mail(ctx.exception), repr(ctx.exception))

    def test_inflate_budget_counts_junk(self):
        # Archives that hold no XML at all still spend the budget.
        junk = gzip.compress(b"\0" * 4096)
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as zf:
            for i in range(10):
                zf.writestr(f"{i}.gz", junk)
        with self.assertRaises(ValueError):
            dmarc.unpack(buf.getvalue(), budget=dmarc.Budget(20000))
        self.assertEqual(dmarc.unpack(buf.getvalue(), budget=dmarc.Budget(10**6)), [])

    def test_nesting_limit(self):
        data = GOOGLE
        for _ in range(dmarc.MAX_DEPTH + 1):
            data = gzip.compress(data)
        with self.assertRaises(ValueError):
            dmarc.unpack(data)
        data = GOOGLE
        for _ in range(dmarc.MAX_DEPTH):
            data = gzip.compress(data)
        self.assertEqual(dmarc.unpack(data), [GOOGLE])

    def test_member_and_total_limits(self):
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as zf:
            for i in range(dmarc.MAX_MEMBERS + 1):
                zf.writestr(f"{i}.xml", GOOGLE)
        with self.assertRaises(ValueError):
            dmarc.unpack(buf.getvalue())
        old = dmarc.MAX_TOTAL
        dmarc.MAX_TOTAL = len(GOOGLE) * 2
        try:
            buf = io.BytesIO()
            with zipfile.ZipFile(buf, "w") as zf:
                for i in range(3):
                    zf.writestr(f"{i}.xml", GOOGLE)
            with self.assertRaises(ValueError):
                dmarc.unpack(buf.getvalue())
        finally:
            dmarc.MAX_TOTAL = old

    def test_message_with_attachment(self):
        msg = EmailMessage()
        msg["Subject"] = "Report domain: jaspermayone.com Submitter: google.com"
        msg.set_content("This is an aggregate report from google.com.")
        msg.add_attachment(
            gzip.compress(GOOGLE), maintype="application", subtype="gzip", filename="r.xml.gz"
        )
        self.assertEqual(dmarc.reports_in_message(msg.as_bytes()), [GOOGLE])


class FakeConn:
    """Stands in for psycopg in store_documents: store() raises `error`."""

    def __init__(self, error):
        self.error = error

    def transaction(self):
        raise self.error


class StoreTest(unittest.TestCase):
    def test_bad_report_is_recorded_and_others_kept(self):
        stored, error = dmarc.store_documents(FakeConn(AssertionError()), [b"<?xml version='1.0'?><x/>"], "t")
        self.assertEqual(stored, 0)
        self.assertIn("root element is x", error)

    def test_no_report_found(self):
        self.assertEqual(dmarc.store_documents(FakeConn(AssertionError()), [], "t"), (0, "no report found in the mail"))

    def test_other_errors_fail_the_run(self):
        # A database or code fault must not mark the mail as done.
        with self.assertRaises(KeyError):
            dmarc.store_documents(FakeConn(KeyError("x")), [GOOGLE], "t")


class AnalysisTest(unittest.TestCase):
    def test_base_domain(self):
        self.assertEqual(dmarc.base_domain("mail-yw1-f169.google.com"), "google.com")
        self.assertEqual(dmarc.base_domain("a.b.example.co.uk."), "example.co.uk")
        self.assertEqual(dmarc.base_domain("localhost"), None)
        self.assertEqual(dmarc.base_domain(None), None)

    def test_readiness(self):
        r = dmarc.readiness
        self.assertEqual(r("reject", 30, 100, 50, 0)[0], "at reject")
        self.assertEqual(r("quarantine", 5, 100, 0, 0)[0], "wait")
        self.assertEqual(r("quarantine", 20, 1000, 10, 0)[0], "not ready")
        self.assertEqual(r("quarantine", 20, 1000, 2, 0)[0], "ready")
        self.assertEqual(r("none", 20, 0, 0, 0)[0], "wait")
        # A service that never aligns must not read as ready.
        self.assertEqual(r("quarantine", 20, 1000, 0, 200)[0], "review")
        self.assertEqual(r("quarantine", 20, 1000, 0, 4)[0], "ready")
        # Forwarded mail does not block the move, and the reason shows it.
        verdict, why = r("quarantine", 20, 1000, 2, 0, 15)
        self.assertEqual(verdict, "ready")
        self.assertIn("1.50% forwarded", why)
        self.assertNotIn("forwarded", r("quarantine", 20, 1000, 2, 0)[1])
        # A large forwarded share can hide a broken service of yours.
        self.assertEqual(r("quarantine", 20, 1000, 0, 0, 600)[0], "review")
        # Forwarded mail does not dilute the other rates: 5 of 985 is over 0.5%, 5 of 1000 is not.
        self.assertEqual(r("quarantine", 20, 1000, 5, 0, 15)[0], "not ready")

    def test_table(self):
        out = dmarc.table(["a", "bb"], [("x", None), ("long", 3)])
        self.assertEqual(out.splitlines()[0].rstrip(), "a     bb")
        self.assertIn("long  3", out)


if __name__ == "__main__":
    unittest.main()

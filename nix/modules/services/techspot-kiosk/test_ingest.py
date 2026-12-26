"""Tests for ingest.py. Run: python3 -m unittest discover nix/modules/services/techspot-kiosk"""

import datetime
import unittest

import ingest

VISIT = {
    "@odata.etag": 'W/"43119173"',
    "srv_kioskvisitid": "bfa9b6c3-a8b6-f111-aaac-7ced8d6fcae4",
    "createdon": "2026-09-22T17:12:28Z",
    "srv_ticketnumber": "INC0280607",
    "srv_category": "b4be9777-0a7d-45bd-b9a4-6ab9eb25e4c8",
    "srv_ticketcreated": True,
    "srv_queuejoined": False,
}
FEEDBACK = {
    "srv_kioskfeedbackid": "f03165cd-a8b6-f111-aaac-7ced8d6fcae4",
    "createdon": "2026-09-22T17:12:42Z",
    "srv_rating": 3,
    "srv_hadproblem": False,
    "srv_ticketnumber": "INC0280607",
}
UTC = datetime.timezone.utc


class ParseTest(unittest.TestCase):
    def test_visit_row_from_dataverse(self):
        self.assertEqual(
            ingest.parse_visit(VISIT),
            (
                "bfa9b6c3-a8b6-f111-aaac-7ced8d6fcae4",
                datetime.datetime(2026, 9, 22, 17, 12, 28, tzinfo=UTC),
                "INC0280607",
                "b4be9777-0a7d-45bd-b9a4-6ab9eb25e4c8",
                True,
                False,
                None,
            ),
        )

    def test_visit_row_with_app_version(self):
        self.assertEqual(ingest.parse_visit({**VISIT, "srv_appversion": "3.4.2"})[-1], "3.4.2")
        self.assertIsNone(ingest.parse_visit({**VISIT, "srv_appversion": ""})[-1])

    def test_visit_with_empty_columns(self):
        row = {"srv_kioskvisitid": VISIT["srv_kioskvisitid"], "createdon": VISIT["createdon"]}
        self.assertEqual(ingest.parse_visit(row)[2:], (None, None, None, None, None))

    def test_feedback_row_from_dataverse(self):
        self.assertEqual(ingest.parse_feedback(FEEDBACK)[2:], (3, False, "INC0280607"))

    def test_bad_rows_are_refused(self):
        for bad in (
            {**VISIT, "srv_kioskvisitid": "not-a-guid"},
            {**VISIT, "createdon": None},
            {**VISIT, "createdon": "2026-09-22T17:12:28"},
            {**VISIT, "srv_queuejoined": "yes"},
        ):
            with self.assertRaises(ValueError):
                ingest.parse_visit(bad)
        for rating in (9, "5", True):
            with self.assertRaises(ValueError):
                ingest.parse_feedback({**FEEDBACK, "srv_rating": rating})

    def test_payload_refuses_a_row_without_its_id(self):
        with self.assertRaises(ValueError):
            ingest.parse_payload({"visits": [{"createdon": VISIT["createdon"]}]})

    def test_payload_refuses_a_non_list(self):
        with self.assertRaises(ValueError):
            ingest.parse_payload({"visits": {"a": 1}})

    def test_payload_parts_are_optional(self):
        self.assertEqual(ingest.parse_payload({}), ([], [], []))
        self.assertEqual(ingest.parse_payload({"visits": None}), ([], [], []))

    def test_categories_skip_rows_without_a_tempo_service(self):
        _, _, categories = ingest.parse_payload(
            {
                "categories": [
                    {"id": 940, "description": "Hardware Assistance", "tempo_id": "abc"},
                    {"id": 944, "description": "Other", "tempo_id": ""},
                    {"id": True, "description": "Odd id", "tempo_id": "def"},
                ]
            }
        )
        self.assertEqual(categories, [("abc", 940, "Hardware Assistance"), ("def", None, "Odd id")])


class SinceTest(unittest.TestCase):
    def test_empty_table_asks_for_everything(self):
        self.assertEqual(ingest.since(None), "2000-01-01T00:00:00Z")

    def test_overlaps_the_newest_row_by_an_hour(self):
        newest = datetime.datetime(2026, 9, 22, 13, 12, 28, tzinfo=datetime.timezone(datetime.timedelta(hours=-4)))
        self.assertEqual(ingest.since(newest), "2026-09-22T16:12:28Z")


class AuthTest(unittest.TestCase):
    def test_bearer_token(self):
        token = "x" * 40
        self.assertTrue(ingest.authorized("Bearer " + token, token))
        self.assertFalse(ingest.authorized("Bearer " + token + "y", token))
        self.assertFalse(ingest.authorized(token, token))
        self.assertFalse(ingest.authorized(None, token))
        self.assertFalse(ingest.authorized("Bearer ", ""))


if __name__ == "__main__":
    unittest.main()

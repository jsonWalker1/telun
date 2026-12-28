import unittest
from check_sarif import blocking_findings


def report(score=None, level="warning", results=True):
    properties = {} if score is None else {"security-severity": score}
    return {"runs": [{"tool": {"driver": {"rules": [
        {"id": "test/rule", "properties": properties, "defaultConfiguration": {"level": level}}
    ]}}, "results": [{"ruleId": "test/rule"}] if results else []}]}


class SecurityGateTests(unittest.TestCase):
    def test_clean_report_and_low_severity_pass(self):
        self.assertEqual(blocking_findings(report("9.8", results=False)), [])
        self.assertEqual(blocking_findings(report("6.9")), [])

    def test_high_critical_and_quality_errors_block(self):
        for score in ("7.0", "8.2", "10"):
            self.assertEqual(blocking_findings(report(score)), ["test/rule"])
        self.assertEqual(blocking_findings(report(level="error")), ["test/rule"])

    def test_rule_index_and_result_level(self):
        data = report("8")
        data["runs"][0]["results"] = [{"ruleIndex": 0}]
        self.assertEqual(blocking_findings(data), ["test/rule"])
        data = report()
        data["runs"][0]["results"][0]["level"] = "error"
        self.assertEqual(blocking_findings(data), ["test/rule"])

    def test_incomplete_or_failed_analysis_does_not_pass(self):
        for data in ({}, {"runs": []}, report("NaN"), report("11")):
            with self.assertRaises(ValueError):
                blocking_findings(data)
        data = report(results=False)
        data["runs"][0]["invocations"] = [{"executionSuccessful": False}]
        with self.assertRaises(ValueError):
            blocking_findings(data)

    def test_codeql_query_pack_extension_severity_is_enforced(self):
        data = report("8.2")
        tool = data["runs"][0]["tool"]
        tool["extensions"] = [{"name": "codeql/java-queries", "rules": tool["driver"].pop("rules")}]
        # Severity is not dependent on the optional result-level field.
        self.assertEqual(blocking_findings(data), ["test/rule"])
        data["runs"][0]["results"] = [{"rule": {"index": 0, "toolComponent": {"index": 0}}}]
        self.assertEqual(blocking_findings(data), ["test/rule"])


import json
import tempfile
from pathlib import Path
import check_sarif

ENTRY = {"language": "java", "ruleId": "test/rule", "path": "a/B.kt", "code": "store(id)",
         "reason": "The value is a public device id and never a key, token or other secret."}


def located(path="a/B.kt", line=2):
    data = report("8")
    data["runs"][0]["results"][0]["locations"] = [{"physicalLocation": {"artifactLocation": {"uri": path}, "region": {"startLine": line}}}]
    return data


class AcceptedFindingsTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        (self.root / "a").mkdir()
        (self.root / "a/B.kt").write_text("x\n    store(id)\ny\n")
        (self.root / "sarif").mkdir()
        self.accepted = self.root / "accepted.json"

    def run_gate(self, data, entries, name="java.sarif"):
        for old in (self.root / "sarif").glob("*.sarif"):
            old.unlink()
        (self.root / "sarif" / name).write_text(json.dumps(data))
        self.accepted.write_text(json.dumps(entries))
        return check_sarif.main(str(self.root / "sarif"), str(self.accepted), str(self.root))

    def test_accepted_finding_passes_and_survives_a_line_shift(self):
        self.assertEqual(self.run_gate(located(), [ENTRY]), 0)
        (self.root / "a/B.kt").write_text("x\nz\nz\n    store(id)\n")
        self.assertEqual(self.run_gate(located(line=4), [ENTRY]), 0)

    def test_other_file_other_code_and_extra_occurrence_block(self):
        self.assertEqual(self.run_gate(located("a/C.kt"), [ENTRY]), 1)
        (self.root / "a/B.kt").write_text("x\n    store(secret)\n")
        self.assertEqual(self.run_gate(located(), [ENTRY]), 1)
        (self.root / "a/B.kt").write_text("x\n    store(id)\n")
        data = located()
        data["runs"][0]["results"] *= 2
        self.assertEqual(self.run_gate(data, [ENTRY]), 1)
        self.assertEqual(self.run_gate(data, [dict(ENTRY, count=2)]), 0)

    def test_unaccepted_language_and_missing_location_block(self):
        self.assertEqual(self.run_gate(located(), [ENTRY], name="swift.sarif"), 1)
        self.assertEqual(self.run_gate(report("8"), [ENTRY]), 1)

    def test_stale_entry_fails_but_only_for_its_own_report(self):
        self.assertEqual(self.run_gate(report("8", results=False), [ENTRY]), 1)
        self.assertEqual(self.run_gate(report("8", results=False), [ENTRY], name="swift.sarif"), 0)

    def test_invalid_accepted_file_is_an_input_error(self):
        for bad in (dict(ENTRY, reason="fine"), dict(ENTRY, path="../x"), dict(ENTRY, path="a/*.kt"), dict(ENTRY, path="/a/B.kt"),
                    dict(ENTRY, extra=1), dict(ENTRY, count=0), {k: v for k, v in ENTRY.items() if k != "code"}):
            self.assertEqual(self.run_gate(located(), [bad]), 2)
        self.assertEqual(self.run_gate(located(), [ENTRY, ENTRY]), 2)
        self.assertEqual(self.run_gate(located(), {}), 2)
        self.accepted.write_text("{")
        self.assertEqual(check_sarif.main(str(self.root / "sarif"), str(self.accepted), str(self.root)), 2)

    def test_file_uri_is_normalised_and_failed_analysis_still_errors(self):
        self.assertEqual(self.run_gate(located("file://a/B.kt"), [ENTRY]), 0)
        data = located()
        data["runs"][0]["invocations"] = [{"executionSuccessful": False}]
        self.assertEqual(self.run_gate(data, [ENTRY]), 2)

    def test_committed_file_is_valid(self):
        self.assertTrue(check_sarif.load_accepted(Path(__file__).parent / "codeql-accepted.json"))

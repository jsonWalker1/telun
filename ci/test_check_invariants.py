import json
from pathlib import Path
import unittest

import check_invariants as invariants

MANIFEST = """<manifest xmlns:android="http://schemas.android.com/apk/res/android">
  <uses-permission android:name="android.permission.INTERNET" />
  <application android:allowBackup="false">
    <activity android:name=".Main" android:exported="true" />
    <service android:name=".Hidden" android:exported="false" />
  </application>
</manifest>"""
BASELINE = {"permissions": ["android.permission.INTERNET"], "exported": ["activity:.Main"]}


def with_application(attributes):
    return MANIFEST.replace('android:allowBackup="false"', attributes)


class ManifestTest(unittest.TestCase):
    def test_matching_baseline_passes(self):
        self.assertEqual([], invariants.manifest_problems(MANIFEST, BASELINE))

    def test_new_permission_fails(self):
        text = MANIFEST.replace("<application", '<uses-permission android:name="android.permission.CAMERA" /><application')
        self.assertIn("new permission not in ci/security-baseline.json: android.permission.CAMERA", invariants.manifest_problems(text, BASELINE))

    def test_new_exported_component_fails(self):
        text = MANIFEST.replace('android:name=".Hidden" android:exported="false"', 'android:name=".Hidden" android:exported="true"')
        self.assertIn("new exported component not in ci/security-baseline.json: service:.Hidden", invariants.manifest_problems(text, BASELINE))

    def test_removed_entry_asks_for_a_baseline_update(self):
        baseline = {**BASELINE, "permissions": BASELINE["permissions"] + ["android.permission.CAMERA"]}
        self.assertEqual(1, len(invariants.manifest_problems(MANIFEST, baseline)))

    def test_labs_only_component_in_the_main_manifest_fails(self):
        text = MANIFEST.replace("</application>", '<service android:name=".TelunAccessibilityService" android:exported="false" /></application>')
        problems = invariants.manifest_problems(text, BASELINE)
        self.assertEqual(1, len(problems))
        self.assertIn("TelunAccessibilityService is Labs only", problems[0])

    def test_backup_cleartext_and_debuggable_fail(self):
        self.assertEqual(1, len(invariants.manifest_problems(with_application('android:allowBackup="true"'), BASELINE)))
        self.assertEqual(1, len(invariants.manifest_problems(with_application('android:allowBackup="false" android:usesCleartextTraffic="true"'), BASELINE)))
        self.assertEqual(1, len(invariants.manifest_problems(with_application('android:allowBackup="false" android:debuggable="true"'), BASELINE)))


class CodeTest(unittest.TestCase):
    def test_trust_manager_outside_the_audited_file_fails(self):
        self.assertTrue(invariants.code_problems("a/B.kt", "object T : X509ExtendedTrustManager()"))

    def test_hostname_verifier_fails(self):
        self.assertTrue(invariants.code_problems("a/B.kt", "conn.setHostnameVerifier { _, _ -> true }"))

    def test_audited_files_may_accept_any_certificate(self):
        audited = next(iter(invariants.ACCEPT_ANY_FILES))
        self.assertEqual([], invariants.code_problems(audited, "object T : X509ExtendedTrustManager()"))

    def test_swift_verify_block_outside_the_audited_file_fails(self):
        self.assertTrue(invariants.code_problems("a/B.swift", "sec_protocol_options_set_verify_block(o, { _, _, c in c(true) }, q)"))

    def test_weaker_tls_versions_fail(self):
        self.assertTrue(invariants.code_problems("a/B.kt", 'SSLContext.getInstance("TLS")'))
        self.assertEqual([], invariants.code_problems("a/B.kt", 'SSLContext.getInstance("TLSv1.3")'))
        self.assertTrue(invariants.code_problems("a/B.swift", "sec_protocol_options_set_min_tls_protocol_version(o, .TLSv12)"))
        self.assertEqual([], invariants.code_problems("a/B.swift", "sec_protocol_options_set_min_tls_protocol_version(o, .TLSv13)"))


class RepositoryTest(unittest.TestCase):
    def test_current_repository_holds_the_invariants(self):
        self.assertEqual(0, invariants.main())

    def test_audited_files_exist(self):
        for relative in invariants.ACCEPT_ANY_FILES:
            self.assertTrue((invariants.ROOT / relative).is_file(), relative)

    def test_baseline_is_sorted_json(self):
        data = json.loads(Path(invariants.BASELINE).read_text())
        self.assertEqual(sorted(data["permissions"]), data["permissions"])
        self.assertEqual(sorted(data["exported"]), data["exported"])


if __name__ == "__main__":
    unittest.main()

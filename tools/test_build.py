"""Tests for tools/build.py, in throwaway folders and Git repositories: python3 -I tools/test_build.py"""
import datetime
import json
import os
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import build as bd


def sh(cwd, *args):
    subprocess.run(args, cwd=cwd, check=True, capture_output=True)


class Repo:
    """A Git repository with version.properties and a builds folder beside it."""

    def __init__(self):
        self.dir = tempfile.TemporaryDirectory()
        self.root = os.path.join(self.dir.name, "repo")
        self.builds = os.path.join(self.dir.name, "builds")
        os.makedirs(self.root)
        sh(self.root, "git", "init", "-q", "-b", "feature/x")
        sh(self.root, "git", "config", "user.email", "t@example.com")
        sh(self.root, "git", "config", "user.name", "T")
        with open(os.path.join(self.root, "version.properties"), "w") as f:
            f.write("VERSION_NAME=0.6.0-rc.3\nVERSION_CODE=26\n")
        self.commit("first")

    def commit(self, subject):
        with open(os.path.join(self.root, "log.txt"), "a") as f:
            f.write(subject + "\n")
        sh(self.root, "git", "add", ".")
        sh(self.root, "git", "commit", "-q", "-m", subject)


class NamingTest(unittest.TestCase):
    def test_both_platforms_use_one_scheme(self):
        self.assertEqual(bd.artifact_name("android", "develop", "debug", "2026-11-29", "759ccc8"),
                         "Telun-Android-develop-debug-2026-11-29-759ccc8")
        self.assertEqual(bd.artifact_name("macos", "develop", "debug", "2026-11-29", "759ccc8"),
                         "Telun-macOS-develop-debug-2026-11-29-759ccc8")

    def test_branch_slashes_and_odd_characters_become_dashes(self):
        self.assertEqual(bd.slug("feature/notch-notifications-per-phone"), "feature-notch-notifications-per-phone")
        self.assertEqual(bd.slug("fix/a b+c"), "fix-a-b-c")
        self.assertEqual(bd.slug("///"), "detached")

    def test_a_dirty_tree_is_named(self):
        self.assertTrue(bd.artifact_name("android", "develop", "debug", "2026-11-29", "abc1234", dirty=True).endswith("-dirty"))

    def test_an_existing_artifact_or_manifest_is_never_reused(self):
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual(os.path.basename(bd.free_path(d, "T", "apk")), "T.apk")
            open(os.path.join(d, "T.apk"), "w").close()
            self.assertEqual(os.path.basename(bd.free_path(d, "T", "apk")), "T-2.apk")
            open(os.path.join(d, "T-2.json"), "w").close()
            self.assertEqual(os.path.basename(bd.free_path(d, "T", "apk")), "T-3.apk")


class IndexTest(unittest.TestCase):
    def test_index_lists_newest_first_and_untouched_files(self):
        with tempfile.TemporaryDirectory() as root:
            os.makedirs(os.path.join(root, "android"))
            for day, sha in (("2026-11-28", "aaaaaaa"), ("2026-11-29", "bbbbbbb")):
                bd.write_manifest(os.path.join(root, "android", f"{sha}.json"), {
                    "platform": "Android", "platform_dir": "android", "file": f"{sha}.apk", "branch": "develop",
                    "commit": sha, "version": f"0.6.0+g{sha}", "type": "debug", "date": day, "built_at": day,
                    "changes": ["bbbbbbb notch: per phone"], "changes_since": "aaaaaaa", "notes": [],
                    "test": {"devices": ["Samsung S23 Ultra"], "focus": ["notifications"]}})
            open(os.path.join(root, "old.apk"), "w").close()
            text = open(bd.write_index(root)).read()
            self.assertLess(text.index("bbbbbbb"), text.index("· aaaaaaa"))
            self.assertIn("- Test on: Samsung S23 Ultra", text)
            self.assertIn("`old.apk`", text)
            self.assertIn("Do not edit by hand", text)


class FlowTest(unittest.TestCase):
    def setUp(self):
        self.repo = Repo()
        self.env = mock.patch.dict(os.environ, {"TELUN_BUILDS_DIR": self.repo.builds})
        self.env.start()
        self.patches = [mock.patch.object(bd, "ROOT", self.repo.root)]
        for p in self.patches:
            p.start()

    def tearDown(self):
        for p in self.patches:
            p.stop()
        self.env.stop()
        self.repo.dir.cleanup()

    def fake_build(self, platform):
        path = os.path.join(self.repo.dir.name, "out.apk")
        with open(path, "w") as f:
            f.write(platform)
        return path

    def test_two_builds_get_names_manifests_changes_and_an_index(self):
        when = datetime.datetime(2026, 11, 29, 15, 0)
        with mock.patch.object(bd, "build", self.fake_build):
            first = bd.make("android", now=when)
            self.repo.commit("notch: per phone")
            second = bd.make("android", focus=["notifications"], now=when + datetime.timedelta(minutes=5))
        sha = bd.git("rev-parse", "--short=7", "HEAD", cwd=self.repo.root)
        self.assertEqual(os.path.basename(second), f"Telun-Android-feature-x-debug-2026-11-29-{sha}.apk")
        self.assertTrue(os.path.exists(first))
        manifest = json.load(open(os.path.splitext(second)[0] + ".json"))
        self.assertEqual(manifest["version"], f"0.6.0-rc.3+g{sha}")
        self.assertEqual(manifest["branch"], "feature/x")
        self.assertEqual(len(manifest["changes"]), 1)
        self.assertTrue(manifest["changes"][0].endswith("notch: per phone"))
        self.assertIn(os.path.basename(second), open(os.path.join(self.repo.builds, "README.md")).read())

    def test_the_same_commit_twice_never_overwrites(self):
        when = datetime.datetime(2026, 11, 29, 15, 0)
        with mock.patch.object(bd, "build", self.fake_build):
            first = bd.make("android", now=when)
            second = bd.make("android", now=when)
        self.assertNotEqual(first, second)
        self.assertTrue(second.endswith("-2.apk"))

    def test_adopt_moves_an_old_build_in_with_a_manifest(self):
        os.makedirs(self.repo.builds)
        old = os.path.join(self.repo.builds, "telun-old.apk")
        open(old, "w").close()
        target = bd.adopt(old, "android", "feature/phone-apps-ble", "24d66ae", "2026-11-28")
        self.assertFalse(os.path.exists(old))
        self.assertEqual(os.path.basename(target), "Telun-Android-feature-phone-apps-ble-debug-2026-11-28-24d66ae.apk")
        self.assertTrue(os.path.exists(os.path.splitext(target)[0] + ".json"))


if __name__ == "__main__":
    unittest.main()

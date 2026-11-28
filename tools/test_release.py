"""Tests for tools/release.py, each in a throwaway Git repository: python3 -I tools/test_release.py"""
import io
import os
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import release as rl

PLIST = """<plist version="1.0"><dict>
    <key>CFBundleShortVersionString</key>
    <string>{name}</string>
    <key>CFBundleVersion</key>
    <string>{code}</string>
</dict></plist>
"""


class Fixture:
    """A repo with the three version files at the pre-Telun values 0.6.0-rc.3 / 26."""

    def __init__(self, name="0.6.0-rc.3", code=26):
        self.dir = tempfile.TemporaryDirectory()
        self.root = self.dir.name
        self.sh("git", "init", "-q", "-b", "main")
        self.sh("git", "config", "user.email", "t@example.com")
        self.sh("git", "config", "user.name", "Test")
        self.write("version.properties", f"# header\nVERSION_NAME={name}\nVERSION_CODE={code}\n")
        for rel in rl.PLISTS:
            self.write(rel, PLIST.format(name=name, code=code))
        self.write("app.txt", "code\n")
        self.sh("git", "add", "-A")
        self.sh("git", "commit", "-q", "-m", "base")
        self.repo = rl.Repo(self.root)

    def sh(self, *cmd):
        return subprocess.run(cmd, cwd=self.root, check=True, capture_output=True, text=True).stdout

    def write(self, rel, text):
        path = os.path.join(self.root, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as f:
            f.write(text)

    def run(self, *argv):
        buf = io.StringIO()
        code = rl.run(self.repo, list(argv), out=lambda s: buf.write(s + "\n"))
        return code, buf.getvalue()

    def release(self, *argv):
        code, text = self.run(*argv, "--release")
        assert code == 0, text
        return self.repo.file_version()

    def head(self):
        return self.sh("git", "rev-parse", "HEAD").strip()


class VersionMathTest(unittest.TestCase):
    def v(self, s):
        return rl.parse(s)

    def test_patch_minor_major(self):
        self.assertEqual("0.7.1", rl.fmt(rl.next_version(self.v("0.7.0"), "patch")))
        self.assertEqual("0.8.0", rl.fmt(rl.next_version(self.v("0.7.3"), "minor")))
        self.assertEqual("1.0.0", rl.fmt(rl.next_version(self.v("0.9.2"), "major")))

    def test_first_rc_next_rc_and_stable(self):
        self.assertEqual("0.8.0-rc.1", rl.fmt(rl.next_version(self.v("0.7.0"), "rc", "minor")))
        self.assertEqual("0.8.0-rc.2", rl.fmt(rl.next_version(self.v("0.8.0-rc.1"), "rc")))
        self.assertEqual("0.8.0", rl.fmt(rl.next_version(self.v("0.8.0-rc.2"), "stable")))

    def test_dev_series_then_rc(self):
        self.assertEqual("0.7.1-dev.1", rl.fmt(rl.next_version(self.v("0.7.0"), "dev", "patch")))
        self.assertEqual("0.7.1-dev.2", rl.fmt(rl.next_version(self.v("0.7.1-dev.1"), "dev")))
        self.assertEqual("0.7.1-rc.1", rl.fmt(rl.next_version(self.v("0.7.1-dev.2"), "rc")))

    def test_ambiguous_or_backwards_steps_are_refused(self):
        for base, kind, level in [("0.7.0", "rc", None), ("0.7.0", "stable", None), ("0.7.0-rc.1", "minor", None),
                                  ("0.7.0-rc.1", "dev", None), ("0.7.0-rc.1", "rc", "minor")]:
            with self.subTest(base=base, kind=kind, level=level), self.assertRaises(rl.ReleaseError):
                rl.next_version(self.v(base), kind, level)

    def test_invalid_versions(self):
        for bad in ["0.7", "v0.7.0", "0.7.0-beta.1", "0.7.0-rc.0", "0.7.0-rc", "01.2.3x", ""]:
            with self.subTest(bad=bad), self.assertRaises(rl.ReleaseError):
                rl.parse(bad)

    def test_semver_precedence(self):
        order = ["0.7.0-dev.1", "0.7.0-dev.2", "0.7.0-rc.1", "0.7.0-rc.2", "0.7.0", "0.7.1-dev.1", "0.8.0"]
        self.assertEqual(order, sorted(reversed(order), key=lambda s: rl.precedence(self.v(s))))

    def test_codes_start_at_100_and_ignore_pre_telun_values(self):
        self.assertEqual(100, rl.next_code(26))
        self.assertEqual(100, rl.next_code())
        self.assertEqual(105, rl.next_code(26, 104, 101))


class ReleaseFlowTest(unittest.TestCase):
    def setUp(self):
        self.f = Fixture()

    def tearDown(self):
        self.f.dir.cleanup()

    def test_no_tag_yet_starts_from_the_baseline_not_the_upstream_files(self):
        code, text = self.f.run("rc", "minor")
        self.assertEqual(0, code)
        self.assertIn("0.6.0-rc.3 → 0.7.0-rc.1", text)
        self.assertIn("versionCode: 26 → 100", text)
        self.assertIn("v0.7.0-rc.1", text)
        # The upstream prerelease in the files is not a series to continue.
        with self.assertRaises(rl.ReleaseError):
            self.f.run("rc")
        with self.assertRaises(rl.ReleaseError):
            self.f.run("stable")

    def test_upstream_file_values_do_not_steer_the_result(self):
        self.f.write("version.properties", "VERSION_NAME=0.9.9-rc.7\nVERSION_CODE=99\n")
        for rel in rl.PLISTS:
            self.f.write(rel, PLIST.format(name="0.9.9-rc.7", code=99))
        p = rl.plan(self.f.repo, "minor")
        self.assertEqual(("0.7.0", 100), (p["name"], p["code"]))

    def test_plan_and_prepare_change_nothing(self):
        before = (self.f.head(), self.f.sh("git", "status", "--porcelain"), self.f.repo.read("version.properties"))
        for flags in ([], ["--prepare"]):
            code, text = self.f.run("minor", *flags)
            self.assertEqual(0, code)
            self.assertIn("nothing changed", text)
        after = (self.f.head(), self.f.sh("git", "status", "--porcelain"), self.f.repo.read("version.properties"))
        self.assertEqual(before, after)
        self.assertEqual("", self.f.sh("git", "tag", "--list"))

    def test_release_commits_only_the_version_files_and_tags(self):
        self.f.release("rc", "minor")
        self.assertEqual("v0.7.0-rc.1\n", self.f.sh("git", "tag", "--list", "v*"))
        changed = self.f.sh("git", "show", "--name-only", "--format=", "HEAD").split()
        self.assertEqual(sorted(rl.METADATA), sorted(changed))
        self.assertEqual("", self.f.sh("git", "status", "--porcelain"))
        self.assertEqual([], rl.check(self.f.repo, "v0.7.0-rc.1"))
        self.assertEqual("tag", self.f.sh("git", "cat-file", "-t", "v0.7.0-rc.1").strip())  # annotated
        for rel in rl.PLISTS:
            self.assertEqual(("0.7.0-rc.1", "100"), self.f.repo.plist_versions(rel))

    def test_full_chain_codes_grow_by_one_per_tag(self):
        steps = [(("rc", "minor"), ("0.7.0-rc.1", 100)), (("rc",), ("0.7.0-rc.2", 101)),
                 (("stable",), ("0.7.0", 102)), (("patch",), ("0.7.1", 103)),
                 (("dev", "minor"), ("0.8.0-dev.1", 104)), (("rc",), ("0.8.0-rc.1", 105)),
                 (("stable",), ("0.8.0", 106)), (("major",), ("1.0.0", 107))]
        for argv, expected in steps:
            with self.subTest(argv=argv):
                self.assertEqual(expected, self.f.release(*argv))
        tags = [t for _, t in self.f.repo.telun_tags()]
        self.assertEqual("v1.0.0", tags[0])
        self.assertEqual(8, len(tags))

    def test_code_counts_from_tags_even_if_the_file_was_edited_down(self):
        self.f.release("minor")  # 0.7.0 / 100
        self.f.write("version.properties", "VERSION_NAME=0.7.0\nVERSION_CODE=50\n")
        self.f.sh("git", "commit", "-qam", "someone lowered the code")
        self.assertEqual(101, rl.plan(self.f.repo, "patch")["code"])

    def test_dirty_worktree_is_refused_and_left_alone(self):
        self.f.write("app.txt", "uncommitted user work\n")
        self.f.write("notes.txt", "untracked\n")
        head = self.f.head()
        code, text = self.f.run("minor", "--release")
        self.assertEqual(2, code)
        self.assertIn("REFUSED", text)
        self.assertIn("app.txt", text)
        self.assertIn("notes.txt", text)
        self.assertEqual(head, self.f.head())
        self.assertEqual("uncommitted user work\n", self.f.repo.read("app.txt"))
        self.assertEqual("", self.f.sh("git", "tag", "--list"))
        self.assertIn("VERSION_CODE=26", self.f.repo.read("version.properties"))

    def test_edited_version_file_also_counts_as_dirty(self):
        self.f.write("version.properties", "VERSION_NAME=0.6.0-rc.3\nVERSION_CODE=27\n")
        self.assertEqual(2, self.f.run("minor", "--release")[0])

    def test_hand_made_tag_never_makes_a_version_or_code_repeat(self):
        self.f.release("rc", "minor")  # v0.7.0-rc.1 / 100
        self.f.sh("git", "tag", "v0.7.0-rc.2")  # tagged by hand on the same commit (its file says 100)
        p = rl.plan(self.f.repo, "rc")
        self.assertEqual(("0.7.0-rc.3", 101), (p["name"], p["code"]))

    def test_foreign_tags_are_ignored(self):
        self.f.sh("git", "tag", "backup/multi-device-pre-cleanup")
        self.f.sh("git", "tag", "photo-sync-alpha-icloud")
        self.f.sh("git", "tag", "v0.5.0-alpha.12")
        self.assertEqual([], self.f.repo.telun_tags())

    def test_check_against_tag(self):
        self.assertEqual(1, self.f.run("check", "v0.7.0")[0])  # pre-Telun files never match a Telun tag
        self.f.release("minor")
        self.assertEqual(0, self.f.run("check", "v0.7.0")[0])
        self.assertEqual(1, self.f.run("check", "v0.7.1")[0])
        self.f.write(rl.PLISTS[1], PLIST.format(name="0.7.0", code=99))
        self.assertEqual(1, self.f.run("check")[0])

    def test_detached_head_is_refused(self):
        self.f.sh("git", "checkout", "-q", "--detach")
        with self.assertRaises(rl.ReleaseError):
            self.f.run("minor", "--release")

    def test_bad_flags(self):
        for argv in (["minor", "--prepare", "--release"], ["minor", "--force"], []):
            with self.subTest(argv=argv), self.assertRaises(rl.ReleaseError):
                self.f.run(*argv)


if __name__ == "__main__":
    unittest.main()

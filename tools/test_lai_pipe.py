"""Offline tests for tools/lai_pipe.py (no model, no network): python3 -m unittest tools/test_lai_pipe.py"""
import os, subprocess, sys, tempfile, unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import lai_pipe as lp

POLICY = lp.load_policy()
KT = "android/app/src/main/java/dev/x/A.kt"
SAMPLE = """package dev.x

/** Doc of the state. */
data class State(val linkReady: Boolean = false)

object Delivery {
    /** Picks a route. */
    fun route(kind: String, ready: Boolean): Int {
        if (ready) {
            return 1
        }
        return 0
    }

    fun send(to: String): Boolean = route(
        to, true,
    ) == 1
}
"""


class Repo(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.old_root, lp.ROOT = lp.ROOT, self.tmp.name
        subprocess.run(["git", "init", "-q", self.tmp.name], check=True)
        os.makedirs(os.path.join(self.tmp.name, os.path.dirname(KT)))
        for path, text in ((KT, SAMPLE), ("README.md", "readme\n"), ("other.kt", "fun send(to: String) = 1\n")):
            with open(os.path.join(self.tmp.name, path), "w") as f:
                f.write(text)
        subprocess.run(["git", "-C", self.tmp.name, "add", "-A"], check=True)
        subprocess.run(["git", "-C", self.tmp.name, "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "x"], check=True)

    def tearDown(self):
        lp.ROOT = self.old_root
        self.tmp.cleanup()

    def read(self, path=KT):
        return open(os.path.join(self.tmp.name, path)).read()

    @staticmethod
    def block(path, search, replace):
        return f"<<<<<<< SEARCH {path}\n{search}\n=======\n{replace}\n>>>>>>> REPLACE"

    def test_a_valid_block_is_applied_and_the_range_follows_it(self):
        ranges = {KT: [6, 18]}
        n, err = lp.apply_blocks(self.block(KT, "            return 1", "            return 2\n            // two"), ranges)
        self.assertEqual((n, err), (1, []))
        self.assertIn("return 2", self.read())
        self.assertEqual(ranges[KT], [6, 19])

    def test_nothing_is_written_when_any_block_is_invalid(self):
        good = self.block(KT, "            return 1", "            return 9")
        for bad in (self.block("README.md", "readme", "pwned"), self.block(KT, "    fun", "x"),
                    self.block(KT, "no such line", "x"), self.block(KT, "package dev.x", "package evil")):
            n, err = lp.apply_blocks(good + "\n" + bad, {KT: [6, 18]})
            self.assertEqual(n, 0, bad)
            self.assertTrue(err)
            self.assertEqual(self.read(), SAMPLE)
            self.assertEqual(self.read("README.md"), "readme\n")

    def test_a_block_without_path_needs_one_unambiguous_edit_file(self):
        n, _ = lp.apply_blocks(self.block("", "            return 1", "            return 3"), {KT: None})
        self.assertEqual(n, 1)
        n, err = lp.apply_blocks(self.block("", "fun send(to: String)", "x"), {KT: None, "other.kt": None})
        self.assertEqual(n, 0)
        self.assertIn("2 EDIT files", err[0])

    def test_a_near_miss_reports_the_differing_line(self):
        n, err = lp.apply_blocks(self.block(KT, "        if (ready) {\n            return 7\n        }", "x"), {KT: None})
        self.assertEqual(n, 0)
        self.assertIn("closest at line 10", err[0])
        self.assertIn("return 1", err[0])

    def test_talk_and_cannot_are_rejected(self):
        for text in ("Sure, here is how", "CANNOT: needs another file"):
            n, err = lp.apply_blocks(text, {KT: None})
            self.assertEqual(n, 0)
            self.assertTrue(err)

    def test_block_and_doc_extent(self):
        lines = SAMPLE.split("\n")
        self.assertEqual(lp.block_end(lines, 4), 4, "one-line data class")
        self.assertEqual(lp.block_end(lines, 8), 13, "braced function")
        self.assertEqual(lp.block_end(lines, 15), 17, "multi-line expression body")
        self.assertEqual(lp.doc_start(lines, 8), 7)

    def test_symbol_slices_find_the_definition_and_call_sites(self):
        slices = lp.symbol_slices("route")
        self.assertEqual(slices[0][:3], (KT, 7, 13))
        self.assertTrue(any(s[3].startswith("call site") for s in slices))

    def test_route_stops_on_forbidden_or_unranged_big_files(self):
        task = {"KIND": "edit", "EDIT": [("android/app/src/main/java/dev/x/ChannelSecurity.kt", None)], "CONTEXT": []}
        name, why = lp.route(task, {}, POLICY)
        self.assertIsNone(name)
        self.assertIn("forbidden", why[0])
        with open(os.path.join(self.tmp.name, "Big.kt"), "w") as f:
            f.write("\n" * 500)
        name, why = lp.route({"KIND": "edit", "EDIT": [("Big.kt", None)], "CONTEXT": []}, {}, POLICY)
        self.assertIn("no range", why[0])


class Pure(unittest.TestCase):
    def test_task_contract(self):
        t = lp.parse_task("TASK: do x\n  and y\nKIND: edit\nEDIT:\n  a.kt:1-5\nCONTEXT: @sym\nTEST: android:FooTest\n")
        self.assertEqual(t["TASK"], "do x\nand y")
        self.assertEqual(t["EDIT"], [("a.kt", (1, 5))])
        self.assertEqual(t["CONTEXT"], ["@sym"])
        for bad in ("TASK: x\nKIND: edit\n", "TASK: x\nKIND: delete\n", "TASK: x\nKIND: edit\nEDIT: a\nTEST: t\nSHELL: rm\n"):
            with self.assertRaises(ValueError):
                lp.parse_task(bad)

    def test_forbidden_paths(self):
        for path in ("macos/Sources/BridgeyMac/ProtocolCrypto.swift", "android/app/src/main/java/dev/bridgey/android/BleLinkLimits.kt",
                     "android/app/src/main/java/dev/bridgey/android/BleTransport.kt", "macos/Sources/BridgeyMac/MacTrustRegistry.swift",
                     "tools/lai.py", "tools/lai-policy.json", "CLAUDE.md", "AGENTS.md", ".claude/agents/x.md", "my-doc/a.md",
                     "docs/SECURITY_STATUS.md", "android/app/build.gradle.kts", "macos/Resources/Info.plist",
                     "./.claude/settings.json", "../outside.kt", "/etc/passwd"):
            self.assertTrue(lp.forbidden_match(path, POLICY), path)
        for path in ("android/app/src/main/java/dev/bridgey/android/PeerDelivery.kt",
                     "android/app/src/main/java/dev/bridgey/android/PairingCoordinator.kt",
                     "features/media/android/MediaContinuityManager.kt", "macos/Sources/BridgeyMac/Pairing.swift"):
            self.assertIsNone(lp.forbidden_match(path, POLICY), path)

    def test_tripwire_sees_security_words_only_in_changed_lines(self):
        diff = "--- a/x\n+++ b/x\n context encrypt(\n+val k = pairingKey\n-    BLE_KINDS_MAC_TO_PHONE\n+plain()\n"
        self.assertEqual(lp.tripwire_hits(diff, POLICY), ["BLE_KINDS_MAC_TO_PHONE", "pairingKey"])

    def test_presets_are_allow_listed(self):
        self.assertEqual(lp.preset("android:PeerDeliveryTest", POLICY)["cmd"][-1], "dev.bridgey.android.PeerDeliveryTest")
        for bad in ("android:Foo;rm -rf /", "android:$(id)", "bash", "mac:../x"):
            with self.assertRaises(ValueError):
                lp.preset(bad, POLICY)


if __name__ == "__main__":
    unittest.main()

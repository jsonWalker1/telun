"""Tests for .claude/hooks/readonly-bash.py (no git, no network): python3 -I tools/test_readonly_bash_hook.py"""
import json
import os
import subprocess
import sys
import unittest

HOOK = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".claude", "hooks", "readonly-bash.py")


def run(command, agent="code-reviewer"):
    event = {"tool_name": "Bash", "tool_input": {"command": command}}
    if agent:
        event["agent_type"] = agent
    r = subprocess.run([sys.executable, "-I", HOOK], input=json.dumps(event), capture_output=True, text=True)
    return r.returncode, r.stdout, r.stderr


ALLOWED = [
    "git status -sb",
    "git log --oneline -5 -- android",
    "git -C ../x show 9425fc8 --stat",
    "git diff main...develop -- macos | head -50",
    "git blame -L 10,20 AGENTS.md",
    "git grep -n Pairing -- macos",
    "git branch --list 'feature/*'",
    "git branch --contains 9425fc8",
    "git log --oneline -3 2>&1 | cat",
    "git log --format=%h:%s -3",
    'rg -n "Error|Exception" docs 2>/dev/null | head',
    "sed -n '10,40p' AGENTS.md",
    "sed -n 1,1p keep.txt",
    "sed -n '10,$p' f",
    'find . -name "*Test*.kt" | wc -l',
    "awk -F: '{print $1}' a.txt | sort | uniq -c",
    "cd android && ls",
    "ls\ngit status",
]

DENIED = [
    "git commit -m x", "git checkout develop", "git reset --hard", "git stash", "git push",
    "git branch newb", "git branch -D x", "git diff --output=x", "git -c core.pager=x log", "git grep -O x",
    "echo x > f", "echo x >> f", "cat <<EOF > x", "cat a | tee b", "ls; touch x", "ls\nrm x",
    "ls a#; rm x", "ls # ; rm x", "echo $(rm x)", "echo `rm x`", "sleep 9 &", "rm -rf build",
    "sed -i 's/a/b/' f", "sed -n 's/a/b/w f' x", "sed -n 1,1w out f", "find . -delete",
    "find . -exec rm {} ;", "awk 'BEGIN{system(\"rm x\")}'", "rg --pre=sh x", "sort -o f a",
    "xargs rm", "python3 -c 1", "X=1 git log",
]


class ReadOnlyBashHookTest(unittest.TestCase):
    def test_read_only_commands_are_allowed_without_a_prompt(self):
        for cmd in ALLOWED:
            with self.subTest(cmd=cmd):
                code, out, err = run(cmd)
                self.assertEqual(0, code, err)
                self.assertEqual("allow", json.loads(out)["hookSpecificOutput"]["permissionDecision"])

    def test_writes_and_escapes_are_blocked(self):
        for cmd in DENIED:
            with self.subTest(cmd=cmd):
                code, _, err = run(cmd)
                self.assertEqual(2, code, f"not blocked: {cmd!r}")
                self.assertIn("read-only agent", err)

    def test_every_read_only_agent_is_checked(self):
        for agent in ("code-reviewer", "qa-engineer", "security-reviewer"):
            with self.subTest(agent=agent):
                self.assertEqual(2, run("rm -rf x", agent)[0])

    def test_primary_session_and_other_agents_pass_through_untouched(self):
        for agent in (None, "ux-designer", "general-purpose"):
            with self.subTest(agent=agent):
                code, out, _ = run("git commit -m x && rm -rf build", agent)
                self.assertEqual((0, ""), (code, out))


if __name__ == "__main__":
    unittest.main()

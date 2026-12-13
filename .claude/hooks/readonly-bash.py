#!/usr/bin/env python3 -I
"""PreToolUse(Bash) hook: read-only shell for the specialist agents.

Registered in .claude/settings.json. Claude Code puts `agent_type` in the hook input when a subagent makes
the call; only READ_ONLY_AGENTS are checked, the primary session (no agent_type) and other agents pass
through untouched. Allow-list: every command in the line must be a known read-only command. Blocked calls
exit 2 (the reason on stderr goes back to the agent); allowed ones are approved without a prompt.
See agent-knowledge/shared/AGENT_NETWORK.md.
"""
import json
import re
import shlex
import sys

READ_ONLY_AGENTS = {"code-reviewer", "qa-engineer", "security-reviewer", "release-engineer", "support-triage",
                    "perf-battery-analyst"}
GIT_READ = {"status", "log", "show", "diff", "blame", "grep", "ls-files", "ls-tree", "rev-parse", "rev-list",
            "merge-base", "for-each-ref", "describe", "cat-file", "shortlog", "name-rev"}
PLAIN = {"rg", "grep", "egrep", "head", "tail", "wc", "cut", "uniq", "ls", "cat", "nl", "tr", "pwd", "echo",
         "basename", "dirname", "realpath", "stat", "file", "diff", "comm", "column", "true", "cd", "sort",
         "find", "fd", "sed", "awk"}
SEPARATORS = {"|", "||", "&&", ";", "\n"}
ALLOWED = ("git status|log|show|diff|blame|grep|ls-files|ls-tree|rev-parse|rev-list|merge-base|"
           "branch --list|for-each-ref|describe|cat-file|shortlog, rg, grep, find, fd, awk, "
           "sed -n 'a,bp', head, tail, wc, cut, sort, uniq, ls, cat, nl, tr, pwd, echo, cd")


def deny(reason):
    print(f"read-only agent: {reason}. Allowed: {ALLOWED}.", file=sys.stderr)
    sys.exit(2)


def check_git(args):
    while args and args[0].startswith("-"):
        if args[0] == "-C" and len(args) > 1:
            args = args[2:]
        elif args[0] == "--no-pager":
            args = args[1:]
        else:
            deny(f"git option {args[0]}")  # -c can set core.pager / fsmonitor and run programs
    if not args:
        return
    sub, rest = args[0], args[1:]
    if any(a.startswith(("--output", "--ext-diff", "--textconv")) for a in rest):
        deny("git output/ext-diff option")
    if sub == "grep" and any(a == "-O" or a.startswith(("-O", "--open-files-in-pager")) for a in rest):
        deny("git grep -O runs a program")
    if sub in GIT_READ:
        return
    if sub == "branch":
        prev = ""
        for a in rest:
            if a in {"--list", "-l", "-a", "-r", "-v", "-vv", "--show-current", "--contains", "--merged",
                     "--no-merged"} or a.startswith("--format="):
                pass
            elif a.startswith("-"):
                deny(f"git branch {a}")
            elif prev not in {"--contains", "--merged", "--no-merged", "--list", "-l"}:
                deny("git branch <name> would create a branch")
            prev = a
        return
    deny(f"git {sub}")


def check(cmd, args):
    if cmd == "git":
        return check_git(args)
    if cmd not in PLAIN:
        deny(f"command {cmd}")
    joined = " ".join(args)
    if cmd == "rg" and any(a.startswith("--pre") for a in args):
        deny("rg --pre runs a program")
    if cmd == "sort" and any(a.startswith(("-o", "--output")) for a in args):
        deny("sort -o")
    if cmd == "find" and any(a in {"-delete", "-exec", "-execdir", "-ok", "-okdir", "-fprint", "-fprintf",
                                   "-fls"} for a in args):
        deny("find action")
    if cmd == "fd" and any(a in {"-x", "-X", "--exec", "--exec-batch"} for a in args):
        deny("fd exec")
    if cmd == "sed" and not (len(args) >= 2 and args[0] in {"-n", "-nE", "-En"}
                             and re.fullmatch(r"\d+(,(\d+|\$))?p", args[1])):
        deny("sed only as sed -n 'a,bp' file")
    if cmd == "awk" and re.search(r"system|getline|>|\|", joined):
        deny("awk side effect")


def main():
    event = json.load(sys.stdin)
    if event.get("agent_type") not in READ_ONLY_AGENTS:
        return
    command = (event.get("tool_input") or {}).get("command") or ""
    if not command.strip():
        return
    if "$(" in command or "`" in command or "<(" in command:
        deny("command substitution")
    lexer = shlex.shlex(command, posix=True, punctuation_chars=";&|<>")
    lexer.whitespace = " \t\r"  # keep newlines as separators
    lexer.commenters = ""  # "a#; rm x" must not hide the rm; a real comment is just checked too
    lexer.wordchars += ",:@%+^!{}[]#"
    try:
        tokens = list(lexer)
    except ValueError:
        deny("unparseable command")
    segment = []
    i = 0
    while i <= len(tokens):
        tok = tokens[i] if i < len(tokens) else ";"
        if tok in SEPARATORS or tok == "\n":
            if segment:
                check(segment[0], segment[1:])
            segment = []
        elif tok in {">", ">>", ">&", "&>", "<", "&", "|&"} or set(tok) <= set(";&|<>"):
            # Only stderr/stdout to /dev/null and 2>&1 are fine.
            nxt = tokens[i + 1] if i + 1 < len(tokens) else ""
            prev = segment[-1] if segment else ""
            if tok in {">", ">>"} and nxt == "/dev/null":
                if prev in {"1", "2"}:
                    segment.pop()
                i += 2
                continue
            if tok == ">&" and prev == "2" and nxt == "1":
                segment.pop()
                i += 2
                continue
            deny(f"redirection or background job '{tok}'")
        else:
            segment.append(tok)
        i += 1


    print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "allow",
                                             "permissionDecisionReason": "read-only command"}}))


if __name__ == "__main__":
    main()

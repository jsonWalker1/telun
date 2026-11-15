#!/usr/bin/env python3
"""lai - feed local OpenCode models only work that fits them.

Estimates the tokens a task will cost (OpenCode base prompt + task + inlined code + reads + answer),
refuses or splits a task that would not fit the model's measured safe budget, inlines exactly the
line ranges the model needs (so it never reads a whole big file), runs `opencode run` and kills it
when the provider starts crashing/retrying instead of looping for half an hour.

  tools/lai.py estimate -m pc101 -f android/.../PairingCoordinator.kt:2900-2960 -t "..."
  tools/lai.py probe    -m pc101                                          # measure the crash limit

Legacy OpenCode path (the model gets OpenCode's file/shell tools - against CLAUDE.md for Telun work, so it
runs only with --legacy-opencode, on the user's explicit request):
  tools/lai.py run      -m mac   -f path:120-200 -t "task text" --legacy-opencode
  tools/lai.py digest   -m mac   -f big/File.kt --legacy-opencode

Pipeline (tools/lai_pipe.py; the model gets no file system and no shell):
  tools/lai.py task  .lai/tasks/NNN.task    # route -> context -> SEARCH/REPLACE -> apply -> test -> repair x2
  tools/lai.py route .lai/tasks/NNN.task    # dry run: why this task goes to which model (or STOP)
  tools/lai.py test  android:PeerDeliveryTest | android | mac | mac:build | android:build   # condensed
  tools/lai.py ctx   @transportState  path:120-160                  # deterministic context slices
  tools/lai.py find  "where does send() pick the BLE link"            # read-only locator (Qwen)

Profiles live in tools/lai-models.json (safe budgets are measured with `probe`); policy (forbidden paths,
limits, test presets, routing order) in tools/lai-policy.json. Standard library only. Never commits.
"""
import argparse, json, os, re, sqlite3, subprocess, sys, time, urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))
PROFILES = os.path.join(ROOT, "tools", "lai-models.json")
DB = os.path.expanduser("~/.local/share/opencode/opencode.db")


def load_profiles():
    with open(PROFILES) as f:
        return json.load(f)


def est_tokens(text, chars_per_token):
    return int(len(text) / chars_per_token) + 1


def parse_spec(spec):
    """path[:a-b] -> (path, a, b); whole file when no range."""
    m = re.match(r"^(.*?):(\d+)-(\d+)$", spec)
    if m:
        return m.group(1), int(m.group(2)), int(m.group(3))
    return spec, None, None


def read_range(path, a, b):
    with open(os.path.join(ROOT, path), encoding="utf-8", errors="replace") as f:
        lines = f.readlines()
    a = a or 1
    b = min(b or len(lines), len(lines))
    return a, b, len(lines), "".join(f"{i}\t{lines[i - 1]}" for i in range(a, b + 1))


def snippet_block(path, a, b, total, body):
    return f"--- {path} lines {a}-{b} (of {total}) ---\n{body}--- end {path} ---\n"


def budget(profile, agent):
    base = profile["base_tokens"].get(agent, profile["base_tokens"]["build"])
    return profile["safe_prompt_tokens"] - base - profile["reserve_tokens"]


def estimate(profile, agent, task, snippets, edits):
    cpt = profile["chars_per_token"]
    task_t = est_tokens(task, cpt)
    snip_t = sum(est_tokens(s, cpt) for s in snippets)
    # Each tool round trip resends the context; an edit re-reads ~its snippet once more.
    reads_t = int(snip_t * profile["reread_factor"]) if edits else 0
    total = profile["base_tokens"].get(agent, profile["base_tokens"]["build"]) + task_t + snip_t + reads_t + profile["reserve_tokens"]
    return {"base": profile["base_tokens"].get(agent, profile["base_tokens"]["build"]), "task": task_t,
            "code": snip_t, "rereads": reads_t, "reserve": profile["reserve_tokens"], "total": total,
            "limit": profile["safe_prompt_tokens"]}


def print_estimate(e, name):
    ok = e["total"] <= e["limit"]
    print(f"[lai] {name}: base {e['base']} + task {e['task']} + code {e['code']} + rereads {e['rereads']}"
          f" + reserve {e['reserve']} = {e['total']} / safe {e['limit']} tok -> {'OK' if ok else 'TOO BIG'}")
    return ok


def build_snippets(files):
    out = []
    for spec in files:
        path, a, b = parse_spec(spec)
        a, b, total, body = read_range(path, a, b)
        out.append((path, a, b, total, snippet_block(path, a, b, total, body)))
    return out


def compose_prompt(task, snippets, edits):
    rules = ("RULES: The code you need is inlined below with line numbers - do NOT read these files again "
             "except the exact range you edit (use offset/limit). Never read a whole file. Never run git, "
             "gradle, swift build or tests. Answer short. End with 'Hotovo: <what>' and file:line of changes.\n"
             if edits else
             "RULES: Read-only. Everything you need is inlined below - do NOT call read/grep/bash. Answer short.\n")
    return rules + "\nTASK:\n" + task.strip() + "\n\n" + "".join(s[4] for s in snippets)


def latest_session_since(t0_ms):
    try:
        con = sqlite3.connect(f"file:{DB}?mode=ro", uri=True, timeout=2)
        row = con.execute("select session_id from session_message where time_created >= ? "
                          "order by time_created desc limit 1", (t0_ms,)).fetchone()
        if not row:
            return None, None
        msg = con.execute("select type, data from session_message where session_id=? order by seq desc limit 1",
                          (row[0],)).fetchone()
        con.close()
        data = json.loads(msg[1]) if msg else {}
        data["_type"] = msg[0] if msg else None
        return row[0], data
    except Exception:
        return None, None


def run_opencode(profile, agent, prompt, max_retries, timeout_s):
    cmd = ["opencode", "run", "-m", profile["opencode_model"]]
    if agent != "build":
        cmd += ["--agent", agent]
    cmd.append(prompt)
    t0 = int(time.time() * 1000)
    proc = subprocess.Popen(cmd, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    out = []
    import threading
    threading.Thread(target=lambda: out.extend(proc.stdout), daemon=True).start()
    reason = None
    while proc.poll() is None:
        time.sleep(5)
        _, data = latest_session_since(t0)
        retry = (data or {}).get("retry") or {}
        if retry.get("attempt", 0) > max_retries:
            reason = f"provider failing ({retry.get('error', {}).get('message', '?')[:120]})"
        elif (data or {}).get("_type") == "compaction":
            reason = "context compaction started (task too big for this model)"
        elif time.time() * 1000 - t0 > timeout_s * 1000:
            reason = f"timeout {timeout_s}s"
        if reason:
            proc.kill()
            break
    time.sleep(0.5)
    text = re.sub(r"\x1b\[[0-9;]*m", "", "".join(out))
    return (reason is None and proc.returncode == 0), reason, text


def git(*a):
    return subprocess.run(["git", *a], cwd=ROOT, capture_output=True, text=True).stdout


def snapshot():
    """Tracked files that differ from HEAD (with their content) + untracked file list, before a run."""
    dirty = [l[3:] for l in git("status", "--porcelain", "--untracked-files=no").splitlines() if l.strip()]
    saved = {}
    for f in dirty:
        path = os.path.join(ROOT, f)
        if os.path.isfile(path):
            with open(path, "rb") as fh:
                saved[f] = fh.read()
    untracked = set(git("ls-files", "--others", "--exclude-standard").splitlines())
    return saved, untracked


def enforce_scope(before, allowed):
    """Undo every change the model made outside `allowed`; returns what was undone / found."""
    saved, untracked_before = before
    report = []
    for l in git("status", "--porcelain", "--untracked-files=no").splitlines():
        f = l[3:]
        if not l.strip() or f in allowed:
            continue
        path = os.path.join(ROOT, f)
        if f in saved:
            with open(path, "rb") as fh:
                if fh.read() == saved[f]:
                    continue
            with open(path, "wb") as fh:
                fh.write(saved[f])
            report.append(f"restored your uncommitted version of {f}")
        else:
            git("restore", "--", f)
            report.append(f"reverted {f} to HEAD")
    for f in set(git("ls-files", "--others", "--exclude-standard").splitlines()) - untracked_before - set(allowed):
        report.append(f"NEW file outside scope left for you to check: {f}")
    return report


def chunk_file(path, max_tokens, cpt):
    """Line windows of a file, each <= max_tokens, cut on blank lines when possible."""
    with open(os.path.join(ROOT, path), encoding="utf-8", errors="replace") as f:
        lines = f.readlines()
    chunks, start, size = [], 1, 0
    for i, line in enumerate(lines, 1):
        size += len(line) + 6
        if size / cpt > max_tokens:
            cut = i - 1
            for j in range(i - 1, max(start, i - 40), -1):  # prefer a blank line near the end
                if not lines[j - 1].strip():
                    cut = j
                    break
            chunks.append((start, cut))
            start, size = cut + 1, sum(len(l) + 6 for l in lines[cut:i])
    chunks.append((start, len(lines)))
    return [c for c in chunks if c[0] <= c[1]]


def cmd_estimate(args, profiles):
    p = profiles[args.model]
    snippets = build_snippets(args.files)
    e = estimate(p, args.agent, args.task or "", [s[4] for s in snippets], edits=True)
    ok = print_estimate(e, args.model)
    for s in snippets:
        print(f"      {s[0]}:{s[1]}-{s[2]} ~{est_tokens(s[4], p['chars_per_token'])} tok")
    if not ok:
        free = budget(p, args.agent) - est_tokens(args.task or "", p["chars_per_token"])
        if free <= 0:
            print(f"[lai] {args.model} cannot take ANY task now: its safe limit leaves no room after the agent's base prompt + answer reserve."
                  f" Fix that server (then `probe`) or use another -m.")
            return 2
        print(f"[lai] split it: keep inlined code under ~{int(free / (1 + p['reread_factor']))} tok per step "
              f"(narrow the line ranges or make more steps).")
    return 0 if ok else 2


def cmd_run(args, profiles):
    p = profiles[args.model]
    snippets = build_snippets(args.files)
    edits = args.agent in ("build", "lean-edit")
    e = estimate(p, args.agent, args.task, [s[4] for s in snippets], edits)
    if not print_estimate(e, args.model) and not args.force:
        print("[lai] refused: too big for this model. Narrow -f ranges, split the task, or use another -m.")
        return 2
    if edits and not args.files:
        print("[lai] refused: an edit task needs -f with the files it may change.")
        return 2
    allowed = {parse_spec(f)[0] for f in args.files} | set(args.allow)
    before = snapshot()
    def digest_of(f):
        try:
            with open(os.path.join(ROOT, f), "rb") as fh:
                return hash(fh.read())
        except OSError:
            return None
    allowed_before = {f: digest_of(f) for f in allowed}
    ok, reason, text = run_opencode(p, args.agent, compose_prompt(args.task, snippets, edits), args.retries, args.timeout)
    print("\n".join(text.strip().splitlines()[-args.tail:]))
    for line in enforce_scope(before, allowed):
        ok = False
        reason = reason or "the model touched files outside its scope"
        print(f"[lai] SCOPE: {line}")
    if edits:
        changed = [f for f in sorted(allowed) if digest_of(f) != allowed_before[f]]
        print("[lai] changed:", ", ".join(changed) or "NOTHING (the model only talked)")
    if not ok:
        print(f"[lai] STOPPED: {reason or 'opencode failed'}")
    return 0 if ok else 1


def cmd_digest(args, profiles):
    p = profiles[args.model]
    cpt = p["chars_per_token"]
    task = args.task or "List each function/type in this code with its line range and one sentence what it does."
    per_chunk = budget(p, "lean-read") - est_tokens(task, cpt) - 200
    results = []
    for spec in args.files:
        path, a, b = parse_spec(spec)
        windows = [(a, b)] if a else chunk_file(path, per_chunk, cpt)
        for (x, y) in windows:
            s = build_snippets([f"{path}:{x}-{y}"])
            e = estimate(p, "lean-read", task, [s[0][4]], edits=False)
            print_estimate(e, f"{args.model} {path}:{x}-{y}")
            ok, reason, text = run_opencode(p, "lean-read", compose_prompt(task, s, False), args.retries, args.timeout)
            body = text.strip().split("\n")
            results.append(f"## {path}:{x}-{y}\n" + "\n".join(body[-args.tail:]) + ("" if ok else f"\n[lai] STOPPED: {reason}"))
    print("\n\n".join(results))
    return 0


def cmd_probe(args, profiles):
    """Find the largest prompt the server survives (direct server API, no OpenCode).
    Ollama profiles use /api/generate; `"api": "openai"` profiles (llama.cpp) use /v1/chat/completions
    and never send num_ctx/num_batch/num_gpu."""
    p = profiles[args.model]
    src = open(os.path.join(ROOT, "macos/Sources/BridgeyMac/Pairing.swift"), encoding="utf-8").read()
    openai = p.get("api") == "openai"
    best = 0
    for n in args.sizes:
        prompt = src[: int(n * p["chars_per_token"])] + "\nOne word: language?"
        if openai:
            url = p["base_url"] + "/chat/completions"
            body = {"model": p["server_model"], "messages": [{"role": "user", "content": prompt}], "max_tokens": 5,
                    "chat_template_kwargs": {"enable_thinking": False}}
        else:
            url = p["ollama_url"] + "/api/generate"
            body = {"model": p["ollama_model"], "prompt": prompt, "stream": False, "options": {"num_predict": 5}}
        t = time.time()
        try:
            req = urllib.request.Request(url, json.dumps(body).encode(), {"Content-Type": "application/json"})
            d = json.load(urllib.request.urlopen(req, timeout=1200))
        except Exception as ex:
            d = {"error": str(ex)}
        if d.get("error"):
            print(f"[probe] {n} tok: CRASH ({str(d['error'])[:70]}) after {int(time.time() - t)}s")
            break
        real = d.get("usage", {}).get("prompt_tokens", 0) if openai else d.get("prompt_eval_count", 0)
        print(f"[probe] {n} tok: OK, real {real} tok, {int(time.time() - t)}s, chars/token {len(src[: int(n * p['chars_per_token'])]) / max(real, 1):.2f}")
        best = real
    print(f"[probe] largest surviving prompt: {best} tok (set safe_prompt_tokens a bit below it)")
    return 0


def main():
    profiles = load_profiles()
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    for name in ("estimate", "run", "digest", "probe"):
        s = sub.add_parser(name)
        s.add_argument("-m", "--model", required=True, choices=sorted(profiles))
        if name != "probe":
            s.add_argument("-f", "--files", nargs="*", action="extend", default=[], help="path[:from-to] (repeatable)")
            s.add_argument("-t", "--task", default="")
            s.add_argument("-a", "--agent", default="lean-edit" if name != "digest" else "lean-read")
            s.add_argument("--retries", type=int, default=2, help="kill after this many provider retries")
            s.add_argument("--timeout", type=int, default=1500, help="seconds")
            s.add_argument("--tail", type=int, default=30)
            s.add_argument("--force", action="store_true")
            s.add_argument("--allow", nargs="*", default=[], help="extra files the edit may create/change (e.g. a new test)")
            if name in ("run", "digest"):
                s.add_argument("--legacy-opencode", action="store_true",
                               help="required: this path gives the model OpenCode's tools (see CLAUDE.md)")
        else:
            s.add_argument("--sizes", type=int, nargs="*", default=[2000, 4000, 6000, 8000, 12000, 16000, 24000])
    s = sub.add_parser("task", help="run one .lai task file through the patch pipeline")
    s.add_argument("path")
    s = sub.add_parser("route", help="explain the routing decision for a task file (no model call)")
    s.add_argument("path")
    s = sub.add_parser("test", help="run an allow-listed test preset, print a condensed result")
    s.add_argument("preset")
    s.add_argument("--baseline", action="store_true", help="use/refresh the cached baseline for this tree")
    s = sub.add_parser("ctx", help="print deterministic context slices: @symbol[ in path] | path[:a-b]")
    s.add_argument("specs", nargs="+")
    s.add_argument("--budget", type=int, default=6000)
    s.add_argument("--print", action="store_true", help="print the code, not only the slice list")
    s = sub.add_parser("find", help="read-only: locate code relevant to a question (grep + read model)")
    s.add_argument("query")
    args = ap.parse_args()
    if args.cmd in ("run", "digest") and not args.legacy_opencode:
        ap.error(f"{args.cmd} gives the model OpenCode's file/shell tools; use `task`/`find` instead "
                 "(or --legacy-opencode on the user's explicit request)")
    if args.cmd == "run" and not args.task:
        ap.error("run needs -t")
    if args.cmd in ("task", "route", "test", "ctx", "find"):
        import lai_pipe as lp
        policy = lp.load_policy()
        if args.cmd == "task":
            status, _ = lp.run_task(args.path, profiles, policy)
            return 0 if status == "OK" else 1
        if args.cmd == "route":
            task = lp.parse_task(open(args.path).read())
            print("\n".join(lp.route(task, profiles, policy)[1]))
            return 0
        if args.cmd == "test":
            r = lp.baseline(args.preset, policy, fresh=False) if args.baseline else lp.run_tests(args.preset, policy)
            print(r["summary"] + (" [cached baseline]" if r.get("cached") else ""))
            if r.get("log"):
                print(f"log: {r['log']}")
            return 0 if r["ok"] else 1
        if args.cmd == "ctx":
            for p, a, b, label, text in lp.resolve_context(args.specs, args.budget):
                print(f"{p}:{a}-{b}  ({label}, ~{lp.est_tokens(text)} tok)")
                if args.print:
                    print(text)
            return 0
        print("\n".join(lp.find(args.query, profiles, policy)))
        return 0
    return {"estimate": cmd_estimate, "run": cmd_run, "digest": cmd_digest, "probe": cmd_probe}[args.cmd](args, profiles)


if __name__ == "__main__":
    sys.exit(main())

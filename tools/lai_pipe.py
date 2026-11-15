"""lai pipeline: deterministic routing, context extraction, patch worker, test runner (used by tools/lai.py).

A local model never gets a file system, a shell or the repository: lai sends it a task, read-only
context slices and the exact EDIT slices, and it may only answer with SEARCH/REPLACE blocks. lai
applies them (all or nothing, EDIT files and ranges only), checks the whole repo's git status and the
diff size, runs an allow-listed test preset itself and sends a condensed failure report back for at
most `max_repairs` stateless repairs; on failure it restores the EDIT files. It never commits.

Policy (forbidden paths, tripwire, limits, presets, routing order): tools/lai-policy.json.
Model capabilities and budgets: tools/lai-models.json. Work files: .lai/ (git-excluded).
Standard library only.
"""
import fnmatch, hashlib, json, os, re, subprocess, time, urllib.request
import xml.etree.ElementTree as ET

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
POLICY_PATH = os.path.join(ROOT, "tools", "lai-policy.json")
LAI = os.path.join(ROOT, ".lai")
CODE_GLOBS = ["*.kt", "*.swift"]


def load_policy():
    with open(POLICY_PATH) as f:
        return json.load(f)


def lai_dir(*parts):
    path = os.path.join(LAI, *parts)
    os.makedirs(path if not os.path.splitext(path)[1] else os.path.dirname(path), exist_ok=True)
    return path


def git(*a):
    return subprocess.run(["git", "-C", ROOT, *a], capture_output=True, text=True).stdout


def est_tokens(text, cpt=4.0):
    return int(len(text) / cpt) + 1


def read_lines(path):
    with open(os.path.join(ROOT, path), encoding="utf-8", errors="replace") as f:
        return f.read().split("\n")


def parse_spec(spec):
    """path[:a-b] -> (path, (a, b) | None)."""
    m = re.match(r"^(.*?):(\d+)-(\d+)$", spec.strip())
    return (m.group(1), (int(m.group(2)), int(m.group(3)))) if m else (spec.strip(), None)


# ---------------------------------------------------------------- task contract

TASK_KEYS = ("TASK", "KIND", "EDIT", "CONTEXT", "TEST")


def parse_task(text):
    """`KEY: value` lines; EDIT/CONTEXT take one item per following line. Unknown keys are an error."""
    task, key = {"EDIT": [], "CONTEXT": []}, None
    for raw in text.split("\n"):
        line = raw.rstrip()
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        m = re.match(r"^([A-Z]+):\s*(.*)$", line)
        if m and not raw[:1].isspace():
            key, value = m.group(1), m.group(2).strip()
            if key not in TASK_KEYS:
                raise ValueError(f"unknown task key {key} (allowed: {', '.join(TASK_KEYS)})")
            if key in ("EDIT", "CONTEXT"):
                if value:
                    task[key].append(value)
            else:
                task[key] = value
        elif key in ("EDIT", "CONTEXT"):
            task[key].append(line.strip())
        elif key == "TASK":
            task["TASK"] = (task.get("TASK", "") + "\n" + line.strip()).strip()
        else:
            raise ValueError(f"unexpected line: {line.strip()[:60]}")
    for k in ("TASK", "KIND"):
        if not task.get(k):
            raise ValueError(f"missing {k}")
    if task["KIND"] not in ("read", "edit"):
        raise ValueError("KIND must be read or edit")
    if task["KIND"] == "edit" and (not task["EDIT"] or not task.get("TEST")):
        raise ValueError("an edit task needs EDIT and TEST")
    task["EDIT"] = [parse_spec(e) for e in task["EDIT"]]
    return task


# ---------------------------------------------------------------- policy checks

def forbidden_match(path, policy):
    rel = os.path.normpath(path)
    while rel.startswith("./"):
        rel = rel[2:]
    if rel.startswith("..") or os.path.isabs(rel):
        return "outside-repo"
    return next((p for p in policy["forbidden"] if fnmatch.fnmatch(rel, p)), None)


def tripwire_hits(diff, policy):
    rx = re.compile(policy["tripwire"])
    hits = []
    for line in diff.split("\n"):
        if line[:1] in "+-" and not line.startswith(("+++", "---")):
            hits += rx.findall(line)
    return sorted(set(hits))


def task_diff(snap, context=3):
    """Unified diff of the EDIT files against their content before the task (not against HEAD), + changed lines."""
    import difflib
    out, changed = [], 0
    for path, before in snap.items():
        after = open(os.path.join(ROOT, path), encoding="utf-8").read()
        d = list(difflib.unified_diff(before.splitlines(True), after.splitlines(True), f"a/{path}", f"b/{path}", n=context))
        changed += sum(1 for l in d if l[:1] in "+-" and not l.startswith(("+++", "---")))
        out += d
    return "".join(out), changed


def status_set():
    return set(git("status", "--porcelain", "--untracked-files=all").splitlines())


# ---------------------------------------------------------------- models

def health(profile):
    url = profile.get("health")
    if not url:
        return False, "no health url"
    try:
        with urllib.request.urlopen(url, timeout=5) as r:
            return r.status == 200, f"HTTP {r.status}"
    except Exception as e:
        return False, str(e)[:60]


def chat(profile, system, user, max_tokens=4000):
    """One stateless request to an OpenAI-compatible endpoint (llama.cpp or Ollama /v1). No tools."""
    if profile.get("no_think"):
        user += "\n/no_think"
    body = {"model": profile["server_model"], "max_tokens": max_tokens, "temperature": 0.2,
            "messages": [{"role": "system", "content": system}, {"role": "user", "content": user}],
            "chat_template_kwargs": {"enable_thinking": False}}
    t = time.time()
    req = urllib.request.Request(profile["base_url"] + "/chat/completions", json.dumps(body).encode(),
                                 {"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=profile.get("request_timeout", 1200)) as r:
        d = json.load(r)
    text = d["choices"][0]["message"].get("content") or ""
    text = re.sub(r"<think>.*?</think>", "", text, flags=re.S).strip()
    u = d.get("usage", {})
    return text, u.get("prompt_tokens", 0), u.get("completion_tokens", 0), time.time() - t


# ---------------------------------------------------------------- router

def route(task, profiles, policy, prompt_tokens=None):
    """Deterministic: forbidden paths -> size -> capability -> files -> health -> budget. Returns (name|None, why)."""
    why = []
    for path, _ in task["EDIT"]:
        hit = forbidden_match(path, policy)
        if hit:
            return None, [f"STOP -> Claude: EDIT {path} matches forbidden '{hit}'"]
    for spec in task["CONTEXT"]:
        path = spec.split(" in ")[-1] if spec.startswith("@") else parse_spec(spec)[0]
        hit = None if spec.startswith("@") and " in " not in spec else forbidden_match(path, policy)
        if hit:
            return None, [f"STOP -> Claude: CONTEXT {path} matches forbidden '{hit}'"]
    if task["KIND"] == "edit":
        for path, rng in task["EDIT"]:
            if not os.path.isfile(os.path.join(ROOT, path)):
                return None, [f"STOP -> Claude: EDIT {path} does not exist (new files are not supported)"]
            n = len(read_lines(path))
            if rng is None and n > policy["max_unranged_edit_lines"]:
                return None, [f"STOP -> Claude: EDIT {path} has {n} lines and no range - give a slice"]
    cap = policy["kind_caps"][task["KIND"]]
    for name in policy["prefer"][task["KIND"]]:
        p = profiles.get(name)
        if not p:
            continue
        if cap not in p.get("caps", []):
            why.append(f"{name}: no '{cap}' capability")
            continue
        if task["KIND"] == "edit" and len(task["EDIT"]) > p.get("max_edit_files", 0):
            why.append(f"{name}: {len(task['EDIT'])} EDIT files > max_edit_files {p.get('max_edit_files', 0)}")
            continue
        if prompt_tokens is not None and prompt_tokens > p["safe_prompt_tokens"] - p["reserve_tokens"]:
            why.append(f"{name}: prompt ~{prompt_tokens} tok > budget {p['safe_prompt_tokens'] - p['reserve_tokens']}")
            continue
        ok, h = health(p)
        if not ok:
            why.append(f"{name}: health failed ({h})")
            continue
        size = f", prompt ~{prompt_tokens}/{p['safe_prompt_tokens'] - p['reserve_tokens']} tok" if prompt_tokens else ""
        return name, why + [f"ROUTE {task['KIND']} -> {name} (caps {cap}, files {len(task['EDIT'])}/{p.get('max_edit_files', 0)}{size}, health ok)"]
    return None, why + [f"STOP -> Claude: no healthy profile with '{cap}' fits this task"]


# ---------------------------------------------------------------- context extraction

DEF_RX = r"(fun|func|class|struct|enum|object|interface|protocol|val|var|let|typealias|case)\s+(?:<[^>]*>\s*)?`?{sym}`?\b"


def _strip_code(line):
    line = re.sub(r'"(?:\\.|[^"\\])*"', '""', line)
    return line.split("//", 1)[0]


def block_end(lines, start):
    """Index (1-based) of the line closing the block that starts at `start`, by brace counting."""
    depth, parens, opened = 0, 0, False
    for i in range(start, min(len(lines), start + 160) + 1):
        code = _strip_code(lines[i - 1])
        depth += code.count("{") - code.count("}")
        parens += code.count("(") + code.count("[") - code.count(")") - code.count("]")
        if "{" in code:
            opened = True
        if opened and depth <= 0:
            return i
        if not opened and parens <= 0 and not code.rstrip().endswith(("=", "(", "[", ",", "->", ":", "{")):
            nxt = lines[i] if i < len(lines) else ""
            if not nxt.lstrip().startswith((".", "{", "?:", "&&", "||")):
                return i  # declaration or expression body without braces
    return min(len(lines), start + 120)


def doc_start(lines, start):
    i = start
    while i > 1 and i > start - 25 and re.match(r"^\s*(///|\*|/\*\*|\*/|@\w+|//)", lines[i - 2]):
        i -= 1
    return i


def grep(pattern, paths=None, word=False, regex=True):
    args = ["grep", "-n", "-I"] + (["-w"] if word else []) + (["-E"] if regex else ["-F"]) + ["-e", pattern, "--"]
    out = git(*args, *(paths or CODE_GLOBS))
    hits = []
    for l in out.splitlines():
        m = re.match(r"^(.*?):(\d+):(.*)$", l)
        if m and not m.group(1).startswith("docs/"):
            hits.append((m.group(1), int(m.group(2)), m.group(3)))
    return hits


def symbol_slices(sym, in_path=None):
    """Definition(s), related tests, call sites of a symbol as (path, a, b, label) in priority order."""
    rx = re.compile(DEF_RX.format(sym=re.escape(sym)))
    defs = [h for h in grep(sym, [in_path] if in_path else None, word=True, regex=False) if rx.search(h[2])]
    out, def_lines = [], set()
    for path, n, _ in defs[:4]:
        lines = read_lines(path)
        a, b = doc_start(lines, n), block_end(lines, n)
        out.append((path, a, b, f"definition of {sym}"))
        def_lines.update((path, i) for i in range(a, b + 1))
    calls = [h for h in grep(sym, word=True, regex=False) if (h[0], h[1]) not in def_lines]
    tests = [h for h in calls if re.search(r"(/test/|Tests?/|Tests?\.(kt|swift)$|/tests/)", h[0])]
    for path, n, _ in tests[:4]:
        lines = read_lines(path)
        start = next((i for i in range(n, max(0, n - 60), -1) if re.search(r"\b(fun|func)\s+\w+", lines[i - 1])), n)
        out.append((path, start, block_end(lines, start), f"test using {sym}"))
    for path, n, _ in [c for c in calls if c not in tests][:12]:
        total = len(read_lines(path))
        out.append((path, max(1, n - 3), min(total, n + 3), f"call site of {sym}"))
    return out


def merge(slices):
    merged = []
    for path, a, b, label in slices:
        for m in merged:
            if m[0] == path and a <= m[2] + 2 and b >= m[1] - 2:
                m[1], m[2] = min(m[1], a), max(m[2], b)
                break
        else:
            merged.append([path, a, b, label])
    return [tuple(m) for m in merged]


def resolve_context(specs, budget, cpt=4.0):
    """CONTEXT items -> list of (path, a, b, label, text) within `budget` tokens, priority order kept."""
    raw = []
    for spec in specs:
        if spec.startswith("@"):
            sym, _, in_path = spec[1:].partition(" in ")
            raw += symbol_slices(sym.strip(), in_path.strip() or None)
        else:
            path, rng = parse_spec(spec)
            n = len(read_lines(path))
            a, b = rng or (1, n)
            raw.append((path, a, min(b, n), "explicit"))
    out, used = [], 0
    for path, a, b, label in merge(raw):
        text = "\n".join(read_lines(path)[a - 1:b])
        t = est_tokens(text, cpt)
        if used + t > budget:
            continue
        used += t
        out.append((path, a, b, label, text))
    return out


def format_slices(slices, kind):
    return "".join(f"### {kind} {p}:{a}-{b} ({label})\n{text}\n" for p, a, b, label, text in slices)


# ---------------------------------------------------------------- tests

def _java_home(version):
    try:
        return subprocess.run(["/usr/libexec/java_home", "-v", version], capture_output=True, text=True).stdout.strip() or None
    except OSError:
        return None


def preset(name, policy):
    presets = policy["test_presets"]
    if name in presets:
        return dict(presets[name])
    head, _, arg = name.partition(":")
    tmpl = presets.get(head + ":*")
    if not tmpl or not re.fullmatch(r"[A-Za-z0-9_.]+", arg):
        raise ValueError(f"unknown test preset {name} (allowed: {', '.join(presets)})")
    p = dict(tmpl)
    p["cmd"] = [c.replace("{arg}", arg) for c in tmpl["cmd"]]
    return p


def _rel(path):
    return os.path.relpath(path, ROOT) if os.path.isabs(path) and path.startswith(ROOT) else path


def run_tests(name, policy):
    """Runs an allow-listed preset; returns {ok, summary (few lines), log}."""
    p = preset(name, policy)
    env = dict(os.environ)
    if p.get("java"):
        jh = _java_home(p["java"]) or "/opt/homebrew/opt/openjdk@21"
        env["JAVA_HOME"] = jh
    results = os.path.join(ROOT, p["results"]) if p.get("results") else None
    if results and os.path.isdir(results):
        for f in os.listdir(results):  # stale XML from other classes would be counted
            if f.endswith(".xml"):
                os.remove(os.path.join(results, f))
    t = time.time()
    try:
        r = subprocess.run(p["cmd"], cwd=os.path.join(ROOT, p["cwd"]), env=env, capture_output=True, text=True,
                           timeout=p.get("timeout", 1800))
        out, code = r.stdout + r.stderr, r.returncode
    except subprocess.TimeoutExpired as e:
        out, code = (e.stdout or "") if isinstance(e.stdout, str) else "", -9
    secs = int(time.time() - t)
    log = lai_dir("logs", f"{time.strftime('%Y%m%d-%H%M%S')}-{name.replace(':', '_')}.log")
    with open(log, "w") as f:
        f.write(out)
    compile_errs, failures, counts = [], [], ""
    if p["parser"] in ("junit", "kotlinbuild"):
        for l in out.splitlines():
            m = re.match(r"^e: (?:file://)?(\S+?):(\d+):(\d+) (.*)$", l.strip())
            if m:
                compile_errs.append(f"{_rel(m.group(1))}:{m.group(2)}: {m.group(4)[:160]}")
        if results and os.path.isdir(results):
            total = failed = 0
            for f in sorted(os.listdir(results)):
                if not f.endswith(".xml"):
                    continue
                root = ET.parse(os.path.join(results, f)).getroot()
                total += int(root.get("tests", 0))
                for case in root.iter("testcase"):
                    fail = case.find("failure") if case.find("failure") is not None else case.find("error")
                    if fail is not None:
                        failed += 1
                        msg = (fail.get("message") or fail.text or "").strip().split("\n")[0][:160]
                        cls = case.get("classname", "").split(".")[-1]
                        where = next((ln.strip() for ln in (fail.text or "").splitlines() if cls + ".kt:" in ln), "")
                        where = re.sub(r"^at .*\((.*)\)$", r"\1", where)
                        failures.append(f"{cls}.{case.get('name')}: {msg}" + (f" [{where}]" if where else "")
                                        + source_line(where))
            counts = f"{total - failed}/{failed}" if total else ""
    else:
        for l in out.splitlines():
            m = re.match(r"^(/\S+?):(\d+): error: -\[(\S+) (\S+)\] : (.*)$", l.strip())
            if m:
                failures.append(f"{m.group(3).split('.')[-1]}.{m.group(4)}: {m.group(5)[:160]} [{_rel(m.group(1))}:{m.group(2)}]")
                continue
            m = re.match(r"^(/\S+?):(\d+):(?:\d+:)? error: (.*)$", l.strip())
            if m:
                compile_errs.append(f"{_rel(m.group(1))}:{m.group(2)}: {m.group(3)[:160]}")
        ex = re.findall(r"Executed (\d+) tests?, with (\d+) failures?", out)
        if ex:
            n, f = map(int, ex[-1])
            counts = f"{n - f}/{f}"
        compile_errs = list(dict.fromkeys(compile_errs))
    ok = code == 0 and not failures and not compile_errs
    lines = [f"TEST {name} {'PASS' if ok else 'FAIL'} {counts or '-'} ({secs} s)"]
    if compile_errs:
        lines += ["COMPILE (max 10):"] + [f"  {c}" for c in compile_errs[:10]]
    if failures:
        lines += ["TESTS (max 5):"] + [f"  {x}" for x in failures[:5]]
    if not ok and not compile_errs and not failures:
        tail = [l for l in out.splitlines() if l.strip()][-8:]
        lines += ["OUTPUT (last 8 lines):"] + [f"  {l[:200]}" for l in tail]
    return {"ok": ok, "summary": "\n".join(lines), "log": _rel(log), "counts": counts}


def source_line(where):
    """' -> <code>' for a 'File.kt:N' location, so a bare AssertionError still says which assertion failed."""
    m = re.match(r"^([\w.]+\.(?:kt|swift)):(\d+)$", where or "")
    if not m:
        return ""
    paths = [p for p in git("ls-files", f"*{m.group(1)}").splitlines() if os.path.basename(p) == m.group(1)]
    if len(paths) != 1:
        return ""
    lines = read_lines(paths[0])
    n = int(m.group(2))
    return f" -> {lines[n - 1].strip()[:140]}" if 0 < n <= len(lines) else ""


def tree_key(name):
    h = hashlib.sha1()
    h.update(git("rev-parse", "HEAD").encode())
    h.update(git("diff", "HEAD").encode())
    for f in sorted(git("ls-files", "--others", "--exclude-standard").splitlines()):
        if f.endswith((".kt", ".swift")):
            with open(os.path.join(ROOT, f), "rb") as fh:
                h.update(f.encode() + fh.read())
    h.update(name.encode())
    return h.hexdigest()


def baseline(name, policy, fresh=False):
    """Green/red of the current tree for a preset, cached by tree content."""
    cache_path = lai_dir("cache", "baseline.json")
    cache = json.load(open(cache_path)) if os.path.exists(cache_path) else {}
    key = tree_key(name)
    if not fresh and key in cache:
        return dict(cache[key], cached=True)
    r = run_tests(name, policy)
    cache[key] = {"ok": r["ok"], "summary": r["summary"], "counts": r["counts"]}
    json.dump(cache, open(cache_path, "w"), indent=1)
    return dict(cache[key], cached=False)


# ---------------------------------------------------------------- patch worker

PATCH_RULES = """You are a code-editing worker. You cannot read files or run commands; you only see what is below.
Answer ONLY with one or more edit blocks in exactly this format, nothing else:

<<<<<<< SEARCH path/relative/to/repo/File.kt
exact existing lines (copy them character for character, including indentation)
=======
the new lines
>>>>>>> REPLACE

Rules:
- Put the file path on the SEARCH line. It must be one of the EDIT files below. Never edit anything else.
- SEARCH must match exactly once and lie inside the shown EDIT slice. Keep SEARCH short (3-6 lines) but
  unique. Code is shown WITHOUT line numbers; copy every SEARCH line exactly from the EDIT slice.
- To insert, SEARCH an anchor and repeat it in REPLACE together with the new lines. To append at the end of a
  class or file, SEARCH only its last 2-3 lines.
- Change only what the task needs. Match the surrounding code style and comment density. Do not
  reformat, rename or "improve" anything else.
- If the task cannot be done inside the EDIT slices, answer exactly: CANNOT: <reason>"""

BLOCK = re.compile(r"<<<<<<< SEARCH[ \t]*(\S*)[ \t]*\n(.*?)\n?=======[ \t]*\n(.*?)\n?>>>>>>> REPLACE", re.S)


def nearest_mismatch(search, content):
    """Where a SEARCH that matched nowhere comes closest: (file line, search line, file line text)."""
    s_lines, f_lines = search.split("\n"), content.split("\n")
    best = (0, 0)
    for i in range(0, max(1, len(f_lines) - len(s_lines) + 1)):
        same = sum(1 for k, l in enumerate(s_lines) if i + k < len(f_lines) and f_lines[i + k] == l)
        if same > best[0]:
            best = (same, i)
    if not best[0]:
        return None
    i = best[1]
    for k, l in enumerate(s_lines):
        if i + k >= len(f_lines) or f_lines[i + k] != l:
            return i + k + 1, l, f_lines[i + k] if i + k < len(f_lines) else "<end of file>"
    return None


def apply_blocks(text, ranges):
    """ranges: {path: [a, b] | None}, updated in place as blocks shift lines. All or nothing; returns (n, errors)."""
    if re.match(r"^\s*CANNOT:", text):
        return 0, ["model answered " + text.strip()[:160]]
    blocks = BLOCK.findall(text)
    if not blocks:
        return 0, ["no edit blocks found: each block is '<<<<<<< SEARCH path', the old lines, '=======', the new "
                   "lines, '>>>>>>> REPLACE'" + (f" (answer began: {text.strip()[:80]!r})" if text.strip() else "")]
    files, errors, new_ranges = {}, [], {p: (list(r) if r else None) for p, r in ranges.items()}

    def content(p):
        return files[p] if p in files else open(os.path.join(ROOT, p), encoding="utf-8").read()

    for path, search, replace in blocks:
        if not search.strip():
            errors.append("empty SEARCH")
            continue
        if not path:  # the file is the one EDIT file containing SEARCH exactly once (and no other contains it)
            holders = [p for p in ranges if search in content(p)]
            if len(holders) == 1 and content(holders[0]).count(search) == 1:
                path = holders[0]
            elif not holders and len(ranges) == 1:
                path = next(iter(ranges))  # reported below as "matched 0 times" with the differing line
            else:
                errors.append(f"SEARCH without a path matches {len(holders)} EDIT files: put the path on the SEARCH line")
                continue
        if path not in ranges:
            errors.append(f"REJECTED: {path} is not an EDIT file")
            continue
        c = content(path)
        n = c.count(search)
        if n != 1:
            msg = f"SEARCH matched {n} times in {path}: {search.splitlines()[0][:80]!r}"
            near = nearest_mismatch(search, c) if n == 0 else None
            if near:
                msg += f"; closest at line {near[0]}: your SEARCH has {near[1].strip()[:90]!r} but the file has {near[2].strip()[:90]!r}"
            errors.append(msg)
            continue
        start = c[: c.index(search)].count("\n") + 1
        end = start + search.count("\n")
        rng = new_ranges[path]
        if rng and (start < rng[0] or end > rng[1]):
            errors.append(f"REJECTED: match at {path}:{start}-{end} is outside the EDIT slice {rng[0]}-{rng[1]}")
            continue
        files[path] = c.replace(search, replace, 1)
        if rng:
            rng[1] += replace.count("\n") - search.count("\n")
    if errors:
        return 0, errors
    for path, c in files.items():
        with open(os.path.join(ROOT, path), "w", encoding="utf-8") as f:
            f.write(c)
    ranges.update(new_ranges)
    return len(blocks), []


def edit_slices(ranges):
    out = []
    for path, rng in ranges.items():
        lines = read_lines(path)
        a, b = rng or (1, len(lines))
        out.append((path, a, b, f"EDIT, you may change only these lines; file has {len(lines)} lines",
                    "\n".join(lines[a - 1:b])))
    return out


def run_task(task_path, profiles, policy, log=print):
    """The whole lifecycle for one .lai task file. Returns (status, result_path)."""
    tid = os.path.splitext(os.path.basename(task_path))[0]
    with open(task_path) as f:
        task = parse_task(f.read())
    res = {"id": tid, "kind": task["KIND"], "status": "?", "route": [], "attempts": [], "flags": []}

    def finish(status, extra=""):
        res["status"] = status
        md = render_result(res, extra)
        path = lai_dir("results", f"{tid}.md")
        with open(path, "w") as f:
            f.write(md)
        log(md)
        return status, _rel(path)

    if task["KIND"] != "edit":
        return finish("STOP", "read tasks use `lai.py find` / `digest`, not `task`")
    ranges = {p: (list(r) if r else None) for p, r in task["EDIT"]}
    name, why = route(task, profiles, policy)
    res["route"] = why
    if not name:
        return finish("STOP")
    prof = profiles[name]
    cpt = prof.get("chars_per_token", 4.0)
    budget = prof["safe_prompt_tokens"] - prof["reserve_tokens"] - est_tokens(PATCH_RULES + task["TASK"], cpt) - 800
    ctx = resolve_context(task["CONTEXT"], budget - sum(est_tokens(s[4], cpt) for s in edit_slices(ranges)), cpt)
    for path, *_ in ctx:
        if forbidden_match(path, policy):
            ctx = [c for c in ctx if not forbidden_match(c[0], policy)]
            res["flags"].append(f"context slice from forbidden {path} dropped")
    base = baseline(task["TEST"], policy)
    res["baseline"] = base["summary"].split("\n")[0] + (" (cached)" if base.get("cached") else "")
    if not base["ok"]:
        return finish("STOP", "red before start:\n" + base["summary"])
    before = status_set()
    snap = {p: open(os.path.join(ROOT, p), encoding="utf-8").read() for p in ranges}

    def rollback():
        for p, c in snap.items():
            with open(os.path.join(ROOT, p), "w", encoding="utf-8") as f:
                f.write(c)

    failure = ""
    for attempt in range(policy["max_repairs"] + 1):
        prompt = (f"TASK:\n{task['TASK']}\n\nEDIT files: {', '.join(ranges)}\n\n" + format_slices(ctx, "CONTEXT (read-only)")
                  + "\n" + format_slices(edit_slices(ranges), "EDIT"))
        if failure:
            prompt += f"\nYOUR CHANGES SO FAR ARE APPLIED (the EDIT slices above show them). THEY FAILED:\n{failure}\nFix it with edit blocks."
        rec = {"attempt": attempt, "prompt_tok_est": est_tokens(PATCH_RULES + prompt, cpt)}
        try:
            text, ptok, ctok, secs = chat(prof, PATCH_RULES, prompt)
        except Exception as e:
            rec["error"] = f"model request failed: {str(e)[:120]}"
            res["attempts"].append(rec)
            rollback()
            return finish("FAILED", "the model server failed; EDIT files restored")
        rec.update(prompt_tok=ptok, completion_tok=ctok, model_s=round(secs))
        with open(lai_dir("logs", f"{tid}.answer{attempt}.txt"), "w") as f:
            f.write(text)
        n, errors = apply_blocks(text, ranges)
        rec["blocks"] = n
        if errors:
            rec["patch_errors"] = errors
            res["attempts"].append(rec)
            failure = "PATCH NOT APPLIED (nothing was written):\n" + "\n".join(f"  {e}" for e in errors)
            log(f"[lai] attempt {attempt}: patch rejected: {errors[0]}")
            continue
        # lai writes only EDIT files; anything else changing means a bug or a foreign writer: stop
        changed_outside = sorted(l for l in status_set() - before if l[3:] not in ranges)
        diff, dl = task_diff(snap)
        rec["diff_lines"] = dl
        if changed_outside:
            res["attempts"].append(rec)
            rollback()
            return finish("STOP", "files outside EDIT changed (rolled back): " + ", ".join(changed_outside))
        limit = min(policy["max_diff_lines"], prof.get("max_diff_lines", policy["max_diff_lines"]))
        if dl > limit:
            res["attempts"].append(rec)
            rollback()
            return finish("STOP", f"diff {dl} lines > limit {limit} (rolled back)")
        r = run_tests(task["TEST"], policy)
        rec["test"] = r["summary"].split("\n")[0]
        res["attempts"].append(rec)
        log(f"[lai] attempt {attempt}: {n} blocks applied, {dl} diff lines, {rec['test']}")
        if r["ok"]:
            res["flags"] += [f"SECURITY-TOUCH: {', '.join(tripwire_hits(diff, policy))}"] if tripwire_hits(diff, policy) else []
            dpath = lai_dir("results", f"{tid}.diff")
            with open(dpath, "w") as f:
                f.write(diff)
            res["diff_path"] = _rel(dpath)
            res["files"] = "\n".join(f"{p}: changed" for p in ranges if open(os.path.join(ROOT, p), encoding="utf-8").read() != snap[p])
            return finish("OK")
        failure = r["summary"] + "\nYOUR DIFF SO FAR:\n" + "\n".join(task_diff(snap, 1)[0].splitlines()[:80])
    rollback()
    return finish("FAILED", "repairs exhausted; EDIT files restored\nlast failure:\n" + failure[:1500])


def render_result(res, extra=""):
    lines = [f"# {res['id']}  {res['status']}"]
    lines += [f"route: {w}" for w in res["route"]]
    if res.get("baseline"):
        lines.append(f"baseline: {res['baseline']}")
    for a in res["attempts"]:
        bits = [f"attempt {a['attempt']}"]
        if "prompt_tok" in a:
            bits.append(f"{a['prompt_tok']}/{a['completion_tok']} tok, {a['model_s']} s")
        if "blocks" in a:
            bits.append(f"{a['blocks']} blocks")
        if a.get("patch_errors"):
            bits.append("patch rejected: " + a["patch_errors"][0][:120])
        if "diff_lines" in a:
            bits.append(f"{a['diff_lines']} diff lines")
        if a.get("test"):
            bits.append(a["test"])
        if a.get("error"):
            bits.append(a["error"])
        lines.append("- " + " | ".join(bits))
    if res.get("files"):
        lines.append("files (+/-):")
        lines += [f"  {l}" for l in res["files"].splitlines()]
    lines.append("flags: " + ("; ".join(res["flags"]) if res["flags"] else "none"))
    if res.get("diff_path"):
        lines.append(f"diff: {res['diff_path']}")
    if extra:
        lines.append(extra)
    return "\n".join(lines) + "\n"


# ---------------------------------------------------------------- find (read-only helper)

FIND_RULES = """You help locate code. Below are numbered excerpts found by grep. Answer with at most 8 lines,
each exactly: <path>:<from>-<to> - <reason, max 12 words>
Use only paths and line numbers that appear in the excerpts. No other text."""

STOP_WORDS = {"where", "which", "what", "that", "this", "with", "from", "into", "when", "does", "the", "and", "for", "over"}


def find(query, profiles, policy, log=print):
    q = query.lower()
    dotted = re.findall(r"[a-z]+(?:\.[a-z]+){1,}", q)
    words = [w for w in re.findall(r"[A-Za-z_][A-Za-z0-9_]{3,}", query)
             if w.lower() not in STOP_WORDS | {"android", "phone", "macos", "mac"}]
    terms = list(dict.fromkeys(dotted + words))
    if not terms:
        return ["no search terms in the query"]
    platform = ("android" if re.search(r"\b(android|phone|kotlin)\b", q) else
                "macos" if re.search(r"\b(mac|macos|swift)\b", q) else None)
    globs = {"android": ["android/*.kt", "features/*/android/*.kt", "features/*/tests/android/*.kt"],
             "macos": ["macos/*.swift", "features/*/macos/*.swift", "features/*/tests/macos/*.swift"]}.get(platform)
    hits = [h for h in grep("|".join(re.escape(t) for t in terms), globs, word=False) if not forbidden_match(h[0], policy)]
    lines_cache, scored = {}, []
    for path, n, _ in hits:
        lines = lines_cache.setdefault(path, read_lines(path))
        a, b = max(1, n - 4), min(len(lines), n + 4)
        window = "\n".join(lines[a - 1:b]).lower()
        scored.append((sum(1 for t in terms if t.lower() in window), path, a, b))
    scored.sort(key=lambda x: (-x[0], x[1], x[2]))
    excerpts = merge([(p, a, b, "grep") for _, p, a, b in scored[:60]])[:30]
    task = {"KIND": "read", "EDIT": [], "CONTEXT": []}
    name, why = route(task, profiles, policy)
    fallback = [f"{p}:{a}-{b} - grep hit" for p, a, b, _ in excerpts[:8]]
    if not name:
        return why + fallback
    prof = profiles[name]
    cpt = prof.get("chars_per_token", 4.0)
    budget = prof["safe_prompt_tokens"] - prof["reserve_tokens"] - 600
    body, used = "", 0
    for p, a, b, _ in excerpts:
        lines = read_lines(p)
        chunk = f"### {p}:{a}-{b}\n" + "\n".join(f"{i}: {lines[i - 1]}" for i in range(a, b + 1)) + "\n"
        if used + est_tokens(chunk, cpt) > budget:
            break
        body, used = body + chunk, used + est_tokens(chunk, cpt)
    try:
        text, *_ = chat(prof, FIND_RULES, f"QUESTION: {query}\n\n{body}", max_tokens=600)
    except Exception as e:
        return why + [f"{name} failed ({str(e)[:60]}); grep candidates:"] + fallback
    valid, shown = [], {(p, a, b) for p, a, b, _ in excerpts}
    for line in text.splitlines():
        m = re.match(r"^\s*[-*]?\s*`?([\w./-]+):(\d+)-(\d+)`?\s*[-:]\s*(.+)$", line)
        if not m:
            continue
        p, a, b = m.group(1), int(m.group(2)), int(m.group(3))
        if any(p == sp and sa <= a <= b <= sb for sp, sa, sb in shown):
            valid.append(f"{p}:{a}-{b} - {m.group(4).strip()[:100]}")
    return why + (valid[:8] if valid else [f"{name} gave no valid locations; grep candidates:"] + fallback)

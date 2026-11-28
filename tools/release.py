#!/usr/bin/env python3 -I
"""Telun release tool. Policy: docs/releasing.md. Run it through ./release.sh.

  ./release.sh status                              version files, latest Telun tag, worktree
  ./release.sh patch|minor|major  [--release]      next stable release
  ./release.sh dev|rc [patch|minor|major] [--release]
                                                   next dev / release candidate (a level starts a series)
  ./release.sh stable             [--release]      finish the current dev/rc series as a stable release
  ./release.sh check [vTAG]                        version files agree with each other (and the tag)

Without --release (or with --prepare) nothing is written: the plan is printed. --release writes the
version files, commits only them and creates an annotated tag. It refuses a dirty worktree, never runs
`git add .`, never stashes, resets or pushes.

Source of truth: the chain of Telun tags v<semver>. The version files are what the builds read; each tag
points at the commit that set them. versionCode: +1 for every tag, starting at 100. Before the first
Telun tag the base is the fixed TELUN_BASELINE; the pre-Telun (upstream) values in the files are history.
"""
import os
import re
import subprocess
import sys

FIRST_TELUN_CODE = 100
TELUN_BASELINE = (0, 6, 0, None, None)  # the 0.6 line is pre-Telun history; the first Telun minor is 0.7.0
VERSION_FILE = "version.properties"
PLISTS = ("macos/Resources/Info.plist", "macos/ShareExtension/Info.plist")
METADATA = (VERSION_FILE,) + PLISTS
SEMVER = re.compile(r"^(\d+)\.(\d+)\.(\d+)(?:-(dev|rc)\.([1-9]\d*))?$")
PRE_ORDER = {"dev": 0, "rc": 1}


class ReleaseError(Exception):
    pass


# ---- versions: (major, minor, patch, pre, n); pre is None, "dev" or "rc" ---------------------------

def parse(name):
    m = SEMVER.match(name)
    if not m:
        raise ReleaseError(f"not a Telun version: {name!r} (X.Y.Z, X.Y.Z-dev.N or X.Y.Z-rc.N)")
    major, minor, patch, pre, n = m.groups()
    return int(major), int(minor), int(patch), pre, int(n) if n else None


def fmt(v):
    major, minor, patch, pre, n = v
    return f"{major}.{minor}.{patch}" + (f"-{pre}.{n}" if pre else "")


def precedence(v):
    """SemVer order: 0.7.0-dev.1 < 0.7.0-dev.2 < 0.7.0-rc.1 < 0.7.0 < 0.7.1-dev.1."""
    major, minor, patch, pre, n = v
    return major, minor, patch, PRE_ORDER[pre] if pre else 2, n or 0


def bump(v, level):
    major, minor, patch = v[:3]
    if level == "major":
        return major + 1, 0, 0
    if level == "minor":
        return major, minor + 1, 0
    if level == "patch":
        return major, minor, patch + 1
    raise ReleaseError(f"unknown level {level!r} (patch, minor or major)")


def next_version(base, kind, level=None):
    """The version after `base` for a command. Raises instead of guessing when the step is ambiguous."""
    core, pre, n = base[:3], base[3], base[4]
    if kind in ("patch", "minor", "major"):
        if pre:
            raise ReleaseError(f"{fmt(base)} is unfinished: release it with `stable`, or continue with dev/rc")
        return bump(base, kind) + (None, None)
    if kind == "stable":
        if not pre:
            raise ReleaseError(f"{fmt(base)} is already stable; `stable` finishes a dev/rc series")
        return core + (None, None)
    if kind in ("dev", "rc"):
        if level:
            if pre:
                raise ReleaseError(f"{fmt(base)} is unfinished: finish it with `stable` before starting another")
            return bump(base, level) + (kind, 1)
        if not pre:
            raise ReleaseError(f"{fmt(base)} is stable: say which release this {kind} is for ({kind} patch|minor|major)")
        if kind == pre:
            return core + (kind, n + 1)
        if kind == "rc":  # dev series → first release candidate of the same version
            return core + ("rc", 1)
        raise ReleaseError(f"{fmt(base)}: a dev build cannot follow a release candidate")
    raise ReleaseError(f"unknown command {kind!r}")


def next_code(*known_codes):
    """Strictly above every Telun code seen; codes below 100 (pre-Telun) never count."""
    return max([FIRST_TELUN_CODE - 1] + [c for c in known_codes if c is not None and c >= FIRST_TELUN_CODE]) + 1


# ---- repository ------------------------------------------------------------------------------------

class Repo:
    def __init__(self, root):
        self.root = root

    def git(self, *args, check=True):
        r = subprocess.run(["git", "-C", self.root, *args], capture_output=True, text=True)
        if check and r.returncode != 0:
            raise ReleaseError(f"git {' '.join(args)}: {r.stderr.strip()}")
        return r.stdout

    def read(self, rel):
        with open(os.path.join(self.root, rel), encoding="utf-8") as f:
            return f.read()

    def write(self, rel, text):
        with open(os.path.join(self.root, rel), "w", encoding="utf-8") as f:
            f.write(text)

    def file_version(self, text=None):
        props = dict(re.findall(r"^(VERSION_NAME|VERSION_CODE)=(.*)$", self.read(VERSION_FILE) if text is None else text, re.M))
        if "VERSION_NAME" not in props or "VERSION_CODE" not in props:
            raise ReleaseError(f"{VERSION_FILE} needs VERSION_NAME and VERSION_CODE")
        try:
            return props["VERSION_NAME"].strip(), int(props["VERSION_CODE"])
        except ValueError:
            raise ReleaseError(f"{VERSION_FILE}: VERSION_CODE must be an integer")

    def telun_tags(self):
        """Telun release tags (v<semver>), highest first. Other tags (backup/…, photo-sync-…) are ignored."""
        tags = []
        for t in self.git("tag", "--list", "v*").split():
            try:
                tags.append((parse(t[1:]), t))
            except ReleaseError:
                pass
        return sorted(tags, key=lambda x: precedence(x[0]), reverse=True)

    def code_at(self, tag):
        text = self.git("show", f"{tag}:{VERSION_FILE}", check=False)
        try:
            return self.file_version(text)[1] if text else None
        except ReleaseError:
            return None

    def dirty(self):
        out = self.git("status", "--porcelain", "--untracked-files=all")
        return [line[3:] for line in out.splitlines() if line.strip()]

    def plist_versions(self, rel):
        text = self.read(rel)
        short = re.search(r"<key>CFBundleShortVersionString</key>\s*<string>([^<]*)</string>", text)
        build = re.search(r"<key>CFBundleVersion</key>\s*<string>([^<]*)</string>", text)
        if not short or not build:
            raise ReleaseError(f"{rel}: CFBundleShortVersionString/CFBundleVersion not found")
        return short.group(1), build.group(1)


def set_property(text, key, value):
    new, n = re.subn(rf"^{key}=.*$", f"{key}={value}", text, flags=re.M)
    if n != 1:
        raise ReleaseError(f"{VERSION_FILE}: expected exactly one {key}")
    return new


def set_plist(text, key, value):
    new, n = re.subn(rf"(<key>{key}</key>\s*<string>)[^<]*(</string>)", rf"\g<1>{value}\g<2>", text)
    if n != 1:
        raise ReleaseError(f"plist: expected exactly one {key}")
    return new


# ---- commands --------------------------------------------------------------------------------------

def plan(repo, kind, level=None):
    file_name, file_code = repo.file_version()
    tags = repo.telun_tags()
    base = tags[0][0] if tags else TELUN_BASELINE
    target = next_version(base, kind, level)
    tag = f"v{fmt(target)}"
    if any(t == tag for _, t in tags) or repo.git("tag", "--list", tag).strip():
        raise ReleaseError(f"{tag} already exists; versions are never reused")
    code = next_code(file_code, *(repo.code_at(t) for _, t in tags))
    return {"from_name": file_name, "from_code": file_code, "base": tags[0][1] if tags else None,
            "name": fmt(target), "code": code, "tag": tag}


def write_metadata(repo, name, code):
    repo.write(VERSION_FILE, set_property(set_property(repo.read(VERSION_FILE), "VERSION_NAME", name),
                                          "VERSION_CODE", code))
    for rel in PLISTS:
        repo.write(rel, set_plist(set_plist(repo.read(rel), "CFBundleShortVersionString", name),
                                  "CFBundleVersion", str(code)))


def check(repo, tag=None):
    """Problems as a list; empty means the version files agree (and match the tag, if given)."""
    name, code = repo.file_version()
    problems = []
    try:
        parse(name)
    except ReleaseError as e:
        problems.append(str(e))
    for rel in PLISTS:
        short, build = repo.plist_versions(rel)
        if short != name or build != str(code):
            problems.append(f"{rel}: {short} ({build}) ≠ {VERSION_FILE}: {name} ({code})")
    if tag is not None:
        if tag != f"v{name}":
            problems.append(f"tag {tag} ≠ v{name} in {VERSION_FILE}")
        if code < FIRST_TELUN_CODE:
            problems.append(f"versionCode {code} is pre-Telun; a Telun tag needs ≥ {FIRST_TELUN_CODE}")
    return problems


def run(repo, argv, out=print):
    flags = {a for a in argv if a.startswith("--")}
    args = [a for a in argv if not a.startswith("--")]
    if flags - {"--prepare", "--release"} or not args or {"--prepare", "--release"} <= flags:
        raise ReleaseError("usage:\n" + __doc__.split("\n\n")[1])
    cmd = args[0]

    if cmd == "status":
        name, code = repo.file_version()
        tags = repo.telun_tags()
        out(f"version files:   {name} (versionCode {code})")
        out(f"latest Telun tag: {tags[0][1] if tags else 'none yet (first Telun release: versionCode 100)'}")
        out(f"branch:          {repo.git('branch', '--show-current').strip() or 'detached HEAD'}")
        dirty = repo.dirty()
        out(f"worktree:        {'clean' if not dirty else f'{len(dirty)} uncommitted path(s)'}")
        return 0

    if cmd == "check":
        problems = check(repo, args[1] if len(args) > 1 else None)
        for p in problems:
            out(f"MISMATCH: {p}")
        if not problems:
            out("OK: version files agree" + (f" with {args[1]}" if len(args) > 1 else ""))
        return 1 if problems else 0

    if cmd not in ("patch", "minor", "major", "stable", "dev", "rc"):
        raise ReleaseError(f"unknown command {cmd!r}")
    level = args[1] if cmd in ("dev", "rc") and len(args) > 1 else None
    p = plan(repo, cmd, level)
    out(f"Version:     {p['from_name']} → {p['name']}" + (f"   (after {p['base']})" if p["base"] else "   (first Telun tag)"))
    out(f"versionCode: {p['from_code']} → {p['code']}")
    out(f"Tag:         {p['tag']}")
    out(f"Files:       {', '.join(METADATA)}")
    dirty = repo.dirty()

    if "--release" not in flags:
        out("Plan only, nothing changed. Run the same command with --release to commit and tag.")
        if dirty:
            out(f"Note: {len(dirty)} uncommitted path(s); --release would refuse.")
        return 0

    if dirty:
        out("REFUSED: the worktree has uncommitted changes. Commit or stash them yourself, then retry:")
        for f in dirty:
            out(f"  {f}")
        return 2
    if not repo.git("branch", "--show-current").strip():
        raise ReleaseError("detached HEAD: release from a branch")

    write_metadata(repo, p["name"], p["code"])
    problems = check(repo, p["tag"])
    if problems:
        raise ReleaseError("version files disagree after writing: " + "; ".join(problems))
    repo.git("add", "--", *METADATA)  # exactly the version files, never `git add .`
    staged = set(repo.git("diff", "--cached", "--name-only").split())
    if staged - set(METADATA):
        raise ReleaseError(f"unexpected staged files: {sorted(staged - set(METADATA))}")
    repo.git("commit", "-q", "-m", f"release: {p['tag']} (versionCode {p['code']})")
    repo.git("tag", "-a", p["tag"], "-m", f"Telun {p['name']} (versionCode {p['code']})")
    out(f"Committed and tagged {p['tag']}. Nothing was pushed. To publish: git push origin HEAD {p['tag']}")
    return 0


def main():
    root = subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True).stdout.strip()
    try:
        sys.exit(run(Repo(root or os.getcwd()), sys.argv[1:]))
    except ReleaseError as e:
        print(f"release: {e}", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()

#!/usr/bin/env python3 -I
"""Telun test builds: build, name, describe and index them. Run it through ./build.sh.

  ./build.sh android [--install] [--serial S] [--note TEXT] [--focus TEXT] [--device NAME]
  ./build.sh macos   [--note TEXT] [--focus TEXT] [--device NAME]
  ./build.sh index                                  rewrite <builds>/README.md from the manifests
  ./build.sh adopt <file> --platform P --branch B --commit SHA --date YYYY-MM-DD [--version V] [--note TEXT]
                                                    move an existing artifact into the scheme

A build is named by its technical identity only, the same on both platforms:
  Telun-<Android|macOS>-<branch>-<type>-<YYYY-MM-DD>-<sha>[-dirty][-N].<apk|app>
and lands in <builds>/<android|macos>/ next to <name>.json (its manifest: version, branch, commit,
date, type, the commits since the previous build of that platform and branch, notes, test focus).
<builds>/README.md is generated from the manifests; never edit it by hand.

<builds> is $TELUN_BUILDS_DIR, else `builds/` beside the folder that holds the repository's main
worktree (~/projekty/telun/builds for ~/projekty/telun/code/<repo>). Nothing is ever overwritten
(a second build of the same commit on the same day gets -2), nothing is deleted, Git is only read.
Release artifacts (signed APK, DMG) come from ./release.sh and CI, not from here (docs/releasing.md).
"""
import argparse
import datetime
import json
import os
import re
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PLATFORMS = {"android": ("Android", "apk"), "macos": ("macOS", "app")}
ANDROID_APK = "android/app/build/outputs/apk/debug/app-debug.apk"
MACOS_APP = "macos/.build/debug/Telun.app"
MAX_CHANGES = 30


class BuildError(Exception):
    pass


# ---- names ------------------------------------------------------------------------------------------

def slug(branch):
    """A branch as a filename part: feature/notch-x -> feature-notch-x (only [A-Za-z0-9._-])."""
    value = re.sub(r"[^A-Za-z0-9._-]+", "-", branch).strip("-.")
    return value or "detached"


def artifact_name(platform, branch, kind, date, sha, dirty=False):
    label, _ = PLATFORMS[platform]
    return f"Telun-{label}-{slug(branch)}-{kind}-{date}-{sha}" + ("-dirty" if dirty else "")


def free_path(directory, stem, extension):
    """<stem>.<ext>, else <stem>-2.<ext>, -3 …: an existing artifact or manifest is never replaced."""
    n = 1
    while True:
        name = stem if n == 1 else f"{stem}-{n}"
        if not any(os.path.exists(os.path.join(directory, name + suffix)) for suffix in (f".{extension}", ".json")):
            return os.path.join(directory, f"{name}.{extension}")
        n += 1


# ---- repository facts (read only) -------------------------------------------------------------------

def git(*args, cwd=None):
    result = subprocess.run(["git", *args], cwd=cwd or ROOT, capture_output=True, text=True)
    if result.returncode != 0:
        raise BuildError(f"git {' '.join(args)}: {result.stderr.strip()}")
    return result.stdout.strip()


def builds_dir():
    if os.environ.get("TELUN_BUILDS_DIR"):
        return os.path.abspath(os.path.expanduser(os.environ["TELUN_BUILDS_DIR"]))
    common = os.path.abspath(os.path.join(ROOT, git("rev-parse", "--git-common-dir")))
    worktree = os.path.dirname(common)  # <workspace>/code/<repo>/.git -> <workspace>/code/<repo>
    return os.path.join(os.path.dirname(os.path.dirname(worktree)), "builds")


def version_name():
    with open(os.path.join(ROOT, "version.properties"), encoding="utf-8") as handle:
        for line in handle:
            key, _, value = line.strip().partition("=")
            if key == "VERSION_NAME":
                return value.strip()
    raise BuildError("version.properties has no VERSION_NAME")


def repo_state():
    branch = git("rev-parse", "--abbrev-ref", "HEAD")
    return {
        "branch": "detached" if branch == "HEAD" else branch,
        "commit": git("rev-parse", "--short=7", "HEAD"),
        "commit_full": git("rev-parse", "HEAD"),
        "dirty": bool(git("status", "--porcelain", "--untracked-files=no")),
    }


def changes_since(previous_commit, commit):
    """Commit subjects since the previous build of this platform and branch (newest first)."""
    if not previous_commit:
        return []
    try:
        log = git("log", "--no-merges", "--format=%h %s", f"{previous_commit}..{commit}")
    except BuildError:
        return []  # the previous commit is gone (rebased): no list rather than a wrong one
    lines = [line for line in log.splitlines() if line]
    return lines[:MAX_CHANGES] + ([f"… and {len(lines) - MAX_CHANGES} more"] if len(lines) > MAX_CHANGES else [])


# ---- manifests and index ----------------------------------------------------------------------------

def manifests(root):
    found = []
    for platform in PLATFORMS:
        directory = os.path.join(root, platform)
        if not os.path.isdir(directory):
            continue
        for name in os.listdir(directory):
            if name.endswith(".json"):
                with open(os.path.join(directory, name), encoding="utf-8") as handle:
                    found.append(json.load(handle))
    return sorted(found, key=lambda m: (m.get("built_at", m["date"]), m["file"]), reverse=True)


def previous_build(root, platform, branch):
    for manifest in manifests(root):
        if manifest["platform"] == PLATFORMS[platform][0] and manifest["branch"] == branch:
            return manifest
    return None


def write_manifest(path, manifest):
    with open(path, "x", encoding="utf-8") as handle:  # "x": never over an existing one
        json.dump(manifest, handle, indent=2, ensure_ascii=False)
        handle.write("\n")


def render_index(items, legacy=()):
    out = ["# Telun test builds", "",
           "Generated by `./build.sh` from the `*.json` manifests next to each build. Do not edit by hand:",
           "the next build rewrites this file. Newest first.", "",
           "Name: `Telun-<platform>-<branch>-<type>-<date>-<commit>`; the version in the app is",
           "`<version>+g<commit>` (Android: Settings ▸ Apps ▸ Telun; Mac: About Telun).", ""]
    if not items:
        out += ["No builds yet.", ""]
    for m in items:
        out.append(f"## {m['platform']} · {m['branch']} · {m['date']} · {m['commit']}" + (" · dirty" if m.get("dirty") else ""))
        out.append("")
        out.append(f"- File: `{m['platform_dir']}/{m['file']}`")
        out.append(f"- Version: {m.get('version') or 'unknown'} ({m['type']})")
        for note in m.get("notes", []):
            out.append(f"- Note: {note}")
        if m.get("test", {}).get("devices"):
            out.append("- Test on: " + ", ".join(m["test"]["devices"]))
        if m.get("test", {}).get("focus"):
            out.append("- Test focus: " + "; ".join(m["test"]["focus"]))
        if m.get("changes"):
            since = m.get("changes_since")
            out.append(f"- Changes since {since}:" if since else "- Changes:")
            out += [f"  - {line}" for line in m["changes"]]
        out.append("")
    if legacy:
        out += ["## Not in the scheme", "", "Files in this folder without a manifest (left as they are):", ""]
        out += [f"- `{name}`" for name in legacy] + [""]
    return "\n".join(out)


def write_index(root):
    legacy = sorted(name for name in os.listdir(root) if name not in ("README.md", ".DS_Store", *PLATFORMS))
    path = os.path.join(root, "README.md")
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(render_index(manifests(root), legacy))
    return path


# ---- building ---------------------------------------------------------------------------------------

def java_env():
    env = dict(os.environ)
    if not env.get("JAVA_HOME"):
        result = subprocess.run(["/usr/libexec/java_home", "-v", "21"], capture_output=True, text=True)
        if result.returncode == 0 and result.stdout.strip():
            env["JAVA_HOME"] = result.stdout.strip()
        elif os.path.isdir("/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home"):
            env["JAVA_HOME"] = "/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home"
    return env


def run(command, cwd, env=None):
    print("$ " + " ".join(command), flush=True)
    if subprocess.run(command, cwd=cwd, env=env).returncode != 0:
        raise BuildError(f"command failed: {' '.join(command)}")


def build(platform):
    """Builds in this worktree and returns the artifact. A failed build stops here (exit status is
    checked, output is not filtered); an up-to-date Gradle/SwiftPM build is still this commit's."""
    if platform == "android":
        run(["./gradlew", ":app:assembleDebug"], cwd=os.path.join(ROOT, "android"), env=java_env())
        artifact = os.path.join(ROOT, ANDROID_APK)
    else:
        run(["./build-app.sh"], cwd=os.path.join(ROOT, "macos"))
        artifact = os.path.join(ROOT, MACOS_APP)
    if not os.path.exists(artifact):
        raise BuildError(f"no artifact at {artifact}")
    return artifact


def copy_artifact(source, target):
    if os.path.isdir(source):
        run(["ditto", source, target], cwd=ROOT)  # keeps the .app's signature and symlinks
    else:
        shutil.copy2(source, target)


def make(platform, notes=(), focus=(), devices=(), install=False, serial=None, now=None):
    state = repo_state()
    root = builds_dir()
    directory = os.path.join(root, platform)
    os.makedirs(directory, exist_ok=True)
    artifact = build(platform)
    now = now or datetime.datetime.now()
    date = now.strftime("%Y-%m-%d")
    label, extension = PLATFORMS[platform]
    target = free_path(directory, artifact_name(platform, state["branch"], "debug", date, state["commit"], state["dirty"]), extension)
    previous = previous_build(root, platform, state["branch"])
    copy_artifact(artifact, target)
    version = version_name()
    manifest = {
        "product": "Telun",
        "platform": label,
        "platform_dir": platform,
        "file": os.path.basename(target),
        "branch": state["branch"],
        "commit": state["commit"],
        "commit_full": state["commit_full"],
        "dirty": state["dirty"],
        "version": f"{version}+g{state['commit']}",
        "type": "debug",
        "date": date,
        "built_at": now.isoformat(timespec="seconds"),
        "changes_since": previous["commit"] if previous else None,
        "changes": changes_since(previous and (previous.get("commit_full") or previous["commit"]), state["commit_full"]),
        "notes": list(notes),
        "test": {"devices": list(devices), "focus": list(focus)},
    }
    write_manifest(os.path.splitext(target)[0] + ".json", manifest)
    index = write_index(root)
    print(f"build:  {target}\nindex:  {index}")
    if install:
        adb = shutil.which("adb") or os.path.expanduser("~/Library/Android/sdk/platform-tools/adb")
        run([adb, *(["-s", serial] if serial else []), "install", "-r", target], cwd=ROOT)
    return target


def adopt(path, platform, branch, commit, date, notes=(), version=None):
    """Moves an artifact built before this tool into the scheme, with a manifest saying so."""
    if platform not in PLATFORMS:
        raise BuildError(f"platform must be one of {', '.join(PLATFORMS)}")
    if not os.path.exists(path):
        raise BuildError(f"no such file: {path}")
    datetime.date.fromisoformat(date)
    root = builds_dir()
    directory = os.path.join(root, platform)
    os.makedirs(directory, exist_ok=True)
    label, extension = PLATFORMS[platform]
    target = free_path(directory, artifact_name(platform, branch, "debug", date, commit), extension)
    shutil.move(path, target)
    write_manifest(os.path.splitext(target)[0] + ".json", {
        "product": "Telun", "platform": label, "platform_dir": platform, "file": os.path.basename(target),
        "branch": branch, "commit": commit, "commit_full": None, "dirty": False,
        "version": version, "type": "debug", "date": date, "built_at": f"{date}T00:00:00",
        "changes_since": None, "changes": [], "notes": ["adopted: built before ./build.sh", *notes],
        "test": {"devices": [], "focus": []},
    })
    write_index(root)
    print(f"adopted: {target}")
    return target


def main(argv=None):
    parser = argparse.ArgumentParser(prog="./build.sh", description="Telun test builds (tools/build.py).")
    sub = parser.add_subparsers(dest="command", required=True)
    for platform in PLATFORMS:
        p = sub.add_parser(platform)
        p.add_argument("--note", action="append", default=[], help="a line for the manifest and index")
        p.add_argument("--focus", action="append", default=[], help="what to test")
        p.add_argument("--device", action="append", default=[], help="a device to test on")
        if platform == "android":
            p.add_argument("--install", action="store_true", help="adb install -r the new build")
            p.add_argument("--serial", help="adb device serial")
    sub.add_parser("index")
    a = sub.add_parser("adopt")
    a.add_argument("file")
    a.add_argument("--platform", required=True, choices=sorted(PLATFORMS))
    a.add_argument("--branch", required=True)
    a.add_argument("--commit", required=True)
    a.add_argument("--date", required=True)
    a.add_argument("--note", action="append", default=[])
    a.add_argument("--version", help="the version the app shows, e.g. 0.6.0-rc.3+g24d66ae")
    args = parser.parse_args(argv)
    try:
        if args.command in PLATFORMS:
            make(args.command, args.note, args.focus, args.device,
                 install=getattr(args, "install", False), serial=getattr(args, "serial", None))
        elif args.command == "index":
            print(write_index(builds_dir()))
        else:
            adopt(os.path.abspath(args.file), args.platform, args.branch, args.commit, args.date, args.note, args.version)
    except BuildError as error:
        print(f"build: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

"""Fail CI when a security-relevant invariant of the transport or the Android manifest changes without a deliberate baseline update."""

import json
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET

ANDROID = "{http://schemas.android.com/apk/res/android}"
ROOT = Path(__file__).resolve().parent.parent
BASELINE = Path(__file__).resolve().parent / "security-baseline.json"
MANIFEST = "android/app/src/main/AndroidManifest.xml"
SOURCE_DIRS = ("android", "app", "core", "features", "macos", "platform", "protocol", "ui", "Sources")
SKIPPED = {"build", ".build", ".gradle", "test", "androidTest", "Tests", "experiments"}
# The single place where the platform accepts any certificate: tls.auth proves the identity afterwards (wire.md section 2).
ACCEPT_ANY_FILES = {
    "platform/android/tls-transport/src/main/kotlin/dev/telun/core/tlstransport/TlsContextFactory.kt",
    "platform/macos/tls-transport/Sources/TelunTlsTransport/TlsTransportParameters.swift",
}


# REL-29 (owner 2026-12-20): KVM, screen share and BT call are Labs only. Their components live in android/app/src/debug/AndroidManifest.xml,
# so the main manifest (the release APK) must name none of them; permissions are covered by the baseline, services are not.
LABS_ONLY_COMPONENTS = (
    "TelunInputMethodService", "ScreenCaptureService", "mediaProjection", "BIND_INPUT_METHOD",
    "WebHandoffPocService", "BooksHandoffTileService",  # REL-32: Web Handoff is Labs only
)


def manifest_facts(text):
    root = ET.fromstring(text)
    app = root.find("application")
    exported = sorted(
        f"{element.tag}:{element.get(ANDROID + 'name')}"
        for element in app.iter()
        if element.get(ANDROID + "exported") == "true"
    )
    return {
        "permissions": sorted(p.get(ANDROID + "name") for p in root.findall("uses-permission")),
        "exported": exported,
        "allowBackup": app.get(ANDROID + "allowBackup"),
        "usesCleartextTraffic": app.get(ANDROID + "usesCleartextTraffic"),
        "debuggable": app.get(ANDROID + "debuggable"),
    }


def manifest_problems(text, baseline):
    facts = manifest_facts(text)
    problems = []
    if facts["allowBackup"] != "false":
        problems.append("android:allowBackup must be false")
    if facts["usesCleartextTraffic"] == "true":
        problems.append("android:usesCleartextTraffic must not be true")
    if facts["debuggable"] == "true":
        problems.append("android:debuggable must not be true")
    for key, label in (("permissions", "permission"), ("exported", "exported component")):
        added = sorted(set(facts[key]) - set(baseline[key]))
        removed = sorted(set(baseline[key]) - set(facts[key]))
        problems += [f"new {label} not in ci/security-baseline.json: {item}" for item in added]
        problems += [f"{label} left the manifest, update ci/security-baseline.json: {item}" for item in removed]
    problems += [f"{name} is Labs only (REL-29): declare it in android/app/src/debug/AndroidManifest.xml" for name in LABS_ONLY_COMPONENTS if name in text]
    return problems


KOTLIN_RULES = (
    (re.compile(r"\bX509(?:Extended)?TrustManager\b"), "a TrustManager"),
    (re.compile(r"\bHostnameVerifier\b|\bALLOW_ALL_HOSTNAME_VERIFIER\b|\bsetHostnameVerifier\b"), "a HostnameVerifier"),
)
SWIFT_RULES = (
    (re.compile(r"sec_protocol_options_set_verify_block"), "a custom certificate verify block"),
    (re.compile(r"NSAllowsArbitraryLoads"), "NSAllowsArbitraryLoads"),
)


def code_problems(path, text):
    problems = []
    rules = KOTLIN_RULES if path.endswith((".kt", ".java")) else SWIFT_RULES if path.endswith(".swift") else ()
    if path not in ACCEPT_ANY_FILES:
        problems += [f"{path}: {label} outside the audited TLS files" for pattern, label in rules if pattern.search(text)]
    for version in re.findall(r"SSLContext\.getInstance\(\s*\"([^\"]*)\"", text):
        if version != "TLSv1.3":
            problems.append(f"{path}: SSLContext.getInstance(\"{version}\") must be TLSv1.3")
    for call in re.findall(r"sec_protocol_options_set_(m(?:in|ax))_tls_protocol_version\([^,]*,\s*([^)]*)\)", text):
        if call[1].strip() != ".TLSv13":
            problems.append(f"{path}: TLS {call[0]}imum version must be .TLSv13")
    return problems


def source_files():
    for directory in SOURCE_DIRS:
        base = ROOT / directory
        if not base.is_dir():
            continue
        for path in base.rglob("*"):
            relative = path.relative_to(ROOT)
            if path.suffix in {".kt", ".java", ".swift", ".plist"} and path.is_file() and not SKIPPED & set(relative.parts):
                yield relative.as_posix(), path


def main():
    baseline = json.loads(BASELINE.read_text())
    problems = manifest_problems((ROOT / MANIFEST).read_text(), baseline)
    for relative, path in source_files():
        problems += code_problems(relative, path.read_text(errors="replace"))
    for problem in problems:
        print(f"FAIL {problem}")
    if problems:
        return 1
    print("security invariants hold")
    return 0


if __name__ == "__main__":
    sys.exit(main())

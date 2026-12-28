"""Fail CI on CodeQL High/Critical security findings or error-level quality findings."""

import json
import math
from pathlib import Path
import sys


def blocking_findings(report):
    return [rule for rule, _, _ in blocking_locations(report)]


def blocking_locations(report):
    """The blocking findings as (ruleId, repo-relative path, line); path and line are None if SARIF has no location."""
    runs = report.get("runs")
    if not isinstance(runs, list) or not runs:
        raise ValueError("SARIF has no analysis runs")
    blocked = []
    for run in runs:
        if any(item.get("executionSuccessful") is False for item in run.get("invocations", [])):
            raise ValueError("SARIF reports an unsuccessful analysis")
        tool = run["tool"]
        rules = tool["driver"].get("rules", [])
        extensions = tool.get("extensions", [])
        # CodeQL query packs store rule metadata in extensions, not the driver.
        rules = rules + [rule for component in extensions for rule in component.get("rules", [])]
        by_id = {rule["id"]: rule for rule in rules}
        if not isinstance(run.get("results"), list):
            raise ValueError("SARIF has no results array")
        for finding in run["results"]:
            reference = finding.get("rule", {})
            rule = by_id.get(finding.get("ruleId", reference.get("id")), {})
            index = finding.get("ruleIndex")
            indexed_rules = tool["driver"].get("rules", [])
            component = reference.get("toolComponent", {}).get("index")
            if isinstance(component, int) and 0 <= component < len(extensions):
                indexed_rules = extensions[component].get("rules", [])
                index = reference.get("index")
            if not rule and isinstance(index, int) and 0 <= index < len(indexed_rules):
                rule = indexed_rules[index]
            score = rule.get("properties", {}).get("security-severity")
            if score is not None:
                score = float(score)
                if not math.isfinite(score) or not 0 <= score <= 10:
                    raise ValueError("Invalid security severity")
            level = finding.get("level", rule.get("defaultConfiguration", {}).get("level", "warning"))
            if (score is not None and score >= 7) or level == "error":
                blocked.append((finding.get("ruleId", rule.get("id", "unknown-rule")), *location_of(finding)))
    return blocked


def location_of(finding):
    try:
        physical = finding["locations"][0]["physicalLocation"]
        uri = physical["artifactLocation"]["uri"]
        line = physical["region"]["startLine"]
    except (KeyError, IndexError, TypeError):
        return None, None
    return (uri[len("file://"):] if uri.startswith("file://") else uri), line


REQUIRED_KEYS = {"language", "ruleId", "path", "code", "reason"}


def load_accepted(path):
    """Accepted findings: every entry names one rule, one file and the exact source line, and says why it is fine."""
    entries = json.loads(Path(path).read_text())
    if not isinstance(entries, list):
        raise ValueError("accepted findings must be a list")
    seen = set()
    for entry in entries:
        if not isinstance(entry, dict) or set(entry) != REQUIRED_KEYS | {"count"} and set(entry) != REQUIRED_KEYS:
            raise ValueError("accepted finding has unknown or missing keys")
        if not all(isinstance(entry[key], str) and entry[key].strip() for key in REQUIRED_KEYS):
            raise ValueError("accepted finding has an empty field")
        if len(entry["reason"].strip()) < 40:
            raise ValueError("accepted finding needs a real reason")
        location = entry["path"]
        if location.startswith("/") or ".." in Path(location).parts or any(c in location for c in "*?[]"):
            raise ValueError("accepted finding path must be one repo-relative file")
        if not isinstance(entry.get("count", 1), int) or entry.get("count", 1) < 1:
            raise ValueError("accepted finding count must be a positive integer")
        key = (entry["language"], entry["ruleId"], location, entry["code"].strip())
        if key in seen:
            raise ValueError("duplicate accepted finding")
        seen.add(key)
    return entries


def source_line(root, path, line):
    try:
        return (Path(root) / path).read_text().splitlines()[line - 1].strip()
    except (OSError, IndexError, TypeError):
        return None


def apply_accepted(blocked, language, accepted, root):
    """Returns (still blocking, accepted ones used, stale entries). An entry covers at most `count` findings."""
    remaining = {}
    for entry in accepted:
        if entry["language"] == language:
            remaining[(entry["ruleId"], entry["path"], entry["code"].strip())] = [entry.get("count", 1), entry]
    blocking, used = [], []
    for rule, path, line in blocked:
        slot = remaining.get((rule, path, source_line(root, path, line)))
        if slot and slot[0] > 0:
            slot[0] -= 1
            used.append((rule, path, line))
        else:
            blocking.append(rule)
    stale = [slot[1] for slot in remaining.values() if slot[0] == slot[1].get("count", 1)]
    return blocking, used, stale


def main(directory, accepted_file=None, root="."):
    reports = sorted(Path(directory).glob("*.sarif"))
    if not reports:
        print("Security gate failed: no SARIF reports were produced", file=sys.stderr)
        return 2
    blocking, stale = [], []
    try:
        accepted = load_accepted(accepted_file) if accepted_file and Path(accepted_file).exists() else []
        for path in reports:
            language = path.stem
            rules, used, unused = apply_accepted(blocking_locations(json.loads(path.read_text())), language, accepted, root)
            blocking += rules
            stale += unused
            for rule, location, line in used:
                print(f"Accepted CodeQL finding ({accepted_file}): {rule} {location}:{line}")
    except (ValueError, KeyError, TypeError, OSError) as error:
        print(f"Security gate failed: invalid/incomplete SARIF or accepted findings ({type(error).__name__}: {error})", file=sys.stderr)
        return 2
    for entry in stale:
        print(f"Stale accepted finding, remove it: {entry['ruleId']} {entry['path']}", file=sys.stderr)
    if blocking:
        print("Blocking CodeQL rules: " + json.dumps(blocking))
        return 1
    if stale:
        return 1
    print("Security gate passed: no High/Critical or error-level CodeQL findings")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else None))

#!/usr/bin/env python3
"""Pre-commit checks for the agent-professionalization manifest (no git writes).
Usage (from repo root): python3 docs/agent-professionalization/validation/tools/precommit_check.py
Checks: (1) manifest file list; (2) every repository path referenced from agent definitions and
agent-knowledge resolves to a file in the manifest or already tracked; (3) sensitive content."""
import os, re, subprocess, sys
ROOT = subprocess.check_output(['git', 'rev-parse', '--show-toplevel'], text=True).strip(); os.chdir(ROOT)
INCLUDE = ['.claude/agents', '.gitignore', 'agent-knowledge', 'docs/agent-review', 'docs/agent-professionalization',
           'security-knowledge', 'docs/SECURITY_STATUS.md']
def files_under(p):
    out = subprocess.check_output(['git', 'ls-files', '--others', '--cached', '--exclude-standard', '--', p], text=True)
    return [f for f in out.splitlines() if f]
manifest = sorted({f for p in INCLUDE for f in files_under(p)})
tracked = set(subprocess.check_output(['git', 'ls-files'], text=True).splitlines())
changed_tracked = subprocess.check_output(['git', 'diff', '--name-only'], text=True).splitlines()
print(f'## Manifest: {len(manifest)} files'); [print('  ', f) for f in manifest if not f.startswith(('security-knowledge/', 'agent-knowledge/', 'docs/agent'))]
print('   … plus', sum(f.startswith(('security-knowledge/', 'agent-knowledge/', 'docs/agent')) for f in manifest), 'files under security-knowledge/, agent-knowledge/, docs/agent-*')
print('\n## Tracked files modified in working tree (all must be in manifest or explicitly excluded)')
for f in changed_tracked: print('  ', f, '-> IN MANIFEST' if f in manifest else '-> NOT IN MANIFEST')
# (2) references: paths inside `backticks` or markdown link targets that look like files/dirs
cands = re.compile(r'`([^`\s]+)`|\]\(([^)\s]+)\)')
looks = re.compile(r'^(\.\./)*[\w.~-]+(/[\w.@-]+)*/?$')
ext = ('.md', '.swift', '.kt', '.kts', '.yaml', '.yml', '.py', '.tsv', '.diff', '.txt', '.json', '.xml', '.properties', '.plist', '.sh', '.gradle')
src = [f for f in manifest if f.startswith(('.claude/agents', 'agent-knowledge')) and f.endswith('.md')]
missing, outside = {}, {}
for f in src:
    for a, b in cands.findall(open(f, encoding='utf-8').read()):
        p = (a or b).split('#')[0].split(':')[0].rstrip('.,);')
        if not p or '*' in p or '<' in p or p.startswith(('http', '~', '/')) or not looks.match(p): continue
        if '/' not in p and not p.endswith(ext): continue
        cand = [p, os.path.normpath(os.path.join(os.path.dirname(f), p))]
        hit = next((c for c in cand if os.path.exists(c)), None)
        if not hit:
            base = os.path.basename(p)
            if base and subprocess.run(['git','ls-files','--others','--cached','--exclude-standard','--','*/'+base, base], capture_output=True, text=True).stdout.strip():
                continue  # short name used inside its own directory context (e.g. INDEX tables)
            missing.setdefault(p, set()).add(f); continue
        if os.path.isfile(hit) and hit not in manifest and hit not in tracked: outside.setdefault(hit, set()).add(f)
        if os.path.isdir(hit):
            d = hit.rstrip('/') + '/'
            if not any(t.startswith(d) for t in tracked) and not any(t.startswith(d) for t in manifest): outside.setdefault(d, set()).add(f)
print('\n## Referenced paths that do not exist'); [print('  ', p, '<-', ', '.join(sorted(s))) for p, s in sorted(missing.items())] or print('   none')
print('\n## Referenced paths that exist but would NOT be in the commit'); [print('  ', p, '<-', ', '.join(sorted(s))) for p, s in sorted(outside.items())] or print('   none')
# (3) sensitive content
pats = {'email': r'[\w.+-]+@(?!noreply\.)[\w-]+\.[a-z]{2,}', 'abs home path': r'/Users/[A-Za-z0-9._-]+', 'username': r'tomaszach', 'tmp session path': r'/private/tmp/claude-',
        'claude project dir': r'\.claude/projects/', 'private key': r'BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY', 'token-like': r'(?i)(api[_-]?key|secret[_-]?key|access[_-]?token|password)\s*[:=]\s*\S{8,}',
        'github/aws token': r'(ghp_[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16})'}
print('\n## Sensitive-content scan (text files in manifest)')
found = 0
for f in manifest:
    if f.startswith('docs/agent-professionalization/validation/tools/'): continue
    try: t = open(f, encoding='utf-8').read()
    except Exception: continue
    for name, p in pats.items():
        for m in set(re.findall(p, t)):
            m = m if isinstance(m, str) else m[0]
            print(f'   {name}: {f}: {m[:80]}'); found += 1
print('   none' if not found else f'   {found} hits')

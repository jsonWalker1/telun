#!/usr/bin/env python3
"""Verify security-knowledge integrity (stdlib only).
- every local_path / text_path in sources.yaml exists and matches its pinned SHA-256
  (files under _cache/ are reported as MISSING-CACHE, not as errors, if absent);
- every *.sections.md records the SHA-256 of the file it maps, and that file still matches.
Exit code 1 on any mismatch."""
import hashlib, pathlib, re, sys
KB = pathlib.Path(__file__).resolve().parent.parent
def sha(p): return hashlib.sha256(p.read_bytes()).hexdigest()
bad = 0; reg = (KB / 'sources.yaml').read_text()
for block in re.split(r'\n- id: ', reg)[1:]:
    sid = block.split('\n', 1)[0].strip()
    for pk, hk in (('local_path', 'sha256'), ('text_path', 'text_sha256')):
        mp = re.search(rf'^  {pk}: (\S+)$', block, re.M); mh = re.search(rf'^  {hk}: ([0-9a-f]{{64}})$', block, re.M)
        if not mp or mp.group(1) == 'null': continue
        f = KB / mp.group(1)
        if not f.exists():
            print(('MISSING-CACHE ' if '_cache/' in mp.group(1) else 'MISSING ') + f'{sid}: {mp.group(1)}')
            bad += '_cache/' not in mp.group(1); continue
        if not mh or sha(f) != mh.group(1): print(f'SHA MISMATCH {sid}: {mp.group(1)}'); bad += 1
for m in KB.rglob('*.sections.md'):
    t = m.read_text()
    src = re.search(r'(?:Source file|Text file): `([^`]+)`', t); h = re.search(r'(?:SHA-256|Text SHA-256): `([0-9a-f]{64})`', t)
    rel = src.group(1); f = (KB / rel) if '/' in rel else m.parent / rel
    if not f.exists(): print(f'MAP TARGET MISSING {m.relative_to(KB)} -> {rel}'); continue
    if sha(f) != h.group(1): print(f'MAP STALE {m.relative_to(KB)} (regenerate)'); bad += 1
print('OK' if not bad else f'{bad} problem(s)'); sys.exit(1 if bad else 0)

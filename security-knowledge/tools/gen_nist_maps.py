#!/usr/bin/env python3
"""Generate section maps for NIST text extracted from PDF (tools/extract_pdf_text.py).
Sections are taken from the table of contents (dot-leader lines) and located in the body.
Usage: gen_nist_maps.py <extracted.txt> <out.sections.md> <source-id> <pdf-sha256>"""
import hashlib, re, sys, pathlib
txt, out, sid, pdfsha = sys.argv[1:5]
raw = pathlib.Path(txt).read_bytes(); sha = hashlib.sha256(raw).hexdigest()
L = raw.decode('utf-8', 'replace').split('\n')
toc = []; last_toc = 0
def toc_lines():
    # join TOC entries that wrap onto a second line before the dot leader
    for i, l in enumerate(L):
        nxt = L[i + 1] if i + 1 < len(L) else ''
        if (re.match(r'^\s*(?:\d+|[A-Z])(?:\.\d+)+\s+\S', l) and not re.search(r'\.{3,}', l)
                and re.search(r'\.{3,}\s*\S+\s*$', nxt) and not re.match(r'^\s*(?:\d+|[A-Z])(?:\.\d+)+\s', nxt)):
            yield i, l.rstrip() + ' ' + nxt.strip()
        else:
            yield i, l
for i, l in toc_lines():
    ma = re.match(r'^\s*APPENDIX\s+([A-Z])\s*[:.]\s*(.+?)\s*\.{3,}\s*\S+\s*$', l, re.I)
    if ma and i < len(L) * 0.25:
        num = 'App. ' + ma.group(1).upper()
        if num not in {t[0] for t in toc}: toc.append((num, ma.group(2).strip()))
        last_toc = i; continue
    m = re.match(r'^\s*((?:\d+|[A-Z])(?:\.\d+)*)\.?\s+(.+?)\s*\.{3,}\s*(\d+|[ivxlc]+)\s*$', l)
    if m and i < len(L) * 0.25:
        if m.group(1) not in {t[0] for t in toc}:
            toc.append((m.group(1), m.group(2).strip()))
        last_toc = i
page = {}; cur = 0
for i, l in enumerate(L):
    m = re.match(r'^=== PDF page (\d+) ===$', l)
    if m: cur = int(m.group(1))
    page[i] = cur
heads = []; pos = last_toc + 1
for num, title in toc:
    # pypdf sometimes inserts spaces inside words; compare with all whitespace removed
    key = (num.replace('App. ', 'appendix') + (':' if num.startswith('App. ') else '') + ''.join(title.split()[:2])).lower()
    keynodot = key
    for j in range(pos, len(L)):
        flat = re.sub(r'\s+', '', L[j]).lower()
        if (flat.startswith(key) or flat.startswith(num.lower() + '.' + ''.join(title.split()[:2]).lower())) and not re.search(r'\.{3,}', L[j]):
            heads.append((num, title, j + 1)); pos = j + 1; break
rows = ['# Section map: ' + sid, '',
        f'- Text file: `_cache/nist/{pathlib.Path(txt).name}` (local cache, not in Git; fetch with `tools/fetch_cache.sh`)',
        f'- Text SHA-256: `{sha}` (extracted with pypdf; `=== PDF page N ===` markers)',
        f'- PDF SHA-256: `{pdfsha}`',
        '- Line numbers are valid only for this text SHA-256. PDF page = physical page in the PDF (not the printed page number).',
        '- Only headings listed in the table of contents are mapped; unmatched TOC entries are listed at the end.', '',
        '| § | Title | Lines | PDF pages |', '|---|---|---|---|']
for k, (num, title, start) in enumerate(heads):
    end = heads[k + 1][2] - 1 if k + 1 < len(heads) else len(L)
    rows.append(f'| {num} | {title.replace("|", "/")} | {start}–{end} | {page[start-1]}–{page[end-1]} |')
missing = [n for n, t in toc if n not in {h[0] for h in heads}]
if missing: rows += ['', 'Unmatched TOC entries: ' + ', '.join(missing)]
pathlib.Path(out).write_text('\n'.join(rows) + '\n')
print(sid, 'toc', len(toc), 'mapped', len(heads), 'missing', len(missing))

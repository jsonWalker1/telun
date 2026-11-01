#!/usr/bin/env python3
"""Extract text from a PDF with `=== PDF page N ===` markers (needs: pip install pypdf).
Usage: extract_pdf_text.py in.pdf out.txt
Output depends on the pypdf version; record the resulting SHA-256 in sources.yaml."""
import sys, pypdf
r = pypdf.PdfReader(sys.argv[1]); out = []
for i, p in enumerate(r.pages, 1):
    out.append(f'=== PDF page {i} ===')
    out.append((p.extract_text() or '').replace('\r', ''))
open(sys.argv[2], 'w').write('\n'.join(out))

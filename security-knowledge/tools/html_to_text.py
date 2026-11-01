#!/usr/bin/env python3
"""Convert a public-domain spec HTML page (signal.org/docs) to plain text with markdown headings.
Usage: html_to_text.py in.html out.txt "<provenance header>" """
import sys, re, html
from html.parser import HTMLParser
class P(HTMLParser):
    def __init__(s): super().__init__(); s.o=[]; s.skip=0; s.inmain=False
    def handle_starttag(s,t,a):
        if t in('script','style','nav','header','footer'): s.skip+=1
        if t in('h1','h2','h3','h4'): s.o.append('\n\n'+'#'*int(t[1])+' ')
        elif t in('p','div','pre','li','tr','br','table'): s.o.append('\n' + ('- ' if t=='li' else ''))
    def handle_endtag(s,t):
        if t in('script','style','nav','header','footer'): s.skip=max(0,s.skip-1)
        if t in('h1','h2','h3','h4','p','pre'): s.o.append('\n')
    def handle_data(s,d):
        if not s.skip: s.o.append(d)
src, out, prov = sys.argv[1:4]
p=P(); p.feed(open(src).read())
t=''.join(p.o); t=re.sub(r'[ \t]+\n','\n',t); t=re.sub(r'\n{3,}','\n\n',t).strip()
open(out,'w').write(prov.rstrip()+'\n\n'+t+'\n')

#!/usr/bin/env python3
"""Extract agent identity, tool use, files read and final report for each validation run.
Usage: audit_runs.py <runs.tsv> <transcript_dir> <meta_dir> <reports_out_dir> > audit.md
Transcripts are subagent JSONL files; meta files are <agentId>.meta.json (agentType)."""
import json, sys, os, re, collections
runs, tdir, mdir, out = sys.argv[1:5]
EMAIL = re.compile(r'[\w.+-]+@[\w-]+\.[\w.]+')
def sanitize(t):
    t = EMAIL.sub('[email]', t)
    t = re.sub(r'/Users/[^/\s]+/projekty/bridgey-MAC-android/', '', t)
    t = re.sub(r'/Users/[^/\s]+/projekty/bridgey-MAC-android', '<repo>', t)
    t = re.sub(r'/Users/[^/\s]+/', '~/', t)
    t = re.sub(r'/private/tmp/claude-[^\s`)\]]*', '<session-scratchpad>', t)
    return t
def cls(p):
    for k in ('agent-knowledge/', 'security-knowledge/', 'docs/agent-professionalization/validation/inputs', 'bridgey-hw1', 'docs/', '.claude/agents'):
        if k in p: return k.rstrip('/')
    return 'source'
print('| Run | Agent | agentType (meta) | Tools | agent-knowledge files | security-knowledge files | repo docs | source files | final report |')
print('|---|---|---|---|---|---|---|---|---|')
for line in open(runs).read().splitlines()[1:]:
    run, agent, task, aid = line.split('\t')
    t = os.path.join(tdir, aid + '.jsonl'); m = os.path.join(mdir, aid + '.meta.json')
    atype = json.load(open(m)).get('agentType', '?') if os.path.exists(m) else '?'
    if not os.path.exists(t): print(f'| {run} | {agent} | {atype} | transcript missing | | | | | |'); continue
    tools = collections.Counter(); files = collections.defaultdict(set); final = ''
    for l in open(t):
        try: d = json.loads(l)
        except Exception: continue
        if d.get('type') != 'assistant': continue
        for c in d['message'].get('content', []):
            if c.get('type') != 'tool_use': continue
            tools[c['name']] += 1
            inp = c.get('input', {})
            if c['name'] == 'SubagentHandback': final = inp.get('message', '')
            p = sanitize(inp.get('file_path') or inp.get('path') or '')
            if p: files[cls(p)].add(p.split('bridgey-MAC-android/')[-1])
    final = sanitize(final)
    open(os.path.join(out, run + '.md'), 'w').write(f'# {run} — {agent} — {task}\n\nagentType: {atype}\n\n' + final + '\n')
    ak = sorted(f.split('agent-knowledge/')[-1] for f in files['agent-knowledge'])
    sk = sorted(f.split('security-knowledge/')[-1] for f in files['security-knowledge'])
    docs = sorted(files['docs']); src = len(files['source'])
    tl = ', '.join(f'{k} {v}' for k, v in sorted(tools.items()))
    print(f"| {run} | {agent} | {atype} | {tl} | {len(ak)}: {'; '.join(ak)} | {len(sk)}: {'; '.join(sk)} | {'; '.join(docs)} | {src} | {len(final)} chars |")

import os,re,sys,subprocess,difflib
os.chdir(os.path.expanduser('~/repos/tl-alloc'))
APPLY = len(sys.argv) > 1 and sys.argv[1] == 'apply'
T = subprocess.check_output("grep -rlE '\\bos_(mmap|madv|prefault|map|region)\\(' src-tl | grep -v lib/os.tl", shell=True).decode().split()
T = [t[len('src-tl/'):] for t in T]
BASES = sorted(set(t.split('/')[-1] for t in T))
trig_re = re.compile(r'(^|[/\s"\'=])(' + '|'.join(re.escape(b) for b in BASES) + r')(?=[\s"\';)\\]|$)')
files = subprocess.check_output("git ls-files '*.files' '*.list' '*.sh' '*.py' '*.nu'", shell=True).decode().split()
review=[]; changed=[]
tok = re.compile(r'''(?P<b>^|[\s"'=(])(?P<pre>\$\{?\w+\}?/|[\w.\-]+/)?rt\.tl(?=(?P<a>["'\s;)\\]|$))''')
def edit_line(l):
    def rep(m):
        b=m.group('b'); pre=m.group('pre') or ''
        after = l[m.end():m.end()+1]
        if b in '"\'' and after == b:
            return b+pre+'rt.tl'+b+' '+b+pre+'lib/os.tl'
        return b+pre+'rt.tl '+pre+'lib/os.tl'
    return tok.sub(rep, l)
for f in files:
    if not os.path.isfile(f): continue
    s=open(f).read()
    if 'lib/os.tl' in s: continue
    if f.endswith('.files'):
        lines=s.split('\n')
        toks=[t for l in lines for t in l.split()]
        if not any(t in T for t in toks): continue
        if 'rt.tl' not in toks:
            review.append(f+': list without rt.tl'); continue
        out=[]
        for l in lines:
            if 'rt.tl' in l.split():
                l=' '.join(sum(([t,'lib/os.tl'] if t=='rt.tl' else [t] for t in l.split()), []))
            out.append(l)
        ns='\n'.join(out)
    elif f.endswith(('.sh','.list')):
        raw=s.split('\n'); blocks=[]; cur=[]
        for l in raw:
            cur.append(l)
            if not l.endswith('\\'):
                blocks.append(cur); cur=[]
        if cur: blocks.append(cur)
        out=[]
        for b in blocks:
            joined=' '.join(b)
            has_rt = any(tok.search(l) for l in b)
            if re.search(r'(^|[\s(|])rt\.tl\|', joined) and not joined.lstrip().startswith('#'):
                out.extend(re.sub(r'(^|[\s(|])rt\.tl\|', r'\1rt.tl|lib/os.tl|', l) for l in b); continue
            if not has_rt or joined.lstrip().startswith('#') or 'grep -v' in joined:
                out.extend(b); continue
            if trig_re.search(joined):
                out.extend(edit_line(l) for l in b)
            else:
                review.append('%s: %s' % (f, joined.strip()[:200])); out.extend(b)
        ns='\n'.join(out)
    else:
        if re.search(r'rt\.tl', s) and trig_re.search(s): review.append(f+': python, by hand')
        continue
    if ns!=s:
        changed.append(f)
        if APPLY: open(f,'w').write(ns)
        else:
            for d in difflib.unified_diff(s.split('\n'), ns.split('\n'), lineterm='', n=0):
                if d.startswith('+') and not d.startswith('+++'): print(f, d[:200])
print('CHANGED', len(changed))
for r in review: print('REVIEW', r)

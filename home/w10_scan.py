import os,re,subprocess
os.chdir(os.path.expanduser('~/repos/tl-alloc'))
T = subprocess.check_output("grep -rlE '\\bos_(mmap|madv|prefault|map|region)\\(' src-tl | grep -v lib/os.tl", shell=True).decode().split()
BASES = sorted(set(t.split('/')[-1] for t in T))
trig_re = re.compile(r'(^|[/\s"\'=])(' + '|'.join(re.escape(b) for b in BASES) + r')(?=[\s"\';)\\]|$)')
for f in subprocess.check_output("git ls-files '*.sh'", shell=True).decode().split():
    s=open(f).read().split('\n'); blocks=[]; cur=[]
    for l in s:
        cur.append(l)
        if not l.endswith('\\'): blocks.append(cur); cur=[]
    for b in blocks:
        j=' '.join(b)
        if j.lstrip().startswith('#'): continue
        if ('build0' in j or ' one ' in j or 'build ' in j) and trig_re.search(j) and 'rt.tl' not in j and 'os.tl' not in j:
            print(f, '|', j.strip()[:220])

import os,re,subprocess
os.chdir(os.path.expanduser('~/repos/tl-alloc'))
def rd(p): return open(p).read()
def wr(p,s): open(p,'w').write(s)
def fn_span(s, name):
    m = re.search(r'^[^\n]*\bfn %s\(' % re.escape(name), s, re.M)
    assert m, name
    i = m.start()
    j = s.index('\n}\n', i) + 3
    return i, j
def drop_fn(s, name, with_comment=True):
    i, j = fn_span(s, name)
    if with_comment:
        # remove the // comment lines right above
        k = i
        while True:
            pk = s.rfind('\n', 0, k - 1)
            line = s[pk+1:k-1] if k > 0 else ''
            if k > 0 and s[pk+1:k].lstrip().startswith('//'):
                k = pk + 1
            else:
                break
        i = k
    while j < len(s) and s[j] == '\n' and (i == 0 or s[i-1] == '\n') and s[i-2:i] == '\n\n':
        j += 1
    return s[:i] + s[j:]
def repl_fn(s, name, new):
    i, j = fn_span(s, name)
    return s[:i] + new + s[j:]
def sub_calls(s, old, new):
    return re.sub(r'(?<![\w.])%s\(' % re.escape(old), new + '(', s)

# ---- hex.tl
p='src-tl/node/hex.tl'; s=rd(p)
a=s.index("// The node's startup mappings"); b=s.index('// The same mapping kept on 4 KiB pages')
s=s[:a]+'''// nd_mmap_shared's huge-page advice: MADV_HUGEPAGE (14), or MADV_NOHUGEPAGE
// (15) under nd_mmap_sparse.
var nd_shm_sparse: u64;       // 1 while nd_mmap_sparse maps: nd_mmap_shared's advice is MADV_NOHUGEPAGE (15)

'''+s[b:]
a=s.index('// A shared anonymous mapping, made before a fork so the children share it;'); b=s.index('// ---- named pools')
s=s[:a]+'''// A shared anonymous mapping (lib/os.tl os_mmap), made before a fork so the
// children share it; halts (97) when the mapping fails.
@total @span(return, n) fn nd_mmap_shared(n: u64) -> u64 {
    let m = os_mmap(n, 16417);
    if m == 0 {
        rt_fatal(97);
    }
    if n >= ND_HUGE {
        os_madv(m, n, 14 + (nd_shm_sparse & 1));
    }
    return m;
}

'''+s[b:]
i,j=fn_span(s,'nd_shm'); s=s[:i]+s[j:]
wr(p,s)

# ---- nd_* callers
for f in subprocess.check_output(['grep','-rlE',r'nd_shm\(|nd_prefault\(|nd_map\(|nd_region\(','src-tl','docs']).decode().split():
    t=rd(f)
    t2=re.sub(r'(?<![\w.])nd_shm\(([^()]*(?:\([^()]*\)[^()]*)*)\)', r'os_map(\1, 1)', t)
    t2=sub_calls(t2,'nd_prefault','os_prefault'); t2=sub_calls(t2,'nd_map','os_map'); t2=sub_calls(t2,'nd_region','os_region')
    if t2!=t: wr(f,t2)

# ---- xe_sys.tl xo_populate
p='src-tl/xe/xe_sys.tl'; s=rd(p); s=drop_fn(s,'xo_populate'); wr(p,s)
for f in subprocess.check_output(['grep','-rl','xo_populate(','src-tl']).decode().split():
    t=rd(f); t=re.sub(r'(?<![\w.])xo_populate\(([^()]*(?:\([^()]*\)[^()]*)*)\)', r'os_prefault(\1, 1)', t); wr(f,t)

# ---- wof copies and shm copies
WOF='''@total @span(return, 4096) fn %s() -> u64 {
    let p = os_mmap(4096, 34);
    if p == 0 {
        exit(%s);
    }
    if os_madv(p, 4096, 18) != 0 {
        exit(%s);
    }
    return p;
}
'''
for p,name,h in [('src-tl/store/r3_sys.tl','r3s_wof','R3S_HALT'),('src-tl/store/v3_rt.tl','v3t_wof','V3T_HALT'),('src-tl/xe/xe_sys.tl','xo_wof','XO_HALT'),('src-tl/xe/xe_st.tl','xs_wof','XS_HALT')]:
    s=rd(p); s=repl_fn(s,name,WOF%(name,h,h)); wr(p,s)
SHM='''@total @span(return, n) fn %s(n: u64) -> u64 {
    let p = os_mmap(n, 16417);
    if p == 0 {
        exit(%s);
    }
%s    return p;
}
'''
for p,name,h,hint in [('src-tl/store/r3_sys.tl','r3s_shm','R3S_HALT',''),
    ('src-tl/store/v2_delta.tl','v2l_shm','78','    if n >= 2097152 {\n        os_madv(p, n, 14);\n    }\n'),
    ('src-tl/store/v2_import.tl','v2i_shm','V2I_HALT',''),('src-tl/store/v2_root.tl','v2r_shm','V2R_HALT',''),
    ('src-tl/store/v2_wal_file.tl','v2wd_shm','78',''),('src-tl/store/v3_rt.tl','v3t_shm','V3T_HALT','    os_madv(p, n, 14);\n')]:
    s=rd(p); s=repl_fn(s,name,SHM%(name,h,hint)); wr(p,s)

# ---- r3s_madv
p='src-tl/store/r3_sys.tl'; s=rd(p); s=drop_fn(s,'r3s_madv'); s=sub_calls(s,'r3s_madv','os_madv'); wr(p,s)
# ---- mm_madv
p='src-tl/store/mpt_mem.tl'; s=rd(p); s=drop_fn(s,'mm_madv'); wr(p,s)
for f in subprocess.check_output(['grep','-rl','mm_madv(','src-tl']).decode().split():
    t=rd(f); wr(f,sub_calls(t,'mm_madv','os_madv'))
# ---- ys_madv
p='src-tl/drivers/node_follow.tl'; s=rd(p); s=drop_fn(s,'ys_madv'); s=sub_calls(s,'ys_madv','os_madv'); wr(p,s)
# ---- d3_punch
p='src-tl/node/state_disk3.tl'; s=rd(p); s=drop_fn(s,'d3_punch'); wr(p,s)
for f in subprocess.check_output(['grep','-rl','d3_punch(','src-tl']).decode().split():
    t=rd(f); t=re.sub(r'(?<![\w.])d3_punch\(([^()]*(?:\([^()]*\)[^()]*)*)\)', r'os_madv(\1, 9)', t); wr(f,t)
# ---- hd_fk_madv
p='src-tl/node/handler.tl'; s=rd(p)
s=repl_fn(s,'hd_fk_madv','''@total @pre(i < 4) fn hd_fk_madv(i: u64, adv: u64) -> u64 {
    if hd_fk_l[i] != 0 {
        os_madv(hd_fk_a[i], hd_fk_l[i], adv);
    }
    return 0;
}
''')
s=s.replace('// madvise(2) of entry i of hd_fk_a / hd_fk_l with advice adv, unless empty.','// madvise(2) of entry i of hd_fk_a / hd_fk_l with advice adv (its callers\'\n// literals 4, 18, 19, 23), unless empty.'.replace("\\'",''))
wr(p,s)
# ---- pax_spop
p='src-tl/exec/par_ahead.tl'; s=rd(p)
i,j=fn_span(s,'pax_spop'); body=s[i:j]
nb=re.sub(r'^@trusted\("[^"]*"\) fn pax_spop','fn pax_spop',body)
nb=nb.replace('syscall6(28, pax_stg + p * PAX_SSZ + lo, hi - lo, 23, 0, 0, 0);','os_madv(wadd(pax_stg, wadd(p * PAX_SSZ, lo)), hi - lo, 23);')
nb=nb.replace('syscall6(28, pax_stg + p * PAX_SSZ + PAX_STAGE, PAX_SSZ - PAX_STAGE, 23, 0, 0, 0);','os_madv(wadd(pax_stg, p * PAX_SSZ + PAX_STAGE), PAX_SSZ - PAX_STAGE, 23);')
assert 'syscall6' not in nb, nb
s=s[:i]+'@total '+nb+s[j:]
wr(p,s)

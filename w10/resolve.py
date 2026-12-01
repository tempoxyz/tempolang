import re
def res(path, fn):
    s=open(path).read()
    pat=re.compile(r'<<<<<<< HEAD\n(.*?)=======\n(.*?)>>>>>>> [^\n]*\n', re.S)
    s2,n=pat.subn(lambda m: fn(m.group(1), m.group(2)), s)
    open(path,'w').write(s2); print(path, n)
res('src-tl/node/state_disk3_xe.tl', lambda h,o: o + "    d3e_cq = os_shm(D3E_CB, 0, R3S_HALT);\n")
for f in ['src-tl/tests/xe_topo.files','tests/conc/xtopo.files','tests/conc/xtopo_flag.files','tests/conc/xtopo_nf_post.files','tests/conc/xtopo_nogo.files','tests/conc/xtopo_nokill.files']:
    res(f, lambda h,o: o + h)
res('docs/scorecard.txt', lambda h,o: h.replace('trusted_lines 4583','trusted_lines 4570').replace('trusted_fns 455','trusted_fns 452'))
res('docs/ARCHITECTURE.md', lambda h,o: h.replace('halts_input <= 4756','halts_input <= 4746').replace('trusted <= 596','trusted <= 593').replace('trusted_lines <= 5273','trusted_lines <= 5260'))

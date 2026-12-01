import os
os.chdir(os.path.expanduser('~/repos/tl-alloc'))
p='docs/trusted_classes.tsv'; L=open(p).read().split('\n')
gone={'ys_madv','pax_spop','hd_fk_madv','nd_map','nd_prefault','d3_punch','mm_madv','r3s_madv','st_shmap','v2l_punch_raw','v3t_madv_pop','xo_populate','xo_madv'}
out=[]; removed=[]
for l in L:
    f=l.split('\t')
    if len(f)>=2 and f[1] in gone: removed.append(f[1]); continue
    out.append(l)
# insert os rows in path order
new=['src-tl/lib/os.tl\t%s\tsyscall\tsys'%n for n in ['os_mmap','os_madv','os_map','os_prefault']]
body=out[1:]; hdr=out[:1]
k=next(i for i,l in enumerate(body) if l and l.split('\t')[0] > 'src-tl/lib/os.tl')
body=body[:k]+new+body[k:]
open(p,'w').write('\n'.join(hdr+body))
print(sorted(removed), sorted(gone-set(removed)))

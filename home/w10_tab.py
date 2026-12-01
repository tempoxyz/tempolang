import os,re,subprocess
os.chdir(os.path.expanduser('~/repos/tl-alloc'))
P='| '+chr(96)
out=open(os.path.expanduser('~/w10/meter.out')).read().split('\n')
i=[k for k,l in enumerate(out) if "differ from docs/ARCHITECTURE.md's trusted table" in l][0]+1
d=[]
while i<len(out) and (re.match(r'^\d+(,\d+)?[acd]\d+(,\d+)?$',out[i]) or out[i].startswith(('< ','> ','---'))):
    d.append(out[i]); i+=1
open('/tmp/w10.diff','w').write('\n'.join(d)+'\n')
doc=open('docs/ARCHITECTURE.md').read()
a=doc.index('<!-- trusted:begin -->'); b=doc.index('<!-- trusted:end -->')
lines=doc[a:b].split('\n')
rows=[l for l in lines if l.startswith(P)]
open('/tmp/w10.rows','w').write('\n'.join(rows)+'\n')
subprocess.check_call(['patch','-s','-R','/tmp/w10.rows','/tmp/w10.diff'])
new=open('/tmp/w10.rows').read().rstrip('\n').split('\n')
idx=[k for k,l in enumerate(lines) if l.startswith(P)]
assert idx==list(range(idx[0],idx[-1]+1)), 'rows not contiguous'
lines=lines[:idx[0]]+new+lines[idx[-1]+1:]
doc=doc[:a]+'\n'.join(lines)+doc[b:]
open('docs/ARCHITECTURE.md','w').write(doc)
print(len(rows),'->',len(new))

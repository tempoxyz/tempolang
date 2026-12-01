import os,re
os.chdir(os.path.expanduser('~/repos/tl-alloc'))
B=chr(96)
p='docs/ARCHITECTURE.md'
lines=open(p).read().split('\n')
def row(f,fn):
    for i,l in enumerate(lines):
        if l.startswith('| %s%s%s | %s%s%s |'%(B,f,B,B,fn,B)): return i
    raise Exception(fn)
src=open('src-tl/node/hex.tl').read()
def reason(fn):
    m=re.search(r'@trusted\("((?:[^"\\]|\\.)*)"\)[^\n]*fn %s\('%fn, src)
    return m.group(1)
def mk(fn): return '| %ssrc-tl/node/hex.tl%s | %s%s%s | %s |'%(B,B,B,fn,B,reason(fn))
i=row('src-tl/node/hex.tl','nd_mmap_shared')
lines[i]=mk('nd_map')+'\n'+mk('nd_prefault')
del lines[row('src-tl/node/hex.tl','nd_shm')]
del lines[row('src-tl/node/import.tl','imp_px_pop')]
open(p,'w').write('\n'.join(lines))

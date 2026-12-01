import os,re
os.chdir(os.path.expanduser('~/repos/tl-alloc'))
B=chr(96)
src=open('src-tl/node/hex.tl').read()
def reason(fn):
    return re.search(r'@trusted\("((?:[^"\\]|\\.)*)"\)[^\n]*fn %s\('%fn, src).group(1)
def mk(fn): return '| %ssrc-tl/node/hex.tl%s | %s%s%s | %s |\n'%(B,B,B,fn,B,reason(fn))
p='docs/ARCHITECTURE.md'
s=open(p).read()
assert s.count('<<<<<<< ')==1
a=s.index('<<<<<<< HEAD\n'); b=s.index('>>>>>>> ',a); be=s.index('\n',b)+1
s=s[:a]+mk('nd_map')+mk('nd_prefault')+s[be:]
open(p,'w').write(s)

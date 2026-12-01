
import os
os.chdir(os.path.expanduser('~/repos/tl-os2'))
p='docs/ARCHITECTURE.md'; s=open(p).read()
b=s.index('<!-- trusted:begin -->'); e=s.index('<!-- trusted:end -->')
blk=s[b:e]
lines=blk.split('\n')
rows=open(os.path.expanduser('~/w10/os2/rows.out')).read().rstrip('\n').split('\n')
# keep non-row lines in order; replace the contiguous rows region
idx=[i for i,l in enumerate(lines) if l.startswith('| \x60')]
first,last=idx[0],idx[-1]
assert all(lines[i].startswith('| \x60') for i in range(first,last+1))
new=lines[:first]+rows+lines[last+1:]
s=s[:b]+'\n'.join(new)+s[e:]
s=s.replace('Trusted ratchet: trusted <= 1079 functions','Trusted ratchet: trusted <= 1066 functions')
s=s.replace('Trusted lines ratchet: trusted_lines <= 8725 function lines','Trusted lines ratchet: trusted_lines <= TLNEW function lines')
open(p,'w').write(s)

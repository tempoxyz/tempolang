import os,re
os.chdir(os.path.expanduser('~/repos/tl-alloc'))
p='src-tl/lib/os.tl'; s=open(p).read()
s=s.replace('''    let m = os_mmap(n, 16418 - (sh == 1));''','''    let fl = 16418;
    if sh == 1 {
        fl = 16417;
    }
    let m = os_mmap(n, fl);''')
open(p,'w').write(s)

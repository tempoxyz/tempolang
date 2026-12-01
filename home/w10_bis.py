import re,sys
src=open(sys.argv[1]).read()
lines=src.split('\n')
# find os_mmap def
i=[k for k,l in enumerate(lines) if 'fn os_mmap(' in l][0]
j=i
while lines[j]!='}': j+=1
defn=lines[i:j+1]
sites=[]
out=[]
for k,l in enumerate(lines):
    if k>=i and k<=j: out.append(l); continue
    def rep(m):
        sites.append(k+1); return 'os_mmap_%d(' % len(sites)
    out.append(re.sub(r'(?<![\w.])os_mmap\(', rep, l))
extra=[]
for n in range(1,len(sites)+1):
    for l in defn: extra.append(l.replace('fn os_mmap(','fn os_mmap_%d(' % n))
# insert copies after def; record new line numbers of each copy's syscall line
ins=j+1
res=out[:ins]+extra+out[ins:]
open(sys.argv[2],'w').write('\n'.join(res))
L=len(defn)
for n,s in enumerate(sites,1):
    # copy n starts at ins+(n-1)*L (0-based) ; syscall line is index 2 within def
    print('copy', n, 'syscall_line', ins+(n-1)*L+3, 'orig_site_line', s, lines[s-1].strip()[:90])

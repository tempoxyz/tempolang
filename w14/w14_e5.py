
p='src-tl/xe/xe_x3r.tl'
s=open(p).read()
old="""    let info = bufaddr(x3r_info);
    let n = load64(info);
    let p = load64(info + 8);
"""
new="""    let n = x3r_info[0];
    let p = x3r_info[1];
"""
assert old in s
s=s.replace(old,new)
open(p,'w').write(s)

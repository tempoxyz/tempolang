
p='src-tl/xe/xe_x3r.tl'
s=open(p).read()
s=s.replace("""    let n = pf_r64(bufaddr(x3r_info), 16, 0);
    let p = pf_r64(bufaddr(x3r_info), 16, 8);
""","""    let n = load64(bufaddr(x3r_info));
    let p = load64(bufaddr(x3r_info) + 8);
""")
open(p,'w').write(s)

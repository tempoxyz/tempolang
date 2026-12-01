
import re
p='src-tl/xe/xe_nst.tl'
s=open(p).read()
s=re.sub(r"<<<<<<< HEAD\n(.*?)=======\n(.*?)>>>>>>> [^\n]*\n", lambda m: m.group(1)+"}\n\n"+m.group(2), s, flags=re.S)
open(p,'w').write(s)
p='src-tl/xe/xe_x4.tl'
s=open(p).read()
s=re.sub(r"<<<<<<< HEAD\n(.*?)=======\n(.*?)>>>>>>> [^\n]*\n", lambda m: m.group(1).replace("    if xe_x4 == 1 && x3_hln >= XE_RN {","    if (xe_x4 == 1 || x3r_cov_on() == 1) && x3_hln >= XE_RN {"), s, flags=re.S)
open(p,'w').write(s)

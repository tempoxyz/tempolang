
p='src-tl/xe/xe_x3r.tl'
s=open(p).read()
s=s.replace("            rn = rn + 1;\n","            rn = wadd(rn, 1);\n")
open(p,'w').write(s)

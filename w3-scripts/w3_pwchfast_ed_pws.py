
p='/home/hand/w3/pwchfast/pws.py'
s=open(p).read()
s=s.replace("""                m2=re.search(r' disk3 feed ([0-9/]+)',line)""","""                m3=re.search(r' disk3 chunks w_ns/records ([0-9]+)/([0-9]+)',line)
                ch=(int(m3.group(1)),int(m3.group(2))) if m3 else None
                m2=re.search(r' disk3 feed ([0-9/]+)',line)""")
s=s.replace("best=None; sf=None","best=None; sf=None; ch=None")
s+="""if ch:
    print('    chunker: W in chunks %.3f us/tx (%.2f ms/blk), records published %d (%.2f/tx, %.0f/job)'%(ch[0]/1000/tx, ch[0]/1e6/n, ch[1], ch[1]/tx, ch[1]/n))
"""
open(p,'w').write(s)

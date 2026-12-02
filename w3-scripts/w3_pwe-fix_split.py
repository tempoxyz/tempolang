import subprocess
d=subprocess.run(['git','diff','-U3','src-tl/node/state_disk3_fx.tl'],capture_output=True,text=True,cwd='/home/hand/wt/pwe-fix').stdout
parts=d.split('\n@@')
hdr=parts[0]
hunks=['@@'+h for h in parts[1:]]
cut=[h for h in hunks if 'd3b_bsame(mem_sl(pr_bufm(), PR_CAP, 0, l0)' in h or 'never matched' in h]
open('/home/hand/w3/pwe-fix/cut.patch','w').write(hdr+'\n'+'\n'.join(cut)+('\n' if not cut[-1].endswith('\n') else ''))
print(len(hunks),len(cut))

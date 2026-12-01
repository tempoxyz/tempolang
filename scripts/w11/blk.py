
import re
rows=[]
for l in open('/home/hand/w11prof/p-0.nodelog',errors='ignore'):
  if l.startswith('XP '):
    d={a:int(b) for a,b in re.findall(r'(\w+)=(\d+)',l)}; rows.append((int(l.split()[1]),d))
full=[(b,d) for b,d in rows if d.get('n',0)>=25000]
print(len(rows),len(full),'first full',full[0][0],'last',full[-1][0])
for b,d in full[::8]: print(b, d['n'], 'exe/tx %.2f'%(d['exe_us']/d['n']), 'l_ss',d.get('l_ss'), 'l_sus',d.get('l_sus'))

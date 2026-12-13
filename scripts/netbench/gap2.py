#!/usr/bin/env python3
# gap2.py <n4 run dir kept with TL_TRACE=1>: a height split by its TB lines at the next leader
# (held build h -> p, the view entered e, the proposal o) for heights whose blocks are full
# (the p line's selection >= 16000): delivery o(v) -> L(v), verify L -> w, w -> h, the build,
# and when the followers entered v + 1 against the next leader's verdict.
import sys,glob,os,statistics as st
d=sys.argv[1]; ev={}; pa={}
for i,f in enumerate(sorted(glob.glob(os.path.join(d,'validator-*','tempo-node.log')))):
    for ln in open(f,errors='replace'):
        if not ln.startswith('TB '): continue
        p=ln.split()
        if len(p)<5: continue
        k=(i,p[1],int(p[2]))
        ev.setdefault(k,int(p[3]))
        if p[1]=='p': pa.setdefault((i,int(p[2])),int(p[4]))
lead={}
for (i,e,v),t in ev.items():
    if e=='o': lead[v]=i
g=lambda i,e,v: ev.get((i,e,v))
S={}
def add(n,a,b):
    if a is not None and b is not None and -1e7<b-a<1e7: S.setdefault(n,[]).append((b-a)/1000)
for v in sorted(lead):
    l=lead[v]; nl=lead.get(v+1)
    if nl is None or pa.get((l,v),0)<16000 or pa.get((nl,v+1),0)<16000: continue
    tag='diff' if nl!=l else 'same'
    w=g(nl,'w',v); n=g(nl,'n',v); h=g(nl,'h',v+1); p=g(nl,'p',v+1); e=g(nl,'e',v+1); o=g(nl,'o',v+1)
    oL=g(l,'o',v)
    add(tag+' height o(v)->o(v+1)',oL,o)
    if tag=='same': continue
    add('nl: o(v)@l -> L(v)@nl',oL,g(nl,'L',v))
    add('nl: L(v) -> w(v) verify',g(nl,'L',v),w)
    add('nl: w(v) -> h(v+1) held build start',w,h)
    add('nl: h -> p held build',h,p)
    add('nl: p(held) -> e(v+1)',p,e)
    add('nl: e(v+1) -> o(v+1)',e,o)
    add('nl: w(v) -> e(v+1) [notarization seen]',w,e)
    for f in range(4):
        if f==nl: continue
        add('f: e(v+1)@f - e(v+1)@nl',e,g(f,'e',v+1)) if False else add('f: w(v)@nl -> e(v+1)@f',w,g(f,'e',v+1))
for k,xs in sorted(S.items()):
    xs.sort(); print(f"{k:42s} n={len(xs):4d} p50={st.median(xs):7.2f} mean={st.mean(xs):7.2f} p90={xs[int(len(xs)*.9)]:7.2f}")

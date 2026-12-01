
p='tests/node/xe_x3/run.sh'
s=open(p).read()
old="""  if [ "$decoy" = 0 ]; then
    [ "$(kv x3r_cov "$c3r")" = 1 ]"""
new="""  if [ "$decoy" = 0 ] && [ "$(kv x3_gclean "$c3r")" = 1 ]; then
    [ "$(kv x3r_cov "$c3r")" = 1 ]"""
assert old in s; s=s.replace(old,new)
s=s.replace("# chain TL_XE=3's in both orders, x3r_bad=0, and where no cache drop happens covered\n# with no fill read (x3r_cov=1, x3_rfill_n 0).","# chain TL_XE=3's in both orders, x3r_bad=0, and where no cache drop happens\n# and the clean-genesis token was minted (x3_gclean=1) covered with no fill\n# read (x3r_cov=1, x3_rfill_n 0).")
open(p,'w').write(s)
p='docs/engine/xe_x3.md'
s=open(p).read()
anchor="Installing a window, with T the kernel's pointer:"
add="""Coverage is claimed only with the clean-genesis token (x4_covered needs
x3_gc, as TL_XE=4's does since the token landed): a genesis seen entry no
ring slot holds is in neither the dump nor the ring. Over disk3 the token is
not minted today (xe_nst_d3.tl xn_gnm answers 0: a datadir may be past
genesis), so there the load holds every slot and names every ring hash's
seen value, which leaves x3_ring_need's (a) and (b) nothing to read, and
only (c), each candidate's own seen entry, stays on L (one read a
candidate instead of up to three).

"""
assert anchor in s; s=s.replace(anchor, add+anchor,1)
open(p,'w').write(s)

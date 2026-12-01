
p='docs/engine/xe_x3.md'
s=open(p).read()
anchor="TL_X3_STRICT=1 (tests) counts in x3r_bad"
add="""**Its states** (named as docs/engine/disk3_states.md names disk3's):

- **The dump channel** is a second request channel of the builder and
  feeder protocol (machine 20). It goes Idle, then Asked (d3hd_seq written,
  x3r_out 1), then Answered: done equals seq, and the answer is still (1)
  or not still (2). It is asked only while the hot tables are held
  (machine 19, d3h_st 1, adopted by a poll), and its answer rests on the
  hot sync window (machine 21): the generation unchanged and even across
  the feeder's read.
- **The xe side, per epoch** (x3r_st): Loading (0), Covered (1) or Gave up
  (3). A drop starts a new epoch at Loading. Gave up and Covered hold until
  the next drop.
- **Off cases.** When the hot tables are off (any d3h_off reason,
  including 13 when xe starts its phase-2 seam), nothing is asked, and the
  epoch stays Loading with x3_ring_need's on-demand reads.

"""
assert anchor in s
s=s.replace(anchor, add+anchor,1)
open(p,'w').write(s)

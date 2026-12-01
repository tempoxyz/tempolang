
p='docs/engine/xe_x3.md'
s=open(p).read()
anchor="## Counters\n"
add="""## Coverage: the ring loaded whole (TL_X3_COV=1)

Once every ring slot is held in the epoch (x3_hln reaches 3,000,000), every
live seen entry has a cell, so x3_ring_need reads nothing (xe_x4.tl
x4_covered and x4_ring_skip). On its own that takes a full lap of the ring
in one epoch. TL_X3_COV=1 (src-tl/xe/xe_x3r.tl, default off) loads the
whole ring once an epoch, so coverage holds under TL_XE=3 too:

- **In memory**, x3_ring_sync reads the whole ring at the epoch's first hot
  segment, as TL_XE=4's x4_ring_load does. This is a one-time cost
  (x3_once_us).
- **Over disk3**, the node does not read the ring itself. disk3's nonce
  tables (node/state_disk3_hot.tl) hold ring[i] for every index and seen[h]
  for every hash in the ring, and the feeder process that built them answers
  dump requests from them (d3hd_*). Each answer covers a window of 65,536
  indices: per index i, the hash h = ring[i] and seen[h]. The feeder reads
  the tables between two reads of the readers' generation word
  (node/state_disk3_rds.tl). When it is the same, even and held, every tuple
  is the committed value at the tables' epoch S, with P their ring pointer;
  otherwise the answer says "not still" and the window is asked for again.
  L asks for one window a block and installs the last answer at the next
  block's hot segment, before x3_ring_need. It never waits.

Installing a window, with T the kernel's pointer:

1. First every slot of P .. T - 1 not held is read through x3_ring_sync, at
   the tip's values. Those are the only slots a commit after S or a pending
   block can have written.
2. Then each tuple whose index is outside P .. T - 1 and not held takes its
   slot (held from here). A cell is put for its hash when the seen value is
   nonzero and the hash has no cell.

After S, seen[h] changes only through a write of a slot in P .. T - 1:

- an insert of h there, which left h a cell, so h is skipped;
- an eviction of h from there, which zeroed a value that was at most that
  block's time (I2's second case).

So I1 and I2 hold after each window. A drop starts the windows again from
index 0. Once every index has been offered, any slot still not held is read
through x3_ring_sync, and coverage holds.

TL_X3_STRICT=1 (tests) halts (91) when a covered epoch takes x3_ring_need's
read path, or when the load gave up. Counters on the XP and RESULT lines:

| counter | meaning |
|---|---|
| x3r_cov | 1 when the epoch is covered |
| x3r_ins | slots installed from the feeder's windows |
| x3r_win | slots read on L by step 1 and the final sweep |
| x3r_us | L's µs for the load: this proposal's on the XP line, the run's on the RESULT line |
| x3r_ns | windows answered while the tables changed |

"""
assert anchor in s
s=s.replace(anchor, add+anchor,1)
open(p,'w').write(s)

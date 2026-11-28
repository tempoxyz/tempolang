# xe shared memory and rings: work in progress (handed to the thread-per-core lane)

Not linked into any build yet. Build and run the ring property test with:

    sh tests/crypto/tlc.sh build0 src-tl/rt.tl src-tl/sys.tl src-tl/store/r3_sys.tl       src-tl/xe/xe_mem.tl src-tl/xe/xe_ring.tl src-tl/drivers/xe_ring_test.tl -o /tmp/xrt
    /tmp/xrt SEED N RSZ      # RSZ 256 (records + raw arena) or 8 (refs)

- xe_mem.tl (xm_): one shared region mapped before fork (MAP_HUGETLB, else 4 KiB pages +
  MADV_HUGEPAGE), bump allocator (64 B / 2 MiB aligned), xm_fault (MADV_POPULATE_WRITE, else
  touch), xm_spawn (fork + PDEATHSIG + pin), xm_pin, xm_wait/xm_wake (futex). New trusted
  leaves xms_map, xms_populate, xms_pin, xm_sub need rows in docs/ARCHITECTURE.md's table.
- xe_ring.tl (xq_, xb_): SPSC rings of fixed records, batch reserve/publish and
  avail/release (one store each), head/tail/bell/room words on their own lines, a doorbell
  shared by several rings of one consumer (bounded futex sleeps: x86 TSO can reorder the
  producer's head store and bell load), answered rings (xq_ack), WIPEONFORK claims with
  XqProd/XqCons until-fork tokens (a forked copy halts with exit 102), and 1-byte-record
  rings as raw-bytes arenas (xb_reserve, monotonic offsets, contiguous). Trusted: xq_c,
  xq_bytes, xq_wp.
- Hosted Hand, 3 seeds x {256, 8}: 200,000 records each, all in order and intact, both fork
  copies halted, ~16k consumer sleeps with matching wakes.

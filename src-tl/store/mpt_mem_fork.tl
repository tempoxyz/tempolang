// mpt_mem_fork.tl: store/mpt_mem.tl's fork hygiene for the in-memory
// builds (node/sources.sh STATE_FILES=full), prefix mm_: mm_fork_idle,
// which store/fork_skip.tl fks_fork and node/val_harness.tl call. A disk3
// build links mpt_mem.tl without this file (node/state_disk3.tl's
// mm_fork_idle claims the mempool process's reader slot instead).

@deterministic;

// Around the forks of processes that read no state at all (node/val_harness.tl
// vh_fork_idle): on 1 makes [at, at + len) MADV_DONTFORK, the range
// store/state.tl's st_init mapped the pool, the tables and the slabs in,
// on 0 MADV_DOFORK again; len 0 (no such range) the pool alone, as
// mm_fork_skip. madvise(2) advises every mapping in the range and answers
// ENOMEM for the holes between st_init's 1 GiB-aligned mappings.
fn mm_fork_idle(on: u64, at: u64, len: Len) -> u64 {
    if len == 0 {
        return mm_fork_skip(on);
    }
    let adv = 11;
    if on == 1 {
        adv = 10;
    }
    mm_madv(at, len, adv);
    return 0;
}

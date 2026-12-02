// ndb_ck_none.tl: the NDB checkpoint seam of store/v2_merge.tl (TL_D3_NDB,
// docs/engine/ndb.md "Durability") in builds without NDB's store. The
// merge (the forked child, or in-line) calls ndb_ck_merge(block) after the
// pages' sync and before the superblock's flip, block being the newest
// merged one; a nonzero answer fails the merge without its flip. Here
// there is nothing to checkpoint: the superblock carries whatever NDB
// fields it had (store/v2.tl v2_sb_ndb_set) forward unchanged.

@deterministic;

@total fn ndb_ck_merge(block: u64) -> u64 {
    return 0;
}

@total fn ndb_ck_start(block: u64) -> u64 {
    return 0;
}

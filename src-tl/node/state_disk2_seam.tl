// store/state.tl's store hooks under STATE_FILES=disk2 (st_back, the
// misses and writes its tables report; st_persist_*, the root and the
// block commit), forwarded to node/state_disk2.tl's sd2_* until that file
// checks.
@trusted("node/state_disk2.tl's sd2_back (@legacy, not checked yet): the store side of store/state.tl's ST_BK_* hooks") fn st_back(op: u64, x: u64, y: u64, z: u64) -> u64 { return sd2_back(op, x, y, z); }
@trusted("node/state_disk2.tl's sd2_persist_root (@legacy, not checked yet): the store's root into out32 (store/state.tl's 32-byte st_rootb)") fn st_persist_root(out32: u64) -> u64 { return sd2_persist_root(out32); }
@trusted("node/state_disk2.tl's sd2_persist_block (@legacy, not checked yet): the block's records to the store") fn st_persist_block() -> u64 { return sd2_persist_block(); }
@trusted("node/state_disk2.tl's sd2_persist_abort (@legacy, not checked yet)") fn st_persist_abort() -> u64 { return sd2_persist_abort(); }

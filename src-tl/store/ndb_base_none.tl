// ndb_base_none.tl: the NDB root worker's base seam (store/ndb_root.tl
// ndr_start) of an empty base: no pair at any index. The default until
// the NDB table (store/ndb.tl) gives the worker its finalized slots.

@deterministic;

// Pair i of the base: its hashed slot and 32-byte value, 1 when live, 0
// for an empty cell (skipped).
@total @span(hs_out32, 32, val_out32, 32) fn ndb_base_at(i: u64, hs_out32: u64, val_out32: u64) -> u64 {
    return 0;
}

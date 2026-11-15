// zx_overlay_read regression (tests/spf/run.sh, spf unit): a TIP-403
// registry slot read whose anchor comes from TempoState's tempo_block_number
// (slot 1) while that slot is not loaded yet, so its load runs inside the
// registry slot's load. The L1 read must still be for the registry's
// account and slot at that anchor: tempo_db.tl, with no checkpoint, records
// the read it could not serve. Exit 0 ok, 1 no read, 2 wrong account,
// 3 wrong slot, 4 wrong block.

fn zo_byte(p: u64, k: u64) -> u64 {
    return load8(p + k);
}

fn main() -> u64 {
    zevm_init();
    zevm_batch_begin();
    zpc_l1_reset();
    zdb_setup();
    zdb_acache = shm_new(64);
    zdb_scache = shm_new(64);
    zdb_codes = shm_new(1);
    twd_active = 0;
    twd_number = 7;
    twd_missing = 0;
    twd_missing_account = arena_alloc(32);
    twd_missing_slot = arena_alloc(32);
    let ts = arena_alloc(32);
    zx_tempo_state_w(ts);
    let reg = arena_alloc(32);
    zx_addr(reg, 0x403C0000, 0, 0);
    // TempoState.tempo_block_number = 7 in the zone state
    let b = arena_alloc(96);
    let w = arena_alloc(32);
    w_store_be32(b, ts);
    w_set64(w, 1);
    w_store_be32(b + 32, w);
    w_set64(w, 7);
    w_store_be32(b + 64, w);
    zdb_cache_slot(b + 12, b + 32, b + 64);
    let soft = zx_soft;
    zx_soft = 2;
    let ri = sx_slot(reg);
    sx_slot(ts);
    zx_soft = soft;
    let k = arena_alloc(32);
    w_set64(k, 5);
    zx_sfind_tempo(ri, k);
    if twd_missing != 1 {
        exit(1);
    }
    if zo_byte(twd_missing_account, 0) != 0x40 || zo_byte(twd_missing_account, 1) != 0x3c {
        exit(2);
    }
    let i = 2;
    while i < 20 fuel 20 {
        if zo_byte(twd_missing_account, i) != 0 {
            exit(2);
        }
        i = i + 1;
    }
    i = 0;
    while i < 31 fuel 31 {
        if zo_byte(twd_missing_slot, i) != 0 {
            exit(3);
        }
        i = i + 1;
    }
    if zo_byte(twd_missing_slot, 31) != 5 {
        exit(3);
    }
    if twd_missing_block != 7 {
        exit(4);
    }
    return 0;
}
@legacy;


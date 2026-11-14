// tdb_kv.tl: the trie store's backend seam (tdb_*) on kv.tl's composite
// keys (kv_putk / kv_getk / kv_seekk, keys 0..64 bytes, values 0..1024).
// Build after store/simdisk.tl and store/kv.tl, in place of tdb_mem.tl.
// tdb_key pads the cursor's key with zeros to 64 bytes (trie_db.tl reads
// nibble-path lengths from the padding). Prefix tk_.

fn tdb_put(t: u64, k: u64, kl: u64, v: u64, vl: u64) -> u64 {
    return kv_putk(t, k, kl, v, vl);
}

fn tdb_del(t: u64, k: u64, kl: u64) -> u64 {
    return kv_delk(t, k, kl);
}

fn tdb_get(t: u64, k: u64, kl: u64, dst: u64) -> u64 {
    return kv_getk(t, k, kl, dst);
}

fn tdb_seek(t: u64, k: u64, kl: u64) -> u64 {
    return kv_seekk(t, k, kl);
}

fn tdb_next() -> u64 {
    return kv_next();
}

fn tdb_key(dst: u64) -> u64 {
    let n = kv_cur_key(dst);
    let i = n;
    while i < 64 fuel 64 {
        store8(dst + i, 0);
        i = i + 1;
    }
    return n;
}

fn tdb_val(dst: u64) -> u64 {
    return kv_cur_val(dst);
}

fn tdb_commit(block: u64) -> u64 {
    return kv_commit(block);
}

// Recovery (kv_open): 0 ok, else kv's error code.
fn tdb_open() -> u64 {
    return kv_open();
}

fn tdb_entries() -> u64 { return 0; }

@legacy;

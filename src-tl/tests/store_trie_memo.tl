// store/trie_iface.tl's memo of one-entry trie roots against mpt_root on a
// fresh mark: tries of one entry drawn from a small pool (memo hits, entries
// of equal lengths a byte apart, more distinct entries than memo slots so
// slots are replaced), of two entries, and of one entry past the memo's
// byte limit. Self-checking: prints 'trie_memo ok checks=N mismatches=0'
// and exits 1 on any mismatch.

var tm_m_ok: [u8; 32] = "trie_memo ok checks=";
var tm_m_bad: [u8; 32] = "trie_memo FAIL checks=";
var tm_m_mis: [u8; 16] = " mismatches=";
var tm_rng: u64;
var tm_pool: u64;
var tm_klen: [u64; 12];
var tm_vlen: [u64; 12];
var tm_a: u64;
var tm_b: u64;

fn tm_puts(p: u64) -> u64 {
    let i = 0;
    while load8(p + i) != 0 fuel 32 {
        put(load8(p + i));
        i = i + 1;
    }
    return 0;
}

fn tm_next() -> u64 {
    tm_rng = wadd(wmul(tm_rng, 6364136223846793005), 1442695040888963407);
    return tm_rng >> 33;
}

fn tm_key(i: u64) -> u64 {
    return tm_pool + i * 4096;
}

fn tm_val(i: u64) -> u64 {
    return tm_pool + i * 4096 + 64;
}

// The reference: the entries' root straight from mpt.tl.
fn tm_ref(ids: u64, n: u64, out: u64) -> u64 {
    let m = mpt_mark();
    let j = 0;
    while j < n fuel 2 {
        let e = load64(ids + 8 * j);
        mpt_put(tm_key(e), tm_klen[e], tm_val(e), tm_vlen[e]);
        j = j + 1;
    }
    mpt_root(m, out);
    mpt_truncate(m);
    return 0;
}

fn tm_seam(ids: u64, n: u64, out: u64) -> u64 {
    trie_begin();
    let j = 0;
    while j < n fuel 2 {
        let e = load64(ids + 8 * j);
        trie_put(tm_key(e), tm_klen[e], tm_val(e), tm_vlen[e]);
        j = j + 1;
    }
    return trie_root(out);
}

fn main() -> u64 {
    trie_init();
    tm_rng = 7;
    tm_pool = arena_alloc(12 * 4096);
    tm_a = arena_alloc(64);
    tm_b = arena_alloc(64);
    let ids = arena_alloc(16);
    // entries 0..9: key rlp(i) style (1..3 bytes), values of 1..700 bytes;
    // 1 and 2 have 0's lengths and differ from it in one byte; 10 and 11
    // have values past the 1024-byte limit
    let i = 0;
    while i < 12 fuel 12 {
        tm_klen[i] = 1 + tm_next() % 3;
        tm_vlen[i] = 1 + tm_next() % 700;
        if i >= 10 {
            tm_vlen[i] = 1020 + tm_next() % 2000;
        }
        let j = 0;
        while j < tm_klen[i] fuel 3 {
            store8(tm_key(i) + j, tm_next() & 255);
            j = j + 1;
        }
        j = 0;
        while j < tm_vlen[i] fuel 4096 {
            store8(tm_val(i) + j, tm_next() & 255);
            j = j + 1;
        }
        i = i + 1;
    }
    let s = 1;
    while s < 3 fuel 2 {
        tm_klen[s] = tm_klen[0];
        tm_vlen[s] = tm_vlen[0];
        let j = 0;
        while j < tm_klen[0] fuel 3 {
            store8(tm_key(s) + j, load8(tm_key(0) + j));
            j = j + 1;
        }
        j = 0;
        while j < tm_vlen[0] fuel 4096 {
            store8(tm_val(s) + j, load8(tm_val(0) + j));
            j = j + 1;
        }
        s = s + 1;
    }
    store8(tm_val(1) + tm_vlen[0] - 1, load8(tm_val(0) + tm_vlen[0] - 1) ^ 1);
    store8(tm_key(2), load8(tm_key(0)) ^ 0x40);
    let checks = 0;
    let bad = 0;
    let r = 0;
    while r < 4000 fuel 4000 {
        let n = 1;
        if tm_next() % 8 == 0 {
            n = 2;
        }
        let pick = tm_next() % 100;
        let e = 0;
        if pick < 40 {
            e = pick % 3;
        } else if pick < 95 {
            e = 3 + pick % 7;
        } else {
            e = 10 + pick % 2;
        }
        store64(ids, e);
        store64(ids + 8, (e + 1 + tm_next() % 11) % 12);
        tm_ref(ids, n, tm_a);
        tm_seam(ids, n, tm_b);
        let j = 0;
        while j < 32 fuel 32 {
            if load8(tm_a + j) != load8(tm_b + j) {
                bad = bad + 1;
                j = 32;
            }
            j = j + 1;
        }
        checks = checks + 1;
        r = r + 1;
    }
    if bad == 0 {
        tm_puts(bufaddr(tm_m_ok));
    } else {
        tm_puts(bufaddr(tm_m_bad));
    }
    put_num(checks);
    tm_puts(bufaddr(tm_m_mis));
    put_num(bad);
    put('\n');
    flush();
    return bad != 0;
}
@legacy;

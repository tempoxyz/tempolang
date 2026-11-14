// spf drivers/spf_t_assemble.tl: tests assemble.tl's ordered trie root (transactions /
// receipts roots) against tl-store's mpt.tl (itself checked against alloy-trie by
// tests/store/run.sh) over random items, n = 0 .. 300. Owner: driver+assembly lane.
// Build (tests/spf/run.sh, unit step): rt.tl out.tl keccak keccak_f sha256 rlp.tl store/mpt.tl
// assemble.tl spf.tl, the input/header/db stubs, the zevm stub minus its tx accessors, this file.

var tz_items: u64;
var tz_len: [u64; 400];
var tz_off: [u64; 400];
var tz_seed: u64;
var tz_out1: u64;
var tz_out2: u64;
var tz_key: u64;

fn tz_rand() -> u64 {
    tz_seed = wmul(tz_seed, 6364136223846793005);
    tz_seed = wadd(tz_seed, 1442695040888963407);
    return tz_seed >> 33;
}

fn zevm_init() -> u64 {
    return 0;
}
fn zevm_batch_begin() -> u64 {
    return 0;
}
fn zevm_execute_block(i: u64, parent: u64) -> u64 {
    return 1 + (i & 0) + (parent & 0);
}
fn zst_storage(a: u64, s: u64, out: u64) -> u64 {
    return 1 + (a & 0) + (s & 0) + (out & 0);
}
fn zst_state_root(out: u64) -> u64 {
    return 1 + (out & 0);
}
fn zevm_ntx() -> u64 {
    return 0;
}
fn zevm_tx_addr(k: u64) -> u64 {
    return tz_items + tz_off[k];
}
fn zevm_tx_len(k: u64) -> u64 {
    return tz_len[k];
}
fn zevm_rcpt_type(k: u64) -> u64 {
    return k & 0;
}
fn zevm_rcpt_success(k: u64) -> u64 {
    return k & 0;
}
fn zevm_rcpt_cumgas(k: u64) -> u64 {
    return k & 0;
}
fn zevm_rcpt_logs_addr(k: u64) -> u64 {
    return k & 0;
}
fn zevm_rcpt_logs_len(k: u64) -> u64 {
    return k & 0;
}
fn zevm_gas_used() -> u64 {
    return 0;
}
fn zevm_blob_gas_used() -> u64 {
    return 0;
}
fn zevm_nreq() -> u64 {
    return 0;
}
fn zevm_req_addr(k: u64) -> u64 {
    return k & 0;
}
fn zevm_req_len(k: u64) -> u64 {
    return k & 0;
}

fn tz_hex(a: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        let b = load8(a + i);
        let h = b >> 4;
        let l = b & 15;
        if h < 10 { put('0' + h); } else { put('a' + h - 10); }
        if l < 10 { put('0' + l); } else { put('a' + l - 10); }
        i = i + 1;
    }
    return 0;
}

fn tz_case(n: u64, maxlen: u64) -> u64 {
    let o = 0;
    let k = 0;
    while k < n fuel 400 {
        let l = 1 + tz_rand() % maxlen;
        tz_off[k] = o;
        tz_len[k] = l;
        let j = 0;
        while j < l fuel 100000 {
            store8(tz_items + o + j, tz_rand() & 255);
            j = j + 1;
        }
        // some single bytes below 0x80 (encoded as themselves)
        if l == 1 {
            store8(tz_items + o, tz_rand() & 127);
        }
        o = o + l;
        k = k + 1;
    }
    sa_ordered_root(0, n, tz_out1);
    let m = mpt_mark();
    k = 0;
    while k < n fuel 400 {
        let kl = 0;
        if k == 0 {
            store8(tz_key, 0x80);
            kl = 1;
        } else if k < 128 {
            store8(tz_key, k);
            kl = 1;
        } else {
            store8(tz_key, 0x82 - (k < 256));
            if k < 256 {
                store8(tz_key + 1, k);
                kl = 2;
            } else {
                store8(tz_key + 1, k >> 8);
                store8(tz_key + 2, k & 255);
                kl = 3;
            }
        }
        mpt_put(tz_key, kl, tz_items + tz_off[k], tz_len[k]);
        k = k + 1;
    }
    mpt_root(m, tz_out2);
    mpt_truncate(m);
    if sp_eq(tz_out1, tz_out2, 32) == 1 {
        put('o'); put('k'); put(' ');
    } else {
        put('F'); put('A'); put('I'); put('L'); put(' ');
    }
    put_num(n);
    put(' ');
    put_num(maxlen);
    put(' ');
    tz_hex(tz_out1);
    put('\n');
    return sp_eq(tz_out1, tz_out2, 32) == 0;
}

fn main() -> u64 {
    mpt_init();
    sa_init();
    tz_seed = 12345;
    tz_items = arena_alloc(400 * 100000);
    tz_out1 = arena_alloc(32);
    tz_out2 = arena_alloc(32);
    tz_key = arena_alloc(8);
    let bad = 0;
    bad = bad + tz_case(0, 10);
    bad = bad + tz_case(1, 1);
    bad = bad + tz_case(1, 3);
    bad = bad + tz_case(1, 200);
    bad = bad + tz_case(2, 5);
    bad = bad + tz_case(3, 40);
    bad = bad + tz_case(5, 2);
    bad = bad + tz_case(16, 30);
    bad = bad + tz_case(17, 30);
    bad = bad + tz_case(127, 10);
    bad = bad + tz_case(128, 10);
    bad = bad + tz_case(129, 70);
    bad = bad + tz_case(200, 300);
    bad = bad + tz_case(256, 5);
    bad = bad + tz_case(300, 1000);
    bad = bad + tz_case(9, 100000);
    flush();
    return bad;
}
@legacy;

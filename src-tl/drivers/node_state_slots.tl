// Slot table check (node/state_store.tl's ss_find index): a block whose
// prestate and writes touch many slots, as mainnet blocks 9897151 (9,673
// payments, 29,033 prestate slots) and 9897136 do. Loads SL_N prestate slots
// over SL_NA accounts, then reads every one back, writes new and existing
// slots at a checkpoint, reverts it (the new slots leave the index), writes
// again, and starts a new block over a smaller prestate (no slot of the old
// table may be found). Before the index, ss_find scanned every slot, so
// loading and reading SL_N slots took SL_N^2 / 2 key compares (minutes here;
// tests/node/state/run.sh bounds the run with a timeout).
// Build (tests/node/state/run.sh): as node_state_destroy.tl, witness mode.
// Prints "fail <id> got <v> want <w>" per failed check and
// "state_slots checks=<n> failed=<f>"; exits 1 on any failure.

const SL_N = 131072;    // prestate slots
const SL_NA = 4;        // accounts
const SL_NEW = 4096;    // new slots written at the checkpoint
const SL_ALL = 135168;  // SL_N + SL_NEW

var sl_n: u64;
var sl_bad: u64;
var sl_ab: u64;         // 20 per account
var sl_w: u64;          // 32-byte scratch words

fn sl_a(k: u64) -> u64 {
    return sl_ab + 20 * k;
}

// Slot key number i as a 32-byte word: small keys (as Solidity's fixed
// slots) and spread ones (as mapping slots, keccak outputs) alternate.
fn sl_key(p: u64, i: u64) -> u64 {
    let j = 0;
    while j < 32 fuel 32 {
        store8(p + j, 0);
        j = j + 1;
    }
    if i % 2 == 0 {
        store64(p + 24, i);
    } else {
        store64(p, wmul(i, 0x9E3779B97F4A7C15));
        store64(p + 16, i);
    }
    return p;
}

// The 32-byte big-endian word v at p.
fn sl_word(p: u64, v: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        store8(p + i, 0);
        i = i + 1;
    }
    let j = 0;
    while j < 8 fuel 8 {
        store8(p + 31 - j, (v >> (8 * j)) & 255);
        j = j + 1;
    }
    return p;
}

fn sl_val(p: u64) -> u64 {
    let v = 0;
    let j = 24;
    while j < 32 fuel 8 {
        v = (v << 8) | load8(p + j);
        j = j + 1;
    }
    return v;
}

fn ck(id: u64, got: u64, want: u64) -> u64 {
    sl_n = sl_n + 1;
    if got != want {
        sl_bad = sl_bad + 1;
        put('f'); put('a'); put('i'); put('l'); put(' ');
        put_num(id);
        put(' '); put('g'); put('o'); put('t'); put(' ');
        put_num(got);
        put(' '); put('w'); put('a'); put('n'); put('t'); put(' ');
        put_num(want);
        put('\n');
        flush();
    }
    return 0;
}

// Slot i of the test lives in account i % SL_NA.
fn sload(i: u64) -> u64 {
    state_sload(sl_a(i % SL_NA), sl_key(sl_w, i), sl_w + 32);
    return sl_val(sl_w + 32);
}

fn sstore(i: u64, v: u64) -> u64 {
    return state_sstore(sl_a(i % SL_NA), sl_key(sl_w, i), sl_word(sl_w + 64, v));
}

fn sl_load(n: u64, base: u64) -> u64 {
    prestate_reset();
    let i = 0;
    while i < n fuel SL_N {
        prestate_slot(sl_a(i % SL_NA), sl_key(sl_w, i), sl_word(sl_w + 64, base + i));
        i = i + 1;
    }
    // a repeated prestate line is ignored (the first is the state before the block)
    prestate_slot(sl_a(0), sl_key(sl_w, 0), sl_word(sl_w + 64, 7));
    return 0;
}

// Checks slots lo..hi-1 read base + i (base 0: they read zero).
fn sl_ck_range(id: u64, lo: u64, hi: u64, base: u64) -> u64 {
    let i = lo;
    let bad = 0;
    let first = 0;
    while i < hi fuel SL_ALL {
        let want = 0;
        if base != 0 {
            want = base + i;
        }
        if sload(i) != want {
            if bad == 0 {
                first = i;
            }
            bad = bad + 1;
        }
        i = i + 1;
    }
    ck(id, bad, 0);
    if bad > 0 {
        ck(id + 1, first, hi);
    }
    return 0;
}

var sl_txt: [u8; 32] = "state_slots checks=| failed=|";

fn sl_say(k: u64) -> u64 {
    let i = 0;
    while k > 0 fuel 32 {
        if sl_txt[i] == '|' {
            k = k - 1;
        }
        i = i + 1;
    }
    while sl_txt[i] != '|' fuel 32 {
        put(sl_txt[i]);
        i = i + 1;
    }
    return 0;
}

fn main() -> u64 {
    sr_init();
    sl_ab = arena_alloc(20 * SL_NA);
    sl_w = arena_alloc(32 * 4);
    let k = 0;
    while k < SL_NA fuel SL_NA {
        let i = 0;
        while i < 20 fuel 20 {
            store8(sl_a(k) + i, (0x10 * (k + 1) + i) & 255);
            i = i + 1;
        }
        k = k + 1;
    }
    sl_load(SL_N, 1000);
    state_begin_block(2, 0);
    sl_ck_range(10, 0, SL_N, 1000);
    // new slots and overwrites at a checkpoint, then reverted
    let cp = state_checkpoint();
    let i = 0;
    while i < SL_NEW fuel SL_NEW {
        sstore(SL_N + i, 5000000 + SL_N + i);
        sstore(i, 5000000 + i);
        i = i + 1;
    }
    sl_ck_range(20, SL_N, SL_N + SL_NEW, 5000000);
    sl_ck_range(30, 0, SL_NEW, 5000000);
    state_revert(cp);
    sl_ck_range(40, SL_N, SL_N + SL_NEW, 0);
    sl_ck_range(50, 0, SL_NEW, 1000);
    // written again after the revert: indexed afresh
    i = 0;
    while i < SL_NEW fuel SL_NEW {
        sstore(SL_N + i, 9000000 + SL_N + i);
        i = i + 1;
    }
    sl_ck_range(60, SL_N, SL_N + SL_NEW, 9000000);
    sl_ck_range(70, SL_NEW, SL_N, 1000);
    // a new block over a smaller prestate: nothing of the old table is found
    state_abort();
    sl_load(SL_NEW, 2000);
    state_begin_block(3, 0);
    sl_ck_range(80, 0, SL_NEW, 2000);
    sl_ck_range(90, SL_NEW, SL_N + SL_NEW, 0);
    sl_say(0);
    put_num(sl_n);
    sl_say(1);
    put_num(sl_bad);
    put('\n');
    flush();
    if sl_bad > 0 {
        exit(1);
    }
    return 0;
}
@legacy;

// warm_test: store/warm.tl's entries, from a reader's notes over the ring
// to the owner's lookups (tests/store/warm.sh).
//
//   warm_test MODE SEED
//
// The reader notes NA accounts (found or absent, random records) and NS
// slots at blocks 1..97; the owner puts every take into its tables and
// looks each key up at a view at or above its block and at one below, and
// looks up keys never noted. Checked: a lookup at a view >= the entry's
// block returns exactly what was noted or "not known" (the tables
// overwrite a key's home cell when its probe run is full, so some keys are
// lost, never confused), one at a view below it returns "not known", a key
// never noted is never found, the reader's buffer drops past WM_BCAP and a
// take is whole entries, and a malformed entry stops wm_put. Last line:
//   warm_test mode=.. hits=.. lost=.. wrong=.. late=.. drops=.. ok=..
//   MODE 0  as warm.tl runs: ok=1 when wrong=0, hits > 0 and no entry was
//           used at a view below its block
//   MODE 1  canary, the view check off (wm_canary): ok=1 when caught (an
//           entry newer than the view was used)

var wt_arg: [u8; 32];
var wt_a: [u8; 64];
var wt_r: [u8; 256];
var wt_g: [u8; 256];
var wt_s: [u8; 64];
var wt_v: [u8; 64];
var wt_seed: u64;
var wt_q: [u8; 8];
var wt_bad: [u8; 2048];
var wt_words: [u8; 64] = "warm_test|mode|hits|lost|wrong|late|drops|ok|";

fn wt_num(i: u64, d: u64) -> u64 {
    if argc() <= i { return d; }
    let l = argv(i, wt_arg, 0, 32);
    let v = 0;
    let j = 0;
    while j < l && j < 32 fuel 32 {
        let c = wt_arg[j];
        if c < '0' || c > '9' { return v; }
        v = wadd(wmul(v, 10), c - '0');
        j = j + 1;
    }
    return v;
}

// key i's address (an account and slots 4i..4i+3 share it)
fn wt_addr(i: u64) -> u64 {
    let k = 0;
    while k < 20 fuel 20 {
        store8(bufaddr(wt_a) + k, (wm_mix(wadd(wadd(i, wmul(k, 7919)), wt_seed)) >> 8) & 255);
        k = k + 1;
    }
    return bufaddr(wt_a);
}

fn wt_fill(p: u64, n: u64, seed: u64) -> u64 {
    let k = 0;
    while k < n fuel 256 {
        store8(p + k, (wm_mix(wadd(wadd(seed, k), wmul(wt_seed, 3))) >> 16) & 255);
        k = k + 1;
    }
    return 0;
}

fn wt_eq(a: u64, b: u64, n: u64) -> u64 {
    let k = 0;
    while k < n fuel 256 {
        if load8(a + k) != load8(b + k) { return 0; }
        k = k + 1;
    }
    return 1;
}

fn wt_word(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 64 fuel 64 {
        let c = wt_words[i];
        if c == '|' {
            if w == k { return 0; }
            w = w + 1;
        } else if w == k {
            mv_put(c);
        } else if c == 0 {
            return 0;
        }
        i = i + 1;
    }
    return 0;
}

fn wt_kv(k: u64, v: u64) -> u64 {
    mv_put(' ');
    wt_word(k);
    mv_put('=');
    mv_num(v);
    return 0;
}

// The reader's notes into the owner's tables (one take): 1 when wrong.
fn wt_flush() -> u64 {
    let n = wm_take(bufaddr(wt_q));
    if n % WM_E != 0 { return 1; }
    if wm_put(load64(bufaddr(wt_q)), n) != 1 { return 1; }
    return 0;
}

fn main() -> u64 {
    let mode = wt_num(1, 0);
    wt_seed = wt_num(2, 1);
    wm_canary = mode;
    let na = 40000;
    let ns = 300000;
    let wrong = 0;
    let hits = 0;
    let lost = 0;
    let late = 0;
    // accounts at block i % 97 + 1, absent when i % 5 == 0
    let i = 0;
    while i < na fuel 1000000 {
        wt_fill(bufaddr(wt_r), 136, wmul(i, 31));
        let f = 1;
        if i % 5 == 0 { f = 0; }
        wm_note_acct(wt_addr(i), bufaddr(wt_r), f, i % 97 + 1);
        if (i & 255) == 255 { wrong = wrong + wt_flush(); }
        i = i + 1;
    }
    wrong = wrong + wt_flush();
    i = 0;
    while i < ns fuel 1000000 {
        wt_fill(bufaddr(wt_s), 32, wadd(wmul(i, 131), 7));
        wt_fill(bufaddr(wt_v), 32, wadd(wmul(i, 137), 11));
        wm_note_slot(wt_addr(i / 4), bufaddr(wt_s), bufaddr(wt_v), i % 89 + 1);
        if (i & 511) == 511 { wrong = wrong + wt_flush(); }
        i = i + 1;
    }
    wrong = wrong + wt_flush();
    i = 0;
    while i < na fuel 1000000 {
        let b = i % 97 + 1;
        wt_fill(bufaddr(wt_r), 136, wmul(i, 31));
        let r = wm_acct(wt_addr(i), bufaddr(wt_g), b + (i % 3));
        if r == 0 {
            lost = lost + 1;
        } else {
            hits = hits + 1;
            if i % 5 == 0 {
                if r != 2 { wrong = wrong + 1; }
            } else if r != 1 || wt_eq(bufaddr(wt_g), bufaddr(wt_r), 136) == 0 {
                wrong = wrong + 1;
            }
        }
        if wm_acct(wt_addr(i), bufaddr(wt_g), b - 1) != 0 { late = late + 1; }
        i = i + 1;
    }
    i = 0;
    while i < ns fuel 1000000 {
        let b = i % 89 + 1;
        wt_fill(bufaddr(wt_s), 32, wadd(wmul(i, 131), 7));
        wt_fill(bufaddr(wt_v), 32, wadd(wmul(i, 137), 11));
        let r = wm_slot(wt_addr(i / 4), bufaddr(wt_s), bufaddr(wt_g), b + 5);
        if r == 0 {
            lost = lost + 1;
        } else {
            hits = hits + 1;
            if wt_eq(bufaddr(wt_g), bufaddr(wt_v), 32) == 0 { wrong = wrong + 1; }
        }
        if wm_slot(wt_addr(i / 4), bufaddr(wt_s), bufaddr(wt_g), b - 1) != 0 { late = late + 1; }
        i = i + 1;
    }
    // keys never noted
    i = 0;
    while i < 20000 fuel 20000 {
        if wm_acct(wt_addr(wadd(i, 5000000)), bufaddr(wt_g), 1000) != 0 { wrong = wrong + 1; }
        wt_fill(bufaddr(wt_s), 32, wadd(i, 900000000));
        if wm_slot(wt_addr(i), bufaddr(wt_s), bufaddr(wt_g), 1000) != 0 { wrong = wrong + 1; }
        i = i + 1;
    }
    // the reader's buffer: notes past WM_BCAP drop, a take is whole entries
    let d0 = wm_n_drop;
    i = 0;
    while i < 3000 fuel 3000 {
        wm_note_slot(wt_addr(i), bufaddr(wt_s), bufaddr(wt_v), 1);
        i = i + 1;
    }
    let drops = wm_n_drop - d0;
    let tn = wm_take(bufaddr(wt_q));
    if drops == 0 || tn != (WM_BCAP / WM_E) * WM_E { wrong = wrong + 1; }
    // a malformed entry (tag 9, or short) stops wm_put
    store64(bufaddr(wt_bad), 9);
    if wm_put(bufaddr(wt_bad), WM_E) != 0 { wrong = wrong + 1; }
    store64(bufaddr(wt_bad), 1);
    if wm_put(bufaddr(wt_bad), 100) != 0 { wrong = wrong + 1; }
    let ok = 0;
    if mode == 0 && wrong == 0 && hits > 0 && late == 0 { ok = 1; }
    if mode == 1 && late > 0 { ok = 1; }
    wt_word(0);
    wt_kv(1, mode);
    wt_kv(2, hits);
    wt_kv(3, lost);
    wt_kv(4, wrong);
    wt_kv(5, late);
    wt_kv(6, drops);
    wt_kv(7, ok);
    mv_put(10);
    mv_flush();
    if ok == 1 { return 0; }
    return 1;
}
@legacy;

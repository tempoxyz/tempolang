// eng_dst: deterministic simulation test of store/eng.tl (the engine API
// v0) over simdisk, against an in-memory model.
//
//   eng_dst d SEED BLOCKS [CANARY]   random blocks of account/slot puts,
//       slot deletes, del_account wipes and re-creates, code, meta; staged
//       root and aborts; after every commit eng_root equals the root of the
//       model computed from scratch (state_root.tl) and every read
//       (accounts, slots, slot and account iteration, code, meta) matches
//       the model; close + reopen every few blocks
//   eng_dst c SEED SCENARIOS [CANARY]   power loss at a random disk op:
//       after eng_open the state equals the model at a prefix k with
//       acked <= k <= acked + 1
//   eng_dst b SEED [CANARY]   bulk import of random entries in random order
//       (small chunks) vs the from-scratch root and vs the same data
//       committed through the staged path; then power loss at random ops of
//       an import: eng_open returns 5 (or the import is whole, or never
//       started)
//
// Last line: eng_dst ... violations=N; exit 0 iff N == 0. CANARY sets
// eng_canary (1: del_account skips the storage wipe, 2: a re-created
// account's storage root keeps the stale storage; 3, crash mode: kv's
// commit skips its fsync; 8: a new slot of a stored account gets no
// preimage): the DST must fail.

const ED_NA = 12;
const ED_NSD = 20;
const ED_NBS = 160;
const ED_NBA = 6;
const ED_NC = 4;
const ED_CMAX = 3000;
const ED_SIM = 16777216;
const ED_FUEL = 1099511627776;

var ed_words: [u8; 512] = "eng_dst|mode|seed|blocks|commits|aborts|crashes|survived|violations|VIOLATION|root|acct|slot|iter|accts|code|meta|open_rc|pending|bulk_root|staged_root|bulk_open|rc5|whole|fresh|reopens|wipes|canary|commit_rc|empty_root|bulk_rc|acct_sroot|layers|drops|finals|items_first|items_last|layer_root|layer_acct|layer_slot|layer_rc|layer_count|crash_block|items_growth|layer_code|has_slots|";
var ed_arg: [u8; 64];

var ed_rng: u64;
var ed_ns: u64;
var ed_na: u64;
var ed_mr: u64;
var ed_addr: u64;
var ed_skey: u64;
var ed_mw: u64;
var ed_mc: u64;
var ed_mn: u64;
var ed_code: u64;
var ed_codel: [u64; ED_NC];
var ed_codeh: u64;
var ed_cw: [u64; ED_NC];
var ed_cc: [u64; ED_NC];
var ed_metaw: u64;
var ed_metac: u64;
var ed_t: u64;
var ed_bad: u64;
var ed_mode: u64;
var ed_seed: u64;
var ed_n_commits: u64;
var ed_n_aborts: u64;
var ed_n_crashes: u64;
var ed_n_surv: u64;
var ed_n_reopens: u64;
var ed_n_rc5: u64;
var ed_n_whole: u64;
var ed_n_fresh: u64;
var ed_block: u64;
var ed_path: [u8; 8] = "sim";

fn ed_word(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 512 fuel 512 {
        let c = ed_words[i];
        if c == '|' {
            if w == k {
                return 0;
            }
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

fn ed_kv(k: u64, v: u64) -> u64 {
    mv_put(' ');
    ed_word(k);
    mv_put('=');
    mv_num(v);
    return 0;
}

fn ed_violation(what: u64, v: u64) -> u64 {
    if ed_bad < 10 {
        ed_word(9);
        ed_kv(2, ed_seed);
        ed_kv(3, ed_block);
        mv_put(' ');
        ed_word(what);
        mv_put('=');
        mv_num(v);
        mv_put('\n');
        mv_flush();
    }
    ed_bad = ed_bad + 1;
    return 0;
}

fn ed_argnum(i: u64, dflt: u64) -> u64 {
    if argc() <= i {
        return dflt;
    }
    let l = argv(i, ed_arg, 0, 64);
    let v = 0;
    let j = 0;
    while j < l fuel 64 {
        v = v * 10 + (ed_arg[j] - '0');
        j = j + 1;
    }
    return v;
}

fn ed_below(n: u64) -> u64 {
    return kvr_below(ed_rng, n);
}

fn ed_rand(dst: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel ED_FUEL {
        store8(dst + i, kvr_next(ed_rng) & 255);
        i = i + 1;
    }
    return 0;
}

fn ed_zero(d: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel ED_FUEL {
        store8(d + i, 0);
        i = i + 1;
    }
    return 0;
}

fn ed_cp(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel ED_FUEL {
        store8(d + i, load8(s + i));
        i = i + 1;
    }
    return 0;
}

fn ed_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel ED_FUEL {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn ed_is0(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel ED_FUEL {
        if load8(p + i) != 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// A random word: zero, small, or wide.
fn ed_word32(dst: u64) -> u64 {
    ed_zero(dst, 32);
    let r = ed_below(10);
    if r < 5 {
        store8(dst + 31, 1 + ed_below(255));
    } else if r < 8 {
        ed_rand(dst + 24, 8);
    } else {
        ed_rand(dst, 32);
    }
    return 0;
}

// --- model ---------------------------------------------------------------------
// record: +0 exists, +8 nonce, +16 bal, +48 code hash, +80 cc, +112 slots (ns x 32)

fn ed_rec(m: u64, i: u64) -> u64 {
    return m + ed_mr * i;
}

fn ed_setup(na: u64, ns: u64) -> u64 {
    ed_na = na;
    ed_ns = ns;
    ed_mr = 112 + ns * 32;
    ed_addr = arena_alloc(32 * na);
    ed_skey = arena_alloc(32 * ns);
    ed_mw = arena_alloc(ed_mr * na);
    ed_mc = arena_alloc(ed_mr * na);
    ed_mn = arena_alloc(ed_mr * na);
    ed_zero(ed_mw, ed_mr * na);
    ed_zero(ed_mc, ed_mr * na);
    let i = 0;
    while i < na fuel ED_FUEL {
        ed_rand(ed_addr + 32 * i, 20);
        i = i + 1;
    }
    i = 0;
    while i < ns fuel ED_FUEL {
        ed_word32(ed_skey + 32 * i);
        // distinct keys: tag the index in the first bytes
        store8(ed_skey + 32 * i, i & 255);
        store8(ed_skey + 32 * i + 1, (i >> 8) + 1);
        i = i + 1;
    }
    i = 0;
    while i < ED_NC fuel ED_NC {
        let l = ed_below(ED_CMAX);
        if i == 0 {
            l = 0;
        }
        ed_codel[i] = l;
        let c = ed_code + ED_CMAX * i;
        let j = 0;
        while j < l fuel ED_FUEL {
            store8(c + j, (i * 7 + j * 13 + ed_seed) & 255);
            j = j + 1;
        }
        st_keccak256(c, l, ed_codeh + 32 * i);
        ed_cw[i] = 0;
        ed_cc[i] = 0;
        i = i + 1;
    }
    store64(ed_metaw, 0);
    store64(ed_metac, 0);
    return 0;
}

fn ed_root_of(m: u64, out: u64) -> u64 {
    sr_begin();
    let i = 0;
    while i < ed_na fuel ED_FUEL {
        let r = ed_rec(m, i);
        if load64(r) == 1 {
            sr_account(ed_addr + 32 * i, load64(r + 8), r + 16, r + 48);
            sr_account_ext(r + 80);
            let j = 0;
            while j < ed_ns fuel ED_FUEL {
                if ed_is0(r + 112 + 32 * j, 32) == 0 {
                    sr_slot(ed_skey + 32 * j, r + 112 + 32 * j);
                }
                j = j + 1;
            }
        }
        i = i + 1;
    }
    sr_root(out);
    return 0;
}

// The empty trie's root, keccak(0x80) =
// 0x56e81f171bcc55a6ff8345e692c0f86e5b48e01b996cadc001622fb5e363b421, from
// the literal (not from the code under test).
var ed_eroot_hex: [u8; 65] = "56e81f171bcc55a6ff8345e692c0f86e5b48e01b996cadc001622fb5e363b421";
var ed_eroot_b: u64;

fn ed_hexv(c: u64) -> u64 {
    if c >= 'a' {
        return c - 'a' + 10;
    }
    return c - '0';
}

fn ed_eroot() -> u64 {
    if ed_eroot_b == 0 {
        ed_eroot_b = arena_alloc(32);
        let i = 0;
        while i < 32 fuel 32 {
            store8(ed_eroot_b + i, ed_hexv(ed_eroot_hex[2 * i]) * 16 + ed_hexv(ed_eroot_hex[2 * i + 1]));
            i = i + 1;
        }
    }
    return ed_eroot_b;
}

// Every read against model m (committed state, nothing staged).
fn ed_check(m: u64) -> u64 {
    let t = ed_t;
    ed_root_of(m, t);
    eng_root(t + 32);
    if ed_eq(t, t + 32, 32) == 0 {
        ed_violation(10, 0);
    }
    let live = 0;
    let i = 0;
    while i < ed_na fuel ED_FUEL {
        let r = ed_rec(m, i);
        let a = ed_addr + 32 * i;
        let f = eng_account(a, t + 64);
        if f != load64(r) {
            ed_violation(11, i);
        } else if f == 1 {
            live = live + 1;
            if load64(t + 64) != load64(r + 8) || ed_eq(t + 72, r + 16, 32) == 0
                || ed_eq(t + 104, r + 48, 32) == 0 || ed_eq(t + 168, r + 80, 32) == 0 {
                ed_violation(11, 100 + i);
            }
        }
        let nz = 0;
        let j = 0;
        while j < ed_ns fuel ED_FUEL {
            let want = r + 112 + 32 * j;
            let g = eng_slot(a, ed_skey + 32 * j, t + 256);
            if ed_eq(t + 256, want, 32) == 0 || g != 1 - ed_is0(want, 32) {
                ed_violation(12, i * 1000 + j);
            }
            nz = nz + 1 - ed_is0(want, 32);
            j = j + 1;
        }
        // iteration: every non-zero slot once, with its value
        eng_slots_iter(a);
        let cnt = 0;
        while eng_next(t + 288, t + 320) == 1 fuel ED_FUEL {
            cnt = cnt + 1;
            let k = 0;
            let found = 0;
            while k < ed_ns fuel ED_FUEL {
                if ed_eq(t + 288, ed_skey + 32 * k, 32) == 1 {
                    found = 1;
                    if ed_eq(t + 320, r + 112 + 32 * k, 32) == 0 {
                        ed_violation(13, i * 1000 + k);
                    }
                }
                k = k + 1;
            }
            if found == 0 {
                ed_violation(13, 999);
            }
        }
        if cnt != nz {
            ed_violation(13, i);
        }
        // an account with no slots reports the empty trie's root at +72
        if f == 1 && nz == 0 && ed_eq(t + 136, ed_eroot(), 32) == 0 {
            ed_violation(31, i);
        }
        i = i + 1;
    }
    eng_accounts_iter();
    let n = 0;
    while eng_next_account(t + 400, t + 448) == 1 fuel ED_FUEL {
        n = n + 1;
        let k = 0;
        let found = 0;
        while k < ed_na fuel ED_FUEL {
            if ed_eq(t + 400, ed_addr + 32 * k, 20) == 1 && load64(ed_rec(m, k)) == 1 {
                found = 1;
                if load64(t + 448) != load64(ed_rec(m, k) + 8) || ed_eq(t + 488, ed_rec(m, k) + 48, 32) == 0 {
                    ed_violation(14, 100 + k);
                }
            }
            k = k + 1;
        }
        if found == 0 {
            ed_violation(14, 999);
        }
    }
    if n != live {
        ed_violation(14, n);
    }
    i = 0;
    while i < ED_NC fuel ED_NC {
        let buf = t + 4096;
        let r = eng_code(ed_codeh + 32 * i, buf, ED_CMAX);
        if ed_cc[i] == 1 {
            if r != ed_codel[i] + 1 || ed_eq(buf, ed_code + ED_CMAX * i, ed_codel[i]) == 0 {
                ed_violation(15, i);
            }
        } else if r != 0 {
            ed_violation(15, 10 + i);
        }
        i = i + 1;
    }
    let ml = eng_meta(t + 1024);
    if ml != load64(ed_metac) || ed_eq(t + 1024, ed_metac + 8, ml) == 0 {
        ed_violation(16, ml);
    }
    return 0;
}

// --- random blocks -------------------------------------------------------------

var ed_dbg: u64;

fn ed_op() -> u64 {
    let r = ed_below(10);
    let i = ed_below(ed_na);
    if ed_dbg == 1 {
        mv_put('o');
        mv_num(r);
        mv_put(' ');
        mv_num(i);
        mv_put(' ');
        mv_num(load64(ed_rec(ed_mw, i)));
        mv_put('\n');
        mv_flush();
    }
    let rec = ed_rec(ed_mw, i);
    let a = ed_addr + 32 * i;
    let w = ed_t + 2048;
    if r < 5 {
        if load64(rec) == 0 {
            return 0;
        }
        let j = ed_below(ed_ns);
        if ed_below(10) < 3 {
            ed_zero(w, 32);
        } else {
            ed_word32(w);
        }
        ed_cp(rec + 112 + 32 * j, w, 32);
        return eng_put_slot(a, ed_skey + 32 * j, w);
    }
    if r < 7 {
        store64(rec, 1);
        store64(rec + 8, ed_below(1000));
        if ed_below(4) == 0 {
            store64(rec + 8, kvr_next(ed_rng));
        }
        ed_word32(rec + 16);
        ed_cp(rec + 48, ed_codeh + 32 * ed_below(ED_NC), 32);
        ed_zero(rec + 80, 32);
        if ed_below(10) < 3 {
            ed_rand(rec + 80, 32);
        }
        let cc = 0;
        if ed_is0(rec + 80, 32) == 0 {
            cc = rec + 80;
        }
        return eng_put_account(a, load64(rec + 8), rec + 16, rec + 48, cc);
    }
    if r == 7 {
        ed_zero(rec, ed_mr);
        let rc = eng_del_account(a);
        if rc != 0 || ed_below(2) == 0 {
            return rc;
        }
        // re-create in the same batch: applies after the wipe
        store64(rec, 1);
        store64(rec + 8, ed_below(50));
        ed_word32(rec + 16);
        ed_cp(rec + 48, ed_codeh + 32 * ed_below(ED_NC), 32);
        rc = eng_put_account(a, load64(rec + 8), rec + 16, rec + 48, 0);
        let k = ed_below(4);
        while k > 0 && rc == 0 fuel 8 {
            let j = ed_below(ed_ns);
            ed_word32(rec + 112 + 32 * j);
            rc = eng_put_slot(a, ed_skey + 32 * j, rec + 112 + 32 * j);
            k = k - 1;
        }
        return rc;
    }
    if r == 8 {
        let c = ed_below(ED_NC);
        ed_cw[c] = 1;
        return eng_put_code(ed_codeh + 32 * c, ed_code + ED_CMAX * c, ed_codel[c]);
    }
    let l = ed_below(257);
    store64(ed_metaw, l);
    ed_rand(ed_metaw + 8, l);
    return eng_set_meta(ed_metaw + 8, l);
}

// Stage one random block into eng and ed_mw; 1 if it should commit.
fn ed_stage_block() -> u64 {
    let n = 1 + ed_below(12);
    let k = 0;
    while k < n fuel ED_FUEL {
        let rc = ed_op();
        if rc != 0 {
            ed_violation(28, rc);
        }
        k = k + 1;
    }
    if ed_below(10) < 3 {
        let t = ed_t;
        ed_root_of(ed_mw, t + 1536);
        let rc = eng_root_pending(t + 1568);
        if rc != 0 || ed_eq(t + 1536, t + 1568, 32) == 0 {
            ed_violation(18, rc);
        }
        if ed_below(2) == 0 {
            // idempotent
            eng_root_pending(t + 1568);
            if ed_eq(t + 1536, t + 1568, 32) == 0 {
                ed_violation(18, 1);
            }
        }
    }
    if ed_below(100) < 8 {
        return 0;
    }
    return 1;
}

fn ed_abort() -> u64 {
    eng_abort();
    ed_cp(ed_mw, ed_mc, ed_mr * ed_na);
    let c = 0;
    while c < ED_NC fuel ED_NC {
        ed_cw[c] = ed_cc[c];
        c = c + 1;
    }
    store64(ed_metaw, load64(ed_metac));
    ed_cp(ed_metaw + 8, ed_metac + 8, 256);
    ed_n_aborts = ed_n_aborts + 1;
    return 0;
}

// The working model becomes the committed one.
fn ed_ack() -> u64 {
    ed_cp(ed_mc, ed_mw, ed_mr * ed_na);
    let c = 0;
    while c < ED_NC fuel ED_NC {
        ed_cc[c] = ed_cw[c];
        c = c + 1;
    }
    store64(ed_metac, load64(ed_metaw));
    ed_cp(ed_metac + 8, ed_metaw + 8, 256);
    return 0;
}

fn ed_open() -> u64 {
    let rc = eng_open(bufaddr(ed_path), 8);
    if rc != 0 {
        ed_violation(17, rc);
    }
    return rc;
}

fn ed_dst(blocks: u64) -> u64 {
    ed_setup(ED_NA, ED_NSD);
    sd_init(ED_SIM, ed_seed);
    if ed_open() != 0 {
        return 0;
    }
    ed_check(ed_mc);
    let b = 1;
    while b <= blocks fuel ED_FUEL {
        ed_block = b;
        if ed_stage_block() == 0 {
            ed_abort();
        } else {
            let rc = eng_commit(b);
            if rc != 0 {
                ed_violation(28, rc);
                ed_abort();
            } else {
                ed_ack();
                ed_n_commits = ed_n_commits + 1;
                if eng_block() != b {
                    ed_violation(3, eng_block());
                }
            }
            ed_check(ed_mc);
        }
        if b % 7 == 0 {
            eng_close();
            ed_n_reopens = ed_n_reopens + 1;
            if ed_open() != 0 {
                return 0;
            }
            ed_check(ed_mc);
        }
        b = b + 1;
    }
    eng_close();
    return 0;
}

// --- crash ----------------------------------------------------------------------

fn ed_recover(inflight: u64, blk: u64) -> u64 {
    sd_crash();
    sd_clear_targets();
    eng_forget();
    ed_n_crashes = ed_n_crashes + 1;
    let rc = eng_open(bufaddr(ed_path), 8);
    if rc != 0 {
        ed_violation(17, rc);
        return 1;
    }
    // the in-flight commit landed iff Meta names its block
    if inflight == 1 && eng_block() == blk {
        ed_ack();
    }
    let before = ed_bad;
    ed_check(ed_mc);
    if ed_bad == before {
        ed_n_surv = ed_n_surv + 1;
    }
    ed_cp(ed_mw, ed_mc, ed_mr * ed_na);
    let c = 0;
    while c < ED_NC fuel ED_NC {
        ed_cw[c] = ed_cc[c];
        c = c + 1;
    }
    store64(ed_metaw, load64(ed_metac));
    ed_cp(ed_metaw + 8, ed_metac + 8, 256);
    return 0;
}

fn ed_crash(scen: u64) -> u64 {
    ed_setup(ED_NA, ED_NSD);
    let s = 0;
    while s < scen fuel ED_FUEL {
        ed_zero(ed_mw, ed_mr * ed_na);
        ed_zero(ed_mc, ed_mr * ed_na);
        let c = 0;
        while c < ED_NC fuel ED_NC {
            ed_cw[c] = 0;
            ed_cc[c] = 0;
            c = c + 1;
        }
        store64(ed_metaw, 0);
        store64(ed_metac, 0);
        eng_forget();
        sd_init(ED_SIM, ed_seed * 1000 + s);
        if ed_open() != 0 {
            return 0;
        }
        sd_crash_at = sd_ops + 1 + ed_below(120);
        let b = 1;
        while sd_crashed == 0 && b < 200 fuel ED_FUEL {
            ed_block = b;
            if ed_stage_block() == 0 {
                ed_abort();
            } else {
                let rc = eng_commit(b);
                if rc != 0 {
                    ed_violation(28, rc);
                }
                if sd_crashed == 1 {
                    ed_recover(1, b);
                    break;
                }
                ed_ack();
                ed_n_commits = ed_n_commits + 1;
                if ed_below(6) == 0 {
                    eng_close();
                    if sd_crashed == 1 {
                        ed_recover(0, 0);
                        break;
                    }
                    if ed_open() != 0 {
                        return 0;
                    }
                    if sd_crashed == 1 {
                        ed_recover(0, 0);
                        break;
                    }
                }
            }
            b = b + 1;
        }
        if sd_crashed == 0 {
            sd_clear_targets();
        }
        // continue a few blocks after recovery, then a clean reopen
        let k = 0;
        while k < 3 fuel 3 {
            ed_block = 1000 + k;
            if ed_stage_block() == 1 {
                if eng_commit(1000 + k) == 0 {
                    ed_ack();
                }
            } else {
                ed_abort();
            }
            k = k + 1;
        }
        eng_close();
        if ed_open() != 0 {
            return 0;
        }
        ed_check(ed_mc);
        eng_close();
        s = s + 1;
    }
    return 0;
}

// --- bulk -----------------------------------------------------------------------
// entries: ed_ent[i] = kind (0 account, 1 slot) | acct << 8 | slot << 24

var ed_ent: u64;
var ed_nent: u64;

var ed_dupv: u64;

// 1 when big-endian a > b (32 bytes).
fn ed_gt32(a: u64, b: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        if load8(a + i) != load8(b + i) {
            if load8(a + i) > load8(b + i) {
                return 1;
            }
            return 0;
        }
        i = i + 1;
    }
    return 0;
}

fn ed_bulk_gen() -> u64 {
    ed_setup(ED_NBA, ED_NBS);
    ed_ent = arena_alloc(8 * (ED_NBA * (2 * ED_NBS + 20) + 64));
    ed_dupv = arena_alloc(32 * ED_NBA * ED_NBS);
    ed_nent = 0;
    let i = 0;
    while i < ED_NBA fuel ED_FUEL {
        let r = ed_rec(ed_mc, i);
        store64(r, 1);
        store64(r + 8, ed_below(100));
        ed_word32(r + 16);
        ed_cp(r + 48, ed_codeh + 32 * ed_below(ED_NC), 32);
        if ed_below(2) == 0 {
            ed_rand(r + 80, 32);
        }
        store64(ed_ent + 8 * ed_nent, i << 8);
        ed_nent = ed_nent + 1;
        // account 0: no slots; 1, 2: many; others: a few
        let ns = 0;
        if i == 1 || i == 2 {
            ns = ED_NBS;
        } else if i > 2 {
            ns = ed_below(8);
        }
        let j = 0;
        while j < ns fuel ED_FUEL {
            let v = r + 112 + 32 * j;
            ed_word32(v);
            if ed_below(12) == 0 {
                // a duplicate in random order: the larger value wins
                // (a zero one is skipped like any zero value)
                let d = ed_dupv + 32 * (i * ED_NBS + j);
                ed_word32(d);
                if ed_below(4) == 0 {
                    ed_zero(d, 32);
                }
                if ed_gt32(d, v) == 1 {
                    ed_cp(v, d, 32);
                }
                store64(ed_ent + 8 * ed_nent, 2 | (i << 8) | (j << 24));
                ed_nent = ed_nent + 1;
            }
            store64(ed_ent + 8 * ed_nent, 1 | (i << 8) | (j << 24));
            ed_nent = ed_nent + 1;
            j = j + 1;
        }
        i = i + 1;
    }
    // shuffle: duplicates come before or after the value the model keeps
    i = ed_nent;
    while i > 1 fuel ED_FUEL {
        let j = ed_below(i);
        let x = load64(ed_ent + 8 * (i - 1));
        store64(ed_ent + 8 * (i - 1), load64(ed_ent + 8 * j));
        store64(ed_ent + 8 * j, x);
        i = i - 1;
    }
    let c = 0;
    while c < ED_NC fuel ED_NC {
        ed_cc[c] = 1;
        c = c + 1;
    }
    store64(ed_metac, 40);
    ed_rand(ed_metac + 8, 40);
    return 0;
}

// The import of all entries; 0, or the first failing rc.
fn ed_bulk_run(root: u64) -> u64 {
    let rc = eng_bulk_begin(bufaddr(ed_path), ed_nent);
    if rc != 0 {
        return rc;
    }
    let w = ed_t + 2048;
    let i = 0;
    while i < ed_nent fuel ED_FUEL {
        let e = load64(ed_ent + 8 * i);
        let a = (e >> 8) & 65535;
        let j = e >> 24;
        let r = ed_rec(ed_mc, a);
        if (e & 255) == 0 {
            let cc = 0;
            if ed_is0(r + 80, 32) == 0 {
                cc = r + 80;
            }
            rc = eng_bulk_account(ed_addr + 32 * a, load64(r + 8), r + 16, r + 48, cc);
        } else if (e & 255) == 1 {
            rc = eng_bulk_slot(ed_addr + 32 * a, ed_skey + 32 * j, r + 112 + 32 * j);
        } else {
            rc = eng_bulk_slot(ed_addr + 32 * a, ed_skey + 32 * j, ed_dupv + 32 * (a * ED_NBS + j));
        }
        if rc != 0 {
            return rc;
        }
        if i == ed_nent / 2 {
            // a zero value is skipped
            ed_zero(w, 32);
            eng_bulk_slot(ed_addr, ed_skey, w);
            let c = 0;
            while c < ED_NC fuel ED_NC {
                eng_bulk_code(ed_codeh + 32 * c, ed_code + ED_CMAX * c, ed_codel[c]);
                c = c + 1;
            }
        }
        i = i + 1;
    }
    return eng_bulk_finish(ed_metac + 8, load64(ed_metac), root);
}

fn ed_bulk(scen: u64) -> u64 {
    ed_bulk_gen();
    // room past the 16 MiB store for the import's spool
    eng_sim_size = 2 * ED_SIM;
    sd_init(eng_sim_size, ed_seed);
    // tiny sorters: every sorter writes several runs and merges them
    eng_bulk_mem = 24576;
    let t = ed_t;
    let rc = ed_bulk_run(t + 1700);
    if rc != 0 {
        ed_violation(30, rc);
        return 0;
    }
    let ops = sd_ops;
    if kv_xs_g(0, 5) < 2 || kv_xs_g(3, 5) < 2 {
        ed_violation(30, 9000 + kv_xs_g(0, 5));
    }
    if kv_verify() != 0 {
        ed_violation(30, 8000);
    }
    ed_root_of(ed_mc, t + 1732);
    if ed_eq(t + 1700, t + 1732, 32) == 0 {
        ed_violation(19, 0);
    }
    ed_check(ed_mc);
    eng_close();
    if ed_open() != 0 {
        return 0;
    }
    ed_check(ed_mc);
    eng_close();
    // the same data through the staged path on a fresh (empty-import) datadir
    rc = eng_bulk_begin(bufaddr(ed_path), 0);
    if rc == 0 {
        rc = eng_bulk_finish(0, 0, t + 1764);
    }
    if rc != 0 {
        ed_violation(30, rc);
        return 0;
    }
    ed_zero(t + 1796, 32);
    store8(t + 1796, 0x80);
    st_keccak256(t + 1796, 1, t + 1796);
    if ed_eq(t + 1764, t + 1796, 32) == 0 {
        ed_violation(29, 0);
    }
    let i = 0;
    while i < ED_NBA fuel ED_FUEL {
        let r = ed_rec(ed_mc, i);
        let cc = 0;
        if ed_is0(r + 80, 32) == 0 {
            cc = r + 80;
        }
        eng_put_account(ed_addr + 32 * i, load64(r + 8), r + 16, r + 48, cc);
        let j = 0;
        while j < ED_NBS fuel ED_FUEL {
            if ed_is0(r + 112 + 32 * j, 32) == 0 {
                eng_put_slot(ed_addr + 32 * i, ed_skey + 32 * j, r + 112 + 32 * j);
            }
            j = j + 1;
        }
        i = i + 1;
    }
    let c = 0;
    while c < ED_NC fuel ED_NC {
        eng_put_code(ed_codeh + 32 * c, ed_code + ED_CMAX * c, ed_codel[c]);
        c = c + 1;
    }
    eng_set_meta(ed_metac + 8, load64(ed_metac));
    rc = eng_commit(0);
    if rc != 0 {
        ed_violation(28, rc);
    }
    eng_root(t + 1764);
    if ed_eq(t + 1764, t + 1700, 32) == 0 {
        ed_violation(20, 0);
    }
    ed_check(ed_mc);
    eng_close();
    // power loss during an import
    let s = 0;
    while s < scen fuel ED_FUEL {
        let at = 1 + ed_below(ops);
        if s % 4 == 3 {
            // near the end: the last commit or the header's flag clear
            at = ops - ed_below(6);
        }
        sd_crash_at = at;
        rc = ed_bulk_run(t + 1828);
        if sd_crashed == 0 {
            sd_clear_targets();
            eng_close();
        } else {
            sd_crash();
            sd_clear_targets();
            eng_forget();
            ed_n_crashes = ed_n_crashes + 1;
        }
        rc = eng_open(bufaddr(ed_path), 8);
        if rc == 5 {
            ed_n_rc5 = ed_n_rc5 + 1;
        } else if rc == 0 {
            eng_root(t + 1860);
            if ed_eq(t + 1860, t + 1700, 32) == 1 {
                ed_n_whole = ed_n_whole + 1;
                ed_check(ed_mc);
            } else if ed_eq(t + 1860, t + 1796, 32) == 1 && at <= 2 {
                ed_n_fresh = ed_n_fresh + 1;
            } else {
                ed_violation(21, at);
            }
            eng_close();
        } else {
            ed_violation(21, 1000 + rc);
        }
        s = s + 1;
    }
    ed_bulk_incr(t);
    return 0;
}

// A whole import, then random blocks through the incremental path (puts,
// slot deletes, del_account wipes and re-creates, code, meta), reopens and
// kv's own check, against the model.
fn ed_bulk_incr(t: u64) -> u64 {
    sd_crash_at = 0;
    let rc = ed_bulk_run(t + 1828);
    if rc != 0 || ed_eq(t + 1828, t + 1700, 32) == 0 {
        ed_violation(30, 7000 + rc);
        return 0;
    }
    eng_close();
    if ed_open() != 0 {
        return 0;
    }
    ed_check(ed_mc);
    ed_cp(ed_mw, ed_mc, ed_mr * ed_na);
    let c = 0;
    while c < ED_NC fuel ED_NC {
        ed_cw[c] = ed_cc[c];
        c = c + 1;
    }
    store64(ed_metaw, load64(ed_metac));
    ed_cp(ed_metaw + 8, ed_metac + 8, 256);
    let b = 1;
    while b <= 24 fuel 24 {
        ed_block = b;
        if ed_stage_block() == 0 {
            ed_abort();
        } else {
            rc = eng_commit(b);
            if rc != 0 {
                ed_violation(28, rc);
                ed_abort();
            } else {
                ed_ack();
                ed_n_commits = ed_n_commits + 1;
            }
            ed_check(ed_mc);
        }
        if b % 6 == 0 {
            eng_close();
            ed_n_reopens = ed_n_reopens + 1;
            if ed_open() != 0 {
                return 0;
            }
            ed_check(ed_mc);
            if kv_verify() != 0 {
                ed_violation(30, 8001);
            }
        }
        b = b + 1;
    }
    eng_close();
    return 0;
}

// --- block layers (eng_stage_end / eng_commit(k) / eng_drop_after) ---------------
// The model keeps one snapshot of the working model per layer (accounts,
// code flags, meta), oldest first, over the committed model ed_mc.

const ED_LM = 48;
var ed_ls: u64;
var ed_lmeta: u64;
var ed_lb: [u64; 48];
var ed_lcc: [u64; 192];
var ed_nl: u64;
var ed_cb: u64;
var ed_n_layers: u64;
var ed_n_drops: u64;
var ed_n_finals: u64;
var ed_items_first: u64;
var ed_items_last: u64;
var ed_kops: u64;   // disk ops of the last eng_commit (ed_final), for ed_lcrash

fn ed_msz() -> u64 {
    return ed_mr * ed_na;
}

fn ed_snap(i: u64) -> u64 {
    return ed_ls + ed_msz() * i;
}

fn ed_lsetup() -> u64 {
    if ed_ls == 0 {
        ed_ls = arena_alloc(ed_msz() * ED_LM);
        ed_lmeta = arena_alloc(512 * ED_LM);
    }
    ed_nl = 0;
    ed_cb = 0;
    return 0;
}

// The working model becomes layer b.
fn ed_push(b: u64) -> u64 {
    let i = ed_nl;
    ed_cp(ed_snap(i), ed_mw, ed_msz());
    let c = 0;
    while c < ED_NC fuel ED_NC {
        ed_lcc[i * ED_NC + c] = ed_cw[c];
        c = c + 1;
    }
    store64(ed_lmeta + 512 * i, load64(ed_metaw));
    ed_cp(ed_lmeta + 512 * i + 8, ed_metaw + 8, 256);
    ed_lb[i] = b;
    ed_nl = i + 1;
    return 0;
}

// The working model back to the newest layer (or the committed model).
fn ed_restore_top() -> u64 {
    if ed_nl == 0 {
        ed_cp(ed_mw, ed_mc, ed_msz());
        let c = 0;
        while c < ED_NC fuel ED_NC {
            ed_cw[c] = ed_cc[c];
            c = c + 1;
        }
        store64(ed_metaw, load64(ed_metac));
        ed_cp(ed_metaw + 8, ed_metac + 8, 256);
        return 0;
    }
    let i = ed_nl - 1;
    ed_cp(ed_mw, ed_snap(i), ed_msz());
    let c = 0;
    while c < ED_NC fuel ED_NC {
        ed_cw[c] = ed_lcc[i * ED_NC + c];
        c = c + 1;
    }
    store64(ed_metaw, load64(ed_lmeta + 512 * i));
    ed_cp(ed_metaw + 8, ed_lmeta + 512 * i + 8, 256);
    return 0;
}

// Layer i of the model is now committed: it becomes ed_mc, the older
// layers go and the newer ones move down.
fn ed_lack(i: u64) -> u64 {
    ed_cp(ed_mc, ed_snap(i), ed_msz());
    let c = 0;
    while c < ED_NC fuel ED_NC {
        ed_cc[c] = ed_lcc[i * ED_NC + c];
        c = c + 1;
    }
    store64(ed_metac, load64(ed_lmeta + 512 * i));
    ed_cp(ed_metac + 8, ed_lmeta + 512 * i + 8, 256);
    ed_cb = ed_lb[i];
    let j = 0;
    while j + i + 1 < ed_nl fuel ED_FUEL {
        let f = j + i + 1;
        ed_cp(ed_snap(j), ed_snap(f), ed_msz());
        c = 0;
        while c < ED_NC fuel ED_NC {
            ed_lcc[j * ED_NC + c] = ed_lcc[f * ED_NC + c];
            c = c + 1;
        }
        ed_cp(ed_lmeta + 512 * j, ed_lmeta + 512 * f, 264);
        ed_lb[j] = ed_lb[f];
        j = j + 1;
    }
    ed_nl = ed_nl - i - 1;
    return 0;
}

// Every read at layer i (eng_root_at, eng_account_at, eng_slot_at,
// eng_has_slots_at, eng_code_at) against the model's snapshot.
fn ed_check_at(i: u64) -> u64 {
    let t = ed_t;
    let m = ed_snap(i);
    let b = ed_lb[i];
    ed_root_of(m, t);
    if eng_root_at(b, t + 32) != 1 || ed_eq(t, t + 32, 32) == 0 {
        ed_violation(37, b);
    }
    let k = 0;
    while k < ed_na fuel ED_FUEL {
        let r = ed_rec(m, k);
        let a = ed_addr + 32 * k;
        let f = eng_account_at(b, a, t + 64);
        if f != load64(r) {
            ed_violation(38, k);
        } else if f == 1 {
            if load64(t + 64) != load64(r + 8) || ed_eq(t + 72, r + 16, 32) == 0
                || ed_eq(t + 104, r + 48, 32) == 0 || ed_eq(t + 168, r + 80, 32) == 0 {
                ed_violation(38, 100 + k);
            }
        }
        let nz = 0;
        let j = 0;
        while j < ed_ns fuel ED_FUEL {
            let want = r + 112 + 32 * j;
            let g = eng_slot_at(b, a, ed_skey + 32 * j, t + 256);
            if ed_eq(t + 256, want, 32) == 0 || g != 1 - ed_is0(want, 32) {
                ed_violation(39, k * 1000 + j);
            }
            nz = nz + 1 - ed_is0(want, 32);
            j = j + 1;
        }
        let hs = 0;
        if f == 1 && nz > 0 {
            hs = 1;
        }
        if eng_has_slots_at(b, a) != hs {
            ed_violation(45, k);
        }
        k = k + 1;
    }
    let c = 0;
    while c < ED_NC fuel ED_NC {
        let buf = t + 4096;
        let r = eng_code_at(b, ed_codeh + 32 * c, buf, ED_CMAX);
        if ed_lcc[i * ED_NC + c] == 1 {
            if r != ed_codel[c] + 1 || ed_eq(buf, ed_code + ED_CMAX * c, ed_codel[c]) == 0 {
                ed_violation(44, c);
            }
        } else if r != 0 {
            ed_violation(44, 10 + c);
        }
        c = c + 1;
    }
    return 0;
}

// The committed reads, eng_has_slots and the layer count.
fn ed_check_c() -> u64 {
    ed_check(ed_mc);
    let k = 0;
    while k < ed_na fuel ED_FUEL {
        let r = ed_rec(ed_mc, k);
        let nz = 0;
        let j = 0;
        while j < ed_ns fuel ED_FUEL {
            nz = nz + 1 - ed_is0(r + 112 + 32 * j, 32);
            j = j + 1;
        }
        let hs = 0;
        if load64(r) == 1 && nz > 0 {
            hs = 1;
        }
        if eng_has_slots(ed_addr + 32 * k) != hs {
            ed_violation(45, 100 + k);
        }
        k = k + 1;
    }
    if eng_layers() != ed_nl {
        ed_violation(41, eng_layers());
    }
    if ed_cb != 0 && eng_block() != ed_cb {
        ed_violation(3, eng_block());
    }
    return 0;
}

// Commit layer i (eng_commit of its block) and check.
fn ed_final(i: u64) -> u64 {
    let o0 = sd_ops;
    let rc = eng_commit(ed_lb[i]);
    ed_kops = sd_ops - o0 + 2;
    if rc != 0 {
        ed_violation(40, 100 + rc);
        return rc;
    }
    ed_lack(i);
    ed_n_finals = ed_n_finals + 1;
    ed_n_commits = ed_n_commits + 1;
    ed_check_c();
    return 0;
}

// Stage one block b as a layer (or abort it): 1 if a layer was made.
fn ed_layer_block(b: u64) -> u64 {
    ed_block = b;
    if ed_stage_block() == 0 {
        eng_abort();
        ed_restore_top();
        ed_n_aborts = ed_n_aborts + 1;
        return 0;
    }
    if ed_nl >= ED_LM - 1 {
        // the model is full: finalize through this block (eng_commit above
        // the newest layer stages it first)
        ed_push(b);
        ed_final(ed_nl - 1);
        return 0;
    }
    if ed_nl > 0 && ed_below(12) == 0 {
        ed_push(b);
        ed_final(ed_nl - 1);
        return 0;
    }
    let rc = eng_stage_end(b);
    if rc != 0 {
        ed_violation(40, rc);
        eng_abort();
        ed_restore_top();
        return 0;
    }
    ed_push(b);
    ed_n_layers = ed_n_layers + 1;
    ed_check_at(ed_nl - 1);
    if eng_layers() != ed_nl || eng_layer_tip() != b {
        ed_violation(41, eng_layers());
    }
    // blocks must increase: the same block again is 13, nothing changes
    if ed_below(8) == 0 && eng_stage_end(b) != 13 {
        ed_violation(40, 13);
    }
    return 1;
}

fn ed_layers(blocks: u64) -> u64 {
    ed_setup(ED_NA, ED_NSD);
    ed_lsetup();
    sd_init(ED_SIM, ed_seed);
    if ed_open() != 0 {
        return 0;
    }
    ed_check_c();
    let b = 1;
    let steps = 0;
    while steps < blocks fuel ED_FUEL {
        steps = steps + 1;
        ed_layer_block(b);
        if ed_nl > 0 && ed_below(3) == 0 {
            ed_check_at(ed_below(ed_nl));
        }
        let r = ed_below(100);
        if r < 12 && ed_nl > 0 {
            // a reorg: keep j layers
            let j = ed_below(ed_nl);
            let keep = ed_cb;
            if j > 0 {
                keep = ed_lb[j - 1];
            }
            let gone = ed_lb[j];
            eng_drop_after(keep);
            ed_nl = j;
            ed_restore_top();
            ed_n_drops = ed_n_drops + 1;
            if eng_layers() != ed_nl || eng_root_at(gone, ed_t) != 0 {
                ed_violation(41, 1000 + eng_layers());
            }
            if ed_nl > 0 {
                ed_check_at(ed_nl - 1);
            }
            // the fork's next block may reuse the dropped numbers
            b = gone - 1;
        } else if r < 24 && ed_nl > 0 {
            ed_final(ed_below(ed_nl));
        } else if r < 28 {
            eng_close();
            ed_n_reopens = ed_n_reopens + 1;
            if ed_open() != 0 {
                return 0;
            }
            // layers live in RAM only
            ed_nl = 0;
            ed_restore_top();
            ed_check_c();
        }
        b = b + 1 + ed_below(3);
    }
    if ed_nl > 0 {
        ed_final(ed_nl - 1);
    }
    eng_close();
    if ed_open() != 0 {
        return 0;
    }
    ed_check_c();
    eng_close();
    return 0;
}

// Power loss at a random disk op during eng_commit(k) over a chain of
// layers: after eng_open the state is the previous commit or k, whole.
fn ed_lcrash(scen: u64) -> u64 {
    ed_setup(ED_NA, ED_NSD);
    ed_lsetup();
    let s = 0;
    while s < scen fuel ED_FUEL {
        ed_zero(ed_mw, ed_msz());
        ed_zero(ed_mc, ed_msz());
        let c = 0;
        while c < ED_NC fuel ED_NC {
            ed_cw[c] = 0;
            ed_cc[c] = 0;
            c = c + 1;
        }
        store64(ed_metaw, 0);
        store64(ed_metac, 0);
        ed_nl = 0;
        ed_cb = 0;
        eng_forget();
        sd_init(ED_SIM, ed_seed * 1000 + s);
        if ed_open() != 0 {
            return 0;
        }
        let nb = 3 + ed_below(8);
        ed_kops = 8;
        let b = 1;
        while b <= nb fuel ED_FUEL {
            ed_layer_block(b);
            if ed_nl > 1 && ed_below(5) == 0 {
                ed_final(ed_below(ed_nl - 1));
            }
            b = b + 1;
        }
        if ed_nl > 0 {
            let i = ed_below(ed_nl);
            let k = ed_lb[i];
            let prev = eng_block();
            ed_block = k;
            sd_crash_at = sd_ops + 1 + ed_below(ed_kops);
            let rc = eng_commit(k);
            if sd_crashed == 1 {
                sd_crash();
                sd_clear_targets();
                eng_forget();
                ed_n_crashes = ed_n_crashes + 1;
                if ed_open() != 0 {
                    return 0;
                }
                let eb = eng_block();
                if eb == k {
                    ed_lack(i);
                    ed_n_whole = ed_n_whole + 1;
                } else if eb == prev {
                    ed_n_fresh = ed_n_fresh + 1;
                } else {
                    ed_violation(42, eb);
                }
                ed_nl = 0;
                ed_cb = eb;
                let before = ed_bad;
                ed_check_c();
                if ed_bad == before {
                    ed_n_surv = ed_n_surv + 1;
                }
            } else {
                sd_clear_targets();
                if rc != 0 {
                    ed_violation(40, rc);
                } else {
                    ed_lack(i);
                    ed_n_commits = ed_n_commits + 1;
                }
            }
            ed_restore_top();
        }
        sd_clear_targets();
        eng_close();
        if ed_open() != 0 {
            return 0;
        }
        ed_nl = 0;
        ed_restore_top();
        ed_check_c();
        eng_close();
        s = s + 1;
    }
    return 0;
}

// O(block): a chain of n layers over ED_ONA accounts, 4 writes a block;
// the trie items, gets and seeks each eng_stage_end makes must not grow
// with the chain's length.
const ED_ONA = 256;

fn ed_items() -> u64 {
    return td_n_gets + td_n_seeks + td_n_hitems + td_n_litems;
}

// Block 1: ED_ONA accounts with two slots each, committed.
fn ed_obase() -> u64 {
    ed_setup(ED_ONA, 4);
    ed_lsetup();
    sd_init(ED_SIM, ed_seed);
    if ed_open() != 0 {
        return 1;
    }
    let i = 0;
    while i < ED_ONA fuel ED_FUEL {
        let rec = ed_rec(ed_mw, i);
        store64(rec, 1);
        store64(rec + 8, i + 1);
        ed_word32(rec + 16);
        ed_cp(rec + 48, ed_codeh, 32);
        eng_put_account(ed_addr + 32 * i, i + 1, rec + 16, rec + 48, 0);
        let j = 0;
        while j < 2 fuel 2 {
            ed_word32(rec + 112 + 32 * j);
            eng_put_slot(ed_addr + 32 * i, ed_skey + 32 * j, rec + 112 + 32 * j);
            j = j + 1;
        }
        i = i + 1;
    }
    if eng_commit(1) != 0 {
        ed_violation(28, 1);
    }
    ed_cp(ed_mc, ed_mw, ed_msz());
    ed_cb = 1;
    return 0;
}

// One block's 4 writes (a balance, three slots) into eng and ed_mw.
fn ed_owrites() -> u64 {
    let w = 0;
    while w < 4 fuel 4 {
        let a = ed_below(ED_ONA);
        let rec = ed_rec(ed_mw, a);
        if w == 0 {
            ed_word32(rec + 16);
            eng_put_account(ed_addr + 32 * a, load64(rec + 8), rec + 16, rec + 48, 0);
        } else {
            let j = ed_below(4);
            ed_word32(rec + 112 + 32 * j);
            eng_put_slot(ed_addr + 32 * a, ed_skey + 32 * j, rec + 112 + 32 * j);
        }
        w = w + 1;
    }
    return 0;
}

fn ed_ochain(n: u64) -> u64 {
    if ed_obase() != 0 {
        return 0;
    }
    let q = n / 4;
    if q == 0 {
        q = 1;
    }
    let b = 2;
    while b < n + 2 fuel ED_FUEL {
        ed_block = b;
        ed_owrites();
        let t0 = ed_items();
        let rc = eng_stage_end(b);
        let d = ed_items() - t0;
        if rc != 0 {
            ed_violation(40, rc);
        }
        ed_n_layers = ed_n_layers + 1;
        if b - 2 < q {
            ed_items_first = ed_items_first + d;
        }
        if b - 2 >= n - q {
            ed_items_last = ed_items_last + d;
        }
        if ed_dbg == 1 {
            mv_num(b);
            mv_put(' ');
            mv_num(d);
            mv_put('\n');
            mv_flush();
        }
        if (b % 32) == 0 || b == n + 1 {
            ed_root_of(ed_mw, ed_t);
            if eng_root_at(b, ed_t + 32) != 1 || ed_eq(ed_t, ed_t + 32, 32) == 0 {
                ed_violation(37, b);
            }
        }
        b = b + 1;
    }
    ed_items_first = ed_items_first / q;
    ed_items_last = ed_items_last / q;
    // a restage-since-finalization engine grows linearly (about n / 2 x
    // over the chain); allow 1.5x for the random trie paths
    if ed_items_last * 2 > ed_items_first * 3 + 20 {
        ed_violation(43, ed_items_last);
    }
    let crc = eng_commit(n + 1);
    if crc != 0 {
        ed_violation(28, crc);
    }
    eng_close();
    if ed_open() != 0 {
        return 0;
    }
    ed_root_of(ed_mw, ed_t);
    eng_root(ed_t + 32);
    if ed_eq(ed_t, ed_t + 32, 32) == 0 {
        ed_violation(10, n + 1);
    }
    eng_close();
    return 0;
}

// The layers' pool (eng_config_layers(1): 1 MiB) fills: eng_stage_end is 9
// with the block still staged; finalizing older layers frees room and the
// same block then stages.
fn ed_pool() -> u64 {
    if ed_obase() != 0 {
        return 0;
    }
    let b = 2;
    let got = 0;
    while got == 0 && b < 100000 fuel ED_FUEL {
        ed_block = b;
        ed_owrites();
        let rc = eng_stage_end(b);
        if rc == 9 {
            got = 1;
            ed_root_of(ed_mw, ed_t);
            if eng_root_pending(ed_t + 32) != 0 || ed_eq(ed_t, ed_t + 32, 32) == 0 {
                ed_violation(18, b);
            }
            let half = eng_layers() / 2;
            ed_n_finals = eng_layers();
            if eng_commit(1 + half) != 0 {
                ed_violation(40, 200);
            }
            if eng_stage_end(b) != 0 {
                ed_violation(40, 300);
            }
            if eng_root_at(b, ed_t + 32) != 1 || ed_eq(ed_t, ed_t + 32, 32) == 0 {
                ed_violation(37, b);
            }
        } else if rc != 0 {
            ed_violation(40, rc);
        } else {
            ed_n_layers = ed_n_layers + 1;
        }
        b = b + 1;
    }
    if got == 0 {
        ed_violation(40, 9);
    }
    if eng_commit(b - 1) != 0 {
        ed_violation(28, b - 1);
    }
    eng_close();
    if ed_open() != 0 {
        return 0;
    }
    ed_root_of(ed_mw, ed_t);
    eng_root(ed_t + 32);
    if ed_eq(ed_t, ed_t + 32, 32) == 0 {
        ed_violation(10, b);
    }
    eng_close();
    return 0;
}

fn main() -> u64 {
    if argc() > 1 {
        argv(1, ed_arg, 0, 64);
        ed_mode = ed_arg[0];
    }
    ed_seed = ed_argnum(2, 1);
    ed_dbg = ed_argnum(5, 0);
    let n = ed_argnum(3, 40);
    sr_init();
    ed_rng = arena_alloc(8);
    kvr_seed(ed_rng, ed_seed * 2654435761 + 17);
    ed_t = arena_alloc(8192);
    ed_code = arena_alloc(ED_CMAX * ED_NC);
    ed_codeh = arena_alloc(32 * ED_NC);
    ed_metaw = arena_alloc(512);
    ed_metac = arena_alloc(512);
    eng_sim_size = ED_SIM;
    eng_sim_seed = ed_seed;
    eng_config(16, 2);
    eng_config_ram(8);
    // Even seeds leave budget checkpoints in flight under a small dirty
    // budget (the node's eng_config_defer; simdisk runs each tail at the
    // next commit, so power losses land in it).
    if ed_seed % 2 == 0 { eng_config_dirty(16 + ed_seed % 48); eng_config_defer(1); }
    // Every third seed prefetches the commits' records (the node's: Preimages).
    if ed_seed % 3 == 0 { eng_config_prefetch(254); }
    if ed_mode == 'p' {
        eng_config_layers(1);
    }
    if ed_mode == 'b' {
        eng_canary = ed_argnum(3, 0);
        if eng_canary == 5 {
            // kv's bulk build drops each table's last partial leaf
            kv_bk_canary = 1;
        }
        ed_bulk(20);
    } else {
        eng_canary = ed_argnum(4, 0);
        if eng_canary == 3 {
            // kv commits without their fsync: acknowledged commits lost
            kv_canary = 1;
        }
        if eng_canary == 6 || eng_canary == 7 {
            // 6: a view reads through the layers' deletes; 7: a view
            // ignores wipe markers (eng_layers.tl)
            ly_canary = eng_canary;
        }
        if ed_mode == 'c' {
            ed_crash(n);
        } else if ed_mode == 'l' {
            ed_layers(n);
        } else if ed_mode == 'k' {
            ed_lcrash(n);
        } else if ed_mode == 'o' {
            ed_ochain(n);
        } else if ed_mode == 'p' {
            ed_pool();
        } else {
            ed_dst(n);
        }
    }
    ed_word(0);
    mv_put(' ');
    mv_put(ed_mode);
    ed_kv(2, ed_seed);
    ed_kv(27, eng_canary);
    ed_kv(4, ed_n_commits);
    ed_kv(5, ed_n_aborts);
    ed_kv(25, ed_n_reopens);
    ed_kv(26, eng_n_wiped);
    ed_kv(6, ed_n_crashes);
    ed_kv(7, ed_n_surv);
    ed_kv(22, ed_n_rc5);
    ed_kv(23, ed_n_whole);
    ed_kv(24, ed_n_fresh);
    if ed_mode == 'l' || ed_mode == 'k' || ed_mode == 'o' || ed_mode == 'p' {
        ed_kv(32, ed_n_layers);
        ed_kv(33, ed_n_drops);
        ed_kv(34, ed_n_finals);
    }
    if ed_mode == 'o' {
        ed_kv(35, ed_items_first);
        ed_kv(36, ed_items_last);
    }
    ed_kv(8, ed_bad);
    mv_put('\n');
    mv_flush();
    if ed_bad == 0 {
        return 0;
    }
    return 1;
}
@legacy;

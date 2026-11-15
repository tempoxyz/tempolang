// tl-exec state.tl: world state with a journal (abi.tl's state contract).
// Accounts are dense indices into global arrays; addresses and balances are
// WORDs in the arena. An account slot exists for every address the EVM ever
// looked at (so warm marks have a home); sx_live says whether the account
// exists in the state. Storage and transient storage are open-addressing
// hash tables over arena entries keyed by (account, key). Every change made
// while a transaction runs goes through a journaled setter; a snapshot is
// the journal length and jr_revert(snap) undoes back to it.

const SX_MAXA = 65536;
const SX_AMASK = 131071;
const SX_MAXS = 524288;
const SX_SMASK = 1048575;
const SX_SE = 192;          // storage entry: acct, key, cur, orig, warm, hslot, masked, hidden cur, hidden orig
const SX_MAXT = 2097152;    // 120M gas of warm TSTOREs (100 each) fits
const SX_TMASK = 4194303;
const SX_TE = 80;           // transient entry: acct, key, val, hslot
const SX_JMAX = 4194304;
const SX_HEAP = 1073741824; // state heap: code bytes (touched on use); a 30M-gas tx loads at most
                            // 30M / 2400 accounts of 24576 bytes (307 MB) on top of tp_cache_bound's half
const SX_K1 = 0x9E3779B97F4A7C15;
const SX_K2 = 0xC2B2AE3D27D4EB4F;
const SX_K3 = 0x165667B19E3779F9;

const J_BAL = 1;
const J_NONCE = 2;
const J_CODE = 3;
const J_STO = 4;
const J_TSTO = 5;
const J_WARMA = 6;
const J_WARMS = 7;
const J_LIVE = 8;
const J_DEAD = 9;
const J_TOUCH = 10;
const J_REFUND = 11;
const J_CMASK = 12;
const J_CC = 13;      // TIP-1108 config commitment (tempo.tl tp_cc_set): b = old registration, w = old 32 bytes

var sx_inited: u64;
@range(140737488355328) var sx_addr: u64;
@range(140737488355328) var sx_bal: u64;
@range(140737488355328) var sx_ahash: u64;
var sx_aslot: [u64; SX_MAXA];
var sx_nonce: [Nonce; SX_MAXA];
var sx_code: [u64; SX_MAXA];
var sx_clen: [u64; SX_MAXA];
var sx_live: [u8; SX_MAXA];
var sx_warm: [u8; SX_MAXA];
var sx_new: [u8; SX_MAXA];
var sx_dead: [u8; SX_MAXA];
var sx_touch: [u8; SX_MAXA];
var sx_cmask: [u8; SX_MAXA];  // created over pre-existing storage this tx (sx_mask_created)
var sx_gone: [u8; SX_MAXA];   // deleted by sx_tx_end and not yet written back (node_adapter)
var sx_n: u64;
@range(140737488355328) var sx_sto: u64;
@range(140737488355328) var sx_shash: u64;
var sx_sn: u64;
@range(140737488355328) var sx_ts: u64;
@range(140737488355328) var sx_thash: u64;
var sx_tn: u64;
@range(140737488355328) var sx_heap: u64;
var sx_htop: u64;
@range(140737488355328) var sx_zero: u64;
var jr_k: [u8; SX_JMAX];
var jr_a: [u64; SX_JMAX];
var jr_b: [u64; SX_JMAX];
@range(140737488355328) var jr_w: u64;
var jr_n: u64;
var sx_refund: u64;
var sx_gen: u64;           // bumped by sx_reset: code addresses are stable within one
// Per-transaction dirty lists (node builds: node_adapter na_init calls
// sx_dl_on). Every change a transaction makes goes through jr_push, which
// lists the account or storage entry it names once per list (marks hold
// the list's serial); sx_tx_begin, sx_tx_end and tempo.tl tp_write_back
// then visit only those instead of every account and slot the block's
// cache holds, which made a block's cost grow with the square of its
// transactions. sx_nl lists the accounts loaded since the last write-back
// (written back once, as the full scan did). A CREATE over existing
// storage (J_CMASK) masks entries without journaling each: sx_dfull makes
// the next boundaries scan everything, as do builds without sx_dl_on.
var sx_lists: u64;
var sx_dfull: u64;
var sx_dser: u64;
var sx_dla: u64;
var sx_dlam: u64;
var sx_dln: u64;
var sx_dle: u64;
var sx_dlem: u64;
var sx_dlen: u64;
var sx_nl: u64;
var sx_nlm: u64;
var sx_nln: u64;
var sx_nser: u64;

fn sx_init() -> u64 {
    if sx_inited == 1 {
        return 0;
    }
    sx_inited = 1;
    sx_addr = arena_alloc(32 * SX_MAXA);
    sx_bal = arena_alloc(32 * SX_MAXA);
    sx_ahash = arena_alloc(8 * (SX_AMASK + 1));
    sx_sto = arena_alloc(SX_SE * SX_MAXS);
    sx_shash = arena_alloc(8 * (SX_SMASK + 1));
    sx_ts = arena_alloc(SX_TE * SX_MAXT);
    sx_thash = arena_alloc(8 * (SX_TMASK + 1));
    jr_w = arena_alloc(32 * SX_JMAX);
    sx_heap = arena_alloc(SX_HEAP);
    sx_htop = 0;
    sx_zero = arena_alloc(32);
    return 0;
}

fn sx_dl_on() -> u64 {
    if sx_lists == 1 {
        return 0;
    }
    sx_dla = arena_alloc(8 * SX_MAXA);
    sx_dlam = arena_alloc(8 * SX_MAXA);
    sx_dle = arena_alloc(8 * SX_MAXS);
    sx_dlem = arena_alloc(8 * SX_MAXS);
    sx_nl = arena_alloc(8 * SX_MAXA);
    sx_nlm = arena_alloc(8 * SX_MAXA);
    sx_dser = 1;
    sx_nser = 1;
    sx_dln = 0;
    sx_dlen = 0;
    sx_nln = 0;
    sx_dfull = 1;
    sx_lists = 1;
    return 0;
}

fn sx_dl_acct(i: u64) -> u64 {
    let m = sx_dlam + 8 * i;
    if load64(m) != sx_dser {
        store64(m, sx_dser);
        store64(sx_dla + 8 * sx_dln, i);
        sx_dln = sx_dln + 1;
    }
    return 0;
}

fn sx_dl_ent(e: u64) -> u64 {
    let m = sx_dlem + 8 * e;
    if load64(m) != sx_dser {
        store64(m, sx_dser);
        store64(sx_dle + 8 * sx_dlen, e);
        sx_dlen = sx_dlen + 1;
    }
    return 0;
}

fn sx_dl_clear() -> u64 {
    sx_dser = sx_dser + 1;
    sx_dln = 0;
    sx_dlen = 0;
    sx_dfull = 0;
    return 0;
}

fn sx_nl_add(i: u64) -> u64 {
    let m = sx_nlm + 8 * i;
    if load64(m) != sx_nser {
        store64(m, sx_nser);
        store64(sx_nl + 8 * sx_nln, i);
        sx_nln = sx_nln + 1;
    }
    return 0;
}

fn sx_nl_clear() -> u64 {
    sx_nser = sx_nser + 1;
    sx_nln = 0;
    return 0;
}

// In-place heapsort of n u64 at p (ascending).
fn sx_sift(p: u64, s: u64, n: u64) -> u64 {
    let r = s;
    while 2 * r + 1 < n fuel 64 {
        let c = 2 * r + 1;
        if c + 1 < n && load64(p + 8 * c + 8) > load64(p + 8 * c) {
            c = c + 1;
        }
        let a = load64(p + 8 * r);
        let b = load64(p + 8 * c);
        if a >= b {
            return 0;
        }
        store64(p + 8 * r, b);
        store64(p + 8 * c, a);
        r = c;
    }
    return 0;
}

fn sx_sort(p: u64, n: u64) -> u64 {
    if n < 2 {
        return 0;
    }
    let s = n / 2;
    while s > 0 fuel 1048576 {
        s = s - 1;
        sx_sift(p, s, n);
    }
    let e = n;
    while e > 1 fuel 1048576 {
        e = e - 1;
        let t = load64(p);
        store64(p, load64(p + 8 * e));
        store64(p + 8 * e, t);
        sx_sift(p, 0, e);
    }
    return 0;
}

// 4-limb helpers on raw arena words (independent of word.tl).
@trusted("raw limb access: its word arguments are 32-byte cells") fn sx_wcopy(d: u64, a: u64) -> u64 {
    store64(d, load64(a));
    store64(d + 8, load64(a + 8));
    store64(d + 16, load64(a + 16));
    store64(d + 24, load64(a + 24));
    return 0;
}

fn sx_wzero(d: u64) -> u64 {
    store64(d, 0);
    store64(d + 8, 0);
    store64(d + 16, 0);
    store64(d + 24, 0);
    return 0;
}

@trusted("raw limb access: its word arguments are 32-byte cells") fn sx_wiszero(a: u64) -> u64 {
    return (load64(a) | load64(a + 8) | load64(a + 16) | load64(a + 24)) == 0;
}

@trusted("raw limb access: its word arguments are 32-byte cells") fn sx_weq(a: u64, b: u64) -> u64 {
    return load64(a) == load64(b) && load64(a + 8) == load64(b + 8) && load64(a + 16) == load64(b + 16) && load64(a + 24) == load64(b + 24);
}

@total fn sx_mix(x: u64) -> u64 {
    let h = wmul(x ^ (x >> 31), SX_K1);
    h = wmul(h ^ (h >> 29), SX_K2);
    return h ^ (h >> 32);
}

// 1 when the cache holds over half of any table (accounts, storage
// entries, code heap): tempo.tl tp_cache_bound drops it between txs.
@total fn sx_over_half() -> u64 {
    return sx_n > SX_MAXA / 2 || sx_sn > SX_MAXS / 2 || sx_htop > SX_HEAP / 2;
}

// Bytes on the state heap (code); reset by sx_reset.
fn sx_halloc(n: u64) -> u64 {
    let m = (n + 7) / 8 * 8;
    if sx_htop + m > SX_HEAP {
        rt_fatal(97);
    }
    let a = sx_heap + sx_htop;
    sx_htop = sx_htop + m;
    return a;
}

fn sx_bytes_copy(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i + 8 <= n fuel 1073741824 {
        store64(d + i, load64(s + i));
        i = i + 8;
    }
    while i < n fuel 8 {
        store8(d + i, load8(s + i));
        i = i + 1;
    }
    return 0;
}

// ---- accounts ----

@trusted("raw limb access: its word arguments are 32-byte cells") fn sx_ahash_of(w: u64) -> u64 {
    return sx_mix(load64(w) ^ wmul(load64(w + 8), SX_K3) ^ wmul(load64(w + 16), SX_K2)) & SX_AMASK;
}

@total @pre(i < SX_MAXA) fn sx_aeq(i: u64, w: u64) -> u64 {
    return sx_weq(sx_addr + 32 * i, w);
}

// index + 1 of the slot for address w, or 0 when it never had one.
fn sx_lookup(w: u64) -> u64 {
    let h = sx_ahash_of(w);
    while 1 fuel 131072 {
        let e = load64(sx_ahash + 8 * h);
        if e == 0 {
            return 0;
        }
        if sx_aeq(e - 1, w) {
            return e;
        }
        h = (h + 1) & SX_AMASK;
    }
    return 0;
}

// The slot for address w, allocated (not live) when new.
fn sx_slot(w: u64) -> u64 {
    let h = sx_ahash_of(w);
    while 1 fuel 131072 {
        let e = load64(sx_ahash + 8 * h);
        if e == 0 {
            let i = sx_n;
            if i == SX_MAXA {
                rt_fatal(96);
            }
            sx_n = sx_n + 1;
            sx_wcopy(sx_addr + 32 * i, w);
            sx_wzero(sx_bal + 32 * i);
            sx_nonce[i] = 0;
            sx_code[i] = 0;
            sx_clen[i] = 0;
            sx_live[i] = 0;
            sx_warm[i] = 0;
            sx_new[i] = 0;
            sx_dead[i] = 0;
            sx_touch[i] = 0;
            sx_gone[i] = 0;
            sx_cmask[i] = 0;
            sx_aslot[i] = h;
            store64(sx_ahash + 8 * h, i + 1);
            if sx_lists == 1 {
                sx_nl_add(i);
            }
            tp_miss_acct(i);         // tempo.tl: lazy load from the node state (off in state tests)
            return i;
        }
        if sx_aeq(e - 1, w) {
            tp_hit_acct(e - 1);      // tempo.tl: retry a failed soft load
            return e - 1;
        }
        h = (h + 1) & SX_AMASK;
    }
    return 0;
}

fn acct_find(w: u64) -> u64 {
    let e = sx_lookup(w);
    if e != 0 && sx_live[e - 1] == 1 {
        return e;
    }
    return 0;
}

fn acct_get(w: u64) -> u64 {
    let i = sx_slot(w);
    sx_live[i] = 1;
    return i;
}

@total @pre(i < SX_MAXA) fn acct_addr(i: u64) -> u64 {
    return sx_addr + 32 * i;
}

@total @pre(i < SX_MAXA) fn acct_balance(i: u64) -> u64 {
    return sx_bal + 32 * i;
}

@total @pre(i < SX_MAXA) fn acct_nonce(i: u64) -> Nonce {
    return sx_nonce[i];
}

@total @pre(i < SX_MAXA) fn acct_set_nonce(i: u64, n: Nonce) -> u64 {
    sx_nonce[i] = n;
    return 0;
}

fn acct_set_code(i: u64, buf: u64, off: u64, n: u64) -> u64 {
    let a = sx_halloc(n);
    sx_bytes_copy(a, buf + off, n);
    sx_code[i] = a;
    sx_clen[i] = n;
    return 0;
}

@total @pre(i < SX_MAXA) fn acct_code(i: u64) -> u64 {
    return sx_code[i];
}

@total @pre(i < SX_MAXA) fn acct_code_len(i: u64) -> u64 {
    return sx_clen[i];
}

@total fn acct_count() -> u64 {
    return sx_n;
}

@total @pre(i < SX_MAXA) fn acct_live(i: u64) -> u64 {
    return sx_live[i];
}

// 1 when sx_tx_end deleted account i (selfdestruct, EIP-161) since the last
// acct_clear_gone(i): the node adapter destroys it in the node state.
@total @pre(i < SX_MAXA) fn acct_gone(i: u64) -> u64 {
    return sx_gone[i];
}

@total @pre(i < SX_MAXA) fn acct_clear_gone(i: u64) -> u64 {
    sx_gone[i] = 0;
    return 0;
}

// EIP-161 empty (or absent).
fn sx_empty(i: u64) -> u64 {
    return sx_nonce[i] == 0 && sx_clen[i] == 0 && sx_wiszero(sx_bal + 32 * i);
}

// ---- storage (t = 0) and transient storage (t = 1) ----

@trusted("raw limb access: its word arguments are 32-byte cells") fn sx_shash_of(i: u64, k: u64) -> u64 {
    return sx_mix(load64(k) ^ wmul(load64(k + 8), SX_K1) ^ wmul(load64(k + 16), SX_K2) ^ wmul(load64(k + 24), SX_K3) ^ wmul(i + 1, 0x2545F4914F6CDD1D));
}

// Entry index + 1 of (acct i, key k) in table t; with create, made (zero) when absent.
fn sx_sfind(t: u64, i: u64, k: u64, create: u64) -> u64 {
    let base = sx_sto;
    let hash = sx_shash;
    let mask = SX_SMASK;
    let es = SX_SE;
    if t == 1 {
        base = sx_ts;
        hash = sx_thash;
        mask = SX_TMASK;
        es = SX_TE;
    }
    let h = sx_shash_of(i, k) & mask;
    while 1 fuel 1048576 {
        let e = load64(hash + 8 * h);
        if e == 0 {
            if create == 0 {
                return 0;
            }
            let n = sx_sn;
            if t == 1 {
                n = sx_tn;
                if n == SX_MAXT {
                    rt_fatal(95);
                }
                sx_tn = sx_tn + 1;
            } else {
                if n == SX_MAXS {
                    rt_fatal(95);
                }
                sx_sn = sx_sn + 1;
            }
            let a = base + es * n;
            store64(a, i);
            sx_wcopy(a + 8, k);
            sx_wzero(a + 40);
            if t == 1 {
                store64(a + 72, h);
            } else {
                sx_wzero(a + 72);
                store64(a + 104, 0);
                store64(a + 112, h);
                store64(a + 120, 0);
            }
            store64(hash + 8 * h, n + 1);
            if t == 0 {
                tp_miss_slot(n);     // tempo.tl: lazy load from the node state
                if sx_cmask[i] == 1 {
                    sx_mask_ent(a);
                }
            }
            return n + 1;
        }
        let ea = base + es * (e - 1);
        if load64(ea) == i && sx_weq(ea + 8, k) {
            if t == 0 {
                tp_hit_slot(e - 1);  // tempo.tl: retry a failed soft load
            }
            return e;
        }
        h = (h + 1) & mask;
    }
    return 0;
}

@total @pre(e < SX_MAXS) fn sx_ent(e: u64) -> u64 {
    return sx_sto + SX_SE * e;
}

@total @pre(e < SX_MAXT) fn sx_tent(e: u64) -> u64 {
    return sx_ts + SX_TE * e;
}

fn sto_set(i: u64, k: u64, v: u64) -> u64 {
    let e = sx_sfind(0, i, k, 1) - 1;
    let a = sx_ent(e);
    sx_wcopy(a + 40, v);
    sx_wcopy(a + 72, v);
    return 0;
}

fn sto_get(i: u64, k: u64, out: u64) -> u64 {
    let e = sx_sfind(0, i, k, 0);
    if e == 0 {
        sx_wzero(out);
        return 0;
    }
    sx_wcopy(out, sx_ent(e - 1) + 40);
    return 0;
}

fn sto_count_nonzero(i: u64) -> u64 {
    let c = 0;
    let e = 0;
    while e < sx_sn fuel SX_MAXS {
        let a = sx_ent(e);
        if load64(a) == i && sx_wiszero(a + 40) == 0 {
            c = c + 1;
        }
        e = e + 1;
    }
    return c;
}

fn sto_slot(i: u64, k: u64, key_out: u64, val_out: u64) -> u64 {
    let c = 0;
    let e = 0;
    while e < sx_sn fuel SX_MAXS {
        let a = sx_ent(e);
        if load64(a) == i && sx_wiszero(a + 40) == 0 {
            if c == k {
                sx_wcopy(key_out, a + 8);
                sx_wcopy(val_out, a + 40);
                return 1;
            }
            c = c + 1;
        }
        e = e + 1;
    }
    return 0;
}

// Any non-zero storage (EIP-7610 collision). Cached slots first; with
// tp_miss on, slots never loaded live in the node state (tempo.tl).
fn sx_has_storage(i: u64) -> u64 {
    let e = 0;
    while e < sx_sn fuel SX_MAXS {
        let a = sx_ent(e);
        if load64(a) == i && sx_wiszero(a + 40) == 0 {
            return 1;
        }
        e = e + 1;
    }
    return tp_miss_has_storage(i);
}

fn sx_tclear() -> u64 {
    let e = 0;
    while e < sx_tn fuel SX_MAXT {
        store64(sx_thash + 8 * load64(sx_tent(e) + 72), 0);
        e = e + 1;
    }
    sx_tn = 0;
    return 0;
}

fn sx_reset() -> u64 {
    let i = 0;
    while i < sx_n fuel SX_MAXA {
        store64(sx_ahash + 8 * sx_aslot[i], 0);
        i = i + 1;
    }
    sx_n = 0;
    let e = 0;
    while e < sx_sn fuel SX_MAXS {
        store64(sx_shash + 8 * load64(sx_ent(e) + 112), 0);
        e = e + 1;
    }
    sx_sn = 0;
    sx_tclear();
    sx_htop = 0;
    jr_n = 0;
    sx_refund = 0;
    sx_gen = sx_gen + 1;
    if sx_lists == 1 {
        sx_dl_clear();
        sx_nl_clear();
    }
    return 0;
}

// ---- journal ----

fn jr_push(k: u64, a: u64, b: u64) -> u64 {
    let j = jr_n;
    if j == SX_JMAX {
        rt_fatal(94);
    }
    jr_k[j] = k;
    jr_a[j] = a;
    jr_b[j] = b;
    jr_n = j + 1;
    if sx_lists == 1 {
        if k == J_STO || k == J_WARMS {
            sx_dl_ent(a);
        } else if k == J_CMASK {
            sx_dfull = 1;
        } else if k != J_TSTO && k != J_REFUND {
            sx_dl_acct(a);
        }
    }
    return jr_w + 32 * j;
}

fn jr_revert(snap: u64) -> u64 {
    while jr_n > snap fuel SX_JMAX {
        jr_n = jr_n - 1;
        let j = jr_n;
        let k = jr_k[j];
        let a = jr_a[j];
        let b = jr_b[j];
        let w = jr_w + 32 * j;
        if k == J_BAL {
            sx_wcopy(sx_bal + 32 * a, w);
        } else if k == J_NONCE {
            sx_nonce[a] = b;
        } else if k == J_CODE {
            sx_code[a] = b;
            sx_clen[a] = load64(w);
        } else if k == J_STO {
            sx_wcopy(sx_ent(a) + 40, w);
        } else if k == J_TSTO {
            sx_wcopy(sx_tent(a) + 40, w);
        } else if k == J_WARMA {
            sx_warm[a] = 0;
        } else if k == J_WARMS {
            store64(sx_ent(a) + 104, 0);
        } else if k == J_LIVE {
            sx_live[a] = b & 1;
            sx_new[a] = b >> 1;
        } else if k == J_DEAD {
            sx_dead[a] = 0;
        } else if k == J_TOUCH {
            sx_touch[a] = 0;
        } else if k == J_REFUND {
            sx_refund = b;
        } else if k == J_CMASK {
            sx_unmask(a, 0);
        } else if k == J_CC {
            tp_cc_undo(a, b, w);
        }
    }
    return 0;
}

// ---- journaled setters (used while a transaction runs) ----

fn sx_set_bal(i: u64, w: u64) -> u64 {
    let jw = jr_push(J_BAL, i, 0);
    sx_wcopy(jw, sx_bal + 32 * i);
    sx_wcopy(sx_bal + 32 * i, w);
    return 0;
}

@pre(i < SX_MAXA) fn sx_set_nonce(i: u64, n: Nonce) -> u64 {
    jr_push(J_NONCE, i, sx_nonce[i]);
    sx_nonce[i] = n;
    return 0;
}

fn sx_set_code(i: u64, a: u64, n: u64) -> u64 {
    let jw = jr_push(J_CODE, i, sx_code[i]);
    store64(jw, sx_clen[i]);
    sx_code[i] = a;
    sx_clen[i] = n;
    return 0;
}

fn sx_sto_write(e: u64, w: u64) -> u64 {
    let a = sx_ent(e) + 40;
    let jw = jr_push(J_STO, e, 0);
    sx_wcopy(jw, a);
    sx_wcopy(a, w);
    return 0;
}

fn sx_t_write(e: u64, w: u64) -> u64 {
    let a = sx_tent(e) + 40;
    let jw = jr_push(J_TSTO, e, 0);
    sx_wcopy(jw, a);
    sx_wcopy(a, w);
    return 0;
}

// Marks account i warm; returns 1 when it was cold.
@pre(i < SX_MAXA) fn sx_warm_acct(i: u64) -> u64 {
    if sx_warm[i] == 1 {
        return 0;
    }
    jr_push(J_WARMA, i, 0);
    sx_warm[i] = 1;
    return 1;
}

fn sx_warm_slot(e: u64) -> u64 {
    let a = sx_ent(e) + 104;
    if load64(a) == 1 {
        return 0;
    }
    jr_push(J_WARMS, e, 0);
    store64(a, 1);
    return 1;
}

fn sx_make_live(i: u64) -> u64 {
    if sx_live[i] == 1 {
        return 0;
    }
    jr_push(J_LIVE, i, sx_live[i] | (sx_new[i] << 1));
    sx_live[i] = 1;
    return 0;
}

// Created in this transaction (EIP-6780).
fn sx_mark_new(i: u64) -> u64 {
    jr_push(J_LIVE, i, sx_live[i] | (sx_new[i] << 1));
    sx_live[i] = 1;
    sx_new[i] = 1;
    return 0;
}

// Storage of an account created over pre-existing storage (Tempo forks:
// no EIP-7610 storage collision). Tempo's EVM (evm2) reads such an account's
// storage as empty for the rest of the transaction (current and original
// zero) and commits only the slots whose value then differs from zero
// (revm CacheAccount::newly_created keeps the database's other slots; a
// self-destruct wipes them all). Each slot's prior values are kept at
// +128/+160 with the mark at +120; slots loaded later are masked as they
// load (sx_sfind).
fn sx_mask_ent(a: u64) -> u64 {
    store64(a + 120, 1);
    sx_wcopy(a + 128, a + 40);
    sx_wcopy(a + 160, a + 72);
    sx_wzero(a + 40);
    sx_wzero(a + 72);
    return 0;
}

fn sx_mask_created(i: u64) -> u64 {
    if sx_cmask[i] == 1 {
        return 0;
    }
    jr_push(J_CMASK, i, 0);
    sx_cmask[i] = 1;
    let e = 0;
    while e < sx_sn fuel SX_MAXS {
        let a = sx_ent(e);
        if load64(a) == i && load64(a + 120) == 0 {
            sx_mask_ent(a);
        }
        e = e + 1;
    }
    return 0;
}

// Ends account i's mask. keep = 0 (journal revert): every slot gets its prior
// values back. keep = 1 (end of the transaction): a slot the transaction left
// at zero gets its prior value back (it was never committed), one it left
// non-zero keeps it; originals return to the prior ones either way, so a
// node write-back sees what changed.
fn sx_unmask(i: u64, keep: u64) -> u64 {
    sx_cmask[i] = 0;
    let e = 0;
    while e < sx_sn fuel SX_MAXS {
        let a = sx_ent(e);
        if load64(a) == i && load64(a + 120) == 1 {
            store64(a + 120, 0);
            if keep == 0 || sx_wiszero(a + 40) {
                sx_wcopy(a + 40, a + 128);
            }
            sx_wcopy(a + 72, a + 160);
        }
        e = e + 1;
    }
    return 0;
}

@pre(i < SX_MAXA) fn sx_mark_dead(i: u64) -> u64 {
    if sx_dead[i] == 1 {
        return 0;
    }
    jr_push(J_DEAD, i, 0);
    sx_dead[i] = 1;
    return 0;
}

@pre(i < SX_MAXA) fn sx_touch_j(i: u64) -> u64 {
    if sx_touch[i] == 1 {
        return 0;
    }
    jr_push(J_TOUCH, i, 0);
    sx_touch[i] = 1;
    return 0;
}

// sx_refund += d (two's complement, may go negative inside a transaction).
fn sx_refund_add(d: u64) -> u64 {
    jr_push(J_REFUND, 0, sx_refund);
    sx_refund = wadd(sx_refund, d);
    return 0;
}

fn sx_delete(i: u64) -> u64 {
    sx_live[i] = 0;
    sx_gone[i] = 1;
    sx_nonce[i] = 0;
    sx_code[i] = 0;
    sx_clen[i] = 0;
    sx_wzero(sx_bal + 32 * i);
    let e = 0;
    while e < sx_sn fuel SX_MAXS {
        let a = sx_ent(e);
        if load64(a) == i {
            sx_wzero(a + 40);
            sx_wzero(a + 72);
        }
        e = e + 1;
    }
    return 0;
}

// Start of a transaction: originals := current, nothing warm, transient cleared.
fn sx_clear_marks(i: u64) -> u64 {
    let e = 0;
    while e < sx_sn fuel SX_MAXS {
        let a = sx_ent(e);
        if load64(a) == i {
            store64(a + 120, 0);
        }
        e = e + 1;
    }
    return 0;
}

fn sx_tx_begin() -> u64 {
    if sx_lists == 1 && sx_dfull == 0 {
        let q = 0;
        while q < sx_dln fuel SX_MAXA {
            let x = load64(sx_dla + 8 * q);
            sx_warm[x] = 0;
            sx_new[x] = 0;
            sx_dead[x] = 0;
            sx_touch[x] = 0;
            q = q + 1;
        }
        q = 0;
        while q < sx_dlen fuel SX_MAXS {
            let a = sx_ent(load64(sx_dle + 8 * q));
            sx_wcopy(a + 72, a + 40);
            store64(a + 104, 0);
            q = q + 1;
        }
        sx_dl_clear();
        sx_tclear();
        jr_n = 0;
        sx_refund = 0;
        return 0;
    }
    if sx_lists == 1 {
        sx_dl_clear();
    }
    let i = 0;
    while i < sx_n fuel SX_MAXA {
        sx_warm[i] = 0;
        sx_new[i] = 0;
        sx_dead[i] = 0;
        sx_touch[i] = 0;
        i = i + 1;
    }
    let e = 0;
    while e < sx_sn fuel SX_MAXS {
        let a = sx_ent(e);
        sx_wcopy(a + 72, a + 40);
        store64(a + 104, 0);
        e = e + 1;
    }
    sx_tclear();
    jr_n = 0;
    sx_refund = 0;
    return 0;
}

// End of a transaction: self-destructed accounts and touched empty ones go.
fn sx_tx_end() -> u64 {
    if tr_on == 1 {
        tr_state_pre();              // trace.tl
    }
    if sx_lists == 1 && sx_dfull == 0 {
        let q = 0;
        while q < sx_dln fuel SX_MAXA {
            let x = load64(sx_dla + 8 * q);
            if sx_live[x] == 1 {
                if sx_dead[x] == 1 {
                    sx_delete(x);
                } else if sx_touch[x] == 1 && sx_empty(x) {
                    sx_delete(x);
                }
            }
            q = q + 1;
        }
        sx_tclear();
        jr_n = 0;
        if tr_on == 1 {
            tr_state_post();
        }
        return 0;
    }
    let i = 0;
    while i < sx_n fuel SX_MAXA {
        if sx_live[i] == 1 {
            if sx_dead[i] == 1 {
                sx_delete(i);
            } else if sx_touch[i] == 1 && sx_empty(i) {
                sx_delete(i);
            }
        }
        i = i + 1;
    }
    i = 0;
    while i < sx_n fuel SX_MAXA {
        if sx_cmask[i] == 1 {
            if sx_live[i] == 1 {
                sx_unmask(i, 1);
            } else {
                sx_cmask[i] = 0;
                sx_clear_marks(i);
            }
        }
        i = i + 1;
    }
    sx_tclear();
    jr_n = 0;
    if tr_on == 1 {
        tr_state_post();
    }
    return 0;
}
@legacy;

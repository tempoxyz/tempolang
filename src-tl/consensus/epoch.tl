// Epochs of the tl validator (tl0): Tempo's fixed epochs, the DKG outcome
// that starts each one, block header fields the transition reads, and the
// state file a restart resumes from. Build after rlp.tl, crypto/sha256.tl,
// consensus/codec.tl (cw_uint, cw_take) and sys.tl. Names ep_.
//
// Epochs (commonware FixedEpocher, tempo genesis config.epochLength): epoch
// e holds heights e L .. (e + 1) L - 1, so genesis is in epoch 0. The last
// block of epoch e - 1 (the boundary) carries epoch e's OnchainDkgOutcome in
// its extra data (genesis carries epoch 0's); the epoch's Simplex instance
// starts from it (its genesis digest is the boundary block's hash, view 1's
// parent view 0). The other blocks of an epoch may carry one dealer's signed
// DKG log (consensus/dkg.tl).
//
// OnchainDkgOutcome (tempo crates/dkg-onchain-artifacts):
//   epoch UInt; Output = summary 32, Sharing (mode u8 = 0, total u32 BE,
//   polynomial: UInt t then t compressed G2 coefficients), dealers, players,
//   revealed (sets: UInt n then n strictly increasing 32-byte keys);
//   next_players (set); is_next_full_dkg (bool byte).
// Epoch e's participants (in commonware's order, sorted keys) are its
// Output's players, its polynomial checks partial signatures and its
// constant term (the identity) certificates; a reshare keeps the identity.
// The DKG round run during epoch e has dealers = those players, players =
// next_players and previous = the Output (none when is_next_full_dkg).
//
//   ep_outcome(a, n)          1 when a..a+n is an outcome: ep_o_* below
//                             (addresses into a)
//   ep_hdr(b, n)              1 when b is an RLP block: ep_h_num, ep_h_ts
//                             (seconds), ep_h_parent, ep_h_x / ep_h_xn
//                             (extra data)
//   ep_of(h), ep_first(e), ep_last(e), ep_phase(h) (0 early, 1 midpoint,
//                             2 late: commonware EpochPhase)
//   ep_save(path, epoch, boundary, share, outcome, n) / ep_load(path)
//                             the state file: epoch, the boundary digest,
//                             the share for the epoch (or none) and the
//                             outcome bytes, written to path.tmp and
//                             renamed; ep_load fills ep_s_*
//   ep_path(base, tag, e)     "base.<tag><e>" in the arena

const EP_MAXSET = 64;
const EP_SCAP = 32768;

var ep_len: u64;

var ep_o_epoch: u64;
var ep_o_out: u64;      // the Output encoding (summary .. revealed)
var ep_o_outn: u64;
var ep_o_total: u64;
var ep_o_t: u64;
var ep_o_coef: u64;
var ep_o_dealers: u64;  // a set's encoding (UInt n, keys), count, length
var ep_o_ndealers: u64;
var ep_o_dealersn: u64;
var ep_o_players: u64;
var ep_o_nplayers: u64;
var ep_o_playersn: u64;
var ep_o_nrev: u64;
var ep_o_next: u64;
var ep_o_nnext: u64;
var ep_o_nextn: u64;
var ep_o_full: u64;

var ep_h_num: u64;
var ep_h_ts: u64;
var ep_h_parent: u64;
var ep_h_x: u64;
var ep_h_xn: u64;

var ep_s_epoch: u64;
var ep_s_bound: u64;
var ep_s_hasshare: u64;
var ep_s_share: u64;
var ep_s_out: u64;
var ep_s_outn: u64;
var ep_sbuf: u64;
var ep_magic: [u8; 8] = "TLEPOCH";
var ep_dig: [u64; 24];

fn ep_of(h: u64) -> u64 {
    if ep_len == 0 {
        return 0;
    }
    return h / ep_len;
}

fn ep_first(e: u64) -> u64 {
    return e * ep_len;
}

fn ep_last(e: u64) -> u64 {
    return (e + 1) * ep_len - 1;
}

fn ep_phase(h: u64) -> u64 {
    let rel = h - ep_first(ep_of(h));
    let mid = ep_len / 2;
    if rel < mid {
        return 0;
    }
    if rel == mid {
        return 1;
    }
    return 2;
}

// -1 / 0 / 1 as 0 / 1 / 2 for a < b, a == b, a > b over n bytes.
fn ep_cmp(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4096 {
        let x = load8(a + i);
        let y = load8(b + i);
        if x < y {
            return 0;
        }
        if x > y {
            return 2;
        }
        i = i + 1;
    }
    return 1;
}

fn ep_eq(a: u64, b: u64, n: u64) -> u64 {
    if ep_cmp(a, b, n) == 1 {
        return 1;
    }
    return 0;
}

fn ep_cpy(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1048576 {
        store8(d + i, load8(s + i));
        i = i + 1;
    }
    return 0;
}

// A set at cw_pos of buf (UInt n in lo..EP_MAXSET, then n strictly
// increasing 32-byte keys); n, cw_err on a violation.
fn ep_set(buf: u64, lo: u64) -> u64 {
    let n = cw_uint(buf, 32);
    if cw_err != 0 || n < lo || n > EP_MAXSET {
        cw_err = 1;
        return 0;
    }
    let k = 0;
    while k < n fuel EP_MAXSET {
        let p = cw_pos;
        if cw_take(32) == 0 {
            return 0;
        }
        if k > 0 && ep_cmp(buf + p - 32, buf + p, 32) != 0 {
            cw_err = 1;
            return 0;
        }
        k = k + 1;
    }
    return n;
}

// Address of key i of the set encoding at s (count n < 128: one length byte).
fn ep_set_key(s: u64, i: u64) -> u64 {
    return s + 1 + 32 * i;
}

// Index of the 32-byte key k in the set encoding at s (count n), or U64_ALL.
fn ep_set_find(s: u64, n: u64, k: u64) -> u64 {
    let i = 0;
    while i < n fuel EP_MAXSET {
        if ep_eq(ep_set_key(s, i), k, 32) == 1 {
            return i;
        }
        i = i + 1;
    }
    return U64_ALL;
}

fn ep_outcome(a: u64, n: u64) -> u64 {
    cw_pos = 0;
    cw_end = n;
    cw_err = 0;
    ep_o_epoch = cw_uint(a, 64);
    if cw_err != 0 {
        return 0;
    }
    ep_o_out = a + cw_pos;
    let p0 = cw_pos;
    if cw_take(32) == 0 {
        return 0;
    }
    if cw_pos + 5 > n || load8(a + cw_pos) != 0 {
        return 0;
    }
    let t = 0;
    let i = 1;
    while i < 5 fuel 4 {
        t = t * 256 + load8(a + cw_pos + i);
        i = i + 1;
    }
    cw_pos = cw_pos + 5;
    if t == 0 || t > EP_MAXSET {
        return 0;
    }
    ep_o_total = t;
    let c = cw_uint(a, 32);
    if cw_err != 0 || c == 0 || c > t {
        return 0;
    }
    ep_o_t = c;
    ep_o_coef = a + cw_pos;
    if cw_take(96 * c) == 0 {
        return 0;
    }
    let q = cw_pos;
    ep_o_dealers = a + q;
    ep_o_ndealers = ep_set(a, 1);
    ep_o_dealersn = cw_pos - q;
    q = cw_pos;
    ep_o_players = a + q;
    ep_o_nplayers = ep_set(a, 1);
    ep_o_playersn = cw_pos - q;
    ep_o_nrev = ep_set(a, 0);
    ep_o_outn = cw_pos - p0;
    q = cw_pos;
    ep_o_next = a + q;
    ep_o_nnext = ep_set(a, 1);
    ep_o_nextn = cw_pos - q;
    if cw_err != 0 || cw_pos + 1 != n || ep_o_nplayers != t {
        return 0;
    }
    let b = load8(a + cw_pos);
    if b > 1 {
        return 0;
    }
    ep_o_full = b;
    return 1;
}

// The RLP block at b: header fields (TempoHeader: three uints, the Ethereum
// header as a nested list, then the consensus context).
fn ep_hdr(b: u64, n: u64) -> u64 {
    if rlp_list(b, b + n) != 0 {
        return 0;
    }
    let lim = rd_end;
    if rlp_list(rd_off, lim) != 0 {
        return 0;
    }
    let he = rd_end;
    let p = rd_off;
    let f = 0;
    while f < 3 fuel 3 {
        if rlp_uint(p, he, 32) != 0 {
            return 0;
        }
        p = rd_end;
        f = f + 1;
    }
    if rlp_list(p, he) != 0 {
        return 0;
    }
    let ee = rd_end;
    p = rd_off;
    // 0 parent hash .. 8 number, 11 timestamp, 12 extra data
    f = 0;
    while f < 13 fuel 13 {
        if rlp_hdr(p, ee) != 0 {
            return 0;
        }
        if f == 0 {
            if rd_list != 0 || rd_len != 32 {
                return 0;
            }
            ep_h_parent = rd_off;
        }
        if f == 12 {
            if rd_list != 0 {
                return 0;
            }
            ep_h_x = rd_off;
            ep_h_xn = rd_len;
        }
        if f == 8 || f == 11 {
            if rlp_u64(p, ee) != 0 {
                return 0;
            }
            if f == 8 {
                ep_h_num = rd_val;
            } else {
                ep_h_ts = rd_val;
            }
        }
        p = rd_end;
        f = f + 1;
    }
    return 1;
}

fn ep_strlen(s: u64) -> u64 {
    let n = 0;
    while load8(s + n) != 0 fuel 4096 {
        n = n + 1;
    }
    return n;
}

// "base.<tag><e>" (tag a 0-terminated string) as a new arena string.
fn ep_path(base: u64, tag: u64, e: u64) -> u64 {
    let bn = ep_strlen(base);
    let tn = ep_strlen(tag);
    let p = arena_alloc(bn + tn + 32);
    ep_cpy(p, base, bn);
    store8(p + bn, 46);
    ep_cpy(p + bn + 1, tag, tn);
    let k = bn + 1 + tn;
    let m = 0;
    let v = e;
    while m == 0 || v > 0 fuel 24 {
        ep_dig[m] = v % 10;
        v = v / 10;
        m = m + 1;
    }
    while m > 0 fuel 24 {
        m = m - 1;
        store8(p + k, 48 + ep_dig[m]);
        k = k + 1;
    }
    store8(p + k, 0);
    return p;
}

fn ep_put64(a: u64, v: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        store8(a + i, (v >> (8 * i)) & 255);
        i = i + 1;
    }
    return 0;
}

fn ep_get64(a: u64) -> u64 {
    let v = 0;
    let i = 8;
    while i > 0 fuel 8 {
        i = i - 1;
        v = (v << 8) | load8(a + i);
    }
    return v;
}

// State file: "TLEPOCH" 0, epoch, boundary 32, has share, share 32,
// outcome length, outcome, sha256 of everything before it (32).
fn ep_save(path: u64, epoch: u64, bound: u64, share: u64, out: u64, n: u64) -> u64 {
    if ep_sbuf == 0 {
        ep_sbuf = arena_alloc(EP_SCAP + 256);
    }
    if n > EP_SCAP {
        return 0;
    }
    let s = ep_sbuf;
    ep_cpy(s, bufaddr(ep_magic), 8);
    ep_put64(s + 8, epoch);
    ep_cpy(s + 16, bound, 32);
    let k = 48;
    let i = 0;
    while i < 40 fuel 40 {
        store8(s + k + i, 0);
        i = i + 1;
    }
    if share != 0 {
        ep_put64(s + k, 1);
        ep_cpy(s + k + 8, share, 32);
    }
    k = k + 40;
    ep_put64(s + k, n);
    ep_cpy(s + k + 8, out, n);
    k = k + 8 + n;
    sha256_to(s, k, s + k);
    k = k + 32;
    let tl = ep_strlen(path);
    let tmp = arena_alloc(tl + 8);
    ep_cpy(tmp, path, tl);
    store8(tmp + tl, 46);
    store8(tmp + tl + 1, 116);
    store8(tmp + tl + 2, 109);
    store8(tmp + tl + 3, 112);
    store8(tmp + tl + 4, 0);
    if sys_write_file(tmp, s, k) != 0 {
        return 0;
    }
    // rename(2)
    if syscall6(82, tmp, path, 0, 0, 0, 0) != 0 {
        return 0;
    }
    return 1;
}

fn ep_load(path: u64) -> u64 {
    if ep_sbuf == 0 {
        ep_sbuf = arena_alloc(EP_SCAP + 256);
    }
    let s = ep_sbuf;
    let fd = syscall6(SYS_OPEN, path, 0, 0, 0, 0, 0);
    if slt(fd, 0) == 1 {
        return 0;
    }
    let n = 0;
    while n < EP_SCAP + 256 fuel 1048576 {
        let r = syscall6(SYS_READ, fd, s + n, EP_SCAP + 256 - n, 0, 0, 0);
        if slt(r, 0) == 1 || r == 0 {
            break;
        }
        n = n + r;
    }
    sys_close(fd);
    if n < 96 + 32 || ep_eq(s, bufaddr(ep_magic), 8) == 0 {
        return 0;
    }
    let on = ep_get64(s + 88);
    if on > EP_SCAP || 96 + on + 32 != n {
        return 0;
    }
    let h = arena_alloc(32);
    sha256_to(s, 96 + on, h);
    if ep_eq(h, s + 96 + on, 32) == 0 {
        return 0;
    }
    ep_s_epoch = ep_get64(s + 8);
    ep_s_bound = s + 16;
    ep_s_hasshare = ep_get64(s + 48);
    ep_s_share = s + 56;
    ep_s_out = s + 96;
    ep_s_outn = on;
    return 1;
}
@legacy;

// fuzz target abi: node/pc_abi.tl, the alloy ABI decoding verdict of every
// Tempo precompile call (np_abi_desc / np_abi_check / pa_init's descriptor
// table). exec/abi.tl holds only EVM value-convention constants (no ABI
// codec), so this target covers pc_abi.tl alone, against an independent
// reference written here:
//   ab_tup / ab_cv: a canonical-encoding checker (head/tail layout, every
//       offset the next expected position, zero padding, valid value words,
//       valid UTF-8 strings), which alloy's strict decoder (T11) must agree
//       with exactly: strict without trailing bytes accepts iff the whole
//       input is one canonical encoding, with trailing bytes (T12) iff a
//       prefix is.
//   ab_gv / ab_gseq: a canonical encoder that builds a value of any
//       descriptor's parameter tuple from the input bytes.
//
// Input: byte 0 selects the mode.
//   b0 % 4 in {0, 1}: bytes 1.. are calldata (4-byte selector first),
//       checked against every precompile group that files the selector.
//   b0 % 4 in {2, 3}: bytes 1..2 pick a descriptor (index into the filed
//       table), the rest seed a generated canonical encoding, then trailing
//       bytes and byte mutations of it.
//
// fz_fail codes:
//   1  strict (no trailing) accepts, strict + trailing rejects
//   2  strict + trailing accepts, lax + validate rejects
//   3  lax + validate accepts, lax (no validate) rejects
//   4  strict (no trailing) verdict != reference canonical check
//   5  strict + trailing verdict != reference canonical-prefix check
//   6  lax verdict depends on the trail flag (only strict reads it)
//   10-13  a generated canonical encoding rejected (strict, strict+trail,
//       validate, lax)
//   14  generated encoding + trailing bytes accepted by strict no-trail
//   15  generated encoding + trailing bytes rejected by strict + trail
//   16  generated encoding + trailing bytes rejected by lax
//   19  reference checker disagrees with the reference encoder
//   20  a harness index or size out of its range (cannot happen: each
//       guard only states what the code around it already keeps)
//   30  descriptor table errors after pa_init (pa_err != 0)
//   31  np_arg reached (abi_deps.tl's stand-in: the harness never calls
//       np_abi_bool)
//
// The reference checker reads a span (d, n) passed down every call; the
// encoder writes the global ab_gb and reads the input copy ab_in.

const AB_FAIL = 18446744073709551615;
const AB_DEP = 40;
const AB_CAP = 2097152;
const AB_ROOM = 2096000;     // generated data stays below this (trailing room)
const AB_INCAP = 1048576;    // fz_one's n <= 1 MiB
const AB_BUG = 20;
const AB_NPOS = 4093;        // type tree positions: every t >= this reads as kind 0

var ab_keys: [u64; 1024];
var ab_descs: [u64; 1024];
var ab_nd: u64;
var ab_inited: u64;
var ab_gb: [u8; 2097152];    // generation buffer (AB_CAP bytes)
var ab_in: [u8; 1048576];    // the generation mode's input bytes
var ab_gfull: u64;
var ab_ip: u64;              // input cursor (index into ab_in) and its end
var ab_ie: u64;

fn ab_init() -> u64 {
    if ab_inited == 1 {
        return 0;
    }
    ab_inited = 1;
    pa_init();
    if pa_err != 0 {
        fz_fail(30);
    }
    ab_nd = 0;
    let i = 0;
    while i < 1024 fuel 1024 {
        if pa_hk[i] != 0 {
            let j = ab_nd;
            if j >= 1024 {
                fz_fail(AB_BUG);
            }
            ab_keys[j] = pa_hk[i];
            ab_descs[j] = pa_hd[i];
            ab_nd = j + 1;
        }
        i = i + 1;
    }
    return 0;
}

// ---- descriptor type trees (pa_code), read independently -------------------

fn ab_k(t: u64) -> u64 {
    if t >= AB_NPOS {
        return 0;
    }
    return pa_code[t];
}

fn ab_arg(t: u64) -> u64 {
    if t >= AB_NPOS {
        return 0;
    }
    return pa_code[t + 1];
}

// Fixed array count.
fn ab_fcnt(t: u64) -> u64 {
    if t >= AB_NPOS {
        return 0;
    }
    return (pa_code[t + 1] << 8) | pa_code[t + 2];
}

// Position after node t's subtree.
@rec(AB_DEP) fn ab_end(dep: u64, t: u64) -> u64 {
    if dep == 0 || t >= AB_NPOS {
        return 4095;
    }
    let k = ab_k(t);
    if k == 1 || k == 2 || k == 3 || k == 8 {
        return t + 2;
    }
    if k == 9 {
        return ab_end(dep - 1, t + 1);
    }
    if k == 10 {
        return ab_end(dep - 1, t + 3);
    }
    if k == 11 {
        let m = ab_arg(t);
        let r = t + 2;
        let i = 0;
        while i < m fuel 256 {
            r = ab_end(dep - 1, r);
            i = i + 1;
        }
        return r;
    }
    return t + 1;
}

// (every t >= AB_NPOS is kind 0: not dynamic)
@rec(AB_DEP) fn ab_dyn(dep: u64, t: u64) -> u64 {
    if dep == 0 || t >= AB_NPOS {
        return 0;
    }
    let k = ab_k(t);
    if k == 6 || k == 7 || k == 9 {
        return 1;
    }
    if k == 10 {
        return ab_dyn(dep - 1, t + 3);
    }
    if k == 11 {
        let m = ab_arg(t);
        let r = t + 2;
        let i = 0;
        while i < m fuel 256 {
            if ab_dyn(dep - 1, r) == 1 {
                return 1;
            }
            r = ab_end(AB_DEP, r);
            i = i + 1;
        }
    }
    return 0;
}

// Head words of node t as a member of a sequence: 1 for a dynamic type,
// its whole inline size for a static one (every t >= AB_NPOS: 1).
@rec(AB_DEP) fn ab_hw(dep: u64, t: u64) -> u64 {
    if dep == 0 || t >= AB_NPOS {
        return 1;
    }
    if ab_dyn(AB_DEP, t) == 1 {
        return 1;
    }
    let k = ab_k(t);
    if k == 10 {
        return wmul(ab_fcnt(t), ab_hw(dep - 1, t + 3));
    }
    if k == 11 {
        let m = ab_arg(t);
        let r = t + 2;
        let i = 0;
        let s = 0;
        while i < m fuel 256 {
            s = wadd(s, ab_hw(dep - 1, r));
            r = ab_end(AB_DEP, r);
            i = i + 1;
        }
        return s;
    }
    return 1;
}

// Member i of container ct (a tuple's i-th member, an array's element).
// Every ct >= AB_NPOS is kind 0, whose members read as kind 0 too (4095).
fn ab_mem(ct: u64, i: u64) -> u64 {
    if ct >= AB_NPOS {
        return 4095;
    }
    let k = ab_k(ct);
    if k == 9 {
        return ct + 1;
    }
    if k == 10 {
        return ct + 3;
    }
    let r = ct + 2;
    let j = 0;
    while j < i fuel 256 {
        r = ab_end(AB_DEP, r);
        j = j + 1;
    }
    return r;
}

// ---- reference canonical checker -----------------------------------------
// Every reader takes the parameter data as a span (d, n), n <= AB_CAP, and
// a data offset q.

// Byte i of the span.
@span(d, n) fn ab_ld(d: u64, n: u64, i: u64) -> u64 {
    if i >= n {
        fz_fail(AB_BUG);
    }
    return load8(d + i);
}

// The 8 bytes at q, big-endian. q + 8 <= n is the caller's.
@span(d, n) @pre(n <= AB_CAP) fn ab_be64(d: u64, n: u64, q: u64) -> u64 {
    if q > n || n - q < 8 {
        fz_fail(AB_BUG);
    }
    let v = 0;
    let i = 0;
    while i < 8 fuel 8 {
        v = (v << 8) | ab_ld(d, n, q + i);
        i = i + 1;
    }
    return v;
}

// The len bytes at q are all zero. q + len <= n is the caller's.
@span(d, n) @pre(n <= AB_CAP) fn ab_zero(d: u64, n: u64, q: u64, len: u64) -> u64 {
    if q > n || len > n - q {
        fz_fail(AB_BUG);
    }
    let i = 0;
    while i < len fuel 2097152 {
        if ab_ld(d, n, q + i) != 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// The len bytes at q are well-formed UTF-8 (Unicode table 3-7). q + len <= n
// is the caller's.
@span(d, n) @pre(n <= AB_CAP) fn ab_utf8(d: u64, n: u64, q: u64, len: u64) -> u64 {
    if q > n || len > n - q {
        fz_fail(AB_BUG);
    }
    let i = 0;
    let st = 0;                  // steps: each one advances i, i < len <= AB_CAP
    while i < len && st < AB_CAP fuel 2097152 {
        st = st + 1;
        let b = ab_ld(d, n, q + i);
        let need = 0;
        let lo = 128;
        let hi = 191;
        if b < 128 {
            need = 0;
        } else if b >= 0xc2 && b <= 0xdf {
            need = 1;
        } else if b >= 0xe0 && b <= 0xef {
            need = 2;
            if b == 0xe0 { lo = 0xa0; }
            if b == 0xed { hi = 0x9f; }
        } else if b >= 0xf0 && b <= 0xf4 {
            need = 3;
            if b == 0xf0 { lo = 0x90; }
            if b == 0xf4 { hi = 0x8f; }
        } else {
            return 0;
        }
        if i + need >= len {
            return 0;
        }
        let j = 1;
        while j <= need fuel 4 {
            let c = ab_ld(d, n, q + i + j);
            if j == 1 {
                if c < lo || c > hi {
                    return 0;
                }
            } else if c < 128 || c > 191 {
                return 0;
            }
            j = j + 1;
        }
        i = i + 1 + need;
    }
    return 1;
}

// The value word at q is a valid token of basic type t. q + 32 <= n is the
// caller's.
@span(d, n) @pre(n <= AB_CAP) fn ab_word_ok(t: u64, d: u64, n: u64, q: u64) -> u64 {
    if q > n || n - q < 32 {
        fz_fail(AB_BUG);
    }
    let k = ab_k(t);
    let nb = ab_arg(t);
    if k == 1 {
        if nb > 32 { return 0; }
        return ab_zero(d, n, q, 32 - nb);
    }
    if k == 2 {
        if nb == 0 || nb > 32 { return 0; }
        let ext = 0;
        if (ab_ld(d, n, q + 32 - nb) & 128) != 0 {
            ext = 255;
        }
        let lim = 32 - nb;
        let i = 0;
        while i < lim fuel 32 {
            if ab_ld(d, n, q + i) != ext {
                return 0;
            }
            i = i + 1;
        }
        return 1;
    }
    if k == 3 {
        if nb > 32 { return 0; }
        return ab_zero(d, n, q + nb, 32 - nb);
    }
    if k == 4 {
        return ab_zero(d, n, q, 12);
    }
    if k == 5 {
        return ab_zero(d, n, q, 31) && ab_ld(d, n, q + 31) <= 1;
    }
    if k == 8 {
        return ab_zero(d, n, q, 31) && ab_ld(d, n, q + 31) < nb;
    }
    return 0;
}

// The word at data offset q as a length / offset (24 zero high bytes), or
// AB_FAIL. q + 32 <= n is the caller's.
@span(d, n) @pre(n <= AB_CAP) fn ab_lenword(d: u64, n: u64, q: u64) -> u64 {
    if q > n || n - q < 32 {
        fz_fail(AB_BUG);
    }
    if ab_zero(d, n, q, 24) == 0 {
        return AB_FAIL;
    }
    return ab_be64(d, n, q + 24);
}

// Canonical size of a value of type t encoded at data offset q (inline for
// a static type, the tail for a dynamic one), or AB_FAIL; at most n - q.
@rec(AB_DEP) @span(d, n) @pre(n <= AB_CAP) fn ab_cv(dep: u64, d: u64, n: u64, t: u64, q: u64) -> u64 {
    if dep == 0 || q > n {
        return AB_FAIL;
    }
    let k = ab_k(t);
    let room = n - q;
    if k == 1 || k == 2 || k == 3 || k == 4 || k == 5 || k == 8 {
        if room < 32 || ab_word_ok(t, d, n, q) == 0 {
            return AB_FAIL;
        }
        return 32;
    }
    if k == 6 || k == 7 {
        if room < 32 {
            return AB_FAIL;
        }
        let ln = ab_lenword(d, n, q);
        if ln == AB_FAIL || ln > room - 32 {
            return AB_FAIL;
        }
        let pad = (32 - ln % 32) % 32;
        if ln + pad > room - 32 {
            return AB_FAIL;
        }
        if ab_zero(d, n, q + 32 + ln, pad) == 0 {
            return AB_FAIL;
        }
        if k == 7 && ab_utf8(d, n, q + 32, ln) == 0 {
            return AB_FAIL;
        }
        return 32 + ln + pad;
    }
    if k == 9 {
        if room < 32 {
            return AB_FAIL;
        }
        let cnt = ab_lenword(d, n, q);
        if cnt == AB_FAIL || cnt > room {
            return AB_FAIL;
        }
        let s = ab_seq(dep - 1, d, n, t, cnt, q + 32);
        if s == AB_FAIL {
            return AB_FAIL;
        }
        if s > room - 32 {
            fz_fail(AB_BUG);
        }
        return 32 + s;
    }
    if k == 10 {
        return ab_seq(dep - 1, d, n, t, ab_fcnt(t), q);
    }
    if k == 11 {
        return ab_seq(dep - 1, d, n, t, ab_arg(t), q);
    }
    return AB_FAIL;
}

// A sequence (container ct's cnt members) encoded canonically at base:
// heads, then each dynamic member's tail in order, each offset the
// position right after the previous tail; its size (at most n - base), or
// AB_FAIL. A tuple (kind 11) has cnt = its member count, below 256.
@rec(AB_DEP) @span(d, n) @pre(n <= AB_CAP) fn ab_seq(dep: u64, d: u64, n: u64, ct: u64, cnt: u64, base: u64) -> u64 {
    if dep == 0 || base > n {
        return AB_FAIL;
    }
    let room = n - base;
    let k = ab_k(ct);
    // the first member's position (used only for a tuple, kind 11, whose ct
    // is below AB_NPOS)
    let r0 = 4095;
    if ct < AB_NPOS {
        r0 = ct + 2;
    }
    // head size; past the room (where the sum only grows) it fails, as the
    // check after the loop would
    let heads = 0;
    let i = 0;
    let r = r0;
    if k == 11 {
        while i < cnt && i < 256 fuel 256 {
            let hw0 = ab_hw(AB_DEP, r);
            if hw0 > room {
                return AB_FAIL;
            }
            heads = heads + hw0 * 32;
            if heads > room {
                return AB_FAIL;
            }
            r = ab_end(AB_DEP, r);
            i = i + 1;
        }
    } else {
        let hw = ab_hw(AB_DEP, ab_mem(ct, 0));
        if cnt > room || (cnt != 0 && hw > room) {
            return AB_FAIL;
        }
        heads = wmul(wmul(cnt, hw), 32);
        if cnt != 0 && heads / cnt / 32 != hw {
            return AB_FAIL;
        }
    }
    if heads > room {
        return AB_FAIL;
    }
    let cur = heads;
    let ho = 0;
    i = 0;
    r = r0;
    let el = ab_mem(ct, 0);
    // (cnt <= room <= AB_CAP for an array, below 256 for a tuple)
    while i < cnt && i < AB_CAP fuel 2097152 {
        let mt = el;
        if k == 11 {
            mt = r;
        }
        let hw = ab_hw(AB_DEP, mt);
        // the heads summed to at most the room, and each tail fits in it
        if hw > room || ho > room || cur > room {
            fz_fail(AB_BUG);
        }
        if ab_dyn(AB_DEP, mt) == 1 {
            let off = ab_lenword(d, n, base + ho);
            if off != cur {
                return AB_FAIL;
            }
            let sz = ab_cv(dep - 1, d, n, mt, base + cur);
            if sz == AB_FAIL {
                return AB_FAIL;
            }
            if sz > room - cur {
                fz_fail(AB_BUG);
            }
            cur = cur + sz;
        } else {
            let sz2 = ab_cv(dep - 1, d, n, mt, base + ho);
            if sz2 != hw * 32 {
                return AB_FAIL;
            }
        }
        ho = ho + hw * 32;
        if k == 11 {
            r = ab_end(AB_DEP, r);
        }
        i = i + 1;
    }
    return cur;
}

// Canonical size of descriptor desc's parameters in calldata cd (len bytes,
// selector included), or AB_FAIL.
@span(cd, len) @pre(len <= AB_CAP) fn ab_ref(cd: u64, len: u64, desc: u64) -> u64 {
    if len < 4 {
        fz_fail(AB_BUG);
    }
    let n = len - 4;
    return ab_seq(AB_DEP, mem_sl(cd, len, 4, n), n, desc, ab_arg(desc), 0);
}

// Every regime on calldata cd for descriptor desc, with the implications
// between them and the reference.
@span(cd, len) @pre(len <= AB_CAP) fn ab_raw(cd: u64, len: u64, desc: u64) -> u64 {
    if len < 4 || desc == 0 {
        return 0;
    }
    let l = np_abi_check(cd, len, desc, 0, 0, 1);
    let l0 = np_abi_check(cd, len, desc, 0, 0, 0);
    let v = np_abi_check(cd, len, desc, 0, 1, 1);
    let s = np_abi_check(cd, len, desc, 1, 1, 0);
    let t = np_abi_check(cd, len, desc, 1, 1, 1);
    if l != l0 {
        fz_fail(6);
    }
    if s == 1 && t == 0 {
        fz_fail(1);
    }
    if t == 1 && v == 0 {
        fz_fail(2);
    }
    if v == 1 && l == 0 {
        fz_fail(3);
    }
    let r = ab_ref(cd, len, desc);
    let rs = 0;
    let rt = 0;
    if r != AB_FAIL {
        rt = 1;
        if r == len - 4 {
            rs = 1;
        }
    }
    if s != rs {
        fz_fail(4);
    }
    if t != rt {
        fz_fail(5);
    }
    return 0;
}

// ---- reference encoder (generation from the input bytes) -------------------

fn ab_rb() -> u64 {
    let i = ab_ip;
    if i < ab_ie && i < AB_INCAP {
        ab_ip = i + 1;
        return ab_in[i];
    }
    return 0;
}

// Byte i of the generation buffer, read and written.
fn ab_gld(i: u64) -> u64 {
    if i >= AB_CAP {
        fz_fail(AB_BUG);
    }
    return ab_gb[i];
}

fn ab_gst(i: u64, v: u64) -> u64 {
    if i >= AB_CAP {
        fz_fail(AB_BUG);
    }
    ab_gb[i] = v & 255;
    return 0;
}

// Room for k bytes at data offset q of the generation buffer.
fn ab_room(q: u64, k: u64) -> u64 {
    if ab_gfull == 1 || q > AB_ROOM || k > AB_ROOM - q {
        ab_gfull = 1;
        return 0;
    }
    return 1;
}

// v big-endian at buffer index a.
@pre(a <= 4194304) fn ab_put_be(a: u64, v: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        ab_gst(a + i, (v >> (56 - 8 * i)) & 255);
        i = i + 1;
    }
    return 0;
}

// A 32-byte word: 24 zero bytes and v. (q <= AB_ROOM once ab_room passed.)
fn ab_put_word(q: u64, v: u64) -> u64 {
    if ab_room(q, 32) == 0 || q > AB_ROOM {
        return 0;
    }
    let a = 4 + q;
    let i = 0;
    while i < 24 fuel 24 {
        ab_gst(a + i, 0);
        i = i + 1;
    }
    ab_put_be(a + 24, v);
    return 0;
}

// A valid value word of basic type t at q.
fn ab_gw(t: u64, q: u64) -> u64 {
    if ab_room(q, 32) == 0 || q > AB_ROOM {
        return 32;
    }
    let a = 4 + q;
    let i = 0;
    while i < 32 fuel 32 {
        ab_gst(a + i, 0);
        i = i + 1;
    }
    let k = ab_k(t);
    let nb = ab_arg(t);
    if nb > 32 {
        nb = 32;
    }
    let e = ab_rb();
    if k == 1 || k == 2 {
        let j = 32 - nb;
        while j < 32 fuel 32 {
            if e < 32 {
                ab_gst(a + j, 255);
            } else if e < 64 {
                ab_gst(a + j, 0);
            } else if e < 80 && j == 32 - nb {
                ab_gst(a + j, 128);
            } else if e < 80 {
                ab_gst(a + j, 0);
            } else {
                ab_gst(a + j, ab_rb());
            }
            j = j + 1;
        }
        if k == 2 && nb < 32 && (ab_gld(a + 32 - nb) & 128) != 0 {
            let hl = 32 - nb;
            let h = 0;
            while h < hl fuel 32 {
                ab_gst(a + h, 255);
                h = h + 1;
            }
        }
    } else if k == 3 {
        let j2 = 0;
        while j2 < nb fuel 32 {
            ab_gst(a + j2, ab_rb());
            j2 = j2 + 1;
        }
    } else if k == 4 {
        let j3 = 12;
        while j3 < 32 fuel 32 {
            ab_gst(a + j3, ab_rb());
            j3 = j3 + 1;
        }
    } else if k == 5 {
        ab_gst(a + 31, e & 1);
    } else if k == 8 {
        if nb == 0 {
            nb = 1;
        }
        ab_gst(a + 31, e % nb);
    }
    return 32;
}

// One UTF-8 character at buffer index a (1 to 4 bytes from selector c); its
// length.
@pre(a <= 4194304) fn ab_char(a: u64, c: u64) -> u64 {
    if c < 0xc0 {
        ab_gst(a, c & 127);
        return 1;
    }
    if c < 0xe0 {
        ab_gst(a, 0xc3);
        ab_gst(a + 1, 0x80 + (c & 63));
        return 2;
    }
    if c < 0xf0 {
        ab_gst(a, 0xe2);
        ab_gst(a + 1, 0x82);
        ab_gst(a + 2, 0x80 + (c & 15));
        return 3;
    }
    ab_gst(a, 0xf0);
    ab_gst(a + 1, 0x9f);
    ab_gst(a + 2, 0x98);
    ab_gst(a + 3, 0x80 + (c & 15));
    return 4;
}

// A value of type t at data offset q (its tail for a dynamic type); its
// size.
@rec(AB_DEP) fn ab_gv(dep: u64, t: u64, q: u64) -> u64 {
    if dep == 0 || ab_gfull == 1 {
        ab_gfull = 1;
        return 32;
    }
    let k = ab_k(t);
    if k == 1 || k == 2 || k == 3 || k == 4 || k == 5 || k == 8 {
        return ab_gw(t, q);
    }
    if k == 6 || k == 7 {
        let want = ab_rb();
        if want >= 200 {
            want = (want - 200) * 37;
        } else {
            want = want % 70;
        }
        if ab_room(q, want + 100) == 0 || q > AB_ROOM {
            return 32;
        }
        let a = 4 + q + 32;
        let ln = 0;
        let st = 0;              // steps: each one advances ln, want <= 2035
        while ln < want && ln < 4096 && st < 4096 fuel 4096 {
            st = st + 1;
            if k == 6 {
                ab_gst(a + ln, ab_rb());
                ln = ln + 1;
            } else {
                ln = ln + ab_char(a + ln, ab_rb());
            }
        }
        let pad = (32 - ln % 32) % 32;
        let z = 0;
        while z < pad fuel 32 {
            ab_gst(a + ln + z, 0);
            z = z + 1;
        }
        ab_put_word(q, ln);
        return 32 + ln + pad;
    }
    if k == 9 {
        let cnt = ab_rb();
        if cnt >= 250 {
            cnt = (cnt - 250) * 20 + 5;
        } else {
            cnt = cnt % 4;
        }
        ab_put_word(q, cnt);
        return wadd(32, ab_gseq(dep - 1, t, cnt, wadd(q, 32)));
    }
    if k == 10 {
        return ab_gseq(dep - 1, t, ab_fcnt(t), q);
    }
    if k == 11 {
        return ab_gseq(dep - 1, t, ab_arg(t), q);
    }
    ab_gfull = 1;
    return 32;
}

// cnt members of container ct at base: static members inline in the head,
// then each dynamic member's offset and tail; the sequence's size.
@rec(AB_DEP) fn ab_gseq(dep: u64, ct: u64, cnt: u64, base: u64) -> u64 {
    if dep == 0 || ab_gfull == 1 || cnt > 65536 {
        ab_gfull = 1;
        return 0;
    }
    let k = ab_k(ct);
    // the first member's position (used only for a tuple, kind 11, whose ct
    // is below AB_NPOS)
    let r0 = 4095;
    if ct < AB_NPOS {
        r0 = ct + 2;
    }
    let heads = 0;
    let i = 0;
    let r = r0;
    while i < cnt fuel 65536 {
        let mt = ab_mem(ct, 0);
        if k == 11 {
            mt = r;
            r = ab_end(AB_DEP, r);
        }
        heads = wadd(heads, wmul(ab_hw(AB_DEP, mt), 32));
        i = i + 1;
        if heads > AB_ROOM {
            ab_gfull = 1;
            return 0;
        }
    }
    let cur = heads;
    let ho = 0;
    let pass = 0;
    while pass < 2 fuel 2 {
        i = 0;
        r = r0;
        ho = 0;
        while i < cnt fuel 65536 {
            if ab_gfull == 1 {
                return 0;
            }
            let mt2 = ab_mem(ct, 0);
            if k == 11 {
                mt2 = r;
                r = ab_end(AB_DEP, r);
            }
            let dy = ab_dyn(AB_DEP, mt2);
            if pass == 0 && dy == 0 {
                ab_gv(dep - 1, mt2, wadd(base, ho));
            }
            if pass == 1 && dy == 1 {
                ab_put_word(wadd(base, ho), cur);
                cur = wadd(cur, ab_gv(dep - 1, mt2, wadd(base, cur)));
            }
            ho = wadd(ho, wmul(ab_hw(AB_DEP, mt2), 32));
            i = i + 1;
        }
        pass = pass + 1;
    }
    return cur;
}

@span(p, n) @pre(n <= 1048576) fn ab_gen(p: u64, n: u64) -> u64 {
    if n < 3 || ab_nd == 0 {
        return 0;
    }
    let idx = (load8(p + 1) | (load8(p + 2) << 8)) % ab_nd;
    if idx >= 1024 {
        fz_fail(AB_BUG);
    }
    let key = ab_keys[idx];
    let desc = ab_descs[idx];
    let c = 0;
    while c < n fuel 1048576 {
        ab_in[c] = load8(p + c);
        c = c + 1;
    }
    ab_ip = 3;
    ab_ie = n;
    ab_gfull = 0;
    let sel = key & 0xffffffff;
    ab_gst(0, (sel >> 24) & 255);
    ab_gst(1, (sel >> 16) & 255);
    ab_gst(2, (sel >> 8) & 255);
    ab_gst(3, sel & 255);
    let sz = ab_gseq(AB_DEP, desc, ab_arg(desc), 0);
    if ab_gfull == 1 {
        return 0;
    }
    // every byte of the encoding passed ab_room
    if sz > AB_ROOM {
        fz_fail(AB_BUG);
    }
    let g = bufaddr(ab_gb);
    let len = 4 + sz;
    if np_abi_check(g, len, desc, 1, 1, 0) == 0 {
        fz_fail(10);
    }
    if np_abi_check(g, len, desc, 1, 1, 1) == 0 {
        fz_fail(11);
    }
    if np_abi_check(g, len, desc, 0, 1, 1) == 0 {
        fz_fail(12);
    }
    if np_abi_check(g, len, desc, 0, 0, 1) == 0 {
        fz_fail(13);
    }
    if ab_ref(g, len, desc) != sz {
        fz_fail(19);
    }
    // trailing bytes
    let tn = 1 + ab_rb() % 40;
    let i = 0;
    while i < tn fuel 64 {
        ab_gst(len + i, ab_rb());
        i = i + 1;
    }
    if np_abi_check(g, len + tn, desc, 1, 1, 0) == 1 {
        fz_fail(14);
    }
    if np_abi_check(g, len + tn, desc, 1, 1, 1) == 0 {
        fz_fail(15);
    }
    if np_abi_check(g, len + tn, desc, 0, 0, 1) == 0 {
        fz_fail(16);
    }
    // byte mutations of the canonical encoding, then the raw properties
    let nm = ab_rb() % 5;
    let m = 0;
    while m < nm fuel 8 {
        if sz > 0 {
            let pos = (ab_rb() | (ab_rb() << 8) | (ab_rb() << 16)) % sz;
            let x = ab_rb();
            if x == 0 {
                x = 1;
            }
            ab_gst(4 + pos, ab_gld(4 + pos) ^ x);
        }
        m = m + 1;
    }
    let cut = ab_rb();
    let ml = len;
    if cut >= 240 && sz > 0 {
        // (cut - 240) % sz < sz = len - 4, so this stays at least 3
        ml = wsub(len - 1, (cut - 240) % sz);   // a truncated encoding
        if ml < 4 {
            ml = 4;
        }
        if ml > len {
            fz_fail(AB_BUG);
        }
    }
    ab_raw(g, ml, desc);
    return 0;
}

@span(p, n) @pre(n <= 1048576) fn fz_one(p: u64, n: u64) -> u64 {
    ab_init();
    if n == 0 {
        return 0;
    }
    let mode = load8(p) & 3;
    if mode >= 2 {
        ab_gen(p, n);
        if np_arg_hit != 0 {
            fz_fail(31);
        }
        return 0;
    }
    if n < 5 {
        return 0;
    }
    let len = n - 1;
    let cd = mem_sl(p, n, 1, len);
    let sel = (load8(p + 1) << 24) | (load8(p + 2) << 16) | (load8(p + 3) << 8) | load8(p + 4);
    let gid = 1;
    while gid <= 19 fuel 19 {
        let d = np_abi_desc(gid, sel);
        if d != 0 {
            ab_raw(cd, len, d);
        }
        gid = gid + 1;
    }
    if np_arg_hit != 0 {
        fz_fail(31);
    }
    return 0;
}

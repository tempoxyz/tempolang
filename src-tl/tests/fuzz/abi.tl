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
//   30  descriptor table errors after pa_init (pa_err != 0)

const AB_FAIL = 18446744073709551615;
const AB_DEP = 40;
const AB_CAP = 2097152;
const AB_ROOM = 2096000;     // generated data stays below this (trailing room)

var ab_keys: [u64; 1024];
var ab_descs: [u64; 1024];
var ab_nd: u64;
var ab_inited: u64;
var ab_g: u64;               // generation buffer (AB_CAP bytes)
var ab_gfull: u64;
var ab_ip: u64;              // input cursor (absolute) and its end
var ab_ie: u64;
var ab_d: u64;               // reference checker: parameter data and length
var ab_n: u64;

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ab_init() -> u64 {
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
            ab_keys[ab_nd] = pa_hk[i];
            ab_descs[ab_nd] = pa_hd[i];
            ab_nd = ab_nd + 1;
        }
        i = i + 1;
    }
    ab_g = arena_alloc(AB_CAP);
    return 0;
}

// ---- descriptor type trees (pa_code), read independently -------------------

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ab_k(t: u64) -> u64 {
    if t >= 4093 {
        return 0;
    }
    return pa_code[t];
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ab_arg(t: u64) -> u64 {
    if t >= 4093 {
        return 0;
    }
    return pa_code[t + 1];
}

// Fixed array count.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ab_fcnt(t: u64) -> u64 {
    if t >= 4093 {
        return 0;
    }
    return (pa_code[t + 1] << 8) | pa_code[t + 2];
}

// Position after node t's subtree.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ab_end(dep: u64, t: u64) -> u64 {
    if dep == 0 || t >= 4093 {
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

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ab_dyn(dep: u64, t: u64) -> u64 {
    if dep == 0 {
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
// its whole inline size for a static one.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ab_hw(dep: u64, t: u64) -> u64 {
    if dep == 0 {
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
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ab_mem(ct: u64, i: u64) -> u64 {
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

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ab_be64(a: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < 8 fuel 8 {
        v = (v << 8) | load8(a + i);
        i = i + 1;
    }
    return v;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ab_zero(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1048576 {
        if load8(a + i) != 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// Well-formed UTF-8 (Unicode table 3-7).
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ab_utf8(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1048576 {
        let b = load8(a + i);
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
        if need > n - i - 1 {
            return 0;
        }
        let j = 1;
        while j <= need fuel 4 {
            let c = load8(a + i + j);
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

// The value word at w is a valid token of basic type t.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ab_word_ok(t: u64, w: u64) -> u64 {
    let k = ab_k(t);
    let nb = ab_arg(t);
    if k == 1 {
        if nb > 32 { return 0; }
        return ab_zero(w, 32 - nb);
    }
    if k == 2 {
        if nb == 0 || nb > 32 { return 0; }
        let ext = 0;
        if (load8(w + 32 - nb) & 128) != 0 {
            ext = 255;
        }
        let i = 0;
        while i < 32 - nb fuel 32 {
            if load8(w + i) != ext {
                return 0;
            }
            i = i + 1;
        }
        return 1;
    }
    if k == 3 {
        if nb > 32 { return 0; }
        return ab_zero(w + nb, 32 - nb);
    }
    if k == 4 {
        return ab_zero(w, 12);
    }
    if k == 5 {
        return ab_zero(w, 31) && load8(w + 31) <= 1;
    }
    if k == 8 {
        return ab_zero(w, 31) && load8(w + 31) < nb;
    }
    return 0;
}

// The word at data offset q as a length / offset (24 zero high bytes), or
// AB_FAIL. q + 32 <= ab_n is the caller's.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ab_lenword(q: u64) -> u64 {
    if ab_zero(ab_d + q, 24) == 0 {
        return AB_FAIL;
    }
    return ab_be64(ab_d + q + 24);
}

// Canonical size of a value of type t encoded at data offset q (inline for
// a static type, the tail for a dynamic one), or AB_FAIL.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ab_cv(dep: u64, t: u64, q: u64) -> u64 {
    if dep == 0 || q > ab_n {
        return AB_FAIL;
    }
    let k = ab_k(t);
    let room = ab_n - q;
    if k == 1 || k == 2 || k == 3 || k == 4 || k == 5 || k == 8 {
        if room < 32 || ab_word_ok(t, ab_d + q) == 0 {
            return AB_FAIL;
        }
        return 32;
    }
    if k == 6 || k == 7 {
        if room < 32 {
            return AB_FAIL;
        }
        let ln = ab_lenword(q);
        if ln == AB_FAIL || ln > room - 32 {
            return AB_FAIL;
        }
        let pad = (32 - ln % 32) % 32;
        if pad > room - 32 - ln {
            return AB_FAIL;
        }
        if ab_zero(ab_d + q + 32 + ln, pad) == 0 {
            return AB_FAIL;
        }
        if k == 7 && ab_utf8(ab_d + q + 32, ln) == 0 {
            return AB_FAIL;
        }
        return 32 + ln + pad;
    }
    if k == 9 {
        if room < 32 {
            return AB_FAIL;
        }
        let cnt = ab_lenword(q);
        if cnt == AB_FAIL || cnt > room {
            return AB_FAIL;
        }
        let s = ab_seq(dep - 1, t, cnt, q + 32);
        if s == AB_FAIL {
            return AB_FAIL;
        }
        return 32 + s;
    }
    if k == 10 {
        return ab_seq(dep - 1, t, ab_fcnt(t), q);
    }
    if k == 11 {
        return ab_seq(dep - 1, t, ab_arg(t), q);
    }
    return AB_FAIL;
}

// A sequence (container ct's cnt members) encoded canonically at base:
// heads, then each dynamic member's tail in order, each offset the
// position right after the previous tail.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ab_seq(dep: u64, ct: u64, cnt: u64, base: u64) -> u64 {
    if dep == 0 || base > ab_n {
        return AB_FAIL;
    }
    let room = ab_n - base;
    let k = ab_k(ct);
    // head size, bounded by the room before it can overflow
    let heads = 0;
    let i = 0;
    let r = ct + 2;
    if k == 11 {
        while i < cnt fuel 256 {
            heads = heads + ab_hw(AB_DEP, r) * 32;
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
    r = ct + 2;
    let el = ab_mem(ct, 0);
    while i < cnt fuel 1048576 {
        let mt = el;
        if k == 11 {
            mt = r;
        }
        let hw = ab_hw(AB_DEP, mt);
        if ab_dyn(AB_DEP, mt) == 1 {
            let off = ab_lenword(base + ho);
            if off != cur {
                return AB_FAIL;
            }
            let sz = ab_cv(dep - 1, mt, base + cur);
            if sz == AB_FAIL {
                return AB_FAIL;
            }
            cur = cur + sz;
        } else {
            let sz2 = ab_cv(dep - 1, mt, base + ho);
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
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ab_ref(cd: u64, len: u64, desc: u64) -> u64 {
    ab_d = cd + 4;
    ab_n = len - 4;
    return ab_seq(AB_DEP, desc, ab_arg(desc), 0);
}

// Every regime on calldata cd for descriptor desc, with the implications
// between them and the reference.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ab_raw(cd: u64, len: u64, desc: u64) -> u64 {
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

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ab_rb() -> u64 {
    if ab_ip < ab_ie {
        let v = load8(ab_ip);
        ab_ip = ab_ip + 1;
        return v;
    }
    return 0;
}

// Room for k bytes at data offset q of the generation buffer.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ab_room(q: u64, k: u64) -> u64 {
    if ab_gfull == 1 || q > AB_ROOM || k > AB_ROOM - q {
        ab_gfull = 1;
        return 0;
    }
    return 1;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ab_put_be(a: u64, v: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        store8(a + i, (v >> (56 - 8 * i)) & 255);
        i = i + 1;
    }
    return 0;
}

// A 32-byte word: 24 zero bytes and v.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ab_put_word(q: u64, v: u64) -> u64 {
    if ab_room(q, 32) == 0 {
        return 0;
    }
    let a = ab_g + 4 + q;
    let i = 0;
    while i < 24 fuel 24 {
        store8(a + i, 0);
        i = i + 1;
    }
    ab_put_be(a + 24, v);
    return 0;
}

// A valid value word of basic type t at q.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ab_gw(t: u64, q: u64) -> u64 {
    if ab_room(q, 32) == 0 {
        return 32;
    }
    let a = ab_g + 4 + q;
    let i = 0;
    while i < 32 fuel 32 {
        store8(a + i, 0);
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
                store8(a + j, 255);
            } else if e < 64 {
                store8(a + j, 0);
            } else if e < 80 && j == 32 - nb {
                store8(a + j, 128);
            } else if e < 80 {
                store8(a + j, 0);
            } else {
                store8(a + j, ab_rb());
            }
            j = j + 1;
        }
        if k == 2 && nb < 32 && (load8(a + 32 - nb) & 128) != 0 {
            let h = 0;
            while h < 32 - nb fuel 32 {
                store8(a + h, 255);
                h = h + 1;
            }
        }
    } else if k == 3 {
        let j2 = 0;
        while j2 < nb fuel 32 {
            store8(a + j2, ab_rb());
            j2 = j2 + 1;
        }
    } else if k == 4 {
        let j3 = 12;
        while j3 < 32 fuel 32 {
            store8(a + j3, ab_rb());
            j3 = j3 + 1;
        }
    } else if k == 5 {
        store8(a + 31, e & 1);
    } else if k == 8 {
        if nb == 0 {
            nb = 1;
        }
        store8(a + 31, e % nb);
    }
    return 32;
}

// One UTF-8 character at a (1 to 4 bytes from selector c); its length.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ab_char(a: u64, c: u64) -> u64 {
    if c < 0xc0 {
        store8(a, c & 127);
        return 1;
    }
    if c < 0xe0 {
        store8(a, 0xc3);
        store8(a + 1, 0x80 + (c & 63));
        return 2;
    }
    if c < 0xf0 {
        store8(a, 0xe2);
        store8(a + 1, 0x82);
        store8(a + 2, 0x80 + (c & 15));
        return 3;
    }
    store8(a, 0xf0);
    store8(a + 1, 0x9f);
    store8(a + 2, 0x98);
    store8(a + 3, 0x80 + (c & 15));
    return 4;
}

// A value of type t at data offset q (its tail for a dynamic type); its
// size.
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ab_gv(dep: u64, t: u64, q: u64) -> u64 {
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
        if ab_room(q, want + 100) == 0 {
            return 32;
        }
        let a = ab_g + 4 + q + 32;
        let ln = 0;
        while ln < want fuel 4096 {
            if k == 6 {
                store8(a + ln, ab_rb());
                ln = ln + 1;
            } else {
                ln = ln + ab_char(a + ln, ab_rb());
            }
        }
        let pad = (32 - ln % 32) % 32;
        let z = 0;
        while z < pad fuel 32 {
            store8(a + ln + z, 0);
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
        return 32 + ab_gseq(dep - 1, t, cnt, q + 32);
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
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ab_gseq(dep: u64, ct: u64, cnt: u64, base: u64) -> u64 {
    if dep == 0 || ab_gfull == 1 || cnt > 65536 {
        ab_gfull = 1;
        return 0;
    }
    let k = ab_k(ct);
    let heads = 0;
    let i = 0;
    let r = ct + 2;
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
        r = ct + 2;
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

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn ab_gen(p: u64, n: u64) -> u64 {
    if n < 3 || ab_nd == 0 {
        return 0;
    }
    let idx = (load8(p + 1) | (load8(p + 2) << 8)) % ab_nd;
    let key = ab_keys[idx];
    let desc = ab_descs[idx];
    ab_ip = p + 3;
    ab_ie = p + n;
    ab_gfull = 0;
    let sel = key & 0xffffffff;
    store8(ab_g, (sel >> 24) & 255);
    store8(ab_g + 1, (sel >> 16) & 255);
    store8(ab_g + 2, (sel >> 8) & 255);
    store8(ab_g + 3, sel & 255);
    let sz = ab_gseq(AB_DEP, desc, ab_arg(desc), 0);
    if ab_gfull == 1 {
        return 0;
    }
    let len = 4 + sz;
    if np_abi_check(ab_g, len, desc, 1, 1, 0) == 0 {
        fz_fail(10);
    }
    if np_abi_check(ab_g, len, desc, 1, 1, 1) == 0 {
        fz_fail(11);
    }
    if np_abi_check(ab_g, len, desc, 0, 1, 1) == 0 {
        fz_fail(12);
    }
    if np_abi_check(ab_g, len, desc, 0, 0, 1) == 0 {
        fz_fail(13);
    }
    if ab_ref(ab_g, len, desc) != sz {
        fz_fail(19);
    }
    // trailing bytes
    let tn = 1 + ab_rb() % 40;
    let i = 0;
    while i < tn fuel 64 {
        store8(ab_g + len + i, ab_rb());
        i = i + 1;
    }
    if np_abi_check(ab_g, len + tn, desc, 1, 1, 0) == 1 {
        fz_fail(14);
    }
    if np_abi_check(ab_g, len + tn, desc, 1, 1, 1) == 0 {
        fz_fail(15);
    }
    if np_abi_check(ab_g, len + tn, desc, 0, 0, 1) == 0 {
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
            store8(ab_g + 4 + pos, load8(ab_g + 4 + pos) ^ x);
        }
        m = m + 1;
    }
    let cut = ab_rb();
    let ml = len;
    if cut >= 240 && sz > 0 {
        ml = len - 1 - (cut - 240) % sz;   // a truncated encoding
        if ml < 4 {
            ml = 4;
        }
    }
    ab_raw(ab_g, ml, desc);
    return 0;
}

@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn fz_one(p: u64, n: u64) -> u64 {
    ab_init();
    if n == 0 {
        return 0;
    }
    let mode = load8(p) & 3;
    if mode >= 2 {
        return ab_gen(p, n);
    }
    let cd = p + 1;
    let len = n - 1;
    if len < 4 {
        return 0;
    }
    let sel = (load8(cd) << 24) | (load8(cd + 1) << 16) | (load8(cd + 2) << 8) | load8(cd + 3);
    let gid = 1;
    while gid <= 19 fuel 19 {
        let d = np_abi_desc(gid, sel);
        if d != 0 {
            ab_raw(cd, len, d);
        }
        gid = gid + 1;
    }
    return 0;
}

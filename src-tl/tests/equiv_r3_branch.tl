// equiv_r3_branch.tl: store/r3.tl's generated branch encoder (r3_bmj,
// built by r3_bmj_build, called through r3_bmj_call) equals its loop
// (r3_branch_loop) byte for byte, by exhaustive enumeration.
//
//   equiv_r3_branch      (no arguments) the whole proof
//
// What is proven. For every branch node in the domain below the encoder
// returns 0 exactly when the loop path is required (a present child with
// an inline reference, or fewer than two children: a payload under 56
// bytes), and otherwise returns the loop's message: the same first-byte
// offset in the 640-byte slot (5 or 6), the same length, and the same
// bytes. Every one of the encoder's message bytes must be written by the
// encoder: before each call the slot's write window [5, 537) holds the
// complement of the loop's bytes at the same offsets, so a byte the
// encoder skips differs. The guard bytes outside that window (w[0, 5) and
// w[537, 640)) hold a fixed pattern that must be unchanged after every
// call (a check of the declared write window).
//
// The domain (the node's control-relevant fields, all enumerated):
//   1. every 16-bit child mask (65536) x every uniform reference kind:
//      every present child's reference a hash (stored length 33, first
//      byte a0) or inline of length L, for each L in 1..32 (33 kinds);
//   2. every 16-bit child mask x every present position p x every inline
//      length L in 1..32: every present child a hash except child p,
//      inline of length L (16 x 32768 x 32 nodes).
// N counts every node compared, (1) then (2).
//
// Why the reference contents are not enumerated. Both encoders branch
// only on (a) each child word (xn + 88 + 8i) being zero or not, a 64-bit
// test in both, and (b) each present child's stored length byte (the
// encoder compares it with 33; the loop advances by it). The 33 bytes
// after the length byte are copied, never tested, by both. So the
// contents are fixed random bytes (one random byte string per slot, so a
// copy from the wrong slot or offset shows), and the child words are fixed
// random nonzero words. A reference's stored length outside 1..33 is not
// in the domain: the loop halts on it (R3_HALT + 35).
//
// Assumed / not checked here: the encoder reading only xn[0, 768) (the
// random test store/drivers/r3_bmj_dst.tl puts the node before a
// PROT_NONE page; that needs mmap and a trusted function, so this
// checked driver drops the page and an over-read inside the pool would not
// show); r3_branch_loop itself being right (it is the reference; the
// roots of tests/store/r3_dst.sh check it against store/mpt_mem.tl). The
// slots past the present children's, and the header's low 48 bits, hold
// whatever r3_new and earlier cases left (neither encoder reads them).
//
// Prints "equiv r3_branch: fast == ref over ... (N cases)" and exits 0, or
// prints the first counterexample (the node's mask and references, both
// results and both messages) and exits 1.

const EB_GUARD = 0xa5;

var eb_rng: u64;
var eb_lb: [u8; 640];     // the loop's slot
var eb_jw: [u8; 640];     // the encoder's slot
var eb_cw: [u64; 16];     // child i's word (nonzero) when present
var eb_c1: [u8; 16];      // slot s's first content byte (inline references)
var eb_t: [u8; 256] = "equiv r3_branch: fast == ref over every 16-bit child mask x (all hash, all inline L, all hash but one inline L at each present child), L in 1..32 (| cases)|equiv r3_branch: MISMATCH mask=| kind=| inline_pos=| inline_len=|";
var eb_u: [u8; 96] = "ref:  off=| len=| bytes=|fast: rv=| off=| len=| bytes=|guard byte | changed to |";

// Word k of the text t (n bytes, words ending in '|').
@span(t, n) fn eb_word(t: u64, n: u64, k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < n && w < k fuel 256 {
        if load8(t + i) == '|' {
            w = w + 1;
        }
        i = i + 1;
    }
    while i < n && load8(t + i) != '|' fuel 256 {
        put(load8(t + i));
        i = i + 1;
    }
    return 0;
}

fn eb_say(k: u64) -> u64 {
    return eb_word(mpt_sl(bufaddr(eb_t), 256, 0, 256), 256, k);
}

fn eb_sayu(k: u64) -> u64 {
    return eb_word(mpt_sl(bufaddr(eb_u), 96, 0, 96), 96, k);
}

fn eb_hexd(v: u64) -> u64 {
    if v < 10 {
        return put('0' + v);
    }
    return put('a' + v - 10);
}

// v as 2 * nb hex digits.
fn eb_hex(v: u64, nb: u64) -> u64 {
    let i = 0;
    while i < nb && i < 8 fuel 8 {
        let sh = (wsub(nb, i + 1) & 7) << 3;
        eb_hexd((v >> (sh + 4)) & 15);
        eb_hexd((v >> sh) & 15);
        i = i + 1;
    }
    return 0;
}

@total fn eb_next() -> u64 {
    let z = wadd(eb_rng, 11400714819323198485);
    eb_rng = z;
    z = (z ^ (z >> 30)) ^ rotl(z, 17);
    z = z ^ (z >> 27) ^ rotl(z, 41);
    return z ^ (z >> 31);
}

// Branch xn: the children of mask m, every present child's reference of
// stored length kind (33: a hash, first byte a0; else inline) but child ip
// (16: none), of length il; packed a slot per present child from byte 216
// (store/r3.tl), the header's bits 48..63 the mask. Returns the count.
@span(xn, 768) fn eb_set(xn: u64, m: u64, kind: u64, ip: u64, il: u64) -> u64 {
    let s = 0;
    let i = 0;
    while i < 16 fuel 16 {
        if ((m >> i) & 1) == 1 {
            store64(xn + 88 + (i << 3), eb_cw[i]);
            let l = kind;
            if i == ip {
                l = il;
            }
            if s < 16 {
                let r = xn + 216 + 34 * s;
                store8(r, l);
                if l == 33 {
                    store8(r + 1, 0xa0);
                } else {
                    store8(r + 1, eb_c1[s]);
                }
                s = s + 1;
            }
        } else {
            store64(xn + 88 + (i << 3), 0);
        }
        i = i + 1;
    }
    store64(xn, (load64(xn) & 281474976710655) | ((m & 65535) << 48));
    return s;
}

// The counterexample: the node, the loop's message (s1, l1 in eb_lb) and
// the encoder's result rv (its message in eb_jw), then exit 1.
fn eb_fail(m: u64, kind: u64, ip: u64, il: u64, s1: u64, l1: u64, rv: u64, gk: u64) -> u64 {
    eb_say(2);
    put('0');
    put('x');
    eb_hex(m, 2);
    eb_say(3);
    put_num(kind);
    eb_say(4);
    put_num(ip);
    eb_say(5);
    put_num(il);
    put(10);
    eb_sayu(0);
    put_num(s1);
    eb_sayu(1);
    put_num(l1);
    eb_sayu(2);
    let k = 0;
    while k < l1 && k < 640 && wadd(s1, k) < 640 fuel 640 {
        eb_hex(eb_lb[wadd(s1, k) % 640], 1);
        k = k + 1;
    }
    put(10);
    eb_sayu(3);
    put('0');
    put('x');
    eb_hex(rv, 8);
    let o = rv & 65535;
    let l = rv >> 16;
    eb_sayu(4);
    put_num(o);
    eb_sayu(5);
    put_num(l);
    eb_sayu(6);
    k = 0;
    while k < l && k < 640 && wadd(o, k) < 640 fuel 640 {
        eb_hex(eb_jw[wadd(o, k) % 640], 1);
        k = k + 1;
    }
    put(10);
    if gk < 640 {
        eb_sayu(7);
        put_num(gk);
        eb_sayu(8);
        put('0');
        put('x');
        eb_hex(eb_jw[gk], 1);
        put(10);
    }
    flush();
    exit(1);
    return 0;
}

// The first guard byte changed (640: none): whole words first (the
// usual case), bytes only when one differs.
fn eb_guard() -> u64 {
    let w = mpt_sl(bufaddr(eb_jw), 640, 0, 640);
    let g = 0xa5a5a5a5a5a5a5a5;
    let d = (load64(w) ^ g) & 0xffffffffff;
    let q = 537;
    while q < 633 fuel 12 {
        d = d | (load64(w + q) ^ g);
        q = q + 8;
    }
    d = d | (load64(w + 632) ^ g);
    if d == 0 {
        return 640;
    }
    let k = 0;
    while k < 5 fuel 5 {
        if eb_jw[k] != EB_GUARD {
            return k;
        }
        k = k + 1;
    }
    k = 537;
    while k < 640 fuel 103 {
        if eb_jw[k] != EB_GUARD {
            return k;
        }
        k = k + 1;
    }
    return 640;
}

// One node (eb_set's arguments) through both: returns 1 (a mismatch
// exits).
@span(xn, 768) fn eb_case(id: u64, xn: u64, m: u64, kind: u64, ip: u64, il: u64) -> u64 {
    let cnt = eb_set(xn, m, kind, ip, il);
    let w = mpt_sl(bufaddr(eb_jw), 640, 0, 640);
    if kind != 33 || ip < 16 || cnt < 2 {
        // the loop path: the encoder must decline
        let rv = r3_bmj_call(xn, w);
        let gk = eb_guard();
        if rv != 0 || gk < 640 {
            let s0 = r3_branch_loop(bufaddr(eb_lb), 640, 0, id);
            return eb_fail(m, kind, ip, il, s0, r3_ml1, rv, gk);
        }
        return 1;
    }
    let s1 = r3_branch_loop(bufaddr(eb_lb), 640, 0, id);
    let l1 = r3_ml1;
    let k = 5;
    while k < 537 fuel 532 {
        eb_jw[k] = eb_lb[k] ^ 255;
        k = k + 1;
    }
    let rv = r3_bmj_call(xn, w);
    let gk = eb_guard();
    let o = rv & 65535;
    let l = rv >> 16;
    if gk < 640 || o != s1 || l != l1 || s1 > 640 || l1 > 640 - s1 {
        return eb_fail(m, kind, ip, il, s1, l1, rv, gk);
    }
    k = 0;
    while k < l1 && k < 640 fuel 640 {
        if eb_jw[wadd(s1, k) % 640] != eb_lb[wadd(s1, k) % 640] {
            return eb_fail(m, kind, ip, il, s1, l1, rv, gk);
        }
        k = k + 1;
    }
    return 1;
}

// Mask m's nodes of (2): every present child p in turn inline of each
// length 1..32, the rest hashes (eb_set(xn, m, 33, p, il), one slot's
// length byte and first byte changed in place). Returns the count.
@span(xn, 768) fn eb_mix(id: u64, xn: u64, m: u64) -> u64 {
    eb_set(xn, m, 33, 16, 0);
    let w = mpt_sl(bufaddr(eb_jw), 640, 0, 640);
    let c = 0;
    let s = 0;
    let p = 0;
    while p < 16 fuel 16 {
        if ((m >> p) & 1) == 1 && s < 16 {
            let r = xn + 216 + 34 * s;
            let il = 1;
            while il < 33 fuel 32 {
                store8(r, il);
                store8(r + 1, eb_c1[s]);
                let rv = r3_bmj_call(xn, w);
                let gk = eb_guard();
                if rv != 0 || gk < 640 {
                    let s0 = r3_branch_loop(bufaddr(eb_lb), 640, 0, id);
                    return eb_fail(m, 33, p, il, s0, r3_ml1, rv, gk);
                }
                c = wadd(c, 1);
                il = il + 1;
            }
            store8(r, 33);
            store8(r + 1, 0xa0);
            s = s + 1;
        }
        p = p + 1;
    }
    return c;
}

fn main() -> u64 {
    eb_rng = 0x5eed0b3a;
    r3_config(0, 0);
    r3_bmj = r3_bmj_build();
    let id = r3_new(R3_K_BRANCH);
    let xn = r3_nd(id);
    // fixed random reference bytes, child words and guard
    let k = 216;
    while k < 768 fuel 552 {
        store8(xn + k, eb_next() & 255);
        k = k + 1;
    }
    let i = 0;
    while i < 16 fuel 16 {
        eb_cw[i] = eb_next() | 1;
        eb_c1[i] = load8(xn + 217 + 34 * i);
        i = i + 1;
    }
    k = 0;
    while k < 640 fuel 640 {
        eb_jw[k] = EB_GUARD;
        k = k + 1;
    }
    let n = 0;
    // 1. every mask x every uniform kind: hash (33), inline 1..32
    let kind = 0;
    while kind < 33 fuel 33 {
        let kd = 33;
        if kind > 0 {
            kd = kind;
        }
        let m = 0;
        while m < 65536 fuel 65536 {
            n = wadd(n, eb_case(id, xn, m, kd, 16, 0));
            m = m + 1;
        }
        kind = kind + 1;
    }
    // 2. every mask x every present child inline (1..32), the rest hashes
    let m = 0;
    while m < 65536 fuel 65536 {
        n = wadd(n, eb_mix(id, xn, m));
        m = m + 1;
    }
    eb_say(0);
    put_num(n);
    eb_say(1);
    put(10);
    flush();
    return 0;
}

// equiv_r3_leaf.tl: store/r3.tl's generated leaf encoder (r3_lmj, built by
// r3_lmj_build, called through r3_lmj_call) equals its loop
// (r3_leaf_loop) byte for byte, by exhaustive enumeration of the leaf's
// control-relevant fields.
//
//   equiv_r3_leaf      (no arguments) the whole proof
//
// What is proven. For every leaf in the domain below the encoder returns 0
// exactly when the loop path is required (depth over 62, a path of one
// nibble or none, or a value outside 2..55 bytes), and otherwise returns
// the loop's message: the same first-byte offset in the 640-byte slot
// (76 or 77), the same length and the same bytes. Before each call the
// encoder's write window [49, 169) holds the complement of the loop's bytes
// at the same offsets, so a message byte the encoder does not write
// differs; the guard bytes outside the window (w[0, 49), w[169, 640)) must
// be unchanged after every call, declined or not.
//
// The domain: every depth d in 0..64 (65; d is a key nibble index, and the
// loop halts past 64) x every value length vl in 1..176 (R3_VMAX; 89..176
// is a two-unit leaf), where vl 1 is taken with every value byte 0..255
// (the loop's single-byte rule: under 0x80 a byte is its own string) x 32
// keys: 16 with nibble i = (v + i) & 15 for v in 0..15 (every nibble value
// at every position, adjacent nibbles different) and 16 random keys.
// N = 65 x (175 + 256) x 32.
//
// What is not enumerated, and why. Value bytes past the first (for vl 2..
// 176) are random, fixed per key and depth: neither encoder tests them,
// both copy them as whole words. The key is copied verbatim (four byte-
// swapped words) by both, and its only tested-or-placed nibble is nibble
// d (the hex-prefix byte when d is odd): the 16 structured keys give it
// every value at every depth. The leaf's bytes past its value are scratch
// left by earlier leaves (both encoders copy whole words over the message's
// end; only the message's length is compared).
//
// Assumed / not checked here: the encoder reading only ln[0, 96)
// (store/drivers/r3_bmj_dst.tl puts the leaf before a PROT_NONE page, an
// mmap that needs a trusted function; this checked driver drops that
// page, so an over-read inside the pool would not show); r3_leaf_loop
// itself being right (the reference; tests/store/r3_dst.sh checks roots
// against store/mpt_mem.tl).
//
// Prints "equiv r3_leaf: fast == ref over ... (N cases)" and exits 0, or
// the first counterexample (depth, value length, first value byte, key,
// both results and messages) and exits 1.

const EL_GUARD = 0xa5;

var el_rng: u64;
var el_lb: [u8; 640];     // the loop's slot
var el_jw: [u8; 640];     // the encoder's slot
var el_t: [u8; 256] = "equiv r3_leaf: fast == ref over every depth 0..64 x every value length 1..176 (every byte at length 1) x 32 keys (| cases)|equiv r3_leaf: MISMATCH depth=| vlen=| v0=0x| key=|";
var el_u: [u8; 96] = "ref:  off=| len=| bytes=|fast: rv=| off=| len=| bytes=|guard byte | changed to |";

// Word k of the text t (n bytes, words ending in '|').
@span(t, n) fn el_word(t: u64, n: u64, k: u64) -> u64 {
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

fn el_say(k: u64) -> u64 {
    return el_word(mpt_sl(bufaddr(el_t), 256, 0, 256), 256, k);
}

fn el_sayu(k: u64) -> u64 {
    return el_word(mpt_sl(bufaddr(el_u), 96, 0, 96), 96, k);
}

fn el_hexd(v: u64) -> u64 {
    if v < 10 {
        return put('0' + v);
    }
    return put('a' + v - 10);
}

// v as 2 * nb hex digits.
fn el_hex(v: u64, nb: u64) -> u64 {
    let i = 0;
    while i < nb && i < 8 fuel 8 {
        let sh = (wsub(nb, i + 1) & 7) << 3;
        el_hexd((v >> (sh + 4)) & 15);
        el_hexd((v >> sh) & 15);
        i = i + 1;
    }
    return 0;
}

@total fn el_next() -> u64 {
    let z = wadd(el_rng, 11400714819323198485);
    el_rng = z;
    z = (z ^ (z >> 30)) ^ rotl(z, 17);
    z = z ^ (z >> 27) ^ rotl(z, 41);
    return z ^ (z >> 31);
}

// Key kv into r3_kw (big-endian words): kv < 16 nibble i = (kv + i) & 15,
// else random.
fn el_key(kv: u64) -> u64 {
    let j = 0;
    while j < 4 fuel 4 {
        let w = el_next();
        if kv < 16 {
            w = 0;
            let q = 0;
            while q < 16 fuel 16 {
                w = (w << 4) | ((kv + (j << 4) + q) & 15);
                q = q + 1;
            }
        }
        r3_kw[j] = w;
        j = j + 1;
    }
    return 0;
}

// The first guard byte changed (640: none): whole words first.
fn el_guard() -> u64 {
    let w = mpt_sl(bufaddr(el_jw), 640, 0, 640);
    let g = 0xa5a5a5a5a5a5a5a5;
    let d = load64(w + 41) ^ g;
    let q = 0;
    while q < 41 fuel 6 {
        d = d | (load64(w + q) ^ g);
        q = q + 8;
    }
    q = 169;
    while q < 633 fuel 58 {
        d = d | (load64(w + q) ^ g);
        q = q + 8;
    }
    d = d | (load64(w + 632) ^ g);
    if d == 0 {
        return 640;
    }
    let k = 0;
    while k < 49 fuel 49 {
        if el_jw[k] != EL_GUARD {
            return k;
        }
        k = k + 1;
    }
    k = 169;
    while k < 640 fuel 471 {
        if el_jw[k] != EL_GUARD {
            return k;
        }
        k = k + 1;
    }
    return 640;
}

// The counterexample, then exit 1.
fn el_fail(d: u64, vl: u64, s1: u64, l1: u64, rv: u64, gk: u64) -> u64 {
    el_say(2);
    put_num(d);
    el_say(3);
    put_num(vl);
    el_say(4);
    el_hex(r3_vb[0], 1);
    el_say(5);
    let j = 0;
    while j < 4 fuel 4 {
        el_hex(r3_kw[j], 8);
        j = j + 1;
    }
    put(10);
    el_sayu(0);
    put_num(s1);
    el_sayu(1);
    put_num(l1);
    el_sayu(2);
    let k = 0;
    while k < l1 && k < 640 && wadd(s1, k) < 640 fuel 640 {
        el_hex(el_lb[wadd(s1, k) % 640], 1);
        k = k + 1;
    }
    put(10);
    el_sayu(3);
    put('0');
    put('x');
    el_hex(rv, 8);
    let o = rv & 65535;
    let l = rv >> 16;
    el_sayu(4);
    put_num(o);
    el_sayu(5);
    put_num(l);
    el_sayu(6);
    k = 0;
    while k < l && k < 640 && wadd(o, k) < 640 fuel 640 {
        el_hex(el_jw[wadd(o, k) % 640], 1);
        k = k + 1;
    }
    put(10);
    if gk < 640 {
        el_sayu(7);
        put_num(gk);
        el_sayu(8);
        put('0');
        put('x');
        el_hex(el_jw[gk], 1);
        put(10);
    }
    flush();
    exit(1);
    return 0;
}

// The leaf of key r3_kw, value r3_vb[0..vl) at depth d through both:
// returns 1 (a mismatch exits).
fn el_case(d: u64, vl: u64) -> u64 {
    let id = r3_new_leaf(vl);
    let ln = mpt_sl(r3_pool(), R3_PB, r3_bo(id, 0), 96);
    let w = mpt_sl(bufaddr(el_jw), 640, 0, 640);
    if d > 62 || vl < 2 || vl > 55 {
        // the loop path: the encoder must decline
        let rv = r3_lmj_call(ln, w, d);
        let gk = el_guard();
        if rv != 0 || gk < 640 {
            let s0 = r3_leaf_loop(bufaddr(el_lb), 640, 0, id, d);
            return el_fail(d, vl, s0, r3_ml1, rv, gk);
        }
        r3_free(id);
        return 1;
    }
    let s1 = r3_leaf_loop(bufaddr(el_lb), 640, 0, id, d);
    let l1 = r3_ml1;
    let k = 49;
    while k < 169 fuel 120 {
        el_jw[k] = el_lb[k] ^ 255;
        k = k + 1;
    }
    let rv = r3_lmj_call(ln, w, d);
    let gk = el_guard();
    let o = rv & 65535;
    let l = rv >> 16;
    if gk < 640 || o != s1 || l != l1 || s1 > 640 || l1 > 640 - s1 {
        return el_fail(d, vl, s1, l1, rv, gk);
    }
    k = 0;
    while k < l1 && k < 640 fuel 640 {
        if el_jw[wadd(s1, k) % 640] != el_lb[wadd(s1, k) % 640] {
            return el_fail(d, vl, s1, l1, rv, gk);
        }
        k = k + 1;
    }
    r3_free(id);
    return 1;
}

fn main() -> u64 {
    el_rng = 0x5eed1eaf;
    r3_config(0, 0);
    r3_lmj = r3_lmj_build();
    let k = 0;
    while k < 640 fuel 640 {
        el_jw[k] = EL_GUARD;
        k = k + 1;
    }
    let n = 0;
    let kv = 0;
    while kv < 32 fuel 32 {
        el_key(kv);
        let d = 0;
        while d < 65 fuel 65 {
            // random value bytes, fixed for this key and depth
            k = 0;
            while k < 256 fuel 256 {
                r3_vb[k] = el_next() & 255;
                k = k + 1;
            }
            let vl = 2;
            while vl < 177 fuel 175 {
                n = wadd(n, el_case(d, vl));
                vl = vl + 1;
            }
            let b = 0;
            while b < 256 fuel 256 {
                r3_vb[0] = b;
                n = wadd(n, el_case(d, 1));
                b = b + 1;
            }
            d = d + 1;
        }
        kv = kv + 1;
    }
    el_say(0);
    put_num(n);
    el_say(1);
    put(10);
    flush();
    return 0;
}

// BLAKE3 (https://github.com/BLAKE3-team/BLAKE3-specs) in tl0: hash,
// keyed_hash, derive_key and the extendable output, one-shot or streamed
// (chunks of 1024 bytes merged up a stack of chaining values, as in the
// reference implementation). commonware-cryptography's Transcript, which
// derives commonware-stream's handshake confirmations and record keys, runs
// on it (crypto/transcript.tl).
//
// Build: crypto/blake3.tl YOURS.tl (needs nothing else).
// API (arena addresses; lengths public, keys and data secret):
//   b3_hash(src, n, out, outn)               out[0..outn] = BLAKE3(src[0..n])
//   b3_keyed(key, src, n, out, outn)         keyed_hash, key[0..32]
//   b3_derive(ctx, ctxn, src, n, out, outn)  derive_key(context, material)
//   streaming: b3_init() / b3_init_keyed(key) / b3_init_derive(ctx, ctxn);
//   b3_update(src, n) any number of times; b3_finalize(out, outn) or
//   b3_finalize_seek(out, outn, seek) (output bytes seek..seek+outn of the
//   XOF stream). Finalizing does not change the state: more b3_update calls
//   may follow and a later finalize covers all the input.
//   There is one hasher state (the b3_ globals); ct_b3_save(a) and
//   ct_b3_load(a) copy it to and from B3_BYTES bytes at a, so several
//   hashers can be interleaved (crypto/transcript.tl keeps one per slot).
// Words are u64 holding 32-bit values (additions masked to 32 bits). The
// compression function and every helper that touches key, data, chaining
// values or output is ct_ and passes ctlint; the tree walk depends only on
// lengths.

const B3_M32 = 4294967295;
const B3_CHUNK_START = 1;
const B3_CHUNK_END = 2;
const B3_PARENT = 4;
const B3_ROOT = 8;
const B3_KEYED_HASH = 16;
const B3_DERIVE_CONTEXT = 32;
const B3_DERIVE_MATERIAL = 64;
// saved state: key 8, flags 1, chunk cv 8, chunk block 64 (a word per
// byte), block length, blocks done, chunk counter, stack depth, stack 54 x 8
const B3_STW = 517;
const B3_BYTES = 4136;

var b3_ivw: [u64; 8];
var b3_cvin: [u64; 8];
var b3_bw: [u64; 16];
var b3_m: [u64; 16];
var b3_mt: [u64; 16];
var b3_v: [u64; 16];
var b3_o: [u64; 16];
var b3_key: [u64; 8];
var b3_flags: u64;
var b3_ccv: [u64; 8];
var b3_cblk: [u8; 64];
var b3_cblen: u64;
var b3_cnb: u64;
var b3_cctr: u64;
var b3_sn: u64;
var b3_stk: [u64; 432];
var b3_ncv: [u64; 8];
var b3_ocv: [u64; 8];
var b3_obw: [u64; 16];
var b3_octr: u64;
var b3_oblen: u64;
var b3_oflg: u64;
var b3_ctxk: [u8; 32];

@total fn b3_ivs() -> u64 {
    b3_ivw[0] = 0x6A09E667;
    b3_ivw[1] = 0xBB67AE85;
    b3_ivw[2] = 0x3C6EF372;
    b3_ivw[3] = 0xA54FF53A;
    b3_ivw[4] = 0x510E527F;
    b3_ivw[5] = 0x9B05688C;
    b3_ivw[6] = 0x1F83D9AB;
    b3_ivw[7] = 0x5BE0CD19;
    return 0;
}

// 32-bit x rotated right by n, 1 <= n <= 31.
// ct-public: n
fn ct_b3_rotr(x: u64, n: u64) -> u64 {
    return ((x >> n) | (x << (32 - n))) & B3_M32;
}

// ct-public: a b c d x y
fn ct_b3_g(a: u64, b: u64, c: u64, d: u64, x: u64, y: u64) -> u64 {
    let va = b3_v[a];
    let vb = b3_v[b];
    let vc = b3_v[c];
    let vd = b3_v[d];
    va = (va + vb + b3_m[x]) & B3_M32;
    vd = ct_b3_rotr(vd ^ va, 16);
    vc = (vc + vd) & B3_M32;
    vb = ct_b3_rotr(vb ^ vc, 12);
    va = (va + vb + b3_m[y]) & B3_M32;
    vd = ct_b3_rotr(vd ^ va, 8);
    vc = (vc + vd) & B3_M32;
    vb = ct_b3_rotr(vb ^ vc, 7);
    b3_v[a] = va;
    b3_v[b] = vb;
    b3_v[c] = vc;
    b3_v[d] = vd;
    return 0;
}

// The message schedule: m = m permuted by 2 6 3 10 7 0 4 13 1 11 12 5 9 14 15 8.
@total fn ct_b3_permute() -> u64 {
    b3_mt[0] = b3_m[2];
    b3_mt[1] = b3_m[6];
    b3_mt[2] = b3_m[3];
    b3_mt[3] = b3_m[10];
    b3_mt[4] = b3_m[7];
    b3_mt[5] = b3_m[0];
    b3_mt[6] = b3_m[4];
    b3_mt[7] = b3_m[13];
    b3_mt[8] = b3_m[1];
    b3_mt[9] = b3_m[11];
    b3_mt[10] = b3_m[12];
    b3_mt[11] = b3_m[5];
    b3_mt[12] = b3_m[9];
    b3_mt[13] = b3_m[14];
    b3_mt[14] = b3_m[15];
    b3_mt[15] = b3_m[8];
    let i = 0;
    while i < 16 fuel 16 {
        b3_m[i] = b3_mt[i];
        i = i + 1;
    }
    return 0;
}

// The compression function: b3_o[0..16] = compress(b3_cvin, b3_bw, ctr,
// blen, flags) (b3_o[0..8] is the new chaining value).
// ct-public: ctr blen flags
fn ct_b3_compress(ctr: u64, blen: u64, flags: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        b3_v[i] = b3_cvin[i];
        i = i + 1;
    }
    b3_v[8] = b3_ivw[0];
    b3_v[9] = b3_ivw[1];
    b3_v[10] = b3_ivw[2];
    b3_v[11] = b3_ivw[3];
    b3_v[12] = ctr & B3_M32;
    b3_v[13] = ctr >> 32;
    b3_v[14] = blen;
    b3_v[15] = flags;
    let j = 0;
    while j < 16 fuel 16 {
        b3_m[j] = b3_bw[j];
        j = j + 1;
    }
    let r = 0;
    while r < 7 fuel 7 {
        ct_b3_g(0, 4, 8, 12, 0, 1);
        ct_b3_g(1, 5, 9, 13, 2, 3);
        ct_b3_g(2, 6, 10, 14, 4, 5);
        ct_b3_g(3, 7, 11, 15, 6, 7);
        ct_b3_g(0, 5, 10, 15, 8, 9);
        ct_b3_g(1, 6, 11, 12, 10, 11);
        ct_b3_g(2, 7, 8, 13, 12, 13);
        ct_b3_g(3, 4, 9, 14, 14, 15);
        ct_b3_permute();
        r = r + 1;
    }
    let k = 0;
    while k < 8 fuel 8 {
        b3_o[k] = b3_v[k] ^ b3_v[k + 8];
        b3_o[k + 8] = b3_v[k + 8] ^ b3_cvin[k];
        k = k + 1;
    }
    return 0;
}

// b3_bw = the k <= 64 bytes at a as little-endian words, zero padded.
// ct-public: a k
fn ct_b3_ldblk(a: u64, k: u64) -> u64 {
    let i = 0;
    while i < 16 fuel 16 {
        b3_bw[i] = 0;
        i = i + 1;
    }
    let j = 0;
    while j < k fuel 64 {
        b3_bw[j >> 2] = b3_bw[j >> 2] | (load8(a + j) << (8 * (j & 3)));
        j = j + 1;
    }
    return 0;
}

// b3_key = the 32 bytes at a as little-endian words.
// ct-public: a
fn ct_b3_ldkey(a: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        let p = a + 4 * i;
        b3_key[i] = load8(p) | (load8(p + 1) << 8) | (load8(p + 2) << 16) | (load8(p + 3) << 24);
        i = i + 1;
    }
    return 0;
}

@total fn ct_b3_ivkey() -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        b3_key[i] = b3_ivw[i];
        i = i + 1;
    }
    return 0;
}

// The chunk's chaining value starts as the key.
@total fn ct_b3_cvkey() -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        b3_ccv[i] = b3_key[i];
        i = i + 1;
    }
    return 0;
}

// Compress the chunk's full buffered block into its chaining value.
// ct-public: a ctr flags
fn ct_b3_chunk_block(a: u64, ctr: u64, flags: u64) -> u64 {
    ct_b3_ldblk(a, 64);
    let i = 0;
    while i < 8 fuel 8 {
        b3_cvin[i] = b3_ccv[i];
        i = i + 1;
    }
    ct_b3_compress(ctr, 64, flags);
    let j = 0;
    while j < 8 fuel 8 {
        b3_ccv[j] = b3_o[j];
        j = j + 1;
    }
    return 0;
}

// b3_cblk[at..at+k] = src[0..k].
// ct-public: src at k
fn ct_b3_fill(src: u64, at: u64, k: u64) -> u64 {
    let i = 0;
    while i < k fuel 64 {
        b3_cblk[at + i] = load8(src + i);
        i = i + 1;
    }
    return 0;
}

// The output node of the current chunk into b3_ocv/b3_obw/... .
// ct-public: a blen
fn ct_b3_chunk_node(a: u64, blen: u64) -> u64 {
    ct_b3_ldblk(a, blen);
    let i = 0;
    while i < 8 fuel 8 {
        b3_ocv[i] = b3_ccv[i];
        i = i + 1;
    }
    let j = 0;
    while j < 16 fuel 16 {
        b3_obw[j] = b3_bw[j];
        j = j + 1;
    }
    return 0;
}

// b3_ncv = the output node's chaining value.
// ct-public: ctr blen flags
fn ct_b3_node_cv(ctr: u64, blen: u64, flags: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        b3_cvin[i] = b3_ocv[i];
        i = i + 1;
    }
    let j = 0;
    while j < 16 fuel 16 {
        b3_bw[j] = b3_obw[j];
        j = j + 1;
    }
    ct_b3_compress(ctr, blen, flags);
    let k = 0;
    while k < 8 fuel 8 {
        b3_ncv[k] = b3_o[k];
        k = k + 1;
    }
    return 0;
}

// The output node becomes the parent of stack entry s and b3_ncv.
// ct-public: s
fn ct_b3_parent_node(s: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        b3_ocv[i] = b3_key[i];
        b3_obw[i] = b3_stk[8 * s + i];
        b3_obw[8 + i] = b3_ncv[i];
        i = i + 1;
    }
    return 0;
}

// ct-public: s
fn ct_b3_push(s: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        b3_stk[8 * s + i] = b3_ncv[i];
        i = i + 1;
    }
    return 0;
}

// The root output node's 64-byte block for counter ctr into b3_o.
// ct-public: ctr blen flags
fn ct_b3_root_block(ctr: u64, blen: u64, flags: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        b3_cvin[i] = b3_ocv[i];
        i = i + 1;
    }
    let j = 0;
    while j < 16 fuel 16 {
        b3_bw[j] = b3_obw[j];
        j = j + 1;
    }
    return ct_b3_compress(ctr, blen, flags);
}

// dst[0..k] = bytes off..off+k of b3_o (little-endian), off + k <= 64.
// ct-public: dst off k
fn ct_b3_emit(dst: u64, off: u64, k: u64) -> u64 {
    let i = 0;
    while i < k fuel 64 {
        let b = off + i;
        store8(dst + i, (b3_o[b >> 2] >> (8 * (b & 3))) & 255);
        i = i + 1;
    }
    return 0;
}

// ct-public: a
@span(a, B3_BYTES)
fn ct_b3_save(a: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        store64(a + 8 * i, b3_key[i]);
        store64(a + 72 + 8 * i, b3_ccv[i]);
        i = i + 1;
    }
    store64(a + 64, b3_flags);
    let j = 0;
    while j < 64 fuel 64 {
        store64(a + 136 + 8 * j, b3_cblk[j]);
        j = j + 1;
    }
    store64(a + 648, b3_cblen);
    store64(a + 656, b3_cnb);
    store64(a + 664, b3_cctr);
    store64(a + 672, b3_sn);
    let k = 0;
    while k < 432 fuel 432 {
        store64(a + 680 + 8 * k, b3_stk[k]);
        k = k + 1;
    }
    return 0;
}

// ct-public: a
@span(a, B3_BYTES)
fn ct_b3_load(a: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        b3_key[i] = load64(a + 8 * i);
        b3_ccv[i] = load64(a + 72 + 8 * i);
        i = i + 1;
    }
    b3_flags = load64(a + 64);
    let j = 0;
    while j < 64 fuel 64 {
        b3_cblk[j] = load8(a + 136 + 8 * j);
        j = j + 1;
    }
    b3_cblen = load64(a + 648);
    b3_cnb = load64(a + 656);
    b3_cctr = load64(a + 664);
    b3_sn = load64(a + 672);
    let k = 0;
    while k < 432 fuel 432 {
        b3_stk[k] = load64(a + 680 + 8 * k);
        k = k + 1;
    }
    return 0;
}

@total fn b3_chunk_reset(ctr: u64) -> u64 {
    ct_b3_cvkey();
    b3_cblen = 0;
    b3_cnb = 0;
    b3_cctr = ctr;
    return 0;
}

@total fn b3_start_flag() -> u64 {
    if b3_cnb == 0 {
        return B3_CHUNK_START;
    }
    return 0;
}

// Feed n bytes that fit in the current chunk.
fn b3_chunk_update(src: u64, n: u64) -> u64 {
    let p = 0;
    while p < n fuel 2048 {
        if b3_cblen == 64 {
            ct_b3_chunk_block(bufaddr(b3_cblk), b3_cctr, b3_flags | b3_start_flag());
            b3_cnb = b3_cnb + 1;
            b3_cblen = 0;
        }
        let k = 64 - b3_cblen;
        if n - p < k {
            k = n - p;
        }
        ct_b3_fill(src + p, b3_cblen, k);
        b3_cblen = b3_cblen + k;
        p = p + k;
    }
    return 0;
}

// Push the finished chunk's chaining value (b3_ncv), merging completed
// subtrees: total is the number of chunks so far.
fn b3_add_cv(total: u64) -> u64 {
    let t = total;
    while (t & 1) == 0 fuel 64 {
        b3_sn = b3_sn - 1;
        ct_b3_parent_node(b3_sn);
        ct_b3_node_cv(0, 64, b3_flags | B3_PARENT);
        t = t >> 1;
    }
    ct_b3_push(b3_sn);
    b3_sn = b3_sn + 1;
    return 0;
}

@trusted("absorbs n caller bytes at src; b3_cnb * 64 + b3_cblen <= 1024 and b3_sn < 54 hold between calls (b3_init, b3_init_keyed and every writer keep them)") fn b3_update(src: u64, n: u64) -> u64 {
    let p = 0;
    while p < n fuel 1099511627776 {
        if b3_cnb * 64 + b3_cblen == 1024 {
            ct_b3_chunk_node(bufaddr(b3_cblk), b3_cblen);
            ct_b3_node_cv(b3_cctr, b3_cblen, b3_flags | b3_start_flag() | B3_CHUNK_END);
            let total = b3_cctr + 1;
            b3_add_cv(total);
            b3_chunk_reset(total);
        }
        let k = 1024 - (b3_cnb * 64 + b3_cblen);
        if n - p < k {
            k = n - p;
        }
        b3_chunk_update(src + p, k);
        p = p + k;
    }
    return 0;
}

// Output bytes seek..seek+outn of the XOF stream into out. Leaves the
// hasher state as it was.
@trusted("writes outn bytes at out from the hasher globals, whose bounds hold between calls (see b3_update)") fn b3_finalize_seek(out: u64, outn: u64, seek: u64) -> u64 {
    ct_b3_chunk_node(bufaddr(b3_cblk), b3_cblen);
    let ctr = b3_cctr;
    let blen = b3_cblen;
    let flg = b3_flags | b3_start_flag() | B3_CHUNK_END;
    let i = b3_sn;
    while i > 0 fuel 64 {
        i = i - 1;
        ct_b3_node_cv(ctr, blen, flg);
        ct_b3_parent_node(i);
        ctr = 0;
        blen = 64;
        flg = b3_flags | B3_PARENT;
    }
    let bc = seek / 64;
    let off = seek % 64;
    let p = 0;
    while p < outn fuel 1099511627776 {
        ct_b3_root_block(bc, blen, flg | B3_ROOT);
        let k = 64 - off;
        if outn - p < k {
            k = outn - p;
        }
        ct_b3_emit(out + p, off, k);
        p = p + k;
        off = 0;
        bc = bc + 1;
    }
    return 0;
}

@total fn b3_finalize(out: u64, outn: u64) -> u64 {
    return b3_finalize_seek(out, outn, 0);
}

@total fn b3_init() -> u64 {
    b3_ivs();
    ct_b3_ivkey();
    b3_flags = 0;
    b3_sn = 0;
    return b3_chunk_reset(0);
}

@span(key, 32)
fn b3_init_keyed(key: u64) -> u64 {
    b3_ivs();
    ct_b3_ldkey(key);
    b3_flags = B3_KEYED_HASH;
    b3_sn = 0;
    return b3_chunk_reset(0);
}

// derive_key: the context string is hashed into the key of a second hasher
// that takes the key material through b3_update.
fn b3_init_derive(ctx: u64, ctxn: u64) -> u64 {
    b3_ivs();
    ct_b3_ivkey();
    b3_flags = B3_DERIVE_CONTEXT;
    b3_sn = 0;
    b3_chunk_reset(0);
    b3_update(ctx, ctxn);
    b3_finalize(bufaddr(b3_ctxk), 32);
    ct_b3_ldkey(bufaddr(b3_ctxk));
    b3_flags = B3_DERIVE_MATERIAL;
    b3_sn = 0;
    return b3_chunk_reset(0);
}

fn b3_hash(src: u64, n: u64, out: u64, outn: u64) -> u64 {
    b3_init();
    b3_update(src, n);
    return b3_finalize(out, outn);
}

fn b3_keyed(key: u64, src: u64, n: u64, out: u64, outn: u64) -> u64 {
    b3_init_keyed(key);
    b3_update(src, n);
    return b3_finalize(out, outn);
}

fn b3_derive(ctx: u64, ctxn: u64, src: u64, n: u64, out: u64, outn: u64) -> u64 {
    b3_init_derive(ctx, ctxn);
    b3_update(src, n);
    return b3_finalize(out, outn);
}
@legacy;

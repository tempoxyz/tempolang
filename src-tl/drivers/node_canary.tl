// Canonicality canaries (built from rt.tl node/hex.tl node/keccak.tl
// node/rlp.tl node/codec.tl node/tempo.tl node/vectors.tl
// drivers/node_canary.tl). For each real block on stdin: decode it, then
// re-encode it once per header/integer position k with the k-th one written
// non-canonically (rlp.tl enc_fault), and decode that. Every such mutant
// must be rejected: alloy_rlp rejects all of them, so an accepted mutant is a
// decoder that is laxer than Tempo's (two encodings of one block). Prints
// "accepted <block> <k>" per lax case and a summary.

var mut: u64;
const PER_BLOCK = 128;
var n_blocks: u64;
var n_mutants: u64;
var n_rejected: u64;
var n_accepted: u64;
var n_skip: u64;
var lbl2: [u8; 64] = "canary_blocks mutants rejected accepted skipped ";

fn put_lbl2(k: u64) -> u64 {
    let i = 0;
    while k > 0 fuel 64 {
        if lbl2[i] == ' ' {
            k = k - 1;
        }
        i = i + 1;
    }
    while lbl2[i] != ' ' fuel 64 {
        put(lbl2[i]);
        i = i + 1;
    }
    return 0;
}

fn do_canary(num: u64, rawlen: u64) -> u64 {
    n_blocks = n_blocks + 1;
    pn = 1;
    codec_err = 0;
    cap_full = 0;
    enc_fault = 0;
    let e = dec_field(DEC_DEP, K_STRUCT, S_BLOCK, 0, raw, rawlen);
    if e != 0 {
        n_skip = n_skip + 1;
        return 0;
    }
    let pn0 = pn;
    enc_init();
    enc_nh = 0;
    enc_field(DEC_DEP, 0);
    let h = enc_nh;
    let stride = 1 + h / PER_BLOCK;
    let k = 1;
    while k <= h fuel 100000000 {
        enc_init();
        enc_nh = 0;
        enc_fault = k;
        enc_field(DEC_DEP, 0);
        enc_fault = 0;
        let n = wp;
        mem_copy(mut, wb, n);
        pn = pn0 + 1;
        codec_err = 0;
        cap_full = 0;
        e = dec_field(DEC_DEP, K_STRUCT, S_BLOCK, pn0, mut, n);
        n_mutants = n_mutants + 1;
        if e == 0 && rd_end == mut + n {
            n_accepted = n_accepted + 1;
            put_lbl2(3);
            put(' ');
            put_num(num);
            put(' ');
            put_num(k);
            put('\n');
        } else {
            n_rejected = n_rejected + 1;
        }
        k = k + stride;
    }
    return 0;
}

fn main() -> u64 {
    hash_use_jit();                  // crypto/hash_jit.tl: generated keccak and sha256
    tempo_schemas();
    raw = arena_alloc(IN_CAP / 2);
    mut = arena_alloc(IN_CAP / 2);
    tmp = arena_alloc(64);
    bh = arena_alloc(64);
    txh = arena_alloc(MAX_TX * 32);
    read_in();
    let num = 0;
    while 1 fuel 100000000 {
        let tag = get_tag();
        if tag == 0 {
            break;
        }
        if tag == 'C' || tag == 'G' {
            skip_line();
        } else if tag == 'B' {
            num = get_dec();
            get_hex(bh, 64);
            get_dec();
        } else if tag == 'T' {
            get_hex(tmp, 64);
        } else if tag == 'F' {
            get_hex(tmp, 64);
        } else if tag == 'A' || tag == 'S' || tag == 'W' || tag == 'H' || tag == 'X' || tag == 'Y' || tag == 'Z' {
            skip_line();
        } else if tag == 'R' {
            let n = get_hex(raw, IN_CAP / 2);
            do_canary(num, n);
            flush();
        } else {
            exit(4);
        }
    }
    put_lbl2(0);
    put('=');
    put_num(n_blocks);
    let w = 1;
    while w < 5 fuel 4 {
        put(' ');
        put_lbl2(w);
        put('=');
        if w == 1 {
            put_num(n_mutants);
        } else if w == 2 {
            put_num(n_rejected);
        } else if w == 3 {
            put_num(n_accepted);
        } else {
            put_num(n_skip);
        }
        w = w + 1;
    }
    put('\n');
    flush();
    return 0;
}
@legacy;

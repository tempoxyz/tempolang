// TempoHeader RLP in tl0 (tempo-primitives at 446e948e over alloy-consensus
// 2.5.0's Header): strict decode (alloy_rlp::decode_exact), encode and
// hash_slow. Prefix sh_. Needs rlp.tl, spf/rlp.tl, crypto/keccak*.tl,
// crypto/sha512.tl and crypto/ed25519.tl (the proposer key must decompress,
// as commonware's ed25519 PublicKey::try_from does).
//
// RLP: [general_gas_limit, shared_gas_limit, timestamp_millis_part, inner,
// consensus_context?] (#[rlp(trailing(no_gaps))]): consensus_context is
// decoded when payload remains, else None; an explicit 0x80 is an error.
// inner = alloy Header: 15 fields then the optional fork fields, each
// decoded while payload remains (base_fee, withdrawals_root, blob_gas_used,
// excess_blob_gas, parent_beacon_block_root, requests_hash,
// block_access_list_hash, slot_number); the encoder writes every Some field.

const SH_GENERAL_GAS_LIMIT = 0;
const SH_SHARED_GAS_LIMIT = 8;
const SH_MILLIS = 16;
const SH_NUMBER = 24;
const SH_GAS_LIMIT = 32;
const SH_GAS_USED = 40;
const SH_TIMESTAMP = 48;
const SH_FLAGS = 56;
const SH_BASE_FEE = 64;
const SH_BLOB_GAS_USED = 72;
const SH_EXCESS_BLOB_GAS = 80;
const SH_SLOT_NUMBER = 88;
const SH_EXTRA = 96;
const SH_EXTRA_LEN = 104;
const SH_CC_EPOCH = 112;
const SH_CC_VIEW = 120;
const SH_CC_PARENT_VIEW = 128;
const SH_PARENT_HASH = 136;
const SH_OMMERS_HASH = 168;
const SH_BENEFICIARY = 200;
const SH_STATE_ROOT = 224;
const SH_TX_ROOT = 256;
const SH_RECEIPTS_ROOT = 288;
const SH_BLOOM = 320;
const SH_DIFFICULTY = 576;
const SH_MIX_HASH = 608;
const SH_NONCE = 640;
const SH_WITHDRAWALS_ROOT = 648;
const SH_PARENT_BEACON_ROOT = 680;
const SH_REQUESTS_HASH = 712;
const SH_BAL_HASH = 744;
const SH_CC_PROPOSER = 776;
const SH_SIZE = 808;

const SH_HAS_BASE_FEE = 1;
const SH_HAS_WITHDRAWALS_ROOT = 2;
const SH_HAS_BLOB_GAS_USED = 4;
const SH_HAS_EXCESS_BLOB_GAS = 8;
const SH_HAS_PARENT_BEACON_ROOT = 16;
const SH_HAS_REQUESTS_HASH = 32;
const SH_HAS_BAL_HASH = 64;
const SH_HAS_SLOT_NUMBER = 128;
const SH_HAS_CONSENSUS_CONTEXT = 256;

var sh_scr: u64;
var sh_scr_cap: u64;

fn sh_new() -> u64 {
    return arena_alloc(SH_SIZE);
}

fn sh_get(rec: u64, off: u64) -> u64 {
    return load64(rec + off);
}

fn sh_set(rec: u64, off: u64, v: u64) -> u64 {
    store64(rec + off, v);
    return 0;
}

fn sh_has(rec: u64, bit: u64) -> u64 {
    if (load64(rec + SH_FLAGS) & bit) != 0 {
        return 1;
    }
    return 0;
}

// ---- decode ----

var sh_p: u64;
var sh_lim: u64;

fn sh_u64(rec: u64, off: u64) -> u64 {
    let e = rlp_u64(sh_p, sh_lim);
    if e != 0 {
        return e;
    }
    store64(rec + off, rd_val);
    sh_p = rd_end;
    return 0;
}

fn sh_fixed(rec: u64, off: u64, n: u64) -> u64 {
    let e = rlp_fixed(sh_p, sh_lim, n);
    if e != 0 {
        return e;
    }
    srlp_cpy(rec + off, rd_off, n);
    sh_p = rd_end;
    return 0;
}

// The proposer: a B256 that must decompress as an Edwards point.
fn sh_proposer(rec: u64) -> u64 {
    let e = sh_fixed(rec, SH_CC_PROPOSER, 32);
    if e != 0 {
        return e;
    }
    ed_setup();
    if ed_decode(ED_PA, rec + SH_CC_PROPOSER) == 0 {
        return RLP_E_CUSTOM;
    }
    return 0;
}

fn sh_context(rec: u64) -> u64 {
    let e = rlp_list(sh_p, sh_lim);
    if e != 0 {
        return e;
    }
    let end = rd_end;
    let outer_lim = sh_lim;
    sh_p = rd_off;
    sh_lim = end;
    e = sh_u64(rec, SH_CC_EPOCH);
    if e == 0 {
        e = sh_u64(rec, SH_CC_VIEW);
    }
    if e == 0 {
        e = sh_u64(rec, SH_CC_PARENT_VIEW);
    }
    if e == 0 {
        e = sh_proposer(rec);
    }
    if e == 0 && sh_p != end {
        e = RLP_E_LENGTH;
    }
    sh_lim = outer_lim;
    sh_p = end;
    return e;
}

fn sh_inner(rec: u64) -> u64 {
    let e = rlp_list(sh_p, sh_lim);
    if e != 0 {
        return e;
    }
    let end = rd_end;
    let outer_lim = sh_lim;
    sh_p = rd_off;
    sh_lim = end;
    e = sh_inner_fields(rec, end);
    if e == 0 && sh_p != end {
        e = RLP_E_LENGTH;
    }
    sh_lim = outer_lim;
    sh_p = end;
    return e;
}

fn sh_inner_fields(rec: u64, end: u64) -> u64 {
    let e = sh_fixed(rec, SH_PARENT_HASH, 32);
    if e != 0 { return e; }
    e = sh_fixed(rec, SH_OMMERS_HASH, 32);
    if e != 0 { return e; }
    e = sh_fixed(rec, SH_BENEFICIARY, 20);
    if e != 0 { return e; }
    e = sh_fixed(rec, SH_STATE_ROOT, 32);
    if e != 0 { return e; }
    e = sh_fixed(rec, SH_TX_ROOT, 32);
    if e != 0 { return e; }
    e = sh_fixed(rec, SH_RECEIPTS_ROOT, 32);
    if e != 0 { return e; }
    e = sh_fixed(rec, SH_BLOOM, 256);
    if e != 0 { return e; }
    e = srlp_u256(sh_p, sh_lim, rec + SH_DIFFICULTY);
    if e != 0 { return e; }
    sh_p = rd_end;
    e = sh_u64(rec, SH_NUMBER);
    if e != 0 { return e; }
    e = sh_u64(rec, SH_GAS_LIMIT);
    if e != 0 { return e; }
    e = sh_u64(rec, SH_GAS_USED);
    if e != 0 { return e; }
    e = sh_u64(rec, SH_TIMESTAMP);
    if e != 0 { return e; }
    e = rlp_str(sh_p, sh_lim);
    if e != 0 { return e; }
    store64(rec + SH_EXTRA, rd_off);
    store64(rec + SH_EXTRA_LEN, rd_len);
    sh_p = rd_end;
    e = sh_fixed(rec, SH_MIX_HASH, 32);
    if e != 0 { return e; }
    e = sh_fixed(rec, SH_NONCE, 8);
    if e != 0 { return e; }
    let flags = 0;
    if sh_p < end {
        e = sh_u64(rec, SH_BASE_FEE);
        if e != 0 { return e; }
        flags = flags | SH_HAS_BASE_FEE;
    }
    if sh_p < end {
        e = sh_fixed(rec, SH_WITHDRAWALS_ROOT, 32);
        if e != 0 { return e; }
        flags = flags | SH_HAS_WITHDRAWALS_ROOT;
    }
    if sh_p < end {
        e = sh_u64(rec, SH_BLOB_GAS_USED);
        if e != 0 { return e; }
        flags = flags | SH_HAS_BLOB_GAS_USED;
    }
    if sh_p < end {
        e = sh_u64(rec, SH_EXCESS_BLOB_GAS);
        if e != 0 { return e; }
        flags = flags | SH_HAS_EXCESS_BLOB_GAS;
    }
    if sh_p < end {
        e = sh_fixed(rec, SH_PARENT_BEACON_ROOT, 32);
        if e != 0 { return e; }
        flags = flags | SH_HAS_PARENT_BEACON_ROOT;
    }
    if sh_p < end {
        e = sh_fixed(rec, SH_REQUESTS_HASH, 32);
        if e != 0 { return e; }
        flags = flags | SH_HAS_REQUESTS_HASH;
    }
    if sh_p < end {
        e = sh_fixed(rec, SH_BAL_HASH, 32);
        if e != 0 { return e; }
        flags = flags | SH_HAS_BAL_HASH;
    }
    if sh_p < end {
        e = sh_u64(rec, SH_SLOT_NUMBER);
        if e != 0 { return e; }
        flags = flags | SH_HAS_SLOT_NUMBER;
    }
    store64(rec + SH_FLAGS, flags);
    return 0;
}

// alloy_rlp::decode_exact::<TempoHeader>(addr[0..n)) into rec (all fields
// overwritten). 0 on success, else an RLP_E_* code. SH_EXTRA points into the
// input bytes.
fn sh_decode(addr: u64, n: u64, rec: u64) -> u64 {
    srlp_zero(rec, SH_SIZE);
    let lim = addr + n;
    let e = rlp_list(addr, lim);
    if e != 0 {
        return e;
    }
    let end = rd_end;
    if end != lim {
        return RLP_E_TRAILING;
    }
    sh_p = rd_off;
    sh_lim = end;
    e = sh_u64(rec, SH_GENERAL_GAS_LIMIT);
    if e != 0 { return e; }
    e = sh_u64(rec, SH_SHARED_GAS_LIMIT);
    if e != 0 { return e; }
    e = sh_u64(rec, SH_MILLIS);
    if e != 0 { return e; }
    e = sh_inner(rec);
    if e != 0 { return e; }
    if sh_p < end {
        let flags = load64(rec + SH_FLAGS);
        e = sh_context(rec);
        if e != 0 { return e; }
        store64(rec + SH_FLAGS, flags | SH_HAS_CONSENSUS_CONTEXT);
    }
    if sh_p != end {
        return RLP_E_LENGTH;
    }
    return 0;
}

// ---- encode ----

// The inner Header payload written at buf[off..] (buf[0..cap) the span); returns
// its length.
fn sh_enc_inner_payload(rec: u64, buf: u64, cap: u64, off: u64) -> u64 {
    let o = off;
    o = o + rlp_put_bytes_s(buf, cap, o, rec + SH_PARENT_HASH, 32);
    o = o + rlp_put_bytes_s(buf, cap, o, rec + SH_OMMERS_HASH, 32);
    o = o + rlp_put_bytes_s(buf, cap, o, rec + SH_BENEFICIARY, 20);
    o = o + rlp_put_bytes_s(buf, cap, o, rec + SH_STATE_ROOT, 32);
    o = o + rlp_put_bytes_s(buf, cap, o, rec + SH_TX_ROOT, 32);
    o = o + rlp_put_bytes_s(buf, cap, o, rec + SH_RECEIPTS_ROOT, 32);
    o = o + rlp_put_bytes_s(buf, cap, o, rec + SH_BLOOM, 256);
    o = o + srlp_put_u256(buf, cap, o, rec + SH_DIFFICULTY);
    o = o + rlp_put_u64_s(buf, cap, o, load64(rec + SH_NUMBER));
    o = o + rlp_put_u64_s(buf, cap, o, load64(rec + SH_GAS_LIMIT));
    o = o + rlp_put_u64_s(buf, cap, o, load64(rec + SH_GAS_USED));
    o = o + rlp_put_u64_s(buf, cap, o, load64(rec + SH_TIMESTAMP));
    o = o + rlp_put_bytes_s(buf, cap, o, load64(rec + SH_EXTRA), load64(rec + SH_EXTRA_LEN));
    o = o + rlp_put_bytes_s(buf, cap, o, rec + SH_MIX_HASH, 32);
    o = o + rlp_put_bytes_s(buf, cap, o, rec + SH_NONCE, 8);
    if sh_has(rec, SH_HAS_BASE_FEE) == 1 {
        o = o + rlp_put_u64_s(buf, cap, o, load64(rec + SH_BASE_FEE));
    }
    if sh_has(rec, SH_HAS_WITHDRAWALS_ROOT) == 1 {
        o = o + rlp_put_bytes_s(buf, cap, o, rec + SH_WITHDRAWALS_ROOT, 32);
    }
    if sh_has(rec, SH_HAS_BLOB_GAS_USED) == 1 {
        o = o + rlp_put_u64_s(buf, cap, o, load64(rec + SH_BLOB_GAS_USED));
    }
    if sh_has(rec, SH_HAS_EXCESS_BLOB_GAS) == 1 {
        o = o + rlp_put_u64_s(buf, cap, o, load64(rec + SH_EXCESS_BLOB_GAS));
    }
    if sh_has(rec, SH_HAS_PARENT_BEACON_ROOT) == 1 {
        o = o + rlp_put_bytes_s(buf, cap, o, rec + SH_PARENT_BEACON_ROOT, 32);
    }
    if sh_has(rec, SH_HAS_REQUESTS_HASH) == 1 {
        o = o + rlp_put_bytes_s(buf, cap, o, rec + SH_REQUESTS_HASH, 32);
    }
    if sh_has(rec, SH_HAS_BAL_HASH) == 1 {
        o = o + rlp_put_bytes_s(buf, cap, o, rec + SH_BAL_HASH, 32);
    }
    if sh_has(rec, SH_HAS_SLOT_NUMBER) == 1 {
        o = o + rlp_put_u64_s(buf, cap, o, load64(rec + SH_SLOT_NUMBER));
    }
    return o - off;
}

// Upper bound of the encoding's size.
fn sh_max_len(rec: u64) -> u64 {
    return 1024 + load64(rec + SH_EXTRA_LEN);
}

fn sh_scratch(n: u64) -> u64 {
    if n > sh_scr_cap {
        sh_scr = arena_alloc(n);
        sh_scr_cap = n;
    }
    return sh_scr;
}

// alloy_rlp::encode(header) written at out (room for sh_max_len(rec) bytes);
// returns its length.
fn sh_encode(rec: u64, out: u64) -> u64 {
    let cap = sh_max_len(rec);
    let s = sh_scratch(cap);
    // inner list at s + 16 (payload), outer fields assembled after it
    let ip = 16;
    let il = sh_enc_inner_payload(rec, s, cap, ip);
    let ihl = rlp_put_hdr_len(il);
    // outer payload into q
    let q = ip + il;
    let o = q;
    o = o + rlp_put_u64_s(s, cap, o, load64(rec + SH_GENERAL_GAS_LIMIT));
    o = o + rlp_put_u64_s(s, cap, o, load64(rec + SH_SHARED_GAS_LIMIT));
    o = o + rlp_put_u64_s(s, cap, o, load64(rec + SH_MILLIS));
    let pre = o - q;
    let cl = 0;
    let cp = o;
    if sh_has(rec, SH_HAS_CONSENSUS_CONTEXT) == 1 {
        let cq = cp + 9;
        let c = cq;
        c = c + rlp_put_u64_s(s, cap, c, load64(rec + SH_CC_EPOCH));
        c = c + rlp_put_u64_s(s, cap, c, load64(rec + SH_CC_VIEW));
        c = c + rlp_put_u64_s(s, cap, c, load64(rec + SH_CC_PARENT_VIEW));
        c = c + rlp_put_bytes_s(s, cap, c, rec + SH_CC_PROPOSER, 32);
        let cpl = c - cq;
        let h = rlp_put_hdr_s(s, cap, cp, 0xc0, cpl);
        srlp_cpy(s + cp + h, s + cq, cpl);
        cl = h + cpl;
    }
    let total = pre + ihl + il + cl;
    let w = 0;
    w = w + rlp_put_hdr_s(out, cap, w, 0xc0, total);
    w = w + srlp_cpy(out + w, s + q, pre);
    w = w + rlp_put_hdr_s(out, cap, w, 0xc0, il);
    w = w + srlp_cpy(out + w, s + ip, il);
    w = w + srlp_cpy(out + w, s + cp, cl);
    return w;
}

// hash_slow: keccak256 of the encoding, 32 bytes at out32.
fn sh_hash(rec: u64, out32: u64) -> u64 {
    let buf = arena_alloc(sh_max_len(rec));
    let n = sh_encode(rec, buf);
    keccak256(buf, n, out32);
    return 0;
}
@legacy;

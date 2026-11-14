// SPFW v1 (docs/ARCHITECTURE.md, SPFW v1) parsed into flat in-memory records, zero
// copy: every bytes item is an (addr, len) into the input. Prefix spi_.
// Needs spf/rlp.tl and spf/header.tl (the parent header must be exact
// TempoHeader RLP, as zone_primitives::serde_rlp decodes it).
//
// spi_parse(in, n) -> 0, or 1 for MalformedInput: any length or count past
// the input, trailing bytes, a bad magic, import_kind or has_finalize not 0
// or 1, a nonzero finalize_count without has_finalize, a zone_id above
// u32::MAX, or a parent header that is not exact TempoHeader RLP.
//
// Block records are 20 u64 words (SPI_B_*). Pair tables hold n entries of
// (addr, len): entry k at table + 16k.

const SPI_B_NUMBER = 0;
const SPI_B_PARENT_HASH = 1;
const SPI_B_TIMESTAMP = 2;
const SPI_B_MILLIS = 3;
const SPI_B_BENEFICIARY = 4;
const SPI_B_KIND = 5;
const SPI_B_DEPOSITS = 6;
const SPI_B_DEPOSITS_LEN = 7;
const SPI_B_DECRYPTIONS = 8;
const SPI_B_DECRYPTIONS_LEN = 9;
const SPI_B_ENABLED_TOKENS = 10;
const SPI_B_ENABLED_TOKENS_LEN = 11;
const SPI_B_NHEADERS = 12;
const SPI_B_HEADERS = 13;
const SPI_B_HAS_FINALIZE = 14;
const SPI_B_FINALIZE_COUNT = 15;
const SPI_B_NSENDERS = 16;
const SPI_B_SENDERS = 17;
const SPI_B_NTXS = 18;
const SPI_B_TXS = 19;
const SPI_B_WORDS = 20;

const SPI_KIND_FULL = 0;
const SPI_KIND_CHECKPOINT_ONLY = 1;

var spi_in: u64;
var spi_in_len: u64;
var spi_pos: u64;
var spi_bad: u64;

var spi_cfg: u64;
var spi_cfg_len: u64;
var spi_parent_chain_id: u64;
var spi_zone_id: u64;
var spi_tempo_block_number: u64;
var spi_anchor_block_number: u64;
var spi_anchor_hash: u64;
var spi_expected_wbi: u64;
var spi_parent_hdr: u64;
var spi_parent_hdr_len: u64;
var spi_parent_rec: u64;
var spi_nblocks: u64;
var spi_blocks: u64;
var spi_zone_nnodes: u64;
var spi_zone_nodes: u64;
var spi_zone_ncodes: u64;
var spi_zone_codes: u64;
var spi_tempo_hdr: u64;
var spi_tempo_hdr_len: u64;
var spi_tempo_nnodes: u64;
var spi_tempo_nodes: u64;
var spi_nancestry: u64;
var spi_ancestry: u64;

fn spi_blk(i: u64) -> u64 {
    return spi_blocks + 8 * SPI_B_WORDS * i;
}

fn spi_bw(i: u64, w: u64) -> u64 {
    return load64(spi_blk(i) + 8 * w);
}

fn spi_pair_addr(tbl: u64, k: u64) -> u64 {
    return load64(tbl + 16 * k);
}

fn spi_pair_len(tbl: u64, k: u64) -> u64 {
    return load64(tbl + 16 * k + 8);
}

fn spi_left() -> u64 {
    return spi_in_len - spi_pos;
}

// n raw bytes; returns their address (0 and spi_bad set when short).
fn spi_take(n: u64) -> u64 {
    if spi_bad != 0 {
        return 0;
    }
    if n > spi_left() {
        spi_bad = 1;
        return 0;
    }
    let p = spi_in + spi_pos;
    spi_pos = spi_pos + n;
    return p;
}

fn spi_u64() -> u64 {
    let p = spi_take(8);
    if p == 0 {
        return 0;
    }
    return load64(p);
}

// bytes = u64 length || raw bytes: the address, length in spi_blen.
var spi_blen: u64;

fn spi_bytes() -> u64 {
    let n = spi_u64();
    spi_blen = 0;
    if spi_bad != 0 {
        return 0;
    }
    let p = spi_take(n);
    if spi_bad != 0 {
        return 0;
    }
    spi_blen = n;
    return p;
}

// list<bytes>: a pair table, count in spi_lcount.
var spi_lcount: u64;

fn spi_bytes_list() -> u64 {
    let n = spi_u64();
    spi_lcount = 0;
    if spi_bad != 0 {
        return 0;
    }
    if n > spi_left() / 8 {
        spi_bad = 1;
        return 0;
    }
    let t = arena_alloc(16 * n + 16);
    let k = 0;
    while k < n fuel 1099511627776 {
        let p = spi_bytes();
        if spi_bad != 0 {
            return 0;
        }
        store64(t + 16 * k, p);
        store64(t + 16 * k + 8, spi_blen);
        k = k + 1;
    }
    spi_lcount = n;
    return t;
}

fn spi_block(rec: u64) -> u64 {
    store64(rec + 8 * SPI_B_NUMBER, spi_u64());
    store64(rec + 8 * SPI_B_PARENT_HASH, spi_take(32));
    store64(rec + 8 * SPI_B_TIMESTAMP, spi_u64());
    store64(rec + 8 * SPI_B_MILLIS, spi_u64());
    store64(rec + 8 * SPI_B_BENEFICIARY, spi_take(20));
    let kind = spi_u64();
    if spi_bad != 0 {
        return 1;
    }
    store64(rec + 8 * SPI_B_KIND, kind);
    if kind == SPI_KIND_FULL {
        let h = spi_bytes();
        let hl = spi_blen;
        let t = arena_alloc(16);
        store64(t, h);
        store64(t + 8, hl);
        store64(rec + 8 * SPI_B_NHEADERS, 1);
        store64(rec + 8 * SPI_B_HEADERS, t);
        store64(rec + 8 * SPI_B_DEPOSITS, spi_bytes());
        store64(rec + 8 * SPI_B_DEPOSITS_LEN, spi_blen);
        store64(rec + 8 * SPI_B_DECRYPTIONS, spi_bytes());
        store64(rec + 8 * SPI_B_DECRYPTIONS_LEN, spi_blen);
        store64(rec + 8 * SPI_B_ENABLED_TOKENS, spi_bytes());
        store64(rec + 8 * SPI_B_ENABLED_TOKENS_LEN, spi_blen);
    } else {
        if kind != SPI_KIND_CHECKPOINT_ONLY {
            spi_bad = 1;
            return 1;
        }
        store64(rec + 8 * SPI_B_HEADERS, spi_bytes_list());
        store64(rec + 8 * SPI_B_NHEADERS, spi_lcount);
    }
    let hf = spi_u64();
    let fc = spi_take(32);
    if spi_bad != 0 {
        return 1;
    }
    if hf > 1 {
        spi_bad = 1;
        return 1;
    }
    if hf == 0 && srlp_iszero(fc, 32) == 0 {
        spi_bad = 1;
        return 1;
    }
    store64(rec + 8 * SPI_B_HAS_FINALIZE, hf);
    store64(rec + 8 * SPI_B_FINALIZE_COUNT, fc);
    store64(rec + 8 * SPI_B_SENDERS, spi_bytes_list());
    store64(rec + 8 * SPI_B_NSENDERS, spi_lcount);
    store64(rec + 8 * SPI_B_TXS, spi_bytes_list());
    store64(rec + 8 * SPI_B_NTXS, spi_lcount);
    return spi_bad;
}

// Smallest encoding of one block (CheckpointOnly with empty lists).
const SPI_MIN_BLOCK = 140;

fn spi_parse(addr: u64, n: u64) -> u64 {
    spi_in = addr;
    spi_in_len = n;
    spi_pos = 0;
    spi_bad = 0;
    let m = spi_take(8);
    if spi_bad != 0 {
        return 1;
    }
    // "SPFW\0\0\0\x01"
    if load8(m) != 'S' || load8(m + 1) != 'P' || load8(m + 2) != 'F' || load8(m + 3) != 'W' {
        return 1;
    }
    if load8(m + 4) != 0 || load8(m + 5) != 0 || load8(m + 6) != 0 || load8(m + 7) != 1 {
        return 1;
    }
    spi_cfg = spi_bytes();
    spi_cfg_len = spi_blen;
    spi_parent_chain_id = spi_u64();
    spi_zone_id = spi_u64();
    spi_tempo_block_number = spi_u64();
    spi_anchor_block_number = spi_u64();
    spi_anchor_hash = spi_take(32);
    spi_expected_wbi = spi_u64();
    if spi_bad != 0 {
        return 1;
    }
    if spi_zone_id > 4294967295 {
        return 1;
    }
    spi_parent_hdr = spi_bytes();
    spi_parent_hdr_len = spi_blen;
    if spi_bad != 0 {
        return 1;
    }
    spi_parent_rec = sh_new();
    if sh_decode(spi_parent_hdr, spi_parent_hdr_len, spi_parent_rec) != 0 {
        return 1;
    }
    let nb = spi_u64();
    if spi_bad != 0 {
        return 1;
    }
    if nb > spi_left() / SPI_MIN_BLOCK {
        return 1;
    }
    spi_nblocks = nb;
    spi_blocks = arena_alloc(8 * SPI_B_WORDS * nb + 8);
    let i = 0;
    while i < nb fuel 1099511627776 {
        if spi_block(spi_blk(i)) != 0 {
            return 1;
        }
        i = i + 1;
    }
    spi_zone_nodes = spi_bytes_list();
    spi_zone_nnodes = spi_lcount;
    spi_zone_codes = spi_bytes_list();
    spi_zone_ncodes = spi_lcount;
    spi_tempo_hdr = spi_bytes();
    spi_tempo_hdr_len = spi_blen;
    spi_tempo_nodes = spi_bytes_list();
    spi_tempo_nnodes = spi_lcount;
    spi_ancestry = spi_bytes_list();
    spi_nancestry = spi_lcount;
    if spi_bad != 0 {
        return 1;
    }
    if spi_pos != spi_in_len {
        return 1;
    }
    return 0;
}
@legacy;

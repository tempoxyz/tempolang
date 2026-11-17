// Transaction JSON check driver (lane rpc-tx). Built with the live
// follower's sources (scripts/node-follow/build.sh's list) and node/rpc_json.tl
// + node/rpc_tx.tl in place of drivers/node_follow.tl, by
// tests/node/rpc_tx/run.sh.
//
// Reads "R <raw block hex>" lines (debug_getRawBlock) on stdin; for each
// block decodes it, hashes its header (the block hash) and every
// transaction (keccak of its EIP-2718 bytes), recovers each sender
// (sighash.tl recover_sender) and prints one line per transaction: the
// object node/rpc_tx.tl's rpc_tx_json writes, as eth_getBlockByNumber(full)
// serves it. A block that does not decode prints "error <n> <codec error>".

var rc_bh: u64;     // arena: block hash
var rc_th: u64;     // arena: tx hash
var rc_from: u64;   // arena: sender

fn rc_block(n: u64, rawlen: u64) -> u64 {
    pn = 1;
    codec_err = 0;
    cap_full = 0;
    let e = dec_field(DEC_DEP, K_STRUCT, S_BLOCK, 0, raw, rawlen);
    if e != 0 || rd_end != raw + rawlen {
        put('e');
        put(' ');
        put_num(n);
        put(' ');
        put_num(codec_err);
        put('\n');
        return 0;
    }
    let hdr = fld(0, 0);
    enc_init();
    enc_field(DEC_DEP, hdr);
    keccak256(wb, wp, rc_bh);
    let inner = fld(hdr, H_INNER);
    let number = pv[fld(inner, I_NUMBER)];
    let ts = pv[fld(inner, I_TIMESTAMP)];
    let basefee = 0;
    if pl[inner] > I_BASE_FEE {
        basefee = pv[fld(inner, I_BASE_FEE)];
    }
    let txs = fld(0, 1);
    let k = 0;
    while k < pl[txs] fuel MAX_TX {
        let t = pv[txs] + k;
        rpc_tx_hash(t, rc_th);
        let i = 0;
        while i < 20 fuel 20 {
            store8(rc_from + i, 0);
            i = i + 1;
        }
        recover_sender(t, rc_from);
        rj_init();
        rx_kid_ok = tx_keyid(t, rx_kid);
        rpc_tx_json(t, rc_th, rc_from, rc_bh, number, ts, k, basefee);
        let j = 0;
        while j < rj_n fuel 268435456 {
            put(load8(rj + j));
            j = j + 1;
        }
        put('\n');
        k = k + 1;
    }
    flush();
    return 0;
}

fn main() -> u64 {
    hash_use_jit();
    tempo_schemas();
    raw = arena_alloc(RAW_CAP);
    rc_bh = arena_alloc(32);
    rc_th = arena_alloc(32);
    rc_from = arena_alloc(32);
    read_in();
    let n = 0;
    while 1 fuel 100000000 {
        let tag = get_tag();
        if tag == 0 {
            break;
        }
        if tag == 'R' {
            let len = get_hex(raw, RAW_CAP);
            rc_block(n, len);
            n = n + 1;
        } else {
            skip_line();
        }
    }
    flush();
    return 0;
}
@legacy;

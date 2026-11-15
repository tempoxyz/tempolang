// Ethereum JSON-RPC for the tl follower (drivers/node_follow.tl): a block
// store fed by every imported block, and the eth_* / tempo methods served
// from it and from the full state. Requests come as "J <json>" lines on the
// follower's input (answered on stdout as "rpc <json>" lines, in order with
// its blk lines) or over HTTP (node/rpc_http.tl, "H <port>" line).
//
// Store (rs_*): each imported block is one record in an mmap'd ring of
// RS_CAP bytes: a header, one RS_TX entry per tx (sender, hash, fee payer,
// receipt fields), the raw block (debug_getRawBlock bytes) and the
// receipts' log lists ("H <port> <bytes>" sets another size, before the
// RPC starts). RS_CAP is 6 GiB, about 720 devnet blocks of 16k transfers
// (8.5 MiB each: 11 minutes at 1 block/s), so a load run's blocks can be
// read back after it; the mapping is lazy, so a quiet chain touches only
// the bytes its blocks take. Blocks are found by number (slot number %
// RS_SLOTS) and by hash, txs by hash (open-addressed tables whose hits are
// checked against the record, so stale entries are harmless; the tx table
// has rs_txht = rs_cap / 512 cells, at least RS_TXHT, about one per
// stored transfer). The oldest records are evicted as the ring wraps
// (eth_getBlockByNumber then answers null for them); a block at or below
// the head (a reorg) drops every stored block above it.
//
// State methods (eth_getCode, eth_getStorageAt, eth_getTransactionCount,
// eth_call, eth_estimateGas) answer at the head only: the follower keeps
// one state, the head's. Any other block gets error -32000 "historical
// state unavailable" (the Rust node answers those from its archive).
// eth_getBalance answers tempo's NATIVE_BALANCE_PLACEHOLDER for any block,
// as the Rust node does.

const RS_CAP = 6442450944;
const RS_SLOTS = 65536;
const RS_HDR = 80;           // number, ntx, rawlen, flags, hash @32, certificate offset (rel) @64 and length @72
const RS_TX = 128;           // per tx: sender 20 | hash 32 @32 | fee payer 20 @64 | status @88 | cum @96 | gas @104 | logs off @112 (rel) | logs len @120 ... first log index in rs_txlog
const RS_HT = 262144;        // block hash table
const RS_TXHT = 1048576;     // tx hash table cells at least (rs_txht)
const RS_PROBE = 16;
const RS_NONE = 18446744073709551615;
const RS_F_RCPT = 1;         // receipts recorded (executed)
const RS_F_ROOTS = 2;        // receipts, bloom and state roots matched

var rs_mem: u64;
var rs_cap: u64;             // ring bytes (RS_CAP unless the H line names a size)
var rs_head_off: u64;        // next write offset
var rs_num: [u64; RS_SLOTS]; // number + 1 of the record in the slot, 0 empty
var rs_off: [u64; RS_SLOTS];
var rs_len: [u64; RS_SLOTS];
var rs_fifo_s: [u64; RS_SLOTS];  // slots in write order (ring)
var rs_fifo_o: [u64; RS_SLOTS];  // their offsets when written
var rs_fifo_t: u64;          // oldest
@capacity(RS_SLOTS, evict) var rs_fifo_n: u64;
var rs_ht_key: u64;          // RS_HT u64 (first 8 bytes of the hash, | 1)
var rs_ht_num: u64;          // RS_HT u64: block number
var rs_txht: u64;            // tx hash table cells: rs_cap / 512, at least RS_TXHT
var rs_tx_key: u64;          // rs_txht u64
var rs_tx_num: u64;          // rs_txht u64: block number
var rs_tx_idx: u64;          // rs_txht u64: index in block
var rs_have: u64;            // a block is stored
var rs_head: u64;            // head (latest) block number
var rs_tmp: u64;             // 256 scratch
var rs_bloom: u64;           // 256 scratch
var rpc_on: u64;
var rpc_n_req: u64;
var rpc_n_err: u64;
var rpc_n_blocks: u64;

fn rpc_init() -> u64 {
    if rpc_on == 1 {
        return 0;
    }
    rpc_on = 1;
    if rs_cap == 0 {
        rs_cap = RS_CAP;
    }
    rs_mem = mmap(rs_cap);
    rs_ht_key = mmap(RS_HT * 8);
    rs_ht_num = mmap(RS_HT * 8);
    rs_txht = rs_cap / 512;
    if rs_txht < RS_TXHT {
        rs_txht = RS_TXHT;
    }
    rs_tx_key = mmap(rs_txht * 8);
    rs_tx_num = mmap(rs_txht * 8);
    rs_tx_idx = mmap(rs_txht * 8);
    rs_tmp = arena_alloc(256);
    rs_bloom = arena_alloc(256);
    imp_kept = mmap(IMP_MAX_TX * 32);
    imp_kept_logs = mmap(IMP_KEPT_CAP);
    imp_keep = 1;
    rj_init();
    rpc_err_init();
    return 0;
}

@total @span(h32, 8) fn rs_key(h32: u64) -> u64 {
    return load64(h32) | 1;
}

// The record of slot s (its number must be checked by the caller).
fn rs_rec(s: u64) -> u64 {
    return rs_mem + rs_off[s];
}

// Slot of block number n, or RS_NONE.
fn rs_slot(n: u64) -> u64 {
    let s = n % RS_SLOTS;
    if rs_have == 0 || n > rs_head || rs_num[s] != n + 1 {
        return RS_NONE;
    }
    return s;
}

fn rs_by_hash(h32: u64) -> u64 {
    let k = rs_key(h32);
    let i = (k >> 8) % RS_HT;
    let j = 0;
    while j < RS_PROBE fuel RS_PROBE {
        let e = (i + j) % RS_HT;
        if load64(rs_ht_key + e * 8) == k {
            let s = rs_slot(load64(rs_ht_num + e * 8));
            if s != RS_NONE && mem_eq(rs_rec(s) + 32, h32, 32) == 1 {
                return s;
            }
        }
        j = j + 1;
    }
    return RS_NONE;
}

// Tx by hash: returns the slot and sets rs_found_idx, or RS_NONE.
var rs_found_idx: u64;
fn rs_tx_by_hash(h32: u64) -> u64 {
    let k = rs_key(h32);
    let i = (k >> 8) % rs_txht;
    let j = 0;
    while j < RS_PROBE fuel RS_PROBE {
        let e = (i + j) % rs_txht;
        if load64(rs_tx_key + e * 8) == k {
            let s = rs_slot(load64(rs_tx_num + e * 8));
            let x = load64(rs_tx_idx + e * 8);
            if s != RS_NONE && x < load64(rs_rec(s) + 8) {
                if mem_eq(rs_rec(s) + RS_HDR + x * RS_TX + 32, h32, 32) == 1 {
                    rs_found_idx = x;
                    return s;
                }
            }
        }
        j = j + 1;
    }
    return RS_NONE;
}

// Insert into an open-addressed table: the first free or stale cell of the
// probe run, else the home cell.
fn rs_ht_put(h32: u64, num: u64) -> u64 {
    let k = rs_key(h32);
    let i = (k >> 8) % RS_HT;
    let j = 0;
    let pick = i;
    while j < RS_PROBE fuel RS_PROBE {
        let e = (i + j) % RS_HT;
        let ek = load64(rs_ht_key + e * 8);
        if ek == 0 || ek == k || rs_slot(load64(rs_ht_num + e * 8)) == RS_NONE {
            pick = e;
            break;
        }
        j = j + 1;
    }
    store64(rs_ht_key + pick * 8, k);
    store64(rs_ht_num + pick * 8, num);
    return 0;
}

fn rs_tx_put(h32: u64, num: u64, idx: u64) -> u64 {
    let k = rs_key(h32);
    let i = (k >> 8) % rs_txht;
    let j = 0;
    let pick = i;
    while j < RS_PROBE fuel RS_PROBE {
        let e = (i + j) % rs_txht;
        let ek = load64(rs_tx_key + e * 8);
        if ek == 0 || ek == k || rs_slot(load64(rs_tx_num + e * 8)) == RS_NONE {
            pick = e;
            break;
        }
        j = j + 1;
    }
    store64(rs_tx_key + pick * 8, k);
    store64(rs_tx_num + pick * 8, num);
    store64(rs_tx_idx + pick * 8, idx);
    return 0;
}

// Room for a record of n bytes: wraps the ring and evicts the oldest
// records it overlaps; returns the offset, or RS_NONE when n is too big.
// On a wrap the records left between the last write and the ring's end
// (the oldest) go first, so the eviction below meets the records at the
// ring's start in write order.
fn rs_alloc(n: u64) -> u64 {
    if n > rs_cap / 4 {
        return RS_NONE;
    }
    let h = (rs_head_off + 7) / 8 * 8;
    if h + n > rs_cap {
        while rs_fifo_n > 0 && rs_fifo_o[rs_fifo_t] >= h fuel RS_SLOTS {
            let s = rs_fifo_s[rs_fifo_t];
            if rs_off[s] == rs_fifo_o[rs_fifo_t] {
                rs_num[s] = 0;
            }
            rs_fifo_t = (rs_fifo_t + 1) % RS_SLOTS;
            rs_fifo_n = rs_fifo_n - 1;
        }
        h = 0;
    }
    while rs_fifo_n > 0 fuel RS_SLOTS {
        let s = rs_fifo_s[rs_fifo_t];
        let o = rs_fifo_o[rs_fifo_t];
        if rs_num[s] != 0 && rs_off[s] == o {
            if o + rs_len[s] <= h || o >= h + n {
                break;
            }
            rs_num[s] = 0;
        }
        rs_fifo_t = (rs_fifo_t + 1) % RS_SLOTS;
        rs_fifo_n = rs_fifo_n - 1;
    }
    rs_head_off = h + n;
    return h;
}

// The blocks the ring keeps (bytes 0) or their bytes (bytes 1).
fn rs_kept(bytes: u64) -> u64 {
    let n = 0;
    let i = 0;
    while i < rs_fifo_n fuel RS_SLOTS {
        let f = (rs_fifo_t + i) % RS_SLOTS;
        let s = rs_fifo_s[f];
        if rs_num[s] != 0 && rs_off[s] == rs_fifo_o[f] {
            if bytes == 1 {
                n = n + rs_len[s];
            } else {
                n = n + 1;
            }
        }
        i = i + 1;
    }
    return n;
}

// The oldest block the ring keeps, or RS_NONE.
fn rs_oldest() -> u64 {
    let i = 0;
    while i < rs_fifo_n fuel RS_SLOTS {
        let f = (rs_fifo_t + i) % RS_SLOTS;
        let s = rs_fifo_s[f];
        if rs_num[s] != 0 && rs_off[s] == rs_fifo_o[f] {
            return rs_num[s] - 1;
        }
        i = i + 1;
    }
    return RS_NONE;
}

@total fn rs_fifo_push(s: u64, o: u64) -> u64 {
    if rs_fifo_n == RS_SLOTS {
        // the oldest entry's slot was reused long since (a slot holds one
        // number): drop it
        rs_fifo_t = (rs_fifo_t + 1) % RS_SLOTS;
        rs_fifo_n = rs_fifo_n - 1;
    }
    let i = (rs_fifo_t + rs_fifo_n) % RS_SLOTS;
    rs_fifo_s[i] = s;
    rs_fifo_o[i] = o;
    rs_fifo_n = rs_fifo_n + 1;
    return 0;
}

// Decodes the raw block at p (n bytes) into fresh pool slots after the
// current ones; returns the root slot or RS_NONE. The caller restores pn
// (rs_pool_mark / rs_pool_release) once done with it.
var rs_pn_save: u64;
@total fn rs_pool_mark() -> u64 {
    rs_pn_save = pn;
    return 0;
}
@total fn rs_pool_release() -> u64 {
    pn = rs_pn_save;
    return 0;
}
fn rs_decode(p: u64, n: u64) -> u64 {
    let root = pool_alloc(1);
    if root == POOL {
        return RS_NONE;
    }
    let ce = codec_err;
    let cf = cap_full;
    codec_err = 0;
    let e = dec_field(K_STRUCT, S_BLOCK, root, p, p + n);
    let ok = e == 0 && rd_end == p + n;
    codec_err = ce;
    cap_full = cf;
    if ok == 0 {
        return RS_NONE;
    }
    return root;
}

@total @span(rec, 16) fn rs_raw(rec: u64) -> u64 {
    return wadd(wadd(rec, RS_HDR), wmul(load64(rec + 8), RS_TX));
}

// Tx hash of tx slot t into out32 (keccak of its EIP-2718 bytes).
fn rs_tx_hash(t: u64, out32: u64) -> u64 {
    enc_init();
    enc_tx_2718(t);
    keccak256(wb, wp, out32);
    return 0;
}

// The block rpc_after_block stores next: its transactions' hashes, 32
// bytes each in order, when the caller has them (node/val_rpc.tl
// vt_committed: the validator hashed each once, node/voter.tl vt_th_fill),
// else 0 and they are hashed here.
var rs_txh: u64;
var rpc_n_txh: u64;            // transactions stored with the caller's hash
var rpc_n_sctake: u64;         // senders from the sender cache, not recovered

// After the follower imported (or failed) a block from raw..raw+n, with its
// finalization certificate (cert, certlen; 0 when it came without one):
// store it. The senders and receipts are the import's (imp_senders,
// imp_kept) when it kept this block's; else each sender comes from the
// validator's sender cache (pl_sc_take: recovered from the same bytes) or
// is recovered here.
fn rpc_after_block(p: u64, n: u64, cert: u64, certlen: u64) -> u64 {
    if rpc_on == 0 {
        return 0;
    }
    rs_pool_mark();
    let root = rs_decode(p, n);
    if root == RS_NONE {
        rs_pool_release();
        return 0;
    }
    let hdr = fld(root, 0);
    let num = imp_u(hdr, I_NUMBER);
    let txs = fld(root, B_TXS);
    let ntx = pl[txs];
    let rc = 0;
    if imp_kept_num == num + 1 && imp_kept_n == ntx && imp_kept_over == 0 && imp_exec_reached >= 2 {
        rc = RS_F_RCPT;
        if imp_exec_reached == 3 {
            rc = RS_F_RCPT | RS_F_ROOTS;
        }
    }
    let logs_n = 0;
    if rc != 0 {
        logs_n = imp_kept_used;
    }
    // the stored block again (a fetcher re-sending from an ancestor):
    // nothing changed, as reth sends nothing for a block already canonical
    imp_seal(root);
    let ss = num % RS_SLOTS;
    if rs_have == 1 && num <= rs_head && rs_num[ss] == num + 1 && mem_eq(rs_rec(ss) + 32, imp_hash, 32) == 1 && (rc == 0 || (load64(rs_rec(ss) + 24) & RS_F_RCPT) != 0) {
        rs_pool_release();
        return 0;
    }
    let total = RS_HDR + ntx * RS_TX + n + logs_n + certlen;
    let o = rs_alloc(total);
    if o == RS_NONE {
        rs_pool_release();
        return 0;
    }
    // a reorg or a re-sent block: drop it and everything above it
    if rs_have == 1 && num <= rs_head {
        rws_on_reorg(num, rs_head);
        rjm_reorgs = rjm_reorgs + 1;
        let m = num;
        while m <= rs_head fuel RS_SLOTS {
            let ds = m % RS_SLOTS;
            if rs_num[ds] == m + 1 {
                rs_num[ds] = 0;
                rjc_drop(ds);
            }
            m = m + 1;
        }
    }
    let s = num % RS_SLOTS;
    let rec = rs_mem + o;
    store64(rec, num);
    store64(rec + 8, ntx);
    store64(rec + 16, n);
    store64(rec + 24, rc);
    imp_seal(root);
    mem_copy(rec + 32, imp_hash, 32);
    let raw2 = rec + RS_HDR + ntx * RS_TX;
    mem_copy(raw2, p, n);
    let lg = raw2 + n;
    if rc != 0 {
        mem_copy(lg, imp_kept_logs, logs_n);
    }
    store64(rec + 64, (lg - rec) + logs_n);
    store64(rec + 72, certlen);
    if certlen > 0 {
        mem_copy(lg + logs_n, cert, certlen);
    }
    // the decoded fields still point into p (never the store's memory),
    // which the loop below only reads; decoded again over the stored copy
    // only if p is in the store
    if p + n > rs_mem && p < rs_mem + rs_cap {
        rs_pool_release();
        rs_pool_mark();
        root = rs_decode(raw2, n);
        txs = fld(root, B_TXS);
    }
    let th = rs_txh;
    rs_txh = 0;
    let k = 0;
    while k < ntx fuel IMP_MAX_TX {
        let t = pv[txs] + k;
        let e = rec + RS_HDR + k * RS_TX;
        let i = 0;
        while i < RS_TX fuel RS_TX {
            store8(e + i, 0);
            i = i + 1;
        }
        if th != 0 {
            mem_copy(e + 32, th + k * 32, 32);
            rpc_n_txh = rpc_n_txh + 1;
        } else {
            rs_tx_hash(t, e + 32);
        }
        if rc != 0 {
            // the follower recovered the senders while executing
            mem_copy(e, imp_senders + k * 32, 20);
            let kr = imp_kept + k * 32;
            store64(e + 88, load64(kr));
            store64(e + 96, load64(kr + 8));
            store64(e + 104, load64(kr + 16));
            store64(e + 112, (lg - rec) + load64(kr + 24));
            let le = logs_n;
            if k + 1 < ntx {
                le = load64(kr + 32 + 24);
            }
            store64(e + 120, le - load64(kr + 24));
        } else if TxType(po[t]) != TxType.Tempo && pl_sc_take(e + 32, e) == IF_OK {
            rpc_n_sctake = rpc_n_sctake + 1;
        } else {
            recover_sender(t, e);
        }
        mem_copy(e + 64, e, 20);
        if TxType(po[t]) == TxType.Tempo && pp[fld(pv[t], T_FEE_PAYER)] == 1 {
            if tx_fee_payer_hash(t, e, rs_tmp) == 0 {
                secp256k1_recover(rs_tmp, sh_recid, sh_r, sh_s, e + 64);
            }
        }
        rs_tx_put(e + 32, num, k);
        k = k + 1;
    }
    rs_pool_release();
    rjc_drop(s);
    rs_num[s] = num + 1;
    rs_off[s] = o;
    rs_len[s] = total;
    rs_fifo_push(s, o);
    rs_ht_put(rec + 32, num);
    rs_head = num;
    rs_have = 1;
    rpc_n_blocks = rpc_n_blocks + 1;
    rpool_on_block();
    rws_on_block(s);
    return 0;
}

// ---- errors -----------------------------------------------------------------
var rpc_ecode: u64;          // magnitude
var rpc_eneg: u64;           // 1: the code is negative
var rpc_emsg: u64;           // arena 4096
var rpc_emsg_n: u64;
var rpc_edata: u64;          // arena 65536 (bytes, written as hex)
var rpc_edata_n: u64;
var rpc_edata_on: u64;
var rpc_edata_str: u64;      // 1: the data is a string, 2: raw JSON, else bytes
var rpc_req_base: u64;       // the request body's first byte (rpc_call.tl's serde error columns)
const RPC_EDATA_CAP = 16777216;

@total fn rpc_err_init() -> u64 {
    if rpc_emsg == 0 {
        rpc_emsg = nd_alloc(4096);
        rpc_edata = nd_mmap(RPC_EDATA_CAP);
    }
    return 0;
}

fn rpc_fail_buf(neg: u64, code: u64, a: u64, n: u64) -> u64 {
    rpc_eneg = neg;
    rpc_ecode = code;
    if n > 4096 {
        n = 4096;
    }
    mem_copy(rpc_emsg, a, n);
    rpc_emsg_n = n;
    return 1;
}

fn rpc_fail(neg: u64, code: u64, lit: u64) -> u64 {
    let n = 0;
    while load8(lit + n) != 0 && n < 4096 fuel 4096 {
        n = n + 1;
    }
    return rpc_fail_buf(neg, code, lit, n);
}

// Error data as raw JSON (rpc_call.tl: a serde error's detail).
fn rpc_set_data_json(a: u64, n: u64) -> u64 {
    rpc_set_data(a, n);
    rpc_edata_str = 2;
    return 0;
}

fn rpc_set_data(a: u64, n: u64) -> u64 {
    if n > RPC_EDATA_CAP {
        n = RPC_EDATA_CAP;
    }
    mem_copy(rpc_edata, a, n);
    rpc_edata_n = n;
    rpc_edata_on = 1;
    rpc_edata_str = 0;
    return 0;
}

var rm_inv: [u8; 16] = "Invalid params";
var rm_nometh: [u8; 24] = "Method not found";
var rm_invreq: [u8; 24] = "Invalid request";
var rm_parse: [u8; 16] = "Parse error";
var rm_hist: [u8; 32] = "historical state unavailable";
var rm_nostate: [u8; 32] = "state unavailable";
var rm_unknown_block: [u8; 24] = "unknown block";
var rm_toobig: [u8; 24] = "Response is too big";       // jsonrpsee's (-32008), whatever the cap
var rm_toobig_d: [u8; 40] = "Exceeded max limit of 167772160";

fn rpc_inv() -> u64 {
    return rpc_fail(1, 32602, rm_inv);
}

// ---- keys -------------------------------------------------------------------
var rk_jsonrpc: [u8; 8] = "jsonrpc";
var rk_v20: [u8; 4] = "2.0";
var rk_id: [u8; 4] = "id";
var rk_result: [u8; 8] = "result";
var rk_error: [u8; 8] = "error";
var rk_code: [u8; 8] = "code";
var rk_message: [u8; 8] = "message";
var rk_data: [u8; 8] = "data";
var rk_method: [u8; 8] = "method";
var rk_params: [u8; 8] = "params";
var rk_hash: [u8; 8] = "hash";
var rk_parentHash: [u8; 16] = "parentHash";
var rk_sha3Uncles: [u8; 16] = "sha3Uncles";
var rk_miner: [u8; 8] = "miner";
var rk_stateRoot: [u8; 16] = "stateRoot";
var rk_transactionsRoot: [u8; 24] = "transactionsRoot";
var rk_receiptsRoot: [u8; 16] = "receiptsRoot";
var rk_logsBloom: [u8; 16] = "logsBloom";
var rk_difficulty: [u8; 16] = "difficulty";
var rk_number: [u8; 8] = "number";
var rk_gasLimit: [u8; 16] = "gasLimit";
var rk_gasUsed: [u8; 8] = "gasUsed";
var rk_timestamp: [u8; 16] = "timestamp";
var rk_extraData: [u8; 16] = "extraData";
var rk_mixHash: [u8; 8] = "mixHash";
var rk_nonce: [u8; 8] = "nonce";
var rk_baseFeePerGas: [u8; 16] = "baseFeePerGas";
var rk_withdrawalsRoot: [u8; 16] = "withdrawalsRoot";
var rk_blobGasUsed: [u8; 16] = "blobGasUsed";
var rk_excessBlobGas: [u8; 16] = "excessBlobGas";
var rk_parentBeaconBlockRoot: [u8; 24] = "parentBeaconBlockRoot";
var rk_requestsHash: [u8; 16] = "requestsHash";
var rk_blockAccessListHash: [u8; 24] = "blockAccessListHash";
var rk_mainBlockGeneralGasLimit: [u8; 32] = "mainBlockGeneralGasLimit";
var rk_sharedGasLimit: [u8; 16] = "sharedGasLimit";
var rk_timestampMillisPart: [u8; 24] = "timestampMillisPart";
var rk_consensusContext: [u8; 24] = "consensusContext";
var rk_epoch: [u8; 8] = "epoch";
var rk_view: [u8; 8] = "view";
var rk_parentView: [u8; 16] = "parentView";
var rk_proposer: [u8; 16] = "proposer";
var rk_size: [u8; 8] = "size";
var rk_timestampMillis: [u8; 16] = "timestampMillis";
var rk_uncles: [u8; 8] = "uncles";
var rk_transactions: [u8; 16] = "transactions";
var rk_withdrawals: [u8; 16] = "withdrawals";
var rk_index: [u8; 8] = "index";
var rk_validatorIndex: [u8; 16] = "validatorIndex";
var rk_address: [u8; 8] = "address";
var rk_amount: [u8; 8] = "amount";
var rk_type: [u8; 8] = "type";
var rk_status: [u8; 8] = "status";
var rk_cumulativeGasUsed: [u8; 24] = "cumulativeGasUsed";
var rk_logs: [u8; 8] = "logs";
var rk_transactionHash: [u8; 16] = "transactionHash";
var rk_transactionIndex: [u8; 24] = "transactionIndex";
var rk_blockHash: [u8; 16] = "blockHash";
var rk_blockNumber: [u8; 16] = "blockNumber";
var rk_blockTimestamp: [u8; 16] = "blockTimestamp";
var rk_effectiveGasPrice: [u8; 24] = "effectiveGasPrice";
var rk_from: [u8; 8] = "from";
var rk_to: [u8; 4] = "to";
var rk_contractAddress: [u8; 16] = "contractAddress";
var rk_feeToken: [u8; 16] = "feeToken";
var rk_feePayer: [u8; 16] = "feePayer";
var rk_topics: [u8; 8] = "topics";
var rk_logIndex: [u8; 16] = "logIndex";
var rk_removed: [u8; 8] = "removed";
var rk_fromBlock: [u8; 16] = "fromBlock";
var rk_header: [u8; 8] = "header";
var rk_body: [u8; 8] = "body";
var rk_ommers: [u8; 8] = "ommers";
var rk_block: [u8; 8] = "block";
var rk_digest: [u8; 8] = "digest";
var rk_certificate: [u8; 16] = "certificate";
var rk_height: [u8; 8] = "height";
var rk_finalized: [u8; 16] = "finalized";
var rk_notarized: [u8; 16] = "notarized";
var rpc_tx_mode: u64;        // 1: rpc_tx_json writes the consensus form (no block fields)
var rk_toBlock: [u8; 8] = "toBlock";

// ---- method names -----------------------------------------------------------
var rn_chainId: [u8; 16] = "eth_chainId";
var rn_blockNumber: [u8; 16] = "eth_blockNumber";
var rn_getBlockByNumber: [u8; 24] = "eth_getBlockByNumber";
var rn_getBlockByHash: [u8; 24] = "eth_getBlockByHash";
var rn_txCountByNumber: [u8; 40] = "eth_getBlockTransactionCountByNumber";
var rn_txCountByHash: [u8; 40] = "eth_getBlockTransactionCountByHash";
var rn_getTxByHash: [u8; 32] = "eth_getTransactionByHash";
var rn_getTxByNumIdx: [u8; 48] = "eth_getTransactionByBlockNumberAndIndex";
var rn_getTxByHashIdx: [u8; 48] = "eth_getTransactionByBlockHashAndIndex";
var rn_getReceipt: [u8; 32] = "eth_getTransactionReceipt";
var rn_getBlockReceipts: [u8; 24] = "eth_getBlockReceipts";
var rn_getLogs: [u8; 16] = "eth_getLogs";
var rn_getBalance: [u8; 16] = "eth_getBalance";
var rn_getCode: [u8; 16] = "eth_getCode";
var rn_getStorageAt: [u8; 24] = "eth_getStorageAt";
var rn_getTxCount: [u8; 32] = "eth_getTransactionCount";
var rn_call: [u8; 16] = "eth_call";
var rn_estimateGas: [u8; 16] = "eth_estimateGas";
var rn_netVersion: [u8; 16] = "net_version";
var rn_syncing: [u8; 16] = "eth_syncing";
var rn_sha3: [u8; 16] = "web3_sha3";
var rn_unclesByNumber: [u8; 40] = "eth_getUncleCountByBlockNumber";
var rn_unclesByHash: [u8; 40] = "eth_getUncleCountByBlockHash";
var rn_rawBlock: [u8; 24] = "debug_getRawBlock";
var rn_rawHeader: [u8; 24] = "debug_getRawHeader";
var rn_rawTx: [u8; 32] = "debug_getRawTransaction";
var rn_rawReceipts: [u8; 24] = "debug_getRawReceipts";

var rt_latest: [u8; 8] = "latest";
var rt_finalized: [u8; 16] = "finalized";
var rt_safe: [u8; 8] = "safe";
var rt_pending: [u8; 8] = "pending";
var rt_earliest: [u8; 16] = "earliest";
var rt_requireCanonical: [u8; 24] = "requireCanonical";

// ---- block selectors --------------------------------------------------------
// A block tag or number (a JSON value): its slot, RS_NONE when unknown;
// rpc_bad = 1 when the value is malformed (invalid params). rpc_sel_num:
// the number asked for (or the head for a tag). "pending" has no block
// (tempo builds no local pending block: PendingBlockKind::None), so it is
// RS_NONE with rpc_sel_pend = 1 and rpc_sel_num the head, whose state
// the state methods read for it, as the Rust node does.
var rpc_bad: u64;
var rpc_sel_num: u64;
var rpc_sel_hash: u64;       // 1: selected by hash (EIP-1898)
var rpc_sel_pend: u64;       // 1: "pending"
fn rpc_sel_tag(a: u64, n: u64) -> u64 {
    rpc_bad = 0;
    rpc_sel_hash = 0;
    rpc_sel_pend = 0;
    if rq_is_str(a, n, rt_pending) == 1 {
        rpc_sel_pend = 1;
        rpc_sel_num = rs_head;
        return RS_NONE;
    }
    if rq_is_str(a, n, rt_latest) == 1 || rq_is_str(a, n, rt_finalized) == 1 || rq_is_str(a, n, rt_safe) == 1 {
        if rs_have == 0 {
            rpc_sel_num = 0;
            return RS_NONE;
        }
        rpc_sel_num = rs_head;
        return rs_slot(rs_head);
    }
    if rq_is_str(a, n, rt_earliest) == 1 {
        rpc_sel_num = 0;
        return rs_slot(0);
    }
    if n > 0 && load8(a) == '{' {
        if rq_get(a, a + n, rk_blockHash) == 1 {
            if rq_hex(rq_vo, rq_vn, rs_tmp, 32) != 32 {
                rpc_bad = 1;
                return RS_NONE;
            }
            rpc_sel_hash = 1;
            let s = rs_by_hash(rs_tmp);
            if s != RS_NONE {
                rpc_sel_num = load64(rs_rec(s));
            }
            return s;
        }
        if rq_get(a, a + n, rk_blockNumber) == 1 {
            return rpc_sel_tag(rq_vo, rq_vn);
        }
        rpc_bad = 1;
        return RS_NONE;
    }
    let v = rq_qty(a, n);
    if rq_bad == 1 {
        rpc_bad = 1;
        return RS_NONE;
    }
    rpc_sel_num = v;
    return rs_slot(v);
}

// A block hash value: its slot or RS_NONE; rpc_bad on a malformed hash.
fn rpc_sel_hashv(a: u64, n: u64) -> u64 {
    rpc_bad = 0;
    if rq_hex(a, n, rs_tmp, 32) != 32 {
        rpc_bad = 1;
        return RS_NONE;
    }
    return rs_by_hash(rs_tmp);
}

// ---- JSON of blocks, receipts, logs ----------------------------------------
var rpc_root: u64;          // pool slot of the decoded block being written
var rpc_rec: u64;

// Decodes slot s's block (rs_pool_mark first); 1 on success.
fn rpc_open(s: u64) -> u64 {
    rpc_rec = rs_rec(s);
    rpc_root = rs_decode(rs_raw(rpc_rec), load64(rpc_rec + 16));
    return rpc_root != RS_NONE;
}

fn rpc_span(f: u64) -> u64 {
    return rj_hex(po[f], pl[f]);
}

fn rpc_ts() -> u64 {
    return imp_u(fld(rpc_root, 0), I_TIMESTAMP);
}

fn rpc_basefee() -> u64 {
    let hdr = fld(rpc_root, 0);
    if imp_has(hdr, I_BASE_FEE) == 1 {
        return imp_u(hdr, I_BASE_FEE);
    }
    return 0;
}

fn rpc_tx_slot(k: u64) -> u64 {
    return pv[fld(rpc_root, B_TXS)] + k;
}

@total fn rpc_txe(k: u64) -> u64 {
    return wadd(wadd(rpc_rec, RS_HDR), wmul(k, RS_TX));
}

fn rpc_tx_obj(k: u64) -> u64 {
    let e = rpc_txe(k);
    return rpc_tx_json(rpc_tx_slot(k), e + 32, e, rpc_rec + 32, load64(rpc_rec), rpc_ts(), k, rpc_basefee());
}

// The consensus form of a tx object written at rj + at..rj_n: drops its
// top-level blockHash, blockNumber, blockTimestamp, transactionIndex, from
// and gasPrice (what a block body's transactions lack), in place.
var rsb_k1: [u8; 16] = "blockHash";
var rsb_k2: [u8; 16] = "blockNumber";
var rsb_k3: [u8; 16] = "blockTimestamp";
var rsb_k4: [u8; 24] = "transactionIndex";
var rsb_k5: [u8; 8] = "from";
var rsb_k6: [u8; 16] = "gasPrice";
var rsb_tmp: u64;
@once fn rpc_strip_block_fields(at: u64) -> u64 {
    if rsb_tmp == 0 {
        rsb_tmp = mmap(RJ_CAP);
    }
    let p = rj + at;
    let e = rj + rj_n;
    // the object may follow a comma
    while p < e && load8(p) != '{' fuel 8 {
        p = p + 1;
    }
    if p >= e {
        return 0;
    }
    let o = 0;
    store8(rsb_tmp, '{');
    o = 1;
    let q = rq_ws(p + 1, e);
    let first = 1;
    while q < e && load8(q) == '"' fuel 4096 {
        let ke = rq_str_end(q, e);
        if ke == 0 {
            return 0;
        }
        let kn = ke - q - 2;
        let c = rq_ws(ke, e);
        let vs = rq_ws(c + 1, e);
        let ve = rq_skip(vs, e);
        if ve == 0 {
            return 0;
        }
        let drop = rq_eq(q + 1, kn, rsb_k1) | rq_eq(q + 1, kn, rsb_k2) | rq_eq(q + 1, kn, rsb_k3) | rq_eq(q + 1, kn, rsb_k4) | rq_eq(q + 1, kn, rsb_k5) | rq_eq(q + 1, kn, rsb_k6);
        if drop == 0 {
            if first == 0 {
                store8(rsb_tmp + o, ',');
                o = o + 1;
            }
            mem_copy(rsb_tmp + o, q, ve - q);
            o = o + (ve - q);
            first = 0;
        }
        q = rq_ws(ve, e);
        if q < e && load8(q) == ',' {
            q = rq_ws(q + 1, e);
        }
    }
    store8(rsb_tmp + o, '}');
    o = o + 1;
    let base = p - rj;
    mem_copy(rj + base, rsb_tmp, o);
    rj_n = base + o;
    return 0;
}

// The block object of eth_getBlockBy*, or with full == 2 the
// consensus_getFinalization form: the header without hash, size and
// timestampMillis, and body {transactions (consensus form), ommers,
// withdrawals}.
fn rpc_block_json(full: u64) -> u64 {
    let hdr = fld(rpc_root, 0);
    let inner = imp_inner(hdr);
    rj_obj();
    if full == 2 {
        rj_key(rk_header);
        rj_obj();
    } else {
        rj_key(rk_hash); rj_hex(rpc_rec + 32, 32);
    }
    rj_key(rk_mainBlockGeneralGasLimit); rj_qty(pv[fld(hdr, H_GENERAL_GAS)]);
    rj_key(rk_sharedGasLimit); rj_qty(pv[fld(hdr, H_SHARED_GAS)]);
    rj_key(rk_timestampMillisPart); rj_qty(pv[fld(hdr, H_MILLIS)]);
    rj_key(rk_parentHash); rpc_span(fld(inner, 0));
    rj_key(rk_sha3Uncles); rpc_span(fld(inner, 1));
    rj_key(rk_miner); rpc_span(fld(inner, 2));
    rj_key(rk_stateRoot); rpc_span(fld(inner, 3));
    rj_key(rk_transactionsRoot); rpc_span(fld(inner, 4));
    rj_key(rk_receiptsRoot); rpc_span(fld(inner, 5));
    rj_key(rk_logsBloom); rpc_span(fld(inner, 6));
    rj_key(rk_difficulty); rj_qty_be(po[fld(inner, 7)], pl[fld(inner, 7)]);
    rj_key(rk_number); rj_qty(pv[fld(inner, 8)]);
    rj_key(rk_gasLimit); rj_qty(pv[fld(inner, 9)]);
    rj_key(rk_gasUsed); rj_qty(pv[fld(inner, 10)]);
    rj_key(rk_timestamp); rj_qty(pv[fld(inner, 11)]);
    rj_key(rk_extraData); rpc_span(fld(inner, 12));
    rj_key(rk_mixHash); rpc_span(fld(inner, 13));
    rj_key(rk_nonce); rpc_span(fld(inner, 14));
    let np = pl[inner];
    if np > 15 { rj_key(rk_baseFeePerGas); rj_qty(pv[fld(inner, 15)]); }
    if np > 16 { rj_key(rk_withdrawalsRoot); rpc_span(fld(inner, 16)); }
    if np > 17 { rj_key(rk_blobGasUsed); rj_qty(pv[fld(inner, 17)]); }
    if np > 18 { rj_key(rk_excessBlobGas); rj_qty(pv[fld(inner, 18)]); }
    if np > 19 { rj_key(rk_parentBeaconBlockRoot); rpc_span(fld(inner, 19)); }
    if np > 20 { rj_key(rk_requestsHash); rpc_span(fld(inner, 20)); }
    if np > 21 { rj_key(rk_blockAccessListHash); rpc_span(fld(inner, 21)); }
    if pl[hdr] > H_CTX && pp[fld(hdr, H_CTX)] == 1 {
        let c = fld(hdr, H_CTX);
        rj_key(rk_consensusContext);
        rj_obj();
        rj_key(rk_epoch); rj_num(pv[fld(c, 0)]);
        rj_key(rk_view); rj_num(pv[fld(c, 1)]);
        rj_key(rk_parentView); rj_num(pv[fld(c, 2)]);
        rj_key(rk_proposer); rpc_span(fld(c, 3));
        rj_end_obj();
    }
    if full == 3 {
        // eth_getHeaderBy*: the block's fields without size, uncles and body
        rj_key(rk_timestampMillis); rj_qty(pv[fld(inner, 11)] * 1000 + pv[fld(hdr, H_MILLIS)]);
        rj_end_obj();
        return 0;
    }
    if full == 2 {
        rj_end_obj();
        rj_key(rk_body);
        rj_obj();
        rj_key(rk_transactions);
        rj_arr();
        let n2 = load64(rpc_rec + 8);
        let k2 = 0;
        rpc_tx_mode = 1;
        while k2 < n2 fuel IMP_MAX_TX {
            let at = rj_n;
            rpc_tx_obj(k2);
            rpc_strip_block_fields(at);
            k2 = k2 + 1;
        }
        rpc_tx_mode = 0;
        rj_end_arr();
        rj_key(rk_ommers);
        rj_arr();
        rj_end_arr();
        rj_key(rk_withdrawals);
        rj_arr();
        rj_end_arr();
        rj_end_obj();
        rj_end_obj();
        return 0;
    }
    rj_key(rk_size); rj_qty(load64(rpc_rec + 16));
    rj_key(rk_timestampMillis); rj_qty(pv[fld(inner, 11)] * 1000 + pv[fld(hdr, H_MILLIS)]);
    rj_key(rk_uncles);
    rj_arr();
    let om = fld(rpc_root, B_OMMERS);
    let i = 0;
    while i < pl[om] fuel 65536 {
        enc_init();
        enc_field(pv[om] + i);
        keccak256(wb, wp, rs_tmp);
        rj_hex(rs_tmp, 32);
        i = i + 1;
    }
    rj_end_arr();
    rj_key(rk_transactions);
    rj_arr();
    let ntx = load64(rpc_rec + 8);
    let k = 0;
    while k < ntx fuel IMP_MAX_TX {
        if full == 1 {
            rpc_tx_obj(k);
        } else {
            rj_hex(rpc_txe(k) + 32, 32);
        }
        k = k + 1;
    }
    rj_end_arr();
    if pl[rpc_root] > B_WDS && pp[fld(rpc_root, B_WDS)] == 1 {
        let wl = fld(rpc_root, B_WDS);
        rj_key(rk_withdrawals);
        rj_arr();
        i = 0;
        while i < pl[wl] fuel 65536 {
            let wd = pv[wl] + i;
            rj_obj();
            rj_key(rk_index); rj_qty(pv[fld(wd, 0)]);
            rj_key(rk_validatorIndex); rj_qty(pv[fld(wd, 1)]);
            rj_key(rk_address); rpc_span(fld(wd, 2));
            rj_key(rk_amount); rj_qty(pv[fld(wd, 3)]);
            rj_end_obj();
            i = i + 1;
        }
        rj_end_arr();
    }
    rj_end_obj();
    return 0;
}

// Field positions per type: gas price (legacy, 0x1) or max fee, priority
// fee (99: none), to (99: the first call's), nonce.
@total fn rpc_f_price(ty: TxType) -> u64 {
    if ty == TxType.Legacy { return 1; }
    if ty == TxType.Eip2930 { return 2; }
    if ty == TxType.Tempo { return 2; }
    return 3;
}
@total fn rpc_f_prio(ty: TxType) -> u64 {
    if ty == TxType.Legacy || ty == TxType.Eip2930 { return 99; }
    if ty == TxType.Tempo { return 1; }
    return 2;
}
@total fn rpc_f_nonce(ty: TxType) -> u64 {
    if ty == TxType.Legacy { return 0; }
    if ty == TxType.Tempo { return 7; }
    return 1;
}

// A span as u64 (saturating past 8 bytes).
fn rpc_su64(f: u64) -> u64 {
    if pl[f] > 8 {
        return 18446744073709551615;
    }
    let v = 0;
    let i = 0;
    while i < pl[f] fuel 8 {
        v = (v << 8) | load8(po[f] + i);
        i = i + 1;
    }
    return v;
}

// Effective gas price of tx slot t at base fee bf (reth's
// effective_gas_price): the gas price, or min(max fee, bf + priority).
fn rpc_eff_price(t: u64, bf: u64) -> u64 {
    let ty = TxType(po[t]);
    let s = pv[t];
    let mf = rpc_su64(fld(s, rpc_f_price(ty)));
    let fp = rpc_f_prio(ty);
    if fp == 99 {
        return mf;
    }
    let pr = rpc_su64(fld(s, fp));
    if pr > 18446744073709551615 - bf {
        return mf;
    }
    if bf + pr < mf {
        return bf + pr;
    }
    return mf;
}

// "to" of tx slot t into out20: 1 when it has one, 0 for a create.
fn rpc_tx_to(t: u64, out20: u64) -> u64 {
    let ty = TxType(po[t]);
    let s = pv[t];
    let f = 99;
    if ty == TxType.Legacy { f = 3; }
    if ty == TxType.Eip2930 { f = 4; }
    if ty == TxType.Eip1559 || ty == TxType.Eip7702 { f = 5; }
    if ty == TxType.Eip7702 {
        mem_copy(out20, po[fld(s, 5)], 20);
        return 1;
    }
    if ty == TxType.Tempo {
        let calls = fld(s, 4);
        if pl[calls] == 0 {
            return 0;
        }
        f = fld(pv[calls], 0);
        if pp[f] == 0 {
            return 0;
        }
        mem_copy(out20, po[f], 20);
        return 1;
    }
    let tf = fld(s, f);
    if pp[tf] == 0 {
        return 0;
    }
    mem_copy(out20, po[tf], 20);
    return 1;
}

// One log (RLP [address, [topics], data] at p..lim) as JSON.
fn rpc_log_json(p: u64, lim: u64, k: u64, li: u64) -> u64 {
    rlp_list(p, lim);
    let le = rd_end;
    rlp_fixed(rd_off, le, 20);
    let a = rd_off;
    let te0 = rd_end;
    rlp_list(te0, le);
    let t = rd_off;
    let te = rd_end;
    rj_obj();
    rj_key(rk_address); rj_hex(a, 20);
    rj_key(rk_topics);
    rj_arr();
    while t < te fuel 1048576 {
        rlp_fixed(t, te, 32);
        rj_hex(rd_off, 32);
        t = rd_end;
    }
    rj_end_arr();
    rlp_str(te, le);
    rj_key(rk_data); rj_hex(rd_off, rd_len);
    rj_key(rk_blockHash); rj_hex(rpc_rec + 32, 32);
    rj_key(rk_blockNumber); rj_qty(load64(rpc_rec));
    rj_key(rk_blockTimestamp); rj_qty(rpc_ts());
    rj_key(rk_transactionHash); rj_hex(rpc_txe(k) + 32, 32);
    rj_key(rk_transactionIndex); rj_qty(k);
    rj_key(rk_logIndex); rj_qty(li);
    rj_key(rk_removed); rj_bool(rpc_log_removed);
    rj_end_obj();
    return 0;
}
var rpc_log_removed: u64;    // 1 while node/rpc_ws.tl sends a reorg's dropped logs

// Logs of tx k: the list span (rpc_lg, rpc_lg_end); its log count.
var rpc_lg: u64;
var rpc_lg_end: u64;
fn rpc_logs_of(k: u64) -> u64 {
    let e = rpc_txe(k);
    let p = rpc_rec + load64(e + 112);
    let n = load64(e + 120);
    rpc_lg = p;
    rpc_lg_end = p;
    if n == 0 || rlp_list(p, p + n) != 0 {
        return 0;
    }
    rpc_lg = rd_off;
    rpc_lg_end = rd_end;
    let q = rd_off;
    let c = 0;
    while q < rpc_lg_end fuel 1048576 {
        if rlp_list(q, rpc_lg_end) != 0 {
            return c;
        }
        q = rd_end;
        c = c + 1;
    }
    return c;
}

// The block-wide index of tx k's first log.
fn rpc_first_log(k: u64) -> u64 {
    let c = 0;
    let i = 0;
    while i < k fuel IMP_MAX_TX {
        c = c + rpc_logs_of(i);
        i = i + 1;
    }
    return c;
}

var rpc_to20b: [u8; 32];
fn rpc_receipt_json(k: u64, first_log: u64) -> u64 {
    let e = rpc_txe(k);
    let t = rpc_tx_slot(k);
    let bf = rpc_basefee();
    let ep = rpc_eff_price(t, bf);
    let gas = load64(e + 104);
    rj_obj();
    rj_key(rk_type); rj_qty(po[t]);
    rj_key(rk_status); rj_qty(load64(e + 88));
    rj_key(rk_cumulativeGasUsed); rj_qty(load64(e + 96));
    let nl = rpc_logs_of(k);
    rj_key(rk_logs);
    rj_arr();
    let q = rpc_lg;
    let qe = rpc_lg_end;
    let last = 0;
    let i = 0;
    while i < nl fuel 1048576 {
        rlp_list(q, qe);
        let next = rd_end;
        last = q;
        rpc_log_json(q, qe, k, first_log + i);
        q = next;
        i = i + 1;
    }
    rj_end_arr();
    // the receipt's own bloom
    i = 0;
    while i < 256 fuel 256 {
        store8(rs_bloom + i, 0);
        i = i + 1;
    }
    let lp = rpc_rec + load64(e + 112);
    let ln = load64(e + 120);
    if ln > 0 {
        imp_logs_bloom(rs_bloom, lp, lp + ln);
    }
    rj_key(rk_logsBloom); rj_hex(rs_bloom, 256);
    rj_key(rk_transactionHash); rj_hex(e + 32, 32);
    rj_key(rk_transactionIndex); rj_qty(k);
    rj_key(rk_blockHash); rj_hex(rpc_rec + 32, 32);
    rj_key(rk_blockNumber); rj_qty(load64(rpc_rec));
    rj_key(rk_gasUsed); rj_qty(gas);
    rj_key(rk_effectiveGasPrice); rj_qty(ep);
    rj_key(rk_from); rj_hex(e, 20);
    rj_key(rk_to);
    let has_to = rpc_tx_to(t, bufaddr(rpc_to20b));
    if has_to == 1 {
        rj_hex(bufaddr(rpc_to20b), 20);
    } else {
        rj_null();
    }
    rj_key(rk_contractAddress);
    if has_to == 0 {
        enc_init();
        let ls = enc_list_begin();
        enc_str(e, 20);
        enc_u64(pv[fld(pv[t], rpc_f_nonce(TxType(po[t])))]);
        enc_list_end(ls);
        keccak256(wb, wp, rs_tmp);
        rj_hex(rs_tmp + 12, 20);
    } else {
        rj_null();
    }
    if ep != 0 && gas != 0 && nl > 0 {
        rlp_list(last, qe);
        rlp_fixed(rd_off, rd_end, 20);
        rj_key(rk_feeToken); rj_hex(rd_off, 20);
    }
    rj_key(rk_feePayer); rj_hex(e + 64, 20);
    rj_end_obj();
    return 0;
}
// ---- methods ----------------------------------------------------------------
// Each writes one result value and returns 0, or sets the error and
// returns 1. rpc_pa/rpc_pl: the params' elements.
var rpc_pa: [u64; 64];
var rpc_pl: [u64; 64];
var rpc_np: u64;

fn rpc_bool_param(i: u64) -> u64 {
    if i >= rpc_np {
        return 0;
    }
    if rpc_pl[i] == 4 && load8(rpc_pa[i]) == 't' {
        return 1;
    }
    return 0;
}

// The block of param 0 by hash (by_hash) or by tag/number.
fn rpc_sel0(by_hash: u64) -> u64 {
    if by_hash == 1 {
        return rpc_sel_hashv(rpc_pa[0], rpc_pl[0]);
    }
    return rpc_sel_tag(rpc_pa[0], rpc_pl[0]);
}

fn m_block_by(by_hash: u64) -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    let s = rpc_sel0(by_hash);
    if rpc_bad == 1 {
        return rpc_inv();
    }
    if s == RS_NONE {
        return rj_null();
    }
    if rjc_block(s, rpc_bool_param(1)) == 1 {
        return 0;
    }
    rs_pool_mark();
    if rpc_open(s) == 0 {
        rs_pool_release();
        return rj_null();
    }
    rpc_block_json(rpc_bool_param(1));
    rs_pool_release();
    return 0;
}

fn m_count_by(by_hash: u64) -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    let s = rpc_sel0(by_hash);
    if rpc_bad == 1 {
        return rpc_inv();
    }
    if s == RS_NONE {
        return rj_null();
    }
    return rj_qty(load64(rs_rec(s) + 8));
}

fn m_uncles_by(by_hash: u64) -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    let s = rpc_sel0(by_hash);
    if rpc_bad == 1 {
        return rpc_inv();
    }
    if s == RS_NONE {
        return rj_null();
    }
    rs_pool_mark();
    if rpc_open(s) == 0 {
        rs_pool_release();
        return rj_null();
    }
    rj_qty(pl[fld(rpc_root, B_OMMERS)]);
    rs_pool_release();
    return 0;
}

// Writes the tx object of tx k of slot s.
fn rpc_tx_at(s: u64, k: u64) -> u64 {
    rs_pool_mark();
    if rpc_open(s) == 0 {
        rs_pool_release();
        return rj_null();
    }
    if k >= load64(rpc_rec + 8) {
        rs_pool_release();
        return rj_null();
    }
    rpc_tx_obj(k);
    rs_pool_release();
    return 0;
}

fn m_tx_by_hash() -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    if rq_hex(rpc_pa[0], rpc_pl[0], rs_tmp, 32) != 32 {
        return rpc_inv();
    }
    let s = rs_tx_by_hash(rs_tmp);
    if s == RS_NONE {
        if rpool_tx_by_hash(rs_tmp) == 1 {
            return 0;
        }
        return rj_null();
    }
    return rpc_tx_at(s, rs_found_idx);
}

fn m_tx_by_idx(by_hash: u64) -> u64 {
    if rpc_np < 2 {
        return rpc_inv();
    }
    let s = rpc_sel0(by_hash);
    if rpc_bad == 1 {
        return rpc_inv();
    }
    let k = rq_qty(rpc_pa[1], rpc_pl[1]);
    if rq_bad == 1 {
        return rpc_inv();
    }
    if s == RS_NONE {
        return rj_null();
    }
    return rpc_tx_at(s, k);
}

fn m_receipt() -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    if rq_hex(rpc_pa[0], rpc_pl[0], rs_tmp, 32) != 32 {
        return rpc_inv();
    }
    let s = rs_tx_by_hash(rs_tmp);
    if s == RS_NONE {
        return rj_null();
    }
    if (load64(rs_rec(s) + 24) & RS_F_RCPT) == 0 {
        return rj_null();
    }
    let k = rs_found_idx;
    if rjc_receipt(s, k) == 1 {
        return 0;
    }
    rs_pool_mark();
    if rpc_open(s) == 0 {
        rs_pool_release();
        return rj_null();
    }
    rpc_receipt_json(k, rpc_first_log(k));
    rs_pool_release();
    return 0;
}

fn m_block_receipts() -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    let s = 0;
    if rpc_pl[0] == 68 && load8(rpc_pa[0] + 1) == '0' {
        // a bare block hash
        s = rpc_sel_hashv(rpc_pa[0], rpc_pl[0]);
    } else {
        s = rpc_sel_tag(rpc_pa[0], rpc_pl[0]);
    }
    if rpc_bad == 1 {
        return rpc_inv();
    }
    if s == RS_NONE {
        return rj_null();
    }
    if (load64(rs_rec(s) + 24) & RS_F_RCPT) == 0 {
        return rj_null();
    }
    if rjc_receipts(s) == 1 {
        return 0;
    }
    rs_pool_mark();
    if rpc_open(s) == 0 {
        rs_pool_release();
        return rj_null();
    }
    rj_arr();
    let ntx = load64(rpc_rec + 8);
    let li = 0;
    let k = 0;
    while k < ntx fuel IMP_MAX_TX {
        rpc_receipt_json(k, li);
        li = li + rpc_logs_of(k);
        k = k + 1;
    }
    rj_end_arr();
    rs_pool_release();
    return 0;
}

// eth_getLogs filter: addresses and topic sets.
const RPC_FA = 64;
var rpc_fa: u64;             // RPC_FA x 20
var rpc_fa_n: u64;
var rpc_ft: u64;             // 4 x 16 x 32
var rpc_ft_n: [u64; 4];      // 0: any
var rpc_ft_k: u64;           // topic positions given

// Reads a topics filter entry (null, a hash, or a list of hashes) into
// position j; 1 when malformed.
fn rpc_topic_pos(j: u64, a: u64, n: u64) -> u64 {
    rpc_ft_n[j] = 0;
    if n == 4 && load8(a) == 'n' {
        return 0;
    }
    if load8(a) == '[' {
        let c = rq_elems(a, a + n);
        if c == 4294967295 || c > 16 {
            return 1;
        }
        return rpc_topic_list(j, c);
    }
    if rq_hex(a, n, rpc_ft + (j * 16) * 32, 32) != 32 {
        return 1;
    }
    rpc_ft_n[j] = 1;
    return 0;
}

fn rpc_topic_list(j: u64, c: u64) -> u64 {
    let i = 0;
    let m = 0;
    while i < c fuel 16 {
        let a = rq_eo[i];
        let n = rq_en[i];
        if n == 4 && load8(a) == 'n' {
            // a null inside the list matches anything
            rpc_ft_n[j] = 0;
            return 0;
        }
        if rq_hex(a, n, rpc_ft + (j * 16 + m) * 32, 32) != 32 {
            return 1;
        }
        m = m + 1;
        i = i + 1;
    }
    rpc_ft_n[j] = m;
    return 0;
}

var rpc_tp_o: [u64; 4];
var rpc_tp_n: [u64; 4];
@once fn rpc_filter(o: u64, oe: u64) -> u64 {
    if rpc_fa == 0 {
        rpc_fa = arena_alloc(RPC_FA * 20);
        rpc_ft = arena_alloc(4 * 16 * 32);
    }
    rpc_fa_n = 0;
    rpc_ft_k = 0;
    if rq_get(o, oe, rk_address) == 1 {
        let a = rq_vo;
        let n = rq_vn;
        if load8(a) == '[' {
            let c = rq_elems(a, a + n);
            if c == 4294967295 || c > RPC_FA {
                return 1;
            }
            let i = 0;
            while i < c fuel RPC_FA {
                if rq_hex(rq_eo[i], rq_en[i], rpc_fa + i * 20, 20) != 20 {
                    return 1;
                }
                i = i + 1;
            }
            rpc_fa_n = c;
        } else if n == 4 && load8(a) == 'n' {
            rpc_fa_n = 0;
        } else {
            if rq_hex(a, n, rpc_fa, 20) != 20 {
                return 1;
            }
            rpc_fa_n = 1;
        }
    }
    if rq_get(o, oe, rk_topics) == 1 {
        let a2 = rq_vo;
        let n2 = rq_vn;
        if n2 == 4 && load8(a2) == 'n' {
            return 0;
        }
        let c2 = rq_elems(a2, a2 + n2);
        if c2 == 4294967295 || c2 > 4 {
            return 1;
        }
        let j = 0;
        while j < c2 fuel 4 {
            rpc_tp_o[j] = rq_eo[j];
            rpc_tp_n[j] = rq_en[j];
            j = j + 1;
        }
        j = 0;
        while j < c2 fuel 4 {
            if rpc_topic_pos(j, rpc_tp_o[j], rpc_tp_n[j]) != 0 {
                return 1;
            }
            j = j + 1;
        }
        rpc_ft_k = c2;
    }
    return 0;
}

// Whether the log at p..lim passes the filter.
fn rpc_log_match(p: u64, lim: u64) -> u64 {
    rlp_list(p, lim);
    let le = rd_end;
    rlp_fixed(rd_off, le, 20);
    let a = rd_off;
    let te0 = rd_end;
    if rpc_fa_n > 0 {
        let hit = 0;
        let i = 0;
        while i < rpc_fa_n fuel RPC_FA {
            if mem_eq(rpc_fa + i * 20, a, 20) == 1 {
                hit = 1;
                break;
            }
            i = i + 1;
        }
        if hit == 0 {
            return 0;
        }
    }
    rlp_list(te0, le);
    let t = rd_off;
    let te = rd_end;
    let j = 0;
    while j < rpc_ft_k fuel 4 {
        if rpc_ft_n[j] > 0 {
            if t >= te {
                return 0;
            }
            rlp_fixed(t, te, 32);
            let tv = rd_off;
            let hit2 = 0;
            let m = 0;
            while m < rpc_ft_n[j] fuel 16 {
                if mem_eq(rpc_ft + (j * 16 + m) * 32, tv, 32) == 1 {
                    hit2 = 1;
                    break;
                }
                m = m + 1;
            }
            if hit2 == 0 {
                return 0;
            }
        }
        if t < te {
            rlp_fixed(t, te, 32);
            t = rd_end;
        }
        j = j + 1;
    }
    return 1;
}

// The logs of slot s that pass the filter.
fn rpc_logs_block(s: u64) -> u64 {
    if (load64(rs_rec(s) + 24) & RS_F_RCPT) == 0 {
        return 0;
    }
    rs_pool_mark();
    if rpc_open(s) == 0 {
        rs_pool_release();
        return 0;
    }
    let ntx = load64(rpc_rec + 8);
    let li = 0;
    let k = 0;
    while k < ntx fuel IMP_MAX_TX {
        let nl = rpc_logs_of(k);
        let q = rpc_lg;
        let qe = rpc_lg_end;
        let i = 0;
        while i < nl fuel 1048576 {
            rlp_list(q, qe);
            let next = rd_end;
            if rpc_log_match(q, qe) == 1 {
                rpc_log_json(q, qe, k, li + i);
            }
            q = next;
            i = i + 1;
        }
        li = li + nl;
        k = k + 1;
    }
    rs_pool_release();
    return 0;
}

var rm_badrange: [u8; 32] = "invalid block range params";
const RPC_MAX_RANGE = 100000;
fn m_logs() -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    if load8(rpc_pa[0]) != '{' {
        return rpc_inv();
    }
    let o = rpc_pa[0];
    let oe = o + rpc_pl[0];
    if rpc_filter(o, oe) != 0 {
        return rpc_inv();
    }
    rjc_logs_begin();
    if rq_get(o, oe, rk_blockHash) == 1 {
        let s = rpc_sel_hashv(rq_vo, rq_vn);
        if rpc_bad == 1 {
            return rpc_inv();
        }
        if s == RS_NONE {
            return rpc_fail(1, 32000, rm_unknown_block);
        }
        rj_arr();
        if rjc_logs(s) == 0 {
            rpc_logs_block(s);
        }
        rj_end_arr();
        return 0;
    }
    if rs_have == 0 {
        rj_arr();
        rj_end_arr();
        return 0;
    }
    let from = rs_head;
    let to = rs_head;
    if rq_get(o, oe, rk_fromBlock) == 1 {
        rpc_sel_tag(rq_vo, rq_vn);
        if rpc_bad == 1 {
            return rpc_inv();
        }
        from = rpc_sel_num;
    }
    if rq_get(o, oe, rk_toBlock) == 1 {
        rpc_sel_tag(rq_vo, rq_vn);
        if rpc_bad == 1 {
            return rpc_inv();
        }
        to = rpc_sel_num;
    }
    if from > to {
        return rpc_fail(1, 32602, rm_badrange);
    }
    if to > rs_head {
        to = rs_head;
    }
    if from > rs_head {
        rj_arr();
        rj_end_arr();
        return 0;
    }
    if to - from > RPC_MAX_RANGE {
        return rpc_fail(1, 32602, rm_badrange);
    }
    rj_arr();
    let b = from;
    while b <= to fuel 100001 {
        let s = rs_slot(b);
        if s != RS_NONE {
            if rjc_logs(s) == 0 {
                rpc_logs_block(s);
            }
        }
        b = b + 1;
    }
    rj_end_arr();
    return 0;
}

// tempo's NATIVE_BALANCE_PLACEHOLDER (4242...42, 76 digits) as a word.
var rpc_native_dec: [u8; 80] = "4242424242424242424242424242424242424242424242424242424242424242424242424242";
var rpc_nat_w: [u8; 32];
var rpc_nat_ok: u64;
fn rpc_native_word() -> u64 {
    if rpc_nat_ok == 1 {
        return 0;
    }
    let i = 0;
    while i < 32 fuel 32 {
        rpc_nat_w[i] = 0;
        i = i + 1;
    }
    let k = 0;
    while rpc_native_dec[k] != 0 fuel 80 {
        let carry = rpc_native_dec[k] - '0';
        let j = 31;
        while 1 fuel 33 {
            let v = rpc_nat_w[j] * 10 + carry;
            rpc_nat_w[j] = v & 255;
            carry = v >> 8;
            if j == 0 {
                break;
            }
            j = j - 1;
        }
        k = k + 1;
    }
    rpc_nat_ok = 1;
    return 0;
}

fn m_balance() -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    if rq_hex(rpc_pa[0], rpc_pl[0], rs_tmp, 20) != 20 {
        return rpc_inv();
    }
    if rpc_np >= 2 {
        rpc_sel_tag(rpc_pa[1], rpc_pl[1]);
        if rpc_bad == 1 {
            return rpc_inv();
        }
    }
    rpc_native_word();
    return rj_qty_be(rpc_nat_w, 32);
}

// The state block argument (param i, default latest) must be the head.
fn rpc_head_state(i: u64) -> u64 {
    if rs_have == 0 {
        return rpc_fail(1, 32000, rm_nostate);
    }
    if i < rpc_np {
        let s = rpc_sel_id(rpc_pa[i], rpc_pl[i]);
        if rpc_bad == 1 {
            return rpc_inv();
        }
        if s == RS_NONE && (rpc_sel_hash == 1 || rpc_sel_num > rs_head) {
            return rh_nf();
        }
        if rpc_sel_num != rs_head {
            return rh_goto(s, rpc_sel_num);
        }
    }
    return 0;
}

// A block id (reth's BlockId): a tag, number or {"blockHash"|"blockNumber"}
// as rpc_sel_tag reads it, or a bare 32-byte hash.
fn rpc_sel_id(a: u64, n: u64) -> u64 {
    if n == 68 && load8(a) == '"' && load8(a + 1) == '0' && (load8(a + 2) == 'x' || load8(a + 2) == 'X') {
        rpc_sel_hash = 1;
        rpc_sel_pend = 0;
        let s = rpc_sel_hashv(a, n);
        if s != RS_NONE {
            rpc_sel_num = load64(rs_rec(s));
        }
        return s;
    }
    return rpc_sel_tag(a, n);
}

// reth's -32001 "block not found: <number>" / "block not found: hash <hash>"
// for the block rpc_sel_id did not find.
fn rh_nf() -> u64 {
    pf_buf_init();
    let m = pf_cat(0, rm_pf_nf);
    if rpc_sel_hash == 1 {
        m = pf_cat(m, rm_pf_hash);
        m = pf_cat_hex(m, rs_tmp, 32);
    } else {
        m = pf_cat_qty(m, rpc_sel_num);
    }
    return rpc_fail_buf(1, 32001, pf_msg, m);
}

// Historical state. A state read or call at an older block within
// PF_WINDOW of the head (eth_getBalance, eth_getCode, eth_getStorageAt,
// eth_getTransactionCount, eth_call, eth_estimateGas, eth_createAccessList,
// trace_call, trace_callMany, debug_traceCall) runs on the state positioned
// at that block, as eth_getProof does (node/rpc_proof.tl's seam: pf_goto
// writes the history ring's before values back and checks the header's
// root; the witness build answers unavailable), with that block's env in
// imp_env (so the call's simulated block is the one after it, with its
// number, timestamp, base fee and fork). rpc_one goes back to the head after
// each request (rh_home). Anything the history does not reach answers
// "historical state unavailable", as before.
var rh_on: u64;
var rh_env: [u8; 256];          // the head's env, put back by rh_home
var rh_hf: u64;
var rpc_n_hist: u64;            // requests answered at an older block (stats)

// Positions the state at block b (slot s): 0 done, else 1 with the error set.
fn rh_goto(s: u64, b: u64) -> u64 {
    if b == rs_head {
        return 0;
    }
    if rh_on == 1 || s == RS_NONE || b > rs_head || rs_head - b > PF_WINDOW {
        return rpc_fail(1, 32000, rm_hist);
    }
    let save = pn;
    if rpc_open(s) == 0 {
        pn = save;
        return rpc_fail(1, 32000, rm_hist);
    }
    let hdr = fld(rpc_root, 0);
    let sr = fld(imp_inner(hdr), 3);
    if pl[sr] != 32 || pf_ready() != 0 || pf_goto(b, po[sr]) != 0 {
        pn = save;
        return rpc_fail(1, 32000, rm_hist);
    }
    mem_copy(bufaddr(rh_env), imp_env, BE_SIZE);
    rh_hf = if_state_hf;
    imp_block_env(hdr);
    pn = save;
    rh_on = 1;
    rpc_n_hist = rpc_n_hist + 1;
    return 0;
}

fn rh_home() -> u64 {
    if rh_on == 1 {
        mem_copy(imp_env, bufaddr(rh_env), BE_SIZE);
        if_state_hf = rh_hf;
        rh_on = 0;
    }
    return pf_home();
}

var rpc_a20: [u8; 32];
var rpc_w1: [u8; 32];
var rpc_w2: [u8; 32];
fn rpc_addr0() -> u64 {
    if rpc_np < 1 {
        return 1;
    }
    if rq_hex(rpc_pa[0], rpc_pl[0], bufaddr(rpc_a20), 20) != 20 {
        return 1;
    }
    return 0;
}

fn m_code() -> u64 {
    if rpc_addr0() != 0 {
        return rpc_inv();
    }
    if rpc_head_state(1) != 0 {
        return 1;
    }
    if rpc_acct_known(bufaddr(rpc_a20)) == 0 {
        return rpc_fail(1, 32000, rm_nostate);
    }
    if state_account(bufaddr(rpc_a20), bufaddr(rpc_w1), bufaddr(rpc_w2)) != IF_OK {
        return rpc_fail(1, 32000, rm_nostate);
    }
    if state_code(bufaddr(rpc_w2)) != IF_OK {
        return rpc_fail(1, 32000, rm_nostate);
    }
    return rj_hex(if_code, if_code_len);
}

fn m_storage() -> u64 {
    if rpc_addr0() != 0 || rpc_np < 2 {
        return rpc_inv();
    }
    if rq_word(rpc_pa[1], rpc_pl[1], bufaddr(rpc_w1)) != 0 {
        return rpc_inv();
    }
    if rpc_head_state(2) != 0 {
        return 1;
    }
    if rpc_slot_known(bufaddr(rpc_a20), bufaddr(rpc_w1)) == 0 {
        return rpc_fail(1, 32000, rm_nostate);
    }
    if state_sload(bufaddr(rpc_a20), bufaddr(rpc_w1), bufaddr(rpc_w2)) != IF_OK {
        return rpc_fail(1, 32000, rm_nostate);
    }
    return rj_hex(bufaddr(rpc_w2), 32);
}

fn m_tx_count() -> u64 {
    if rpc_addr0() != 0 {
        return rpc_inv();
    }
    if rpc_head_state(1) != 0 {
        return 1;
    }
    if rpc_acct_known(bufaddr(rpc_a20)) == 0 {
        return rpc_fail(1, 32000, rm_nostate);
    }
    if state_account(bufaddr(rpc_a20), bufaddr(rpc_w1), bufaddr(rpc_w2)) != IF_OK {
        return rpc_fail(1, 32000, rm_nostate);
    }
    if rpc_np >= 2 && rq_is_str(rpc_pa[1], rpc_pl[1], rt_pending) == 1 {
        return rj_qty(rpool_pending_nonce(bufaddr(rpc_a20), if_nonce));
    }
    return rj_qty(if_nonce);
}

fn m_call(est: u64) -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    if load8(rpc_pa[0]) != '{' {
        return rpc_inv();
    }
    // state and block overrides (node/rpc_override.tl)
    if rpc_np > 2 && ro_parse_state(rpc_pa[2], rpc_pl[2], rpc_pa[2]) != 0 {
        return 1;
    }
    if rpc_np > 3 && ro_parse_block(rpc_pa[3], rpc_pl[3], rpc_pa[3]) != 0 {
        return 1;
    }
    if rpc_head_state(1) != 0 {
        return 1;
    }
    if est == 1 {
        return rpc_eth_estimate(rpc_pa[0], rpc_pa[0] + rpc_pl[0]);
    }
    return rpc_eth_call(rpc_pa[0], rpc_pa[0] + rpc_pl[0]);
}

fn m_sha3() -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    let n = rq_hex(rpc_pa[0], rpc_pl[0], rpc_edata, 65536);
    if n == 4294967295 {
        return rpc_inv();
    }
    keccak256(rpc_edata, n, rs_tmp);
    return rj_hex(rs_tmp, 32);
}

var rpc_dec: [u8; 24];
fn m_net_version() -> u64 {
    let v = imp_chain;
    let k = 0;
    if v == 0 {
        rpc_dec[0] = '0';
        k = 1;
    }
    while v > 0 fuel 24 {
        rpc_dec[k] = '0' + v % 10;
        v = v / 10;
        k = k + 1;
    }
    let i = 0;
    while i < k / 2 fuel 12 {
        let c = rpc_dec[i];
        rpc_dec[i] = rpc_dec[k - 1 - i];
        rpc_dec[k - 1 - i] = c;
        i = i + 1;
    }
    return rj_str(bufaddr(rpc_dec), k);
}

fn m_raw_block(header_only: u64) -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    let s = rpc_sel_tag(rpc_pa[0], rpc_pl[0]);
    if rpc_bad == 1 {
        return rpc_inv();
    }
    if s == RS_NONE {
        if rpc_sel_pend == 1 {
            return rpc_fail(1, 32001, rm_blocknf);
        }
        return rj_null();
    }
    let rec = rs_rec(s);
    if header_only == 0 {
        return rj_hex(rs_raw(rec), load64(rec + 16));
    }
    rs_pool_mark();
    if rpc_open(s) == 0 {
        rs_pool_release();
        return rj_null();
    }
    enc_init();
    enc_field(fld(rpc_root, 0));
    rj_hex(wb, wp);
    rs_pool_release();
    return 0;
}

fn m_raw_tx() -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    if rq_hex(rpc_pa[0], rpc_pl[0], rs_tmp, 32) != 32 {
        return rpc_inv();
    }
    let s = rs_tx_by_hash(rs_tmp);
    if s == RS_NONE {
        return rj_null();
    }
    let k = rs_found_idx;
    rs_pool_mark();
    if rpc_open(s) == 0 {
        rs_pool_release();
        return rj_null();
    }
    enc_init();
    enc_tx_2718(rpc_tx_slot(k));
    rj_hex(wb, wp);
    rs_pool_release();
    return 0;
}

// ---- tempo_forkSchedule -------------------------------------------------------
// crates/node/src/rpc/fork_schedule.rs: every scheduled Tempo fork (node
// ordinal 1 = T0 .. 19 = T15, import.tl imp_hf_ts) with its activation
// time, whether the head's timestamp reached it, and, once active, its
// EIP-2124 fork id: CRC32 of the genesis hash then each distinct activation
// time after genesis up to it, as big-endian u64s. The genesis hash is
// block 0's when the store holds it, else presto's or moderato's.
var rf_names: [u8; 80] = "T0 T1 T1A T1B T1C T2 T3 T4 T5 T6 T7 T8 T9 T10 T11 T12 T13 T14 T15 ";
var rn_forkSchedule: [u8; 24] = "tempo_forkSchedule";
var rk_schedule: [u8; 16] = "schedule";
var rk_name: [u8; 8] = "name";
var rk_activationTime: [u8; 16] = "activationTime";
var rk_active: [u8; 8] = "active";
var rk_forkId: [u8; 8] = "forkId";
var rm_nogenesis: [u8; 32] = "genesis hash unknown";
var rf_gh: [u8; 32];
var rf_b8: [u8; 8];
var rf_crc: u64;

@total @span(a, n) @pre(n <= 64) fn rf_crc_bytes(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 64 {
        rf_crc = rf_crc ^ load8(a + i);
        let k = 0;
        while k < 8 fuel 8 {
            if (rf_crc & 1) == 1 {
                rf_crc = (rf_crc >> 1) ^ 0xedb88320;
            } else {
                rf_crc = rf_crc >> 1;
            }
            k = k + 1;
        }
        i = i + 1;
    }
    return 0;
}

// Fork id after the activations up to ts (genesis timestamp 0).
fn rf_fork_id(ts: u64) -> u64 {
    rf_crc = 0xffffffff;
    rf_crc_bytes(bufaddr(rf_gh), 32);
    let last = 0;
    let done = 0;
    // distinct activation times in increasing order
    let nd = 0;
    while nd < 32 && done == 0 fuel 32 {
        nd = nd + 1;
        let next = HF_NEVER;
        let f = 1;
        while f < HF_N fuel HF_N {
            let t = imp_hf_ts[f];
            if t != HF_NEVER && t > last && t <= ts && t < next {
                next = t;
            }
            f = f + 1;
        }
        if next == HF_NEVER {
            done = 1;
        } else {
            let i = 0;
            while i < 8 fuel 8 {
                rf_b8[i] = (next >> (56 - 8 * i)) & 255;
                i = i + 1;
            }
            rf_crc_bytes(bufaddr(rf_b8), 8);
            last = next;
        }
    }
    return rf_crc ^ 0xffffffff;
}

// The word w of rf_names (from 0) as a string value.
fn rf_name(w: u64) -> u64 {
    let i = 0;
    let k = 0;
    while k < w fuel 80 {
        while rf_names[i] != ' ' fuel 8 {
            i = i + 1;
        }
        i = i + 1;
        k = k + 1;
    }
    let j = i;
    while rf_names[j] != ' ' fuel 8 {
        j = j + 1;
    }
    return rj_str(bufaddr(rf_names) + i, j - i);
}

fn m_fork_schedule() -> u64 {
    let s0 = rs_slot(0);
    if s0 != RS_NONE {
        mem_copy(bufaddr(rf_gh), rs_rec(s0) + 32, 32);
    } else if imp_chain == 4217 || imp_chain == 42431 {
        let i = 0;
        while i < 32 fuel 32 {
            let b = hex_val(imp_gh_presto[2 * i]) * 16 + hex_val(imp_gh_presto[2 * i + 1]);
            if imp_chain == 42431 {
                b = hex_val(imp_gh_moderato[2 * i]) * 16 + hex_val(imp_gh_moderato[2 * i + 1]);
            }
            rf_gh[i] = b;
            i = i + 1;
        }
    } else {
        return rpc_fail(1, 32000, rm_nogenesis);
    }
    if rs_have == 0 {
        return rpc_fail(1, 32000, rm_nostate);
    }
    rs_pool_mark();
    if rpc_open(rs_slot(rs_head)) == 0 {
        rs_pool_release();
        return rpc_fail(1, 32000, rm_nostate);
    }
    let hts = rpc_ts();
    rs_pool_release();
    rj_obj();
    rj_key(rk_schedule);
    rj_arr();
    let act = 0;
    let f = 1;
    while f < HF_N fuel HF_N {
        let t = imp_hf_ts[f];
        if t != HF_NEVER {
            rj_obj();
            rj_key(rk_name); rf_name(f - 1);
            rj_key(rk_activationTime); rj_num(t);
            rj_key(rk_active); rj_bool(t <= hts);
            if t <= hts {
                act = f;
                let id = rf_fork_id(t);
                let i = 0;
                while i < 4 fuel 4 {
                    rf_b8[i] = (id >> (24 - 8 * i)) & 255;
                    i = i + 1;
                }
                rj_key(rk_forkId); rj_hex(bufaddr(rf_b8), 4);
            }
            rj_end_obj();
        }
        f = f + 1;
    }
    rj_end_arr();
    rj_key(rk_active);
    if act == 0 {
        rj_null();
    } else {
        rf_name(act - 1);
    }
    rj_end_obj();
    return 0;
}

// ---- consensus_getFinalization / consensus_getLatest --------------------------
// crates/node/src/rpc/consensus: a block's finalization certificate (the
// follower's Z line for it) with the epoch and view its proposal names
// (commonware varints at its start, then the parent view and the digest),
// the digest, the certificate as bare hex and the block (rpc_block_json
// form 2). "latest" is the highest stored block with a certificate; a block
// finalized only through a descendant has none, as on the Rust node (error
// 503, data "certificate").
var rn_getFinalization: [u8; 32] = "consensus_getFinalization";
var rn_getLatest: [u8; 24] = "consensus_getLatest";
var rm_nocert: [u8; 96] = "the consensus subservice was not available, but the request can be retried later";
var rm_certw: [u8; 16] = "certificate";
var rf_p: u64;

fn rf_varint(lim: u64) -> u64 {
    let v = 0;
    let sh = 0;
    while rf_p < lim fuel 10 {
        let b = load8(rf_p);
        rf_p = rf_p + 1;
        v = v | ((b & 127) << sh);
        if (b & 128) == 0 {
            return v;
        }
        sh = sh + 7;
        if sh > 63 {
            return v;
        }
    }
    return v;
}

fn rpc_no_cert() -> u64 {
    rpc_fail(0, 503, rm_nocert);
    let n = 0;
    while rm_certw[n] != 0 fuel 16 {
        n = n + 1;
    }
    rpc_set_data(bufaddr(rm_certw), n);
    rpc_edata_str = 1;
    return 1;
}

// The certified block object of slot s (it has a certificate).
fn rpc_certified(s: u64) -> u64 {
    let rec = rs_rec(s);
    let c = rec + load64(rec + 64);
    let cl = load64(rec + 72);
    rf_p = c;
    let ep = rf_varint(c + cl);
    let vw = rf_varint(c + cl);
    rf_varint(c + cl);
    rj_obj();
    rj_key(rk_epoch); rj_num(ep);
    rj_key(rk_view); rj_num(vw);
    rj_key(rk_digest);
    if rf_p + 32 <= c + cl {
        rj_hex(rf_p, 32);
    } else {
        rj_hex(rec + 32, 32);
    }
    rj_key(rk_certificate);
    rj_pre();
    rj_b('"');
    let i = 0;
    while i < cl fuel 1048576 {
        rj_nib(load8(c + i) >> 4);
        rj_nib(load8(c + i) & 15);
        i = i + 1;
    }
    rj_b('"');
    rj_key(rk_block);
    rs_pool_mark();
    if rpc_open(s) == 1 {
        rpc_block_json(2);
    } else {
        rj_null();
    }
    rs_pool_release();
    rj_end_obj();
    return 0;
}

// The highest stored block with a certificate (within RS_SLOTS of the head).
fn rpc_latest_cert() -> u64 {
    if rs_have == 0 {
        return RS_NONE;
    }
    let b = rs_head;
    let k = 0;
    while k < RS_SLOTS fuel RS_SLOTS {
        let s = rs_slot(b);
        if s != RS_NONE && load64(rs_rec(s) + 72) > 0 {
            return s;
        }
        if b == 0 {
            return RS_NONE;
        }
        b = b - 1;
        k = k + 1;
    }
    return RS_NONE;
}

fn m_get_finalization() -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    let a = rpc_pa[0];
    let n = rpc_pl[0];
    let s = RS_NONE;
    if rq_is_str(a, n, rt_latest) == 1 {
        s = rpc_latest_cert();
    } else if load8(a) == '{' && rq_get(a, a + n, rk_height) == 1 {
        let v = 0;
        let i = 0;
        while i < rq_vn fuel 24 {
            let ch = load8(rq_vo + i);
            if ch < '0' || ch > '9' {
                return rpc_inv();
            }
            v = v * 10 + ch - '0';
            i = i + 1;
        }
        s = rs_slot(v);
    } else {
        return rpc_inv();
    }
    if s == RS_NONE || load64(rs_rec(s) + 72) == 0 {
        return rpc_no_cert();
    }
    return rpc_certified(s);
}

fn m_get_latest() -> u64 {
    let s = rpc_latest_cert();
    rj_obj();
    rj_key(rk_finalized);
    if s == RS_NONE {
        rj_null();
    } else {
        rpc_certified(s);
    }
    rj_key(rk_notarized); rj_null();
    rj_end_obj();
    return 0;
}

// Tempo's own methods (rpc_extra: 1 when it handled m, rpc_extra_ret its
// status).
var rpc_extra_ret: u64;
@roots(report) fn rpc_extra(m: u64, mn: u64) -> u64 {
    if rq_eq(m, mn, rn_forkSchedule) == 1 {
        rpc_extra_ret = m_fork_schedule();
        return 1;
    }
    if rq_eq(m, mn, rn_getFinalization) == 1 {
        rpc_extra_ret = m_get_finalization();
        return 1;
    }
    if rq_eq(m, mn, rn_getLatest) == 1 {
        rpc_extra_ret = m_get_latest();
        return 1;
    }
    return rpc_more(m, mn);
}

// ---- dispatch -----------------------------------------------------------------
@roots(report) fn rpc_dispatch(m: u64, mn: u64) -> u64 {
    // a validator's front worker (node/rpc_workers.tl rfr_dispatch)
    if rfr_ph != 0 { return rfr_dispatch(m, mn); }
    if rq_eq(m, mn, rn_chainId) == 1 { return rj_qty(imp_chain); }
    if rq_eq(m, mn, rn_blockNumber) == 1 {
        if rs_have == 0 { return rj_qty(0); }
        return rj_qty(rs_head);
    }
    if rq_eq(m, mn, rn_getBlockByNumber) == 1 { return m_block_by(0); }
    if rq_eq(m, mn, rn_getBlockByHash) == 1 { return m_block_by(1); }
    if rq_eq(m, mn, rn_txCountByNumber) == 1 { return m_count_by(0); }
    if rq_eq(m, mn, rn_txCountByHash) == 1 { return m_count_by(1); }
    if rq_eq(m, mn, rn_unclesByNumber) == 1 { return m_uncles_by(0); }
    if rq_eq(m, mn, rn_unclesByHash) == 1 { return m_uncles_by(1); }
    if rq_eq(m, mn, rn_getTxByHash) == 1 { return m_tx_by_hash(); }
    if rq_eq(m, mn, rn_getTxByNumIdx) == 1 { return m_tx_by_idx(0); }
    if rq_eq(m, mn, rn_getTxByHashIdx) == 1 { return m_tx_by_idx(1); }
    if rq_eq(m, mn, rn_getReceipt) == 1 { return m_receipt(); }
    if rq_eq(m, mn, rn_getBlockReceipts) == 1 { return m_block_receipts(); }
    if rq_eq(m, mn, rn_getLogs) == 1 { return m_logs(); }
    if rq_eq(m, mn, rn_getBalance) == 1 { return m_balance(); }
    if rq_eq(m, mn, rn_getCode) == 1 { return m_code(); }
    if rq_eq(m, mn, rn_getStorageAt) == 1 { return m_storage(); }
    if rq_eq(m, mn, rn_getTxCount) == 1 { return m_tx_count(); }
    if rq_eq(m, mn, rn_call) == 1 { return m_call(0); }
    if rq_eq(m, mn, rn_estimateGas) == 1 { return m_call(1); }
    if rq_eq(m, mn, rn_getProof) == 1 { return m_get_proof(); }
    if rq_eq(m, mn, rn_createAccessList) == 1 { return m_create_access_list(); }
    if rq_eq(m, mn, rn_netVersion) == 1 { return m_net_version(); }
    if rq_eq(m, mn, rn_syncing) == 1 { return rj_bool(0); }
    if rq_eq(m, mn, rn_sha3) == 1 { return m_sha3(); }
    if rq_eq(m, mn, rn_rawBlock) == 1 { return m_raw_block(0); }
    if rq_eq(m, mn, rn_rawHeader) == 1 { return m_raw_block(1); }
    if rq_eq(m, mn, rn_rawTx) == 1 { return m_raw_tx(); }
    if rpc_filters(m, mn) == 1 { return rpc_extra_ret; }
    if rpc_pool(m, mn) == 1 { return rpc_extra_ret; }
    if rpc_ws_methods(m, mn) == 1 { return rpc_extra_ret; }
    if rpc_gas_dispatch(m, mn) == 1 { return rpc_gas_ret; }
    if rpc_extra(m, mn) == 1 { return rpc_extra_ret; }
    if rpc_trace_dispatch(m, mn) == 1 { return rpc_extra_ret; }   // node/rpc_trace.tl
    return rpc_fail(1, 32601, rm_nometh);
}

// One request object at a..ae, appended to the response.
var rpc_null_id: [u8; 8] = "null";
fn rpc_one(a: u64, ae: u64) -> u64 {
    rpc_n_req = rpc_n_req + 1;
    let ido = bufaddr(rpc_null_id);
    let idn = 4;
    let p = rq_ws(a, ae);
    let ok = 0;
    if p < ae && load8(p) == '{' {
        ok = 1;
        if rq_get(a, ae, rk_id) == 1 {
            ido = rq_vo;
            idn = rq_vn;
        }
    }
    rj_obj();
    rj_key(rk_jsonrpc); rj_strz(rk_v20);
    rj_key(rk_id); rj_json(ido, idn);
    let mark = rj_n;
    rpc_eneg = 0;
    rpc_ecode = 0;
    rpc_edata_on = 0;
    let r = 1;
    if ok == 0 {
        rpc_fail(1, 32600, rm_invreq);
    } else if rq_get(a, ae, rk_method) == 0 {
        rpc_fail(1, 32600, rm_invreq);
    } else if load8(rq_vo) != '"' {
        rpc_fail(1, 32600, rm_invreq);
    } else {
        let mo = rq_vo + 1;
        let mn = rq_vn - 2;
        rpc_np = 0;
        let pok = 1;
        let mpp = 0;
        let mpn = 0;
        if rq_get(a, ae, rk_params) == 1 {
            mpp = rq_vo;
            mpn = rq_vn;
            // serde error columns count from the byte after the params' '['
            rpc_req_base = rq_vo + 1;
            if load8(rq_vo) == '[' {
                let c = rq_elems(rq_vo, rq_vo + rq_vn);
                if c == 4294967295 || c > 64 {
                    pok = 0;
                } else {
                    let i = 0;
                    while i < c fuel 64 {
                        rpc_pa[i] = rq_eo[i];
                        rpc_pl[i] = rq_en[i];
                        i = i + 1;
                    }
                    rpc_np = c;
                }
            } else if rq_vn != 4 || load8(rq_vo) != 'n' {
                pok = 0;
            }
        }
        if pok == 0 {
            rpc_inv();
        } else {
            rj_key(rk_result);
            ro_reset();
            // node/rpc_memo.tl: a kept answer, else dispatch and keep it
            if rjm_try(mo, mn, mpp, mpn) == 1 {
                r = 0;
            } else {
                let p0 = rj_n;
                r = rpc_dispatch(mo, mn);
                if r == 0 {
                    rjm_put(p0);
                }
            }
            rjm_kc = 0;
            rh_home();
        }
    }
    if rj_full == 1 {
        rj_full = 0;
        r = 1;
        rpc_fail(1, 32008, rm_toobig);
        rpc_set_data(bufaddr(rm_toobig_d), 31);
        rpc_edata_str = 1;
    }
    if r != 0 {
        rpc_n_err = rpc_n_err + 1;
        rj_n = mark;
        rj_need = 1;
        rj_afterkey = 0;
        rj_key(rk_error);
        rj_obj();
        rj_key(rk_code);
        if rpc_eneg == 1 {
            rj_pre();
            rj_b('-');
            rj_afterkey = 1;
        }
        rj_num(rpc_ecode);
        rj_key(rk_message); rj_str(rpc_emsg, rpc_emsg_n);
        if rpc_edata_on == 1 {
            rj_key(rk_data);
            if rpc_edata_str == 1 {
                rj_str(rpc_edata, rpc_edata_n);
            } else if rpc_edata_str == 2 {
                rj_json(rpc_edata, rpc_edata_n);
            } else {
                rj_hex(rpc_edata, rpc_edata_n);
            }
        }
        rj_end_obj();
    }
    rj_end_obj();
    return 0;
}

// A request body a..a+n (one object or a batch) into rj/rj_n.
fn rpc_handle(a: u64, n: u64) -> u64 {
    rj_init();
    rpc_req_base = 0;
    let ae = a + n;
    let p = rq_ws(a, ae);
    if p < ae && load8(p) == '[' {
        let c = rq_elems(p, ae);
        if c == 4294967295 || c == 0 {
            rpc_one(p, p);
            return 0;
        }
        // a batch's raw transactions go to the sender recovery workers
        // first (node/rpc_pool.tl rpool_prefetch)
        rpool_prefetch(p, ae);
        // rq_elems' arrays are reused by every request: walk the batch by
        // skipping value by value instead
        rj_arr();
        let q = rq_ws(p + 1, ae);
        let i = 0;
        while i < c fuel 1048576 {
            let ve = rq_skip(q, ae);
            rpc_one(q, ve);
            q = rq_ws(ve, ae);
            if q < ae && load8(q) == ',' {
                q = rq_ws(q + 1, ae);
            }
            i = i + 1;
        }
        rj_end_arr();
        return 0;
    }
    rpc_one(a, ae);
    return 0;
}

// A "J <json>" line (ip after the tag): answered as "rpc <json>" on stdout.
fn rpc_line() -> u64 {
    rpc_init();
    skip_sp();
    let s = ip;
    while ip < in_len && inb[ip] != '\n' fuel IN_CAP {
        ip = ip + 1;
    }
    rpc_handle(bufaddr(inb) + s, ip - s);
    put('r'); put('p'); put('c'); put(' ');
    let i = 0;
    while i < rj_n fuel RJ_CAP {
        put(load8(rj + i));
        i = i + 1;
    }
    put('\n');
    flush();
    return 0;
}
@legacy;

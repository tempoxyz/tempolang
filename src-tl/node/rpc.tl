// Ethereum JSON-RPC for the tl follower (drivers/node_follow.tl): a block
// store fed by every imported block, and the eth_* / tempo methods served
// from it and from the full state. Requests come as "J <json>" lines on the
// follower's input (answered on stdout as "rpc <json>" lines, in order with
// its blk lines) or over HTTP (node/rpc_http.tl, "H <port>" line).
//
// Store (rs_*): each imported block is one record in an mmap'd ring of
// RS_CAP bytes: a header, one RS_TX entry per tx (sender, hash, fee payer,
// receipt fields), the raw block (debug_getRawBlock bytes) and the
// receipts' log lists, most in node/rpc_logz.tl's compact form (a TIP-20
// transfer's two logs take about 45 of their 320 RLP bytes). The ring's
// size is its retention promise (rs_cap_for below): with no size named,
// every block's full record (receipts, logs, transactions) stays readable
// for at least TL_RPC_KEEP_S seconds of blocks (180 by default) while the
// chain runs at up to TL_RPC_TPS transactions a second (64,000 by
// default), so a load run's receipts can be read back after it; "H <port>
// <bytes>" names the size instead, before the RPC starts. The mapping is
// lazy, so a quiet chain touches only the bytes its blocks take. A validator maps it from a file (rs_fset,
// rs_fmap below), so its pages are reclaimable page cache. Blocks are
// found by number (slot number %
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

@deterministic;

const RS_CAP = 1610612736;  // 1.5 GiB: the smallest ring rs_cap_for gives; past the ring, summaries (rsl_) last longer
// The retention promise rs_cap_for sizes the ring by: RS_BPT ring bytes a
// transaction (the store keeps 0.46 KB a transaction of a TIP-20 load,
// docs/EXEC_ENGINE.md, rounded up), x the rate, x the seconds kept.
const RS_BPT = 512;
const RS_KEEP_S = 180;       // TL_RPC_KEEP_S's default: a 90 s run and its read-back
const RS_TPS = 64000;        // TL_RPC_TPS's default: the n=4 AWS bench's ~62k tx/s
const RS_MAX = 68719476736 - TL_WASM_TF * (68719476736 - 2097152);  // rs_mem maps this many bytes (MAP_NORESERVE); rs_cap is at most it
const RS_SLOTS = 65536 - TL_WASM_TF * (65536 - 4096);
const RS_HDR = 80;           // number, ntx, rawlen, flags, hash @32, certificate offset (rel) @64 and length @72
const RS_TX = 128;           // per tx: sender 20 | hash 32 @32 | fee payer 20 @64 | status @88 | cum @96 | gas @104 | logs off @112 (rel) | logs len @120 ... first log index in rs_txlog
const RS_HT = 262144 - TL_WASM_TF * (262144 - 4096);        // block hash table
const RS_HTB = 2097152 - TL_WASM_TF * (2097152 - 32768);      // its bytes (RS_HT u64 cells)
const RS_TXHT = 1048576 - TL_WASM_TF * (1048576 - 4096);     // tx hash table cells at least (rs_txht)
const RS_TXI_MASK = 65535;   // a tx hash table cell's index bits (IMP_MAX_TX - 1)
const RS_TXN_LIM = 281474976710656;  // block numbers it indexes are below 2^48
const RS_PROBE = 16;
const RS_NONE = 18446744073709551615;
const RS_F_RCPT = 1;         // receipts recorded (executed)
const RS_F_ROOTS = 2;        // receipts, bloom and state roots matched

@mem_fill(rs_cap, 1, 0, "rs_alloc hands out ring offsets below rs_cap (a record that would pass it wraps to 0) and every read of rs_mem is at an offset it recorded: rs_mem is touched below rs_cap of its RS_MAX bytes") var rs_mem: u64;
@mem_input("rpc_ring") var rs_cap: u64;             // ring bytes (rs_cap_for unless the H line names a size; at most RS_MAX)
var rs_head_off: Off;        // next write offset
var rs_num: [u64; RS_SLOTS]; // number + 1 of the record in the slot, 0 empty
var rs_off: [Off; RS_SLOTS];
var rs_len: [Len; RS_SLOTS];
var rs_fifo_s: [u64; RS_SLOTS];  // slots in write order (ring)
var rs_fifo_o: [u64; RS_SLOTS];  // their offsets when written
var rs_fifo_t: u64;          // oldest
@capacity(RS_SLOTS, evict, 4194304) var rs_fifo_n: u64;
var rs_ht_key: u64;          // RS_HT u64 (first 8 bytes of the hash, | 1)
var rs_ht_num: u64;          // RS_HT u64: block number
var rs_txht: u64;            // tx hash table cells: rs_cap / 512, at least RS_TXHT
var rs_tx_tab: u64;          // rs_txht 16-byte cells: key, then block number << 16 | index in block
// Empty until the first block is stored, Stored after.
machine RsHave {
    Empty, Stored;
    Empty -> Stored;
    Stored -> Stored;
}
var rs_have: RsHave;
var rs_head: u64;            // head (latest) block number
var rpc_head_ts: Timestamp;  // the head block's timestamp (rh_stale)
// For a load balancer in front (the H line's seventh number, rh_lb): 1 when
// the request being answered holds a call this node cannot answer the way
// a Rust archive node would (an unknown method, a block, transaction or log
// range outside the blocks it keeps or past its head, state outside its
// history, a pending tag), so rh_serve answers it HTTP 503 and the balancer
// asks another node; rpc_handle clears it per request body.
// Unav: this request reached a block or state the node does not hold (cleared per request).
machine RpcUnav {
    Avail, Unav;
    Avail -> Unav;
    Unav -> Unav;
    * -> Avail;
}
var rpc_unav: RpcUnav;
@span(256) var rs_tmp: u64;             // 256 scratch
var rs_bloom: u64;           // 256 scratch
machine RpcOn {
    Off, On;
    Off -> On;
    On -> On;
}
var rpc_on: RpcOn;
var rpc_n_req: u64;
var rpc_n_err: u64;
var rpc_n_blocks: u64;
var rpc_k_finw: [u8; 16] = "TL_XE_FIN_W=";

// The ring's backing. A validator (drivers/sx_validator.tl) names a file
// beside its journal (rs_fset: the journal's path + ".rpcring", in the
// datadir's run directory, which no state or root check reads), and
// rpc_init maps the ring's rs_cap bytes from it MAP_SHARED over the start
// of rs_mem (rs_fmap): its pages are then page cache the kernel writes back
// and may reclaim, not anonymous memory the cgroup holds until the process
// exits (at bloat75gf, 150k offered, MEM_CAP=24G the split mempool process
// held ~8.8 GB, most of it this ring). The file is made at startup,
// emptying any one a previous run left, and sized (sparse) to rs_cap;
// nothing on the block path maps or allocates. TL_RPC_RING_FILE=0, no
// path (the follower, the drivers) or a failed step keeps the ring
// anonymous, as before. node/val_glue.tl logs the size and backing
// ("node: rpc_ring <bytes> file <path>" or "... anonymous").
const RS_FPN = 4096;          // a path's bytes at most (rs_fset)
var rs_fpath: [u8; 4112];     // the file's path, 0-terminated; empty: anonymous
var rs_fback: u64;            // 1: rs_mem's first rs_cap bytes map rs_fpath's file
var rs_fsuf: [u8; 16] = ".rpcring";
var rs_k_file: [u8; 24] = "TL_RPC_RING_FILE=";
var rs_k_keep: [u8; 16] = "TL_RPC_KEEP_S=";
var rs_k_tps: [u8; 16] = "TL_RPC_TPS=";

// The ring's file: the path at base (0-terminated within its n bytes, at
// most RS_FPN) and ".rpcring"; before rpc_init only.
@total @span(base, n) fn rs_fset(base: u64, n: u64) -> u64 {
    if n > RS_FPN || rpc_on == RpcOn.On {
        return 0;
    }
    let i = 0;
    while i < n && i < RS_FPN && load8(base + i) != 0 fuel 4096 {
        rs_fpath[i] = load8(base + i);
        i = i + 1;
    }
    if i == 0 || i == n {
        rs_fpath[0] = 0;
        return 0;
    }
    let j = 0;
    while j < 8 fuel 8 {
        rs_fpath[i + j] = rs_fsuf[j];
        j = j + 1;
    }
    rs_fpath[i + 8] = 0;
    return 0;
}

// rs_fpath's file, made empty (O_TRUNC: what a previous run left goes),
// then with mk 1 sized (sparse) to n bytes and mapped over [at, at + n)
// (rs_fdmap); with mk 0 only emptied when it exists. 1 when the range maps
// the file, else 0 with the range still mapped. The ring's seam.
world rpc_ring_os { disk: rs_fmap, rs_fdmap; }
@total fn rs_fmap(at: u64, n: u64, mk: u64) -> u64 {
    if mk != 1 {
        // O_RDWR | O_TRUNC | O_CLOEXEC
        let e = syscall6(2, bufaddr(rs_fpath), 524802, 0, 0, 0, 0);
        if slt(e, 0) == 0 {
            syscall6(3, e, 0, 0, 0, 0, 0);
        }
        return 0;
    }
    // O_RDWR | O_CREAT | O_TRUNC | O_CLOEXEC, 0600
    let fd = syscall6(2, bufaddr(rs_fpath), 524866, 384, 0, 0, 0);
    if slt(fd, 0) == 1 {
        return 0;
    }
    let ok = 0;
    if syscall6(77, fd, n, 0, 0, 0, 0) == 0 {
        ok = rs_fdmap(at, n, fd);
    }
    syscall6(3, fd, 0, 0, 0, 0, 0);
    return ok;
}

@trusted("mmap(2) MAP_SHARED | MAP_FIXED of fd, a file of at least n bytes, over [at, at + n), a range this process mapped read-write (rs_mem's first rs_cap bytes): 1 when the range maps the file; else MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED | MAP_NORESERVE over it again and 0, so the range stays mapped") fn rs_fdmap(at: u64, n: u64, fd: u64) -> u64 {
    if syscall6(9, at, n, 3, 17, fd, 0) == at { return 1; }
    syscall6(9, at, n, 3, 16434, 18446744073709551615, 0);
    return 0;
}

// rs_txht = rs_cap / 512 cells, at least RS_TXHT.
@total fn rs_txht_cells(cap: u64) -> u64 {
    let c = cap / 512;
    if c < RS_TXHT {
        return RS_TXHT;
    }
    return c;
}

// The ring's bytes for keeping keep seconds of blocks at tps transactions
// a second (0: the default of either): RS_BPT x tps x keep, at most
// 1/RS_CG_DIV of cg_mib MiB (the cgroup's memory.max, lib/layout.tl; 0
// when none: the ring's page cache counts against it, beside a store's
// datadir pages, so a capped box keeps 1.5 GiB at 24 GiB), at least
// RS_CAP and at most RS_MAX. A heavier transaction (more logs, a bigger
// raw form) than RS_BPT bytes shortens the window in proportion; the
// "node: rpc_ring <bytes>" line says what the ring holds.
const RS_CG_DIV = 16;
@total fn rs_cap_for(keep: u64, tps: u64, cg_mib: u64) -> u64 {
    let k = keep;
    if k == 0 {
        k = RS_KEEP_S;
    }
    let t = tps;
    if t == 0 {
        t = RS_TPS;
    }
    if t > RS_MAX / RS_BPT {
        return RS_MAX;
    }
    let per = RS_BPT * t;
    if k > RS_MAX / per {
        return RS_MAX;
    }
    let c = per * k;
    if cg_mib != 0 && cg_mib < RS_MAX / 1048576 {
        let m = cg_mib * 1048576 / RS_CG_DIV;
        if c > m {
            c = m;
        }
    }
    if c < RS_CAP {
        return RS_CAP;
    }
    return c;
}

@total @once fn rpc_init() -> u64 {
    if rpc_on == RpcOn.On {
        return 0;
    }
    rpc_on = RpcOn.On;
    if rs_cap == 0 {
        let cg = 0;
        // the cgroup's memory.max, when below the RAM (lib/layout.tl ly_cgroup)
    if ly_mib() != 0 && ly_cg == 1 {
            cg = ly_mem;
        }
        if FW_XE == 1 && imp_env(bufaddr(rpc_k_finw), 12, 1) == 1 {
            // xe's finalize stage evicts a floor ahead of its writes (src-tl/
            // xe/xe_fin.tl XFS_GDIV: a ring keeps 7/8 of its bytes), so the
            // promise is sized for 8/7 of the rate, before the memory.max
            // cap (a capped box's ring is unchanged)
            let tps = imp_env(bufaddr(rs_k_tps), 11, 0);
            if tps == 0 {
                tps = RS_TPS;
            }
            if tps < RS_MAX / RS_BPT {
                tps = (tps * 8 + 6) / 7;
            }
            rs_cap = rs_cap_for(imp_env(bufaddr(rs_k_keep), 14, 0), tps, cg);
        } else {
            rs_cap = rs_cap_for(imp_env(bufaddr(rs_k_keep), 14, 0), imp_env(bufaddr(rs_k_tps), 11, 0), cg);
        }
    }
    if rs_cap > RS_MAX {
        rs_cap = RS_MAX;
    }
    rs_mem = nd_mmap(RS_MAX);
    nd_pool_note(rs_mem, RS_MAX, ND_P_RS_MEM);
    if rs_fpath[0] != 0 {
        rs_fback = rs_fmap(rs_mem, rs_cap, imp_env(bufaddr(rs_k_file), 17, 1));
    }
    if rsl_cap == 0 {
        rsl_cap = RSL_CAP;
    }
    rsl_mem = nd_mmap(RSL_MAX);
    nd_pool_note(rsl_mem, RSL_MAX, ND_P_RSL_MEM);
    rs_ht_key = nd_mmap(RS_HTB);
    rs_ht_num = nd_mmap(RS_HTB);
    rs_txht = rs_txht_cells(rs_cap);
    rs_tx_tab = nd_mmap(rs_txht * 16);
    if FW_XE == 1 {
        // with TL_XE_FIN_W=1 the hash tables and the summary ring mapped
        // again MAP_SHARED in place from files beside the ring's, untouched
        // yet, for xe's finalize stage (src-tl/xe/xe_fin.tl xfs_shfile: the
        // filer files the store alone)
        if imp_env(bufaddr(rpc_k_finw), 12, 1) == 1 {
            xfs_lcap();
            xfs_shfile(rs_ht_key, RS_HTB, 0);
            xfs_shfile(rs_ht_num, RS_HTB, 1);
            xfs_shfile(rs_tx_tab, rs_txht * 16, 2);
            xfs_shfile(rsl_mem, rsl_cap, 3);
        }
        // an xe validator's tx hash table present from the start (node/
        // hex.tl nd_prefault, before any fork): a block's inserts land at
        // random, so their first touches were page faults on the commit
        // path for the first blocks
        nd_prefault(rs_tx_tab, rs_txht * 16, 1);
    }
    rs_tmp = nd_alloc(256);
    rs_bloom = nd_alloc(256);
    imp_kept_map();                 // node/import.tl (made at startup by nd_warm where it runs)
    imp_kept_logs_map();
    // the fee payers kept beside them (node/import.tl), present from the start
    nd_prefault(bufaddr(imp_kept_fpb), IMP_KEPT_REC, 1);
    imp_kept_fp = ImpFp.On;
    imp_keep = 1;
    // node/rpc_logz.tl's dictionary, index and buffers. With xe's filer
    // process (TL_XE_FIN_W=1, src-tl/xe/xe_fin.tl) the dictionary is
    // shared, its count in its last page (lz_nw): the filer appends, every
    // reader here and in a forked RPC process decodes, and no encoder
    // process runs (the filer is the dictionary's one writer). Otherwise
    // the dictionary, its index and the staged lists are shared with the
    // encoder process when the ring is the file's (lzw_want, lzw_start).
    let fwr = 0;
    if FW_XE == 1 && imp_env(bufaddr(rpc_k_finw), 12, 1) == 1 {
        fwr = 1;
    }
    let lsh = 0;
    if fwr == 0 {
        lsh = lzw_want();
    }
    if fwr == 1 {
        lz_dict = nd_mmap_shared(LZ_DBM);
        if lz_dict != 0 {
            lz_nw = LzDict.Shared;
        }
    } else {
        lz_dict = lzw_map(LZ_DBM, lsh);
    }
    lz_ix = lzw_map(LZ_HTB, lsh);
    lz_scr = nd_mmap(LZ_SCRB);
    lz_chk = nd_mmap(LZ_SCRB);
    lz_eb = nd_mmap(LZ_SCRB);
    lz_ib = nd_mmap(LZ_SCRB);
    // the encoder's staging: none in a wasm-tf core whose lists stay raw
    // (an embedder that set lz_noenc before rpc_init: nothing encodes here)
    if TL_WASM_TF == 0 || lz_noenc == LzEnc.Here {
        lz_stage = lzw_map(IMP_KEPT_CAP, lsh);
        lz_txw = lzw_map(LZ_TXWB, lsh);
    }
    lz_vall = imp_env(bufaddr(lz_k_chk), 16, 0);
    if lsh == 1 {
        lzw_start();
    }
    rj_init();
    rpc_err_init();
    return 0;
}

// The blocks the ring keeps (bytes 0) or their bytes (bytes 1).
@total fn rs_kept(bytes: u64) -> u64 {
    let n = 0;
    let i = 0;
    while i < rs_fifo_n fuel RS_SLOTS {
        let f = (rs_fifo_t + i) % RS_SLOTS;
        let s = rs_fifo_s[f];
        if s < RS_SLOTS {
            if rs_num[s] != 0 && rs_off[s] == rs_fifo_o[f] {
                if bytes == 1 {
                    n = wadd(n, rs_len[s]);
                } else {
                    n = wadd(n, 1);
                }
            }
        }
        i = i + 1;
    }
    return n;
}

// The oldest block the ring keeps, or RS_NONE.
@total fn rs_oldest() -> u64 {
    let i = 0;
    while i < rs_fifo_n fuel RS_SLOTS {
        let f = (rs_fifo_t + i) % RS_SLOTS;
        let s = rs_fifo_s[f];
        if s < RS_SLOTS {
            let v = rs_num[s];
            if v != 0 && rs_off[s] == rs_fifo_o[f] {
                return v - 1;
            }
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
@total @span(p, n) fn rs_decode(p: u64, n: u64) -> u64 {
    let root = pool_alloc(1);
    if root == POOL {
        return RS_NONE;
    }
    let ce = codec_err;
    let cf = cap_full;
    codec_err = 0;
    let e = dec_field(DEC_DEP, FieldKind.Struct, S_BLOCK, root, p, n);
    let ok = e == 0 && rd_end == wadd(p, n);
    codec_err = ce;
    cap_full = cf;
    if ok == 0 {
        return RS_NONE;
    }
    return root;
}

// The header of the raw block at p (n bytes), decoded alone into a fresh
// pool slot (as rs_decode's fld(root, 0), its transactions left as bytes):
// the slot, or RS_NONE. The caller restores pn as for rs_decode.
@total @span(p, n) fn rs_decode_hdr(p: u64, n: u64) -> u64 {
    let lim = wadd(p, n);
    if rlp_hdr(p, lim) != 0 || rd_list != 1 || rd_end != lim {
        return RS_NONE;
    }
    let bo = rd_off;
    if rlp_hdr(bo, lim) != 0 || rd_list != 1 {
        return RS_NONE;
    }
    let ho = wsub(bo, p);
    let hn = wsub(rd_end, bo);
    if ho > n || hn > n - ho {
        return RS_NONE;
    }
    let h = pool_alloc(1);
    if h == POOL {
        return RS_NONE;
    }
    let hp = mem_sl(p, n, ho, hn);
    let ce = codec_err;
    let cf = cap_full;
    codec_err = 0;
    let e = dec_field(DEC_DEP, FieldKind.Struct, S_HEADER, h, hp, hn);
    let ok = e == 0 && rd_end == wadd(hp, hn);
    codec_err = ce;
    cap_full = cf;
    if ok == 0 {
        return RS_NONE;
    }
    return h;
}

// The decoded block's transaction hashes when its seal or verification
// kept none (node/val_rpc.tl rs_hx_has): keccak256_many over the bytes each
// transaction came as (dec_tx_raw; its EIP-2718 encoding when it has none),
// RS_HXB at a time, into rs_hx (transaction k's at rs_hxp(k)). It replaced a
// re-encode and a keccak256 per transaction (docs/REAL_STATE.md, "xe leader
// at ~105k": 0.95 us/tx of L at finalize).
const RS_HXB = 256;                 // a keccak256_many batch
const RS_HXBYTES = 2097152 - TL_WASM_TF * (2097152 - 524288);         // IMP_MAX_TX * 32
var rs_hx: [u8; RS_HXBYTES];
var rs_hx_src: [u8; 2048];          // RS_HXB words each: keccak256_many's arrays
var rs_hx_len: [u8; 2048];
var rs_hx_dst: [u8; 2048];

// Transaction k's hash in rs_hx.
@span(return, 32) @pre(k < IMP_MAX_TX) fn rs_hxp(k: u64) -> u64 {
    return mem_sl(bufaddr(rs_hx), RS_HXBYTES, 32 * k, 32);
}

@pre(m <= RS_HXB) fn rs_hx_flush(m: u64) -> u64 {
    if m > 0 {
        keccak256_many(m, bufaddr(rs_hx_src), bufaddr(rs_hx_len), bufaddr(rs_hx_dst));
    }
    return 0;
}

// The EIP-2718 envelope of slot t when it holds a transaction kept as its
// bytes (FieldKind.TxL, the block's list item): the item itself for a legacy one
// (a list), else the string's payload. 1 with it in rs_env_p / rs_env_n,
// else 0 (t is decoded, or its bytes do not read as an item).
var rs_env_p: u64;
var rs_env_n: u64;
fn rs_txl_env(t: u64) -> u64 {
    if t >= POOL || pk[t] != FieldKind.TxL {
        return 0;
    }
    let n = pl[t];
    let p = pool_span(t, n);
    let lim = wadd(p, n);
    if rlp_hdr(p, lim) != 0 || rd_end != lim {
        return 0;
    }
    if rd_list == 1 {
        rs_env_p = p;
        rs_env_n = n;
        return 1;
    }
    rs_env_p = rd_off;
    rs_env_n = wsub(lim, rd_off);
    return 1;
}

// The RLP item header at offset o of the n bytes at p (rs_txl_fp's): its
// payload's offset, with the item's end in rs_fp_e and 1 in rs_fp_l for a
// list; RS_NONE when it does not fit in the n bytes. Its canonical form
// goes unchecked (see rs_txl_fp).
var rs_fp_e: u64;
var rs_fp_l: u64;
@total @span(p, n) fn rs_fp_hdr(p: u64, n: u64, o: u64) -> u64 {
    if o >= n {
        return RS_NONE;
    }
    let b = load8(p + o);
    if b < 0x80 {
        rs_fp_l = 0;
        rs_fp_e = wadd(o, 1);
        return o;
    }
    let l = 0;
    let s = b - 0x80;
    if b >= 0xc0 {
        l = 1;
        s = b - 0xc0;
    }
    let off = wadd(o, 1);
    let len = s;
    if s > 55 {
        let nl = s - 55;                // 1 to 8 length bytes
        if off > n || nl > wsub(n, off) {
            return RS_NONE;
        }
        len = 0;
        let i = 0;
        while i < nl && i < 8 fuel 8 {
            let q = wadd(off, i);
            if q >= n {
                return RS_NONE;
            }
            len = (len << 8) | load8(p + q);
            i = i + 1;
        }
        off = wadd(off, nl);
    }
    if off > n || len > wsub(n, off) {
        return RS_NONE;
    }
    rs_fp_l = l;
    rs_fp_e = wadd(off, len);
    return off;
}

// Whether the 0x76 transaction kept as its bytes in slot t carries a fee
// payer signature (S_TEMPO field T_FEE_PAYER is not the empty string 0x80,
// as dec_field's FieldKind.OptStruct reads it): 1 yes, 0 no, 2 when its bytes do
// not read as one (the caller decodes it). It walks the field headers
// only, where a decode built every field and call of every transaction,
// and steps over a short item (a byte, or a string or list of at most 55
// bytes: every field before the fee payer of a transfer but its calls) in
// line. The headers' canonical form goes unchecked: bytes that are not
// canonical do not decode, and dec_txl fails on them where the caller
// decodes (an answer 1 or 2), so it keeps the sender as the fee payer for
// any answer this gives them.
fn rs_txl_fp(t: u64) -> u64 {
    if t >= POOL || pk[t] != FieldKind.TxL {
        return 2;
    }
    let n = pl[t];
    let p = pool_span(t, n);
    // the block's list item: a string whose payload is 0x76 and the
    // fields' list, to the item's end
    let o = rs_fp_hdr(p, n, 0);
    if o == RS_NONE || rs_fp_l == 1 || rs_fp_e != n || o >= n || load8(p + o) != 0x76 {
        return 2;
    }
    let fo = rs_fp_hdr(p, n, wadd(o, 1));
    if fo == RS_NONE || rs_fp_l == 0 || rs_fp_e != n {
        return 2;
    }
    let j = 0;
    while j < T_FEE_PAYER fuel 16 {
        if fo >= n {
            return 2;
        }
        let b = load8(p + fo);
        let w = 1;                      // the item's bytes, header included
        if b >= 0xf8 || (b >= 0xb8 && b < 0xc0) {
            if rs_fp_hdr(p, n, fo) == RS_NONE {
                return 2;
            }
            w = wsub(rs_fp_e, fo);
        } else if b >= 0xc0 {
            w = b - 0xbf;
        } else if b >= 0x80 {
            w = b - 0x7f;
        }
        if w > n - fo {
            return 2;
        }
        fo = fo + w;
        j = j + 1;
    }
    if fo >= n {
        return 2;
    }
    if load8(p + fo) == 0x80 {
        return 0;
    }
    return 1;
}

// The n transactions from pool slot base on, hashed into rs_hx.
@grant(decode) fn rs_txh(base: u64, n: u64) -> u64 {
    let m = 0;                          // entries waiting for keccak256_many
    enc_init();
    let k = 0;
    while k < n && k < IMP_MAX_TX fuel IMP_MAX_TX {
        if m >= RS_HXB || wp >= ENC_CAP / 2 {
            // a full batch, or the encodings' buffer half full (a
            // transaction is far below ENC_CAP / 2): hash and start again
            rs_hx_flush(m);
            m = 0;
            enc_init();
        }
        let q = wadd(base, k);
        let r = dec_tx_raw(q);          // the bytes it came as, else its encoding
        if rs_txl_env(q) == 1 {
            // kept as its bytes (dec_lazy): its envelope inside them
            mem_st64(bufaddr(rs_hx_src), RS_HXB, m, rs_env_p);
            mem_st64(bufaddr(rs_hx_len), RS_HXB, m, rs_env_n);
        } else if r < POOL {
            let rn = pool_l(r);
            mem_st64(bufaddr(rs_hx_src), RS_HXB, m, pool_span(r, rn));
            mem_st64(bufaddr(rs_hx_len), RS_HXB, m, rn);
        } else {
            let o = wp;
            enc_tx_2718(q);
            if wp < o {
                // never (the writers only append): the batch's encodings
                // may be gone, so every hash is taken again one at a time
                return rs_txh1(base, n);
            }
            mem_st64(bufaddr(rs_hx_src), RS_HXB, m, wb + o);
            mem_st64(bufaddr(rs_hx_len), RS_HXB, m, wp - o);
        }
        mem_st64(bufaddr(rs_hx_dst), RS_HXB, m, rs_hxp(k));
        m = m + 1;
        k = k + 1;
    }
    rs_hx_flush(m);
    return 0;
}

// rs_txh one transaction at a time (each encoding hashed on its own, the
// encodings' buffer started again for each).
@grant(decode) fn rs_txh1(base: u64, n: u64) -> u64 {
    let k = 0;
    while k < n && k < IMP_MAX_TX fuel IMP_MAX_TX {
        enc_init();
        let q = wadd(base, k);
        let r = dec_tx_raw(q);
        if rs_txl_env(q) == 1 {
            mem_st64(bufaddr(rs_hx_src), RS_HXB, 0, rs_env_p);
            mem_st64(bufaddr(rs_hx_len), RS_HXB, 0, rs_env_n);
        } else if r < POOL {
            let rn = pool_l(r);
            mem_st64(bufaddr(rs_hx_src), RS_HXB, 0, pool_span(r, rn));
            mem_st64(bufaddr(rs_hx_len), RS_HXB, 0, rn);
        } else {
            enc_tx_2718(q);
            mem_st64(bufaddr(rs_hx_src), RS_HXB, 0, wb);
            mem_st64(bufaddr(rs_hx_len), RS_HXB, 0, wp);
        }
        mem_st64(bufaddr(rs_hx_dst), RS_HXB, 0, rs_hxp(k));
        rs_hx_flush(1);
        k = k + 1;
    }
    return 0;
}

// After the follower imported (or failed) a block from raw..raw+n, with its
// finalization certificate (cert, certlen; 0 when it came without one):
// store it. Its steps: rs_prep decodes the block (each transaction kept as
// its bytes until a field is read), works out its receipts flag and sizes
// the record, rs_fill writes it (its lists raw, encoded later by node/
// rpc_logz.tl lz_pend_step), rs_link files it (the tx and block hash
// tables, its slot, the head) and rs_drop_from drops what a reorg replaced.
// xe's filer process (TL_XE_FIN_W=1, src-tl/xe/xe_fin.tl) runs rs_prep and
// rs_fill into its ring's bytes and encodes the lists there (lz_rec_enc,
// lz_rec_put); rs_put files such a record here, never pending, or, with
// xe's finalize stage (xe_fin.tl xfs_*: the store's ring, summary ring and
// hash tables shared), the filer files it itself (xfs_file) and this
// process replays where on its own view of the slots (xfs_take).
@span(p, n, cert, certlen) fn rpc_after_block(p: u64, n: u64, cert: u64, certlen: u64) -> u64 {
    if rpc_on == RpcOn.Off {
        return 0;
    }
    lz_pend_finish();
    pl_sink_yield();
    let total = rs_prep(p, n, certlen, 1);
    if total == RS_NONE {
        return 0;
    }
    let o = rs_alloc(total);
    if o == RS_NONE {
        rs_p_end();
        return 0;
    }
    // a reorg or a re-sent block: drop it and everything above it
    rs_drop_from(rs_p_num);
    if rs_mem == 0 {
        rs_p_end();
        return 0; // never: rpc_init maps it
    }
    // the record: o..o + total of the ring (rs_alloc keeps it inside; halts otherwise)
    let rec = mem_sl(rs_mem, RS_MAX, o, total);
    let rc = rs_p_rc;
    let logs_n = rs_p_logs;
    if rs_fill(rec, total, p, n, cert, certlen) != 0 {
        return 0;
    }
    pl_sink_yield();
    // its lists encoded later (node/rpc_logz.tl lz_pend_step), unless xe's
    // filer is the dictionary's one writer (lz_noenc)
    let pend = 0;
    if rc != 0 && logs_n > 0 && lz_noenc == LzEnc.Here {
        pend = 1;
    }
    return rs_link(rec, o, total, pend);
}

// The block rs_prep decoded: its number, transactions, receipts flag, the
// log lists' bytes and its hash; its decode stays in the pool (marked)
// while rs_p_live, its transactions' pool slot in rs_p_txs.
var rs_p_num: u64;
var rs_p_ntx: u64;
var rs_p_rc: u64;
var rs_p_logs: u64;
var rs_p_hash: [u8; 32];
var rs_p_txs: u64;
// Whether rs_prep's decode of the block is live for rs_fill.
enum RsPrep {
    Idle,
    Live,
}
var rs_p_live: RsPrep;
var rs_p_ts: Timestamp;          // the block's timestamp (rs_link moves rpc_head_ts to it)

// rs_prep's decode let go (rs_fill not to follow).
fn rs_p_end() -> u64 {
    if rs_p_live == RsPrep.Live {
        rs_p_live = RsPrep.Idle;
        rs_pool_release();
    }
    return 0;
}

// 1 when the store holds block num with hash h32 already, with its
// receipts unless rc is 0 (the stored block again, a fetcher re-sending
// from an ancestor: nothing changed, as reth sends nothing for a block
// already canonical).
@span(h32, 32) fn rs_same(num: u64, h32: u64, rc: u64) -> u64 {
    let ss = num % RS_SLOTS;
    if rs_have == RsHave.Stored && num <= rs_head && rs_num[ss] == wadd(num, 1) && mem_eq(rs_rec(ss) + 32, h32, 32) == 1 && (rc == 0 || (load64(rs_rec(ss) + 24) & RS_F_RCPT) != 0) {
        return 1;
    }
    return 0;
}

// The raw block p..p+n decoded once, its transactions kept as their bytes
// (node/codec.tl dec_lazy 1: each decoded in rs_fill only when the store
// needs its fields, a sender to recover or a fee payer), its receipts flag
// (from imp_kept: what the execution kept): the record's bytes with
// certlen more, RS_NONE when nothing is to be stored (chk 1: also when the
// store holds it already, rs_same). rs_p_* hold the block, its decode
// live for rs_fill.
@span(p, n) fn rs_prep(p: u64, n: u64, certlen: u64, chk: u64) -> u64 {
    rs_pool_mark();
    let dl = dec_lazy;
    dec_lazy = 1;
    let root = rs_decode(p, n);
    dec_lazy = dl;
    if root == RS_NONE {
        rs_pool_release();
        return RS_NONE;
    }
    let hdr = fld(root, 0);
    let num = imp_u(hdr, I_NUMBER);
    let txs = fld(root, B_TXS);
    if txs >= POOL {
        rs_pool_release();
        return RS_NONE; // never: fld gives a pool index
    }
    let ntx = pl[txs];
    if ntx > IMP_MAX_TX {
        rs_pool_release();
        return RS_NONE; // never: a decoded block holds at most IMP_MAX_TX transactions
    }
    let rc = 0;
    if imp_kept_num == wadd(num, 1) && imp_kept_n == ntx && imp_kept_over == 0 && (imp_exec_reached == ImpReach.Executed || imp_exec_reached == ImpReach.Rooted) {
        rc = RS_F_RCPT;
        if imp_exec_reached == ImpReach.Rooted {
            rc = RS_F_RCPT | RS_F_ROOTS;
        }
    }
    if rc == 0 {
        // no kept receipts: every sender recovered here, so every
        // transaction decoded now, before anything is stored (a block
        // that does not decode is not stored, as with a whole decode)
        let d = 0;
        while d < ntx && d < IMP_MAX_TX fuel IMP_MAX_TX {
            if dec_txl(wadd(pv[txs], d)) != 0 {
                rs_pool_release();
                return RS_NONE;
            }
            d = d + 1;
        }
    }
    let logs_n = 0;
    if rc != 0 {
        logs_n = imp_kept_used;
    }
    if logs_n > IMP_KEPT_CAP || imp_kept == 0 || imp_kept_logs == 0 {
        rs_pool_release();
        return RS_NONE; // never: the kept logs fit IMP_KEPT_CAP, rpc_init maps both
    }
    imp_seal(root);
    mem_copy(bufaddr(rs_p_hash), bufaddr(imp_hash), 32);
    if chk == 1 && rs_same(num, bufaddr(rs_p_hash), rc) == 1 {
        rs_pool_release();
        return RS_NONE;
    }
    rs_p_num = num;
    rs_p_ts = imp_u(hdr, I_TIMESTAMP);
    rs_p_ntx = ntx;
    rs_p_rc = rc;
    rs_p_logs = logs_n;
    rs_p_txs = txs;
    rs_p_live = RsPrep.Live;
    return wadd(RS_HDR + ntx * RS_TX + n, logs_n + certlen);
}

// Tx k's fee payer from its execution (node/import.tl imp_kept_fp) into
// out20 when it is kept for this block: 1, else 0.
@span(out20, 20) fn rs_kept_fp(k: u64, out20: u64) -> u64 {
    if imp_kept_fp == ImpFp.Off || k >= IMP_MAX_TX {
        return 0;
    }
    let f = mem_sl(bufaddr(imp_kept_fpb), IMP_KEPT_REC, k * 32, 32);
    let kn: u64 = imp_kept_num;
    if kn == 0 || load64(f + 24) != kn {
        return 0;
    }
    mem_copy(out20, f, 20);
    return 1;
}

// A reorg or a re-sent block num: every stored block from num to the head
// dropped.
fn rs_drop_from(num: u64) -> u64 {
    if rs_have == RsHave.Stored && num <= rs_head {
        rws_on_reorg(num, rs_head);
        rjm_reorgs = wadd(rjm_reorgs, 1);
        let m = num;
        let c = 0;
        while m <= rs_head && c < RS_SLOTS fuel RS_SLOTS {
            let ds = m % RS_SLOTS;
            if rs_num[ds] == wadd(m, 1) {
                rs_num[ds] = 0;
                rjc_drop(ds);
            }
            if rsl_num[ds] == wadd(m, 1) {
                rsl_num[ds] = 0;
            }
            m = wadd(m, 1);
            c = c + 1;
        }
    }
    return 0;
}

// The record of the block rs_prep decoded (p..p+n, with its certificate)
// written at rec (total bytes, as rs_prep sized it with certlen): the
// header, the raw block, the kept log lists raw, the certificate, then one
// RS_TX entry per transaction (its hash, sender, receipt fields and fee
// payer). rs_prep's decode let go. 0 written, 1 not (never).
@span(rec, total, p, n, cert, certlen) fn rs_fill(rec: u64, total: u64, p: u64, n: u64, cert: u64, certlen: u64) -> u64 {
    let num = rs_p_num;
    let ntx = rs_p_ntx;
    let rc = rs_p_rc;
    let logs_n = rs_p_logs;
    let txs = rs_p_txs;
    if rs_p_live == RsPrep.Idle || ntx > IMP_MAX_TX || logs_n > IMP_KEPT_CAP {
        rs_p_end();
        return 1; // never: rs_prep's
    }
    rs_p_live = RsPrep.Idle;
    let lgo = RS_HDR + ntx * RS_TX + n;
    // never short: rs_prep sized it
    if total < lgo {
        rs_pool_release();
        return 1;
    }
    let left = total - lgo;
    if left < logs_n || left - logs_n < certlen {
        rs_pool_release();
        return 1;
    }
    store64(rec, num);
    store64(rec + 8, ntx);
    store64(rec + 16, n);
    store64(rec + 24, rc);
    mem_copy(rec + 32, bufaddr(rs_p_hash), 32);
    let raw2 = mem_sl(rec, total, RS_HDR + ntx * RS_TX, n);
    mem_copy(raw2, p, n);
    if rc != 0 && imp_kept_logs != 0 {          // the kept lists (not the encoder staging: a wasm-tf core maps none)
        mem_copy(mem_sl(rec, total, lgo, logs_n), mem_sl(imp_kept_logs_m(), IMP_KEPT_CAP, 0, logs_n), logs_n);
    }
    store64(rec + 64, lgo + logs_n);
    store64(rec + 72, certlen);
    if certlen > 0 {
        mem_copy(mem_sl(rec, total, lgo + logs_n, certlen), cert, certlen);
    }
    // the block decoded once: its slots point into p, which the caller
    // keeps for the call, and nothing below keeps a span past it. The
    // transactions' hashes: those its seal or verification kept (rs_hx_has:
    // node/val_rpc.tl, the pool's for this digest), else hashed here once
    let kept = rs_hx_has(rec + 32, ntx);
    if FW_XE == 1 {
        // in xe's filer process: the hashes its job carried, the leader's
        // pool's (src-tl/xe/xe_fin.tl xfh_has; FW_XE alone in the
        // condition: the other builds link no xe_fin.tl)
        if kept == 0 && xfh_has(num, ntx) == 1 {
            kept = 2;
        }
        xfh_note(kept);
    }
    if kept == 0 {
        rs_txh(pv[txs], ntx);
    }
    let k = 0;
    while k < ntx && k < IMP_MAX_TX fuel IMP_MAX_TX {
        let t = wadd(pv[txs], k);
        if t >= POOL {
            break; // never: the block's tx slots
        }
        let e = mem_sl(rec, total, RS_HDR + k * RS_TX, RS_TX);
        let i = 0;
        while i < 16 fuel 16 {                  // RS_TX / 8 words
            store64(e + i * 8, 0);
            i = i + 1;
        }
        if kept == 1 {
            if rs_hx_at(k, e + 32) == 0 {
                // never (rs_hx_has checked the count): hashed here
                rs_txh(t, 1);
                mem_copy(e + 32, rs_hxp(0), 32);
            }
        } else if kept == 2 {
            if FW_XE == 1 {
                xfh_get(num, ntx, k, e + 32);
            }
        } else {
            mem_copy(e + 32, rs_hxp(k), 32);
        }
        if rc != 0 && imp_kept != 0 && imp_senders != 0 {
            // the follower recovered the senders while executing
            let kr = mem_sl(imp_kept_m(), IMP_MAX_TX * 32, k * 32, 32);
            mem_copy(e, imp_senders + k * 32, 20);
            store64(e + 88, load64(kr));
            store64(e + 96, load64(kr + 8));
            store64(e + 104, load64(kr + 16));
            store64(e + 112, wadd(lgo, load64(kr + 24)));
            let le = logs_n;
            if k + 1 < ntx {
                le = load64(mem_sl(imp_kept_m(), IMP_MAX_TX * 32, (k + 1) * 32, 32) + 24);
            }
            store64(e + 120, wsub(le, load64(kr + 24)));
        } else {
            recover_sender(t, e);
        }
        mem_copy(e + 64, e, 20);
        // a 0x76 transaction's fee payer: its execution's when kept
        // (node/import.tl imp_kept_fp); else, kept as its bytes, it is
        // decoded only when its fee payer field is not empty (rs_txl_fp)
        let ty = po[t];
        if pk[t] == FieldKind.TxL {
            ty = pv[t];
        }
        let fpv = 1;
        if TxType(ty) == TxType.Tempo && rc != 0 && rs_kept_fp(k, e + 64) == 1 {
            fpv = 0;
        } else if pk[t] == FieldKind.TxL && TxType(ty) == TxType.Tempo {
            fpv = rs_txl_fp(t);
            if fpv != 0 && dec_txl(t) != 0 {
                fpv = 0;                // never: it executed in this block
            }
        }
        if fpv != 0 && TxType(ty) == TxType.Tempo {
            let fp = fld(pv[t], T_FEE_PAYER);
            if fp < POOL && pp[fp] == 1 {
                if rs_tmp != 0 && tx_fee_payer_hash(t, e, rs_tmp) == 0 {
                    if rs_tmp != 0 && sh_r != 0 && sh_s != 0 {
                        secp256k1_recover(rs_tmp, sh_recid, sh_r, sh_s, e + 64);
                    }
                }
            }
        }
        k = k + 1;
    }
    rs_pool_release();
    return 0;
}

// The record at rec (total bytes at ring offset o, rs_fill's) filed: its
// transactions in the tx hash table, its slot, the block hash table, the
// head; then the RPC pool and the subscriptions told, and its lists marked
// for encoding (pend 1: node/rpc_logz.tl lz_pend_step; a record already
// encoded, xe's filer's, is not).
@span(rec, total) fn rs_link(rec: u64, o: u64, total: u64, pend: u64) -> u64 {
    if total < RS_HDR {
        return 0; // never: rs_fill wrote the header
    }
    let num = load64(rec);
    let ntx = load64(rec + 8);
    let k = 0;
    while k < ntx && k < IMP_MAX_TX fuel IMP_MAX_TX {
        if RS_HDR + k * RS_TX + RS_TX > total {
            break; // never: rs_fill wrote ntx entries
        }
        rs_tx_put(mem_sl(rec, total, RS_HDR + k * RS_TX + 32, 32), num, k);
        if (k & 255) == 255 {
            pl_sink_yield();
        }
        k = k + 1;
    }
    let s = num % RS_SLOTS;
    rjc_drop(s);
    rs_num[s] = wadd(num, 1);
    rs_off[s] = o;
    rs_len[s] = total;
    rs_fifo_push(s, o);
    rs_ht_put(rec + 32, num);
    rsl_put(rec, total);
    pl_sink_yield();
    rs_head = num;
    rs_have = RsHave.Stored;
    rpc_head_ts = rs_p_ts;           // rs_prep's (the follower's load balancer reads it, rh_stale)
    rpc_n_blocks = wadd(rpc_n_blocks, 1);
    rpool_on_block();
    pl_sink_yield();
    rws_on_block(s);
    pl_sink_yield();
    if pend == 1 {
        lz_pend_set(s, num);
    }
    return 0;
}

// A record rs_fill wrote elsewhere, its lists encoded (q, total bytes: xe's
// filer process, src-tl/xe/xe_fin.tl), stored as rpc_after_block stores
// one: 1 filed. (With xe's finalize stage the filer stores it, xe_fin.tl
// xfs_file, and nothing calls this.)
@span(q, total) fn rs_put(q: u64, total: u64) -> u64 {
    if rpc_on == RpcOn.Off || total < RS_HDR || rs_mem == 0 {
        return 0;
    }
    lz_pend_finish();
    let num = load64(q);
    let ntx = load64(q + 8);
    if ntx > IMP_MAX_TX || RS_HDR + ntx * RS_TX > total {
        return 0;
    }
    if rs_same(num, q + 32, load64(q + 24)) == 1 {
        return 0;
    }
    let o = rs_alloc(total);
    if o == RS_NONE {
        return 0;
    }
    rs_drop_from(num);
    if rs_mem == 0 {
        return 0; // never: checked above
    }
    let rec = mem_sl(rs_mem, RS_MAX, o, total);
    if FW_XE == 1 {
        // a record is megabytes: crypto/x86_jit.tl xj_copy's rep movsb
        // from 4 KiB on (node/voter.tl vt_copy)
        vt_copy(rec, q, total, total);
    } else {
        mem_copy(rec, q, total);
    }
    rs_link(rec, o, total, 0);
    return 1;
}

// The summary of the record at rec (total bytes: its header, entries and
// raw block, node/rpc_leaf.tl's rsl_ layout) written to the summary ring:
// the header with RS_F_LEAN (the raw length at + 72, the summary's raw
// block's at + 16), each transaction's hash, and the raw block with its
// transaction list replaced by an empty one. A block that does not split
// into its items gets none (never: it was stored).
const RSL_TXI = 1;      // the transactions' item of a block (import.tl B_TXS)
@span(rec, total) fn rsl_put(rec: u64, total: u64) -> u64 {
    if rsl_mem == 0 || total < RS_HDR {
        return 0;
    }
    let num = load64(rec);
    let ntx = load64(rec + 8);
    let n = load64(rec + 16);
    if ntx > IMP_MAX_TX || n > total || RS_HDR + ntx * RS_TX > total - n {
        return 0;
    }
    let raw = mem_sl(rec, total, RS_HDR + ntx * RS_TX, n);
    if rlp_list(raw, wadd(raw, n)) != 0 || rd_end != wadd(raw, n) {
        return 0;
    }
    let q0 = rd_off;
    let qe = rd_end;
    // the items' bytes, the transactions' list (item B_TXS) as an empty one
    let pl = 0;
    let tb = 0;
    let te = 0;
    let q = q0;
    let i = 0;
    while q < qe && i < 64 fuel 64 {
        if rlp_hdr(q, qe) != 0 {
            return 0;
        }
        if i == RSL_TXI {
            tb = q;
            te = rd_end;
            pl = wadd(pl, 1);
        } else {
            pl = wadd(pl, wsub(rd_end, q));
        }
        q = rd_end;
        i = i + 1;
    }
    if q != qe || te == 0 || tb < raw || te > wadd(raw, n) || pl > n {
        return 0;
    }
    let rl = wadd(rlp_put_hdr_len(pl), pl);
    let ln = wadd(RS_HDR + ntx * 32, rl);
    let o = rsl_alloc(ln);
    if o == RS_NONE {
        return 0;
    }
    let d = mem_sl(rsl_mem, RSL_MAX, o, ln);
    let dh = mem_sl(d, ln, 0, RS_HDR);
    mem_copy(dh, mem_sl(rec, total, 0, RS_HDR), RS_HDR);
    store64(dh + 16, rl);
    store64(dh + 24, RS_F_LEAN);
    store64(dh + 64, 0);
    store64(dh + 72, n);
    let k = 0;
    while k < ntx && k < IMP_MAX_TX fuel IMP_MAX_TX {
        mem_copy(mem_sl(d, ln, RS_HDR + k * 32, 32), mem_sl(rec, total, RS_HDR + k * RS_TX + 32, 32), 32);
        k = k + 1;
    }
    let w = RS_HDR + ntx * 32;
    let hl = rlp_put_hdr_s(d, ln, w, 0xc0, pl);
    w = wadd(w, hl);
    let a = wsub(tb, q0);
    let b = wsub(qe, te);
    let ob = wsub(q0, raw);
    mem_copy(mem_sl(d, ln, w, a), mem_sl(raw, n, ob, a), a);
    w = wadd(w, a);
    store8(mem_sl(d, ln, w, 1), 0xc0);
    w = wadd(w, 1);
    mem_copy(mem_sl(d, ln, w, b), mem_sl(raw, n, wsub(te, raw), b), b);
    let s = num % RS_SLOTS;
    rsl_num[s] = wadd(num, 1);
    rsl_off[s] = o;
    rsl_len[s] = ln;
    rsl_fifo_push(s, o);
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
const RPC_EDATA_CAP = 16777216 - TL_WASM_TF * (16777216 - 65536);

@total @once fn rpc_err_init() -> u64 {
    if rpc_emsg == 0 {
        rpc_emsg = nd_alloc(4096);
        rpc_edata = nd_mmap(RPC_EDATA_CAP);
    }
    return 0;
}

// The error message and data buffers (rpc_err_init maps both before any
// request; halts on 0).
@halts("unreviewed") @span(return, 4096) fn rpc_emsg_mem() -> u64 {
    if rpc_emsg == 0 {
        rt_fatal(99);
    }
    return mem_sl(rpc_emsg, 4096, 0, 4096);
}

@halts("unreviewed") @span(return, RPC_EDATA_CAP) fn rpc_edata_mem() -> u64 {
    if rpc_edata == 0 {
        rt_fatal(99);
    }
    return mem_sl(rpc_edata, RPC_EDATA_CAP, 0, RPC_EDATA_CAP);
}

// Whether the error message is "Invalid params" (0 before any error).
@total fn rpc_emsg_is_inv() -> u64 {
    let en = rpc_emsg_n;
    if rpc_emsg == 0 || en > 4096 {
        return 0;
    }
    return rq_eq(mem_sl(rpc_emsg, 4096, 0, en), en, rm_inv_k);
}

@total @span(a, n) fn rpc_fail_buf(neg: u64, code: u64, a: u64, n: u64) -> u64 {
    rpc_eneg = neg;
    rpc_ecode = code;
    let m = n;
    if m > 4096 {
        m = 4096;
    }
    mem_copy(rpc_emsg, a, m);
    rpc_emsg_n = m;
    return 1;
}

// lit: a NUL-terminated message in a cap-byte array (callers pass the
// array's size).
@total @span(lit, cap) fn rpc_fail(neg: u64, code: u64, lit: u64, cap: u64) -> u64 {
    let n = 0;
    while n < cap && n < 4096 && load8(lit + n) != 0 fuel 4096 {
        n = n + 1;
    }
    if n > cap {
        return 1;
    }
    return rpc_fail_buf(neg, code, lit, n);
}

// Error data as raw JSON (rpc_call.tl: a serde error's detail).
@total fn rpc_set_data_json(a: u64, n: u64) -> u64 {
    rpc_set_data(a, n);
    rpc_edata_str = 2;
    return 0;
}

@total fn rpc_set_data(a: u64, n: u64) -> u64 {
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
// The same text as a C-string key (rq_eq), which nothing else names.
var rm_inv_k: [u8; 16] = "Invalid params";
var rm_nometh: [u8; 24] = "Method not found";
var rm_invreq: [u8; 24] = "Invalid request";
var rm_parse: [u8; 16] = "Parse error";
var rm_hist: [u8; 32] = "historical state unavailable";
var rm_nostate: [u8; 32] = "state unavailable";
var rm_unknown_block: [u8; 24] = "unknown block";
var rm_toobig: [u8; 24] = "Response is too big";       // jsonrpsee's (-32008), whatever the cap
var rm_toobig_d: [u8; 40] = "Exceeded max limit of 167772160";

@total fn rpc_inv() -> u64 {
    return rpc_fail(1, 32602, rm_inv, 16);
}

// A guard that holds for every block the node keeps (a count, length or
// offset read back from a held record) did not hold: the request gets
// -32603 "Internal error" instead of an answer, and the process goes on.
// The callers return at once; rpc_one sees rpc_ierr after the method and
// answers the error whatever the method returned.
var rm_internal: [u8; 16] = "Internal error";
@total fn rpc_internal() -> u64 {
    rj_internal();
    rpc_fail(1, 32603, rm_internal, 16);
    return 0;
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

// ---- JSON of blocks, receipts, logs ----------------------------------------
var rpc_root: u64;          // pool slot of the decoded block being written

// Decodes slot s's block (rs_pool_mark first); 1 on success, 0 on RS_NONE
// or a block that does not decode.
@total fn rpc_open(s: u64) -> u64 {
    if s == RS_NONE {
        return 0;
    }
    rpc_rs = s;
    let n = load64(rs_rec(s) + 16);
    rpc_root = rs_decode(rs_raw(s, n), n);
    return rpc_root != RS_NONE;
}


@total fn rpc_ts() -> Timestamp {
    return imp_u(fld(rpc_root, 0), I_TIMESTAMP);
}

@total fn rpc_basefee() -> u64 {
    let hdr = fld(rpc_root, 0);
    if imp_has(hdr, I_BASE_FEE) == 1 {
        return imp_u(hdr, I_BASE_FEE);
    }
    return 0;
}

// "to" of tx slot t into out20: 1 when it has one, 0 for a create.
@total fn rpc_tx_to(t: u64, out20: u64) -> u64 {
    if t >= POOL {
        return rpc_internal(); // never: t is a pool index (rpc_tx_slot)
    }
    let ty = TxType(po[t]);
    let s = pv[t];
    let f = 99;
    if ty == TxType.Legacy { f = 3; }
    if ty == TxType.Eip2930 { f = 4; }
    if ty == TxType.Eip1559 || ty == TxType.Eip7702 { f = 5; }
    if ty == TxType.Eip7702 {
        let ta = fld(s, 5);
        if ta >= POOL {
            return rpc_internal(); // never: fld gives a pool index
        }
        mem_copy(out20, po[ta], 20);
        return 1;
    }
    if ty == TxType.Tempo {
        let calls = fld(s, 4);
        if calls >= POOL {
            return rpc_internal();
        }
        if pl[calls] == 0 {
            return 0;
        }
        f = fld(pv[calls], 0);
        if f >= POOL {
            return rpc_internal();
        }
        if pp[f] == 0 {
            return 0;
        }
        mem_copy(out20, po[f], 20);
        return 1;
    }
    let tf = fld(s, f);
    if tf >= POOL {
        return rpc_internal();
    }
    if pp[tf] == 0 {
        return 0;
    }
    mem_copy(out20, po[tf], 20);
    return 1;
}

// The n bytes at address a inside the open block's record (rpc_open's
// rpc_rs), where every log rpc_logs_of walks lies; halts outside it.
@halts("unreviewed") @span(return, n) fn rpc_lg_at(a: u64, n: u64) -> u64 {
    // or in rs_logs' decoded copy (node/rpc_logz.tl)
    if lz_scr != 0 && a >= lz_scr {
        let zo = a - lz_scr;
        if zo <= LZ_SCRB && n <= LZ_SCRB - zo {
            return mem_sl(lz_scr, LZ_SCRB, zo, n);
        }
    }
    let s = rpc_rs;
    if s < RS_SLOTS {
        let l = rs_len[s];
        let b = rs_at(s, 0, l);
        if a >= b {
            let o = a - b;
            if o <= l && n <= l - o {
                return mem_sl(b, l, o, n);
            }
        }
    }
    rt_fatal(99);
    return mem_sl(bufaddr(rs_halt), 128, 0, n);
}

// One log (RLP [address, [topics], data] at p..lim) as JSON.
@total fn rpc_log_json(p: u64, lim: u64, k: u64, li: u64) -> u64 {
    rlp_list(p, lim);
    let le = rd_end;
    rlp_fixed(rd_off, le, 20);
    let a = rd_off;
    let te0 = rd_end;
    rlp_list(te0, le);
    let t = rd_off;
    let te = rd_end;
    rj_obj();
    rj_key(rk_address); rj_hex(rpc_lg_at(a, 20), 20);
    rj_key(rk_topics);
    rj_arr();
    let j = 0;
    while t < te && j < 1048576 fuel 1048576 {
        rlp_fixed(t, te, 32);
        rj_hex(rpc_lg_at(rd_off, 32), 32);
        t = rd_end;
        j = j + 1;
    }
    rj_end_arr();
    rlp_str(te, le);
    let dn = rd_len;
    if dn > 268435456 {
        return rpc_internal(); // never: a log's data is far smaller
    }
    rj_key(rk_data); rj_hex(rpc_lg_at(rd_off, dn), dn);
    rj_key(rk_blockHash); rj_hex(rpc_hdr() + 32, 32);
    rj_key(rk_blockNumber); rj_qty(load64(rpc_hdr()));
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
@total fn rpc_logs_of(k: u64) -> u64 {
    let e = rpc_txe(k);
    // the record's list, or its decoded copy (halts past the record's end)
    let n = rs_logs_len(rpc_rs, e);
    let b = rs_logs_at(rpc_rs, e, n);
    rpc_lg = b;
    rpc_lg_end = b;
    if n == 0 {
        return 0;
    }
    if rlp_list(b, wadd(b, n)) != 0 {
        return 0;
    }
    rpc_lg = rd_off;
    rpc_lg_end = rd_end;
    let q = rd_off;
    let c = 0;
    while q < rpc_lg_end && c < 1048576 fuel 1048576 {
        if rlp_list(q, rpc_lg_end) != 0 {
            return c;
        }
        q = rd_end;
        c = c + 1;
    }
    return c;
}

// Tx k's log count (no decode).
@total fn rpc_nlogs(k: u64) -> u64 {
    return rs_lcount(rpc_rs, rpc_txe(k));
}

// The block-wide index of tx k's first log.
@total fn rpc_first_log(k: u64) -> u64 {
    let c = 0;
    let i = 0;
    // k is a tx index, so i < IMP_MAX_TX never stops it
    while i < k && i < IMP_MAX_TX fuel IMP_MAX_TX {
        c = wadd(c, rpc_nlogs(i));
        i = i + 1;
    }
    return c;
}

var rpc_to20b: [u8; 32];
@total fn rpc_receipt_json(k: u64, first_log: u64) -> u64 {
    if rs_bloom == 0 || rs_tmp == 0 {
        return rpc_internal(); // never: rpc_init maps both
    }
    let e = rpc_txe(k);
    let t = rpc_tx_slot(k);
    if t >= POOL {
        return rpc_internal(); // never: rpc_tx_slot gives a pool index
    }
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
        rpc_log_json(q, qe, k, wadd(first_log, i));
        q = next;
        i = i + 1;
    }
    rj_end_arr();
    // the receipt's own bloom
    if rs_bloom == 0 {
        return rpc_internal();
    }
    i = 0;
    while i < 256 fuel 256 {
        store8(rs_bloom + i, 0);
        i = i + 1;
    }
    let ln = rs_logs_len(rpc_rs, e);
    let lp = rs_logs_at(rpc_rs, e, ln);
    if ln > 0 {
        imp_logs_bloom(rs_bloom, lp, ln);
    }
    rj_key(rk_logsBloom);
    if rs_bloom == 0 {
        return rpc_internal();
    }
    rj_hex(rs_bloom, 256);
    rj_key(rk_transactionHash); rj_hex(e + 32, 32);
    rj_key(rk_transactionIndex); rj_qty(k);
    rj_key(rk_blockHash); rj_hex(rpc_hdr() + 32, 32);
    rj_key(rk_blockNumber); rj_qty(load64(rpc_hdr()));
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
        let nf = fld(pv[t], rpc_f_nonce(TxType(po[t])));
        if nf >= POOL {
            return rpc_internal(); // never: fld gives a pool index
        }
        enc_u64(pv[nf]);
        enc_list_end(ls);
        keccak256(wb, wp, rs_tmp);
        if rs_tmp == 0 {
            return rpc_internal();
        }
        rj_hex(mem_sl(rs_tmp, 256, 12, 20), 20);
    } else {
        rj_null();
    }
    if ep != 0 && gas != 0 && nl > 0 {
        rlp_list(last, qe);
        rlp_fixed(rd_off, rd_end, 20);
        rj_key(rk_feeToken); rj_hex(rpc_lg_at(rd_off, 20), 20);
    }
    rj_key(rk_feePayer); rj_hex(e + 64, 20);
    rj_end_obj();
    return 0;
}
// ---- methods ----------------------------------------------------------------
// Each writes one result value and returns 0, or sets the error and
// returns 1. rq_param(i, n) (node/rpc_leaf.tl): the params' elements.

@total fn m_block_by(by_hash: u64) -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    // without its transactions' objects, a summary answers (rs_lean_ok)
    if rpc_bool_param(1) == 0 {
        rs_lean_ok = RsLean.Lean;
    }
    let s = rpc_sel0(by_hash);
    rs_lean_ok = RsLean.Full;
    if rpc_bad == 1 {
        return rpc_inv();
    }
    if s == RS_NONE {
        return rj_null();
    }
    if s < RS_SLOTS && rjc_block(s, rpc_bool_param(1)) == 1 {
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

@total fn m_count_by(by_hash: u64) -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    rs_lean_ok = RsLean.Lean;
    let s = rpc_sel0(by_hash);
    rs_lean_ok = RsLean.Full;
    if rpc_bad == 1 {
        return rpc_inv();
    }
    if s == RS_NONE {
        return rj_null();
    }
    return rj_qty(load64(rs_rec(s) + 8));
}

@total fn m_uncles_by(by_hash: u64) -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    rs_lean_ok = RsLean.Lean;
    let s = rpc_sel0(by_hash);
    rs_lean_ok = RsLean.Full;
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
    let om = fld(rpc_root, B_OMMERS);
    if om >= POOL {
        rs_pool_release();
        return rj_null(); // never: fld gives a pool index
    }
    rj_qty(pl[om]);
    rs_pool_release();
    return 0;
}

// Writes the tx object of tx k of slot s.
@total fn rpc_tx_at(s: u64, k: u64) -> u64 {
    rs_pool_mark();
    if rpc_open(s) == 0 {
        rs_pool_release();
        return rj_null();
    }
    if k >= load64(rpc_hdr() + 8) {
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
    if rs_tmp == 0 {
        return rpc_inv(); // never: rpc_init maps it
    }
    let n0 = rpc_pl[0];
    if rq_hex(rq_param(0, n0), n0, rs_tmp, 32) != 32 {
        return rpc_inv();
    }
    if rs_tmp == 0 {
        return rpc_inv(); // never: rpc_init maps it
    }
    let s = rs_tx_by_hash(mem_sl(rs_tmp, 256, 0, 32));
    if s == RS_NONE {
        if rpool_tx_by_hash(rs_tmp) == 1 {
            return 0;
        }
        return rj_null();
    }
    return rpc_tx_at(s, rs_found_idx);
}

@total fn m_tx_by_idx(by_hash: u64) -> u64 {
    if rpc_np < 2 {
        return rpc_inv();
    }
    let s = rpc_sel0(by_hash);
    if rpc_bad == 1 {
        return rpc_inv();
    }
    let n1 = rpc_pl[1];
    let k = rq_qty(rq_param(1, n1), n1);
    if rq_bad == 1 {
        return rpc_inv();
    }
    if s == RS_NONE {
        return rj_null();
    }
    return rpc_tx_at(s, k);
}

@total fn m_receipt() -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    if rs_tmp == 0 {
        return rpc_inv(); // never: rpc_init maps it
    }
    let n0 = rpc_pl[0];
    if rq_hex(rq_param(0, n0), n0, rs_tmp, 32) != 32 {
        return rpc_inv();
    }
    if rs_tmp == 0 {
        return rpc_inv(); // never: rpc_init maps it
    }
    let s = rs_tx_by_hash(mem_sl(rs_tmp, 256, 0, 32));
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

@total fn m_block_receipts() -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    let s = 0;
    let n0 = rpc_pl[0];
    if n0 == 68 && load8(rq_param(0, n0) + 1) == '0' {
        // a bare block hash
        s = rpc_sel_hashv(rq_param(0, n0), n0);
    } else {
        s = rpc_sel_tag(rq_param(0, n0), n0);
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
    let ntx = load64(rpc_hdr() + 8);
    let li = 0;
    let k = 0;
    while k < ntx && k < IMP_MAX_TX fuel IMP_MAX_TX {
        rpc_receipt_json(k, li);
        li = wadd(li, rpc_nlogs(k));
        k = k + 1;
    }
    rj_end_arr();
    rs_pool_release();
    return 0;
}

// eth_getLogs filter: addresses and topic sets.
const RPC_FA = 64;
const RPC_FAB = 1280;        // RPC_FA * 20
const RPC_FTB = 2048;        // 4 * 16 * 32
var rpc_fa: u64;             // RPC_FA x 20
var rpc_fa_n: u64;
var rpc_ft: u64;             // 4 x 16 x 32
var rpc_ft_n: [u64; 4];      // 0: any
var rpc_ft_k: u64;           // topic positions given
// Read once rpc_filter has read a filter.
machine RpcFOk {
    Unread, Read;
    Unread -> Read;
    Read -> Read;
}
var rpc_f_ok: RpcFOk;

// Element i of the last rq_elems over a[0..n]: its first m bytes (they
// lie in a; halts otherwise).
@total @span(a, n, return, m) fn rpc_fel(a: u64, n: u64, i: u64, m: u64) -> u64 {
    if i >= 64 {
        return mem_sl(a, n, n + 1, m); // never: halts (rq_elems keeps 64)
    }
    let e = rq_eo[i];
    if e < a {
        return mem_sl(a, n, n + 1, m); // never: halts (elements lie in a)
    }
    return mem_sl(a, n, e - a, m);
}

// Reads a topics filter entry (null, a hash, or a list of hashes, the JSON
// value a[0..n]) into position j; 1 when malformed.
@total @span(a, n) fn rpc_topic_pos(j: u64, a: u64, n: u64) -> u64 {
    if j >= 4 || n > 268435456 {
        return 1; // never: 4 positions, a request body
    }
    if rpc_ft == 0 {
        return 1; // never: rpc_filter maps it
    }
    rpc_ft_n[j] = 0;
    if n == 4 && load8(a) == 'n' {
        return 0;
    }
    if n > 0 && load8(a) == '[' {
        let c = rq_elems(a, n);
        if c == 4294967295 || c > 16 {
            return 1;
        }
        return rpc_topic_list(j, c, a, n);
    }
    if rpc_ft == 0 {
        return 1; // never: as above (the guard is again here: calls may store rpc_ft as far as check0 knows)
    }
    if rq_hex(a, n, mem_sl(rpc_ft, RPC_FTB, j * 512, 32), 32) != 32 {
        return 1;
    }
    rpc_ft_n[j] = 1;
    return 0;
}

// The c <= 16 hashes of the list a[0..n] rq_elems just read into position j.
@total @span(a, n) fn rpc_topic_list(j: u64, c: u64, a: u64, n: u64) -> u64 {
    if j >= 4 || c > 16 {
        return 1; // never: rpc_topic_pos checked them
    }
    if rpc_ft == 0 {
        return 1; // never: rpc_filter maps it
    }
    let i = 0;
    let m = 0;
    while i < c fuel 16 {
        let en = rq_en[i];
        if en > n || en > 268435456 {
            return 1; // never: elements lie in a
        }
        let e = rpc_fel(a, n, i, en);
        if en == 4 && load8(e) == 'n' {
            // a null inside the list matches anything
            rpc_ft_n[j] = 0;
            return 0;
        }
        if rpc_ft == 0 {
            return 1; // never: as above
        }
        if rq_hex(e, en, mem_sl(rpc_ft, RPC_FTB, j * 512 + m * 32, 32), 32) != 32 {
            return 1;
        }
        m = m + 1;
        i = i + 1;
    }
    rpc_ft_n[j] = m;
    return 0;
}

// The c <= RPC_FA addresses of the list a[0..n] rq_elems just read, into
// rpc_fa; 1 when one is malformed.
@total @span(a, n) fn rpc_addr_list(c: u64, a: u64, n: u64) -> u64 {
    if c > RPC_FA {
        return 1; // never: rpc_filter checked it
    }
    let i = 0;
    while i < c fuel RPC_FA {
        let en = rq_en[i];
        if en > n {
            return 1; // never: elements lie in a
        }
        let e = rpc_fel(a, n, i, en);
        if rpc_fa == 0 {
            return 1; // never: rpc_filter maps it
        }
        if rq_hex(e, en, mem_sl(rpc_fa, RPC_FAB, i * 20, 20), 20) != 20 {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// rpc_fa and rpc_ft, at startup (node/val_glue.tl nd_warm) or on first use.
@once @total fn rpc_fbuf() -> u64 {
    if rpc_fa == 0 {
        rpc_fa = nd_alloc(RPC_FAB);
        rpc_ft = nd_alloc(RPC_FTB);
    }
    return 0;
}

// Reads the filter object o[0..n] (eth_getLogs, a log filter or a logs
// subscription) into rpc_fa / rpc_ft; 1 when malformed.
var rpc_tp_o: [u64; 4];      // topic position j: its offset in the topics value
var rpc_tp_n: [u64; 4];
@total @span(o, n) fn rpc_filter(o: u64, n: u64) -> u64 {
    rpc_fbuf();
    rpc_f_ok = RpcFOk.Read;
    rpc_fa_n = 0;
    rpc_ft_k = 0;
    if rpc_fa == 0 {
        return 1; // never: rpc_fbuf maps it
    }
    if rpc_ft == 0 {
        return 1; // never: rpc_fbuf maps it
    }
    if rq_get(o, n, rk_address) == 1 {
        let ao = rq_voff;
        let an = rq_vn;
        if ao > n || an > n - ao || an > 268435456 {
            return 1; // never: rq_get's value lies in o
        }
        let a = mem_sl(o, n, ao, an);
        if an > 0 && load8(a) == '[' {
            let c = rq_elems(a, an);
            if c == 4294967295 || c > RPC_FA {
                return 1;
            }
            if rpc_addr_list(c, a, an) != 0 {
                return 1;
            }
            rpc_fa_n = c;
        } else if an == 4 && load8(a) == 'n' {
            rpc_fa_n = 0;
        } else {
            if rpc_fa == 0 {
                return 1; // never: as above
            }
            if rq_hex(a, an, mem_sl(rpc_fa, RPC_FAB, 0, 20), 20) != 20 {
                return 1;
            }
            rpc_fa_n = 1;
        }
    }
    if rq_get(o, n, rk_topics) == 1 {
        let bo = rq_voff;
        let a2n = rq_vn;
        if bo > n || a2n > n - bo || a2n > 268435456 {
            return 1; // never: rq_get's value lies in o
        }
        let a2 = mem_sl(o, n, bo, a2n);
        if a2n == 4 && load8(a2) == 'n' {
            return 0;
        }
        let c2 = rq_elems(a2, a2n);
        if c2 == 4294967295 || c2 > 4 {
            return 1;
        }
        let j = 0;
        while j < c2 fuel 4 {
            let e = rq_eo[j];
            let en = rq_en[j];
            if e < a2 {
                return 1; // never: elements lie in a2
            }
            let eo = e - a2;
            if eo > a2n || en > a2n - eo {
                return 1; // never: elements lie in a2
            }
            rpc_tp_o[j] = eo;
            rpc_tp_n[j] = en;
            j = j + 1;
        }
        j = 0;
        while j < c2 fuel 4 {
            let to = rpc_tp_o[j];
            let tn = rpc_tp_n[j];
            if to > a2n || tn > a2n - to {
                return 1; // never: checked as they were stored
            }
            if rpc_topic_pos(j, mem_sl(a2, a2n, to, tn), tn) != 0 {
                return 1;
            }
            j = j + 1;
        }
        rpc_ft_k = c2;
    }
    return 0;
}

// Whether the log at p..lim passes the filter.
@total fn rpc_log_match(p: u64, lim: u64) -> u64 {
    rlp_list(p, lim);
    let le = rd_end;
    rlp_fixed(rd_off, le, 20);
    let a = rd_off;
    let te0 = rd_end;
    if rpc_fa_n > 0 {
        if rpc_fa == 0 {
            return 0;                   // never: rpc_filter maps it first
        }
        let hit = 0;
        let i = 0;
        while i < rpc_fa_n && i < RPC_FA fuel RPC_FA {
            if mem_eq(rpc_fa + i * 20, rpc_lg_at(a, 20), 20) == 1 {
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
    while j < rpc_ft_k && j < 4 fuel 4 {
        if rpc_ft_n[j] > 0 {
            if t >= te || rpc_ft == 0 {
                return 0;               // rpc_ft: never 0, rpc_filter maps it first
            }
            rlp_fixed(t, te, 32);
            let tv = rpc_lg_at(rd_off, 32);
            let hit2 = 0;
            let m = 0;
            while m < rpc_ft_n[j] && m < 16 fuel 16 {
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
@total fn rpc_logs_block(s: u64) -> u64 {
    if (load64(rs_rec(s) + 24) & RS_F_RCPT) == 0 {
        return 0;
    }
    rs_pool_mark();
    if rpc_open(s) == 0 {
        rs_pool_release();
        return 0;
    }
    let ntx = load64(rpc_hdr() + 8);
    if ntx > IMP_MAX_TX {
        rs_pool_release();
        return 0; // never: a block holds at most IMP_MAX_TX transactions
    }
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
                rpc_log_json(q, qe, k, wadd(li, i)); // a log index: far below 2^64
            }
            q = next;
            i = i + 1;
        }
        li = wadd(li, nl);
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
    let n0 = rpc_pl[0];
    let o = rq_param(0, n0);
    if n0 == 0 || load8(o) != '{' {
        return rpc_inv();
    }
    if rpc_filter(o, n0) != 0 {
        return rpc_inv();
    }
    rjc_logs_begin();
    if rq_get(o, n0, rk_blockHash) == 1 {
        let ho = rq_voff;
        let hn = rq_vn;
        if ho > n0 || hn > n0 - ho {
            return rpc_inv(); // never: rq_get's value lies in o
        }
        let s = rpc_sel_hashv(mem_sl(o, n0, ho, hn), hn);
        if rpc_bad == 1 {
            return rpc_inv();
        }
        if s == RS_NONE {
            return rpc_fail(1, 32000, rm_unknown_block, 24);
        }
        rj_arr();
        if rjc_logs(s) == 0 {
            rpc_logs_block(s);
        }
        rj_end_arr();
        return 0;
    }
    if rs_have == RsHave.Empty {
        rpc_unav = RpcUnav.Unav;
        rj_arr();
        rj_end_arr();
        return 0;
    }
    let from = rs_head;
    let to = rs_head;
    if rq_get(o, n0, rk_fromBlock) == 1 {
        let fo = rq_voff;
        let fln = rq_vn;
        if fo > n0 || fln > n0 - fo {
            return rpc_inv(); // never: rq_get's value lies in o
        }
        rpc_sel_tag(mem_sl(o, n0, fo, fln), fln);
        if rpc_bad == 1 {
            return rpc_inv();
        }
        from = rpc_sel_num;
    }
    if rq_get(o, n0, rk_toBlock) == 1 {
        let tof = rq_voff;
        let tn = rq_vn;
        if tof > n0 || tn > n0 - tof {
            return rpc_inv(); // never: rq_get's value lies in o
        }
        rpc_sel_tag(mem_sl(o, n0, tof, tn), tn);
        if rpc_bad == 1 {
            return rpc_inv();
        }
        to = rpc_sel_num;
    }
    if from > to {
        return rpc_fail(1, 32602, rm_badrange, 32);
    }
    if to > rs_head {
        to = rs_head;
        rpc_unav = RpcUnav.Unav;
    }
    if from > rs_head {
        rpc_unav = RpcUnav.Unav;
        rj_arr();
        rj_end_arr();
        return 0;
    }
    if wsub(to, from) > RPC_MAX_RANGE {
        return rpc_fail(1, 32602, rm_badrange, 32);
    }
    rj_arr();
    let b = from;
    let c = 0;
    while b <= to && c <= RPC_MAX_RANGE fuel 100001 {
        let s = rs_slot(b);
        if s != RS_NONE {
            if rjc_logs(s) == 0 {
                rpc_logs_block(s);
            }
        } else {
            rpc_unav = RpcUnav.Unav;    // a block the ring no longer (or never) held
        }
        b = wadd(b, 1);
        c = c + 1;
    }
    rj_end_arr();
    return 0;
}

// tempo's NATIVE_BALANCE_PLACEHOLDER (4242...42, 76 digits) as a word.
var rpc_native_dec: [u8; 80] = "4242424242424242424242424242424242424242424242424242424242424242424242424242";
var rpc_nat_w: [u8; 32];
// Ready once rpc_nat_w holds the placeholder word.
machine RpcNat {
    Unset, Ready;
    Unset -> Ready;
}
var rpc_nat_ok: RpcNat;
@total fn rpc_native_word() -> u64 {
    if rpc_nat_ok == RpcNat.Ready {
        return 0;
    }
    let i = 0;
    while i < 32 fuel 32 {
        rpc_nat_w[i] = 0;
        i = i + 1;
    }
    let k = 0;
    while k < 80 fuel 80 {
        let ch = rpc_native_dec[k];
        if ch < '0' {
            break;
        }
        let carry = ch - '0';
        let t = 0;
        while t < 32 fuel 32 {
            let j = 31 - t;
            if carry > 255 {
                return 0; // never: a carry is at most 9
            }
            let v = rpc_nat_w[j] * 10 + carry;
            rpc_nat_w[j] = v & 255;
            carry = v >> 8;
            t = t + 1;
        }
        k = k + 1;
    }
    rpc_nat_ok = RpcNat.Ready;
    return 0;
}

@total fn m_balance() -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    if rs_tmp == 0 {
        return rpc_inv(); // never: rpc_init maps it
    }
    let n0 = rpc_pl[0];
    if rq_hex(rq_param(0, n0), n0, rs_tmp, 20) != 20 {
        return rpc_inv();
    }
    if rpc_np >= 2 {
        let n1 = rpc_pl[1];
        rpc_sel_tag(rq_param(1, n1), n1);
        if rpc_bad == 1 {
            return rpc_inv();
        }
    }
    rpc_native_word();
    return rj_qty_be(rpc_nat_w, 32);
}

// The state block argument (param i, default latest) must be the head.
fn rpc_head_state(i: u64) -> u64 {
    if rs_have == RsHave.Empty {
        return rpc_fail(1, 32000, rm_nostate, 32);
    }
    if i < rpc_np && i < 64 {
        let ni = rpc_pl[i];
        let s = rpc_sel_id(rq_param(i, ni), ni);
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

// reth's -32001 "block not found: <number>" / "block not found: hash <hash>"
// for the block rpc_sel_id did not find.
fn rh_nf() -> u64 {
    pf_buf_init();
    let m = pf_cat(0, rm_pf_nf, 24);
    if rpc_sel_hash == 1 {
        m = pf_cat(m, rm_pf_hash, 8);
        if rs_tmp != 0 {
            m = pf_cat_hex(m, mem_sl(rs_tmp, 256, 0, 32), 32);
        }
    } else {
        m = pf_cat_qty(m, rpc_sel_num);
    }
    return pf_fail(1, 32001, m);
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
// Hist while the state is positioned at an older block (rh_goto), Head after rh_home.
machine RhOn {
    Head, Hist;
    Head -> Hist;
    Hist -> Hist;
    * -> Head;
}
var rh_on: RhOn;
// 1 once a request needs the process that roots the state: a read worker
// forked off r3's producer cannot position or prove its copy
// (node/rpc_proof_full.tl pf_ready sets it), so node/rpc_workers.tl's
// rwp_req hands the request to that process instead of answering it.
// Yes once this request needs the process that roots the state.
machine RpcMainNeed {
    No, Yes;
    No -> Yes;
    Yes -> Yes;
    * -> No;
}
var rpc_main_need: RpcMainNeed;
var rh_env: [u8; 256];          // the head's env, put back by rh_home
var rh_hf: u64;
var rpc_n_hist: u64;            // requests answered at an older block (stats)

// Positions the state at block b (slot s): 0 done, else 1 with the error set.
fn rh_goto(s: u64, b: u64) -> u64 {
    if b == rs_head {
        return 0;
    }
    if rh_on == RhOn.Hist || s == RS_NONE || b > rs_head || rs_head - b > pf_window() {
        return rpc_fail(1, 32000, rm_hist, 32);
    }
    let save = pn;
    if rpc_open(s) == 0 {
        pn = save;
        return rpc_fail(1, 32000, rm_hist, 32);
    }
    let hdr = fld(rpc_root, 0);
    let sr = fld(imp_inner(hdr), 3);
    if sr >= POOL || pl[sr] != 32 || pf_ready() != 0 || pf_goto(b, pool_span(sr, 32)) != 0 {
        pn = save;
        return rpc_fail(1, 32000, rm_hist, 32);
    }
    mem_copy(bufaddr(rh_env), imp_env, BE_SIZE);
    rh_hf = if_state_hf;
    imp_block_env(hdr);
    pn = save;
    rh_on = RhOn.Hist;
    rpc_n_hist = wadd(rpc_n_hist, 1);
    return 0;
}

fn rh_home() -> u64 {
    if rh_on == RhOn.Hist {
        mem_copy(imp_env, bufaddr(rh_env), BE_SIZE);
        if_state_hf = rh_hf;
        rh_on = RhOn.Head;
    }
    return pf_home();
}

var rpc_a20: [u8; 32];
var rpc_w1: [u8; 32];
var rpc_w2: [u8; 32];
@total fn rpc_addr0() -> u64 {
    if rpc_np < 1 {
        return 1;
    }
    let n0 = rpc_pl[0];
    if rq_hex(rq_param(0, n0), n0, bufaddr(rpc_a20), 20) != 20 {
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
        return rpc_fail(1, 32000, rm_nostate, 32);
    }
    if state_account(bufaddr(rpc_a20), bufaddr(rpc_w1), bufaddr(rpc_w2)) != IfRes.Ok {
        return rpc_fail(1, 32000, rm_nostate, 32);
    }
    if state_code(bufaddr(rpc_w2)) != IfRes.Ok {
        return rpc_fail(1, 32000, rm_nostate, 32);
    }
    // the code (state_code's if_code_len bytes at if_code) through the
    // error data buffer, which no answer uses
    let cl = if_code_len;
    if cl > RPC_EDATA_CAP {
        return rpc_fail(1, 32000, rm_nostate, 32); // never: code is far smaller
    }
    let cb = rpc_edata_mem();
    mem_copy(cb, if_code, cl);
    return rj_hex(mem_sl(cb, RPC_EDATA_CAP, 0, cl), cl);
}

fn m_storage() -> u64 {
    if rpc_addr0() != 0 || rpc_np < 2 {
        return rpc_inv();
    }
    let n1 = rpc_pl[1];
    if rq_word(rq_param(1, n1), n1, bufaddr(rpc_w1)) != 0 {
        return rpc_inv();
    }
    if rpc_head_state(2) != 0 {
        return 1;
    }
    if rpc_slot_known(bufaddr(rpc_a20), bufaddr(rpc_w1)) == 0 {
        return rpc_fail(1, 32000, rm_nostate, 32);
    }
    if state_sload(bufaddr(rpc_a20), bufaddr(rpc_w1), bufaddr(rpc_w2)) != IfRes.Ok {
        return rpc_fail(1, 32000, rm_nostate, 32);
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
        return rpc_fail(1, 32000, rm_nostate, 32);
    }
    if state_account(bufaddr(rpc_a20), bufaddr(rpc_w1), bufaddr(rpc_w2)) != IfRes.Ok {
        return rpc_fail(1, 32000, rm_nostate, 32);
    }
    let n1 = rpc_pl[1];
    if rpc_np >= 2 && rq_is_str(rq_param(1, n1), n1, rt_pending) == 1 {
        return rj_qty(rpool_pending_nonce(bufaddr(rpc_a20), if_nonce));
    }
    return rj_qty(if_nonce);
}

fn m_call(est: u64) -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    let n0 = rpc_pl[0];
    let o = rq_param(0, n0);
    if n0 == 0 || load8(o) != '{' {
        return rpc_inv();
    }
    // state and block overrides (node/rpc_override.tl)
    if rpc_np > 2 {
        let n2 = rpc_pl[2];
        if ro_parse_state(rq_param(2, n2), n2, rq_param(2, n2)) != 0 {
            return 1;
        }
    }
    if rpc_np > 3 {
        let n3 = rpc_pl[3];
        if ro_parse_block(rq_param(3, n3), n3, rq_param(3, n3)) != 0 {
            return 1;
        }
    }
    if rpc_head_state(1) != 0 {
        return 1;
    }
    if est == 1 {
        return rpc_eth_estimate(o, n0);
    }
    return rpc_eth_call(o, n0);
}

@total fn m_sha3() -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    if rs_tmp == 0 {
        return rpc_inv(); // never: rpc_init maps it
    }
    let n0 = rpc_pl[0];
    let d = rpc_edata_mem();
    let n = rq_hex(rq_param(0, n0), n0, d, 65536);
    if n == 4294967295 {
        return rpc_inv();
    }
    keccak256(d, n, rs_tmp);
    if rs_tmp == 0 {
        return rpc_inv(); // never: rpc_init maps it
    }
    return rj_hex(rs_tmp, 32);
}

var rpc_dec: [u8; 24];
@total fn m_net_version() -> u64 {
    let v = imp_chain;
    let k = 0;
    if v == 0 {
        rpc_dec[0] = '0';
        k = 1;
    }
    while v > 0 && k < 24 fuel 24 {
        rpc_dec[k] = '0' + v % 10;
        v = v / 10;
        k = k + 1;
    }
    let i = 0;
    while i < k / 2 && i < 12 fuel 12 {
        let j = wsub(wsub(k, 1), i);
        if j < 24 {
            let c = rpc_dec[i];
            rpc_dec[i] = rpc_dec[j];
            rpc_dec[j] = c;
        }
        i = i + 1;
    }
    return rj_str(bufaddr(rpc_dec), k);
}

@total fn m_raw_block(header_only: u64) -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    let n0 = rpc_pl[0];
    if header_only == 1 {
        rs_lean_ok = RsLean.Lean;
    } else {
        rs_lean_ok = RsLean.Full;
    }
    let s = rpc_sel_tag(rq_param(0, n0), n0);
    rs_lean_ok = RsLean.Full;
    if rpc_bad == 1 {
        return rpc_inv();
    }
    if s == RS_NONE {
        if rpc_sel_pend == RpcSelPend.Pending {
            return rpc_fail(1, 32001, rm_blocknf, 16);
        }
        return rj_null();
    }
    let rec = rs_rec(s);
    if header_only == 0 {
        let rn = load64(rec + 16);
        if rn > 268435456 {
            return rj_null(); // never: a stored block is far smaller
        }
        return rj_hex(rs_raw(s, rn), rn);
    }
    rs_pool_mark();
    if rpc_open(s) == 0 {
        rs_pool_release();
        return rj_null();
    }
    enc_init();
    enc_field(DEC_DEP, fld(rpc_root, 0));
    let n = wp;
    if n > ENC_CAP {
        rs_pool_release();
        return rj_null(); // never: enc keeps wp <= ENC_CAP
    }
    rj_hex(enc_at(0, n), n);
    rs_pool_release();
    return 0;
}

@grant(decode) fn m_raw_tx() -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    if rs_tmp == 0 {
        return rpc_inv(); // never: rpc_init maps it
    }
    let n0 = rpc_pl[0];
    if rq_hex(rq_param(0, n0), n0, rs_tmp, 32) != 32 {
        return rpc_inv();
    }
    if rs_tmp == 0 {
        return rpc_inv(); // never: rpc_init maps it
    }
    let s = rs_tx_by_hash(mem_sl(rs_tmp, 256, 0, 32));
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
    let n = wp;
    if n > ENC_CAP {
        rs_pool_release();
        return rj_null(); // never: enc keeps wp <= ENC_CAP
    }
    rj_hex(enc_at(0, n), n);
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
@total fn rf_fork_id(ts: Timestamp) -> u64 {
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
@total fn rf_name(w: u64) -> u64 {
    let i = 0;
    let k = 0;
    while k < w && k < 80 && i < 79 fuel 80 {
        let u = 0;
        while u < 8 && i < 79 && rf_names[i] != ' ' fuel 8 {
            i = i + 1;
            u = u + 1;
        }
        i = i + 1;
        k = k + 1;
    }
    let j = i;
    let u2 = 0;
    while u2 < 8 && j < 79 && rf_names[j] != ' ' fuel 8 {
        j = j + 1;
        u2 = u2 + 1;
    }
    if i > j || j > 80 {
        return rj_null(); // never: the names are words of rf_names
    }
    let len = j - i;
    return rj_str(mem_sl(bufaddr(rf_names), 80, i, len), len);
}

@total fn m_fork_schedule() -> u64 {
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
            rf_gh[i] = b & 255; // valid hex constants: b < 256
            i = i + 1;
        }
    } else {
        return rpc_fail(1, 32000, rm_nogenesis, 32);
    }
    if rs_have == RsHave.Empty {
        return rpc_fail(1, 32000, rm_nostate, 32);
    }
    rs_pool_mark();
    if rpc_open(rs_slot(rs_head)) == 0 {
        rs_pool_release();
        return rpc_fail(1, 32000, rm_nostate, 32);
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

// The varint at offset rf_p of the cl bytes at c (rf_p moves past it).
@total @span(c, cl) fn rf_varint(c: u64, cl: u64) -> u64 {
    let v = 0;
    let sh = 0;
    let q = rf_p;
    let t = 0;
    while q < cl && t < 10 fuel 10 {
        let b = load8(c + q);
        q = q + 1;
        rf_p = q;
        if sh < 57 {
            v = v | ((b & 127) << sh);
        } else {
            v = v | ((b & 1) << 63);
        }
        if (b & 128) == 0 {
            return v;
        }
        sh = sh + 7;
        if sh > 63 {
            return v;
        }
        t = t + 1;
    }
    return v;
}

@total fn rpc_no_cert() -> u64 {
    rpc_fail(0, 503, rm_nocert, 96);
    let n = 0;
    while n < 16 && rm_certw[n] != 0 fuel 16 {
        n = n + 1;
    }
    rpc_set_data(bufaddr(rm_certw), n);
    rpc_edata_str = 1;
    return 1;
}

// The certified block object of slot s (it has a certificate).
@total fn rpc_certified(s: u64) -> u64 {
    let rec = rs_rec(s);
    let co = load64(rec + 64);
    let cl = load64(rec + 72);
    let c = rs_at(s, co, cl);
    rf_p = 0;
    let ep = rf_varint(c, cl);
    let vw = rf_varint(c, cl);
    rf_varint(c, cl);
    rj_obj();
    rj_key(rk_epoch); rj_num(ep);
    rj_key(rk_view); rj_num(vw);
    rj_key(rk_digest);
    let dp = rf_p;
    if dp <= cl && cl - dp >= 32 {
        rj_hex(mem_sl(c, cl, dp, 32), 32);
    } else {
        rj_hex(rec + 32, 32);
    }
    rj_key(rk_certificate);
    rj_pre();
    rj_b('"');
    let i = 0;
    while i < cl && i < 1048576 fuel 1048576 {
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
@total fn rpc_latest_cert() -> u64 {
    if rs_have == RsHave.Empty {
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

@total fn m_get_finalization() -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    let n = rpc_pl[0];
    let a = rq_param(0, n);
    let s = RS_NONE;
    if rq_is_str(a, n, rt_latest) == 1 {
        s = rpc_latest_cert();
    } else if n > 0 && load8(a) == '{' && rq_get(a, n, rk_height) == 1 {
        let vo = rq_voff;
        let vn = rq_vn;
        if vo > n || vn > n - vo {
            return rpc_inv(); // never: rq_get's value lies in a
        }
        let d = mem_sl(a, n, vo, vn);
        let v = 0;
        let i = 0;
        while i < vn && i < 24 fuel 24 {
            let ch = load8(d + i);
            if ch < '0' || ch > '9' || v > 1844674407370955160 {
                return rpc_inv();
            }
            v = v * 10 + (ch - '0');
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

@total fn m_get_latest() -> u64 {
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
@run(report) @input @roots(report) @span(m, mn) @pre(mn <= 65536) fn rpc_extra(m: u64, mn: u64) -> u64 {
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
    // a validator's own methods (node/val_rpc.tl; node/rpc_sink_none.tl's
    // answers none)
    if mn <= 65536 && pl_sink_more(m, mn) == 1 {
        return 1;
    }
    return rpc_more(m, mn);
}

// ---- dispatch -----------------------------------------------------------------
@run(report) @input @roots(report) @span(m, mn) fn rpc_dispatch(m: u64, mn: u64) -> u64 {
    if mn > 65536 {
        return rpc_fail(1, 32601, rm_nometh, 24); // no method name is this long
    }
    // a validator's front worker (node/rpc_pool.tl rfr_dispatch)
    if rfr_ph != 0 { return rfr_dispatch(m, mn); }
    if rq_eq(m, mn, rn_chainId) == 1 { return rj_qty(imp_chain); }
    if rq_eq(m, mn, rn_blockNumber) == 1 {
        if rs_have == RsHave.Empty { rpc_unav = RpcUnav.Unav; return rj_qty(0); }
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
    return rpc_fail(1, 32601, rm_nometh, 24);
}

// rpc_unav's checks (rpc_one): the result written from rj offset p is JSON
// null (a block, transaction or receipt this node does not hold: evicted,
// not imported yet, or unknown to every node; the balancer's other node
// tells which).
@total fn rpc_null_at(p: u64) -> u64 {
    let e = rj_n;
    if p > RJ_CAP || e > RJ_CAP || e != wadd(p, 4) || p + 4 > RJ_CAP {
        return 0;
    }
    let m = rj_mem();
    if mem_ld8(m, RJ_CAP, p) == 'n' && mem_ld8(m, RJ_CAP, p + 1) == 'u' && mem_ld8(m, RJ_CAP, p + 2) == 'l' && mem_ld8(m, RJ_CAP, p + 3) == 'l' {
        return 1;
    }
    return 0;
}

// The params name the "pending" tag: tempo answers it from its own
// mempool, which a follower does not have.
@total @span(a, n) fn rpc_pending_at(a: u64, n: u64) -> u64 {
    if n < 9 {
        return 0;
    }
    let last = n - 9;
    let i = 0;
    while i <= last && i < 268435456 fuel 268435456 {
        if i > n || 9 > n - i {
            return 0;    // never: i <= n - 9
        }
        let w = mem_sl(a, n, i, 9);
        if mem_ld8(w, 9, 0) == 34 && mem_ld8(w, 9, 1) == 'p' && mem_ld8(w, 9, 2) == 'e' && mem_ld8(w, 9, 3) == 'n' && mem_ld8(w, 9, 4) == 'd' && mem_ld8(w, 9, 5) == 'i' && mem_ld8(w, 9, 6) == 'n' && mem_ld8(w, 9, 7) == 'g' && mem_ld8(w, 9, 8) == 34 {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// The error set is one an archive node would not give: an unknown method,
// a block not found (past this node's head), the proof window, or state,
// a block or a log range this node does not keep.
// rm_hist, rm_nostate and rm_unknown_block as C-string keys (rq_eq), as
// rm_inv_k is rm_inv's.
var rm_hist_k: [u8; 32] = "historical state unavailable";
var rm_nostate_k: [u8; 32] = "state unavailable";
var rm_unknown_block_k: [u8; 24] = "unknown block";
@total fn rpc_err_unav() -> u64 {
    if rpc_eneg == 1 && (rpc_ecode == 32601 || rpc_ecode == 32001) {
        return 1;
    }
    if rpc_eneg == 0 && rpc_ecode == 4444 {
        return 1;
    }
    if rpc_eneg == 1 && rpc_ecode == 32000 {
        let en = rpc_emsg_n;
        if rpc_emsg == 0 || en > 4096 {
            return 0;
        }
        let e = mem_sl(rpc_emsg, 4096, 0, en);
        if rq_eq(e, en, rm_hist_k) == 1 || rq_eq(e, en, rm_nostate_k) == 1 || rq_eq(e, en, rm_unknown_block_k) == 1 {
            return 1;
        }
    }
    return 0;
}

// One request object at a..ae, appended to the response.
var rpc_null_id: [u8; 8] = "null";
@span(a, n) @pre(n <= 268435456) fn rpc_one(a: u64, n: u64) -> u64 {
    rpc_n_req = wadd(rpc_n_req, 1);
    let pi = rq_ws_i(a, n, 0);
    let ok = 0;
    if pi < n && load8(a + pi) == '{' {
        ok = 1;
    }
    rj_obj();
    rj_key(rk_jsonrpc); rj_strz(rk_v20);
    rj_key(rk_id);
    let idw = 0;
    if ok == 1 && rq_get(a, n, rk_id) == 1 {
        let io = rq_voff;
        let il = rq_vn;
        if io <= n && il <= n - io && il <= 67108864 {
            rj_json(mem_sl(a, n, io, il), il);
            idw = 1;
        }
    }
    if idw == 0 {
        rj_json(bufaddr(rpc_null_id), 4);
    }
    let mark = rj_n;
    rpc_eneg = 0;
    rpc_ecode = 0;
    rpc_edata_on = 0;
    let r = 1;
    let mo = 0;
    let mv = 0;
    if ok == 1 && rq_get(a, n, rk_method) == 1 {
        mo = rq_voff;
        mv = rq_vn;
    }
    if ok == 0 || mv < 2 || mo > n || mv > n - mo {
        rpc_fail(1, 32600, rm_invreq, 24);
    } else if mo >= n || load8(a + mo) != '"' {
        rpc_fail(1, 32600, rm_invreq, 24);
    } else {
        let mn = mv - 2;
        let m = mem_sl(a, n, mo + 1, mn);
        rpc_np = 0;
        let pok = 1;
        let po0 = 0;
        let pn0 = 0;
        if rq_get(a, n, rk_params) == 1 {
            po0 = rq_voff;
            pn0 = rq_vn;
            if po0 > n || pn0 > n - po0 || pn0 == 0 {
                pok = 0; // never: rq_get's value lies in a
                po0 = 0;
                pn0 = 0;
            }
        }
        let pn = pn0;
        let pp = mem_sl(a, n, po0, pn);
        if pn > 0 {
            if load8(pp) == '[' {
                pok = rpc_params(pp, pn);
            } else if pn != 4 || load8(pp) != 'n' {
                pok = 0;
            }
        }
        if pok == 0 {
            rpc_inv();
        } else {
            rj_key(rk_result);
            ro_reset();
            if rpc_pending_at(pp, pn) == 1 {
                rpc_unav = RpcUnav.Unav;
            }
            let pr = rj_n;
            // node/rpc_memo.tl: a kept answer, else dispatch and keep it
            if rjm_try(m, mn, pp, pn) == 1 {
                r = 0;
            } else {
                let p0 = rj_n;
                rpc_ierr = 0;
                r = rpc_dispatch(m, mn);
                if rpc_ierr == 1 {
                    // a guard failed under the method (rpc_internal): its
                    // partial answer is dropped and never kept
                    rpc_ierr = 0;
                    r = 1;
                    rpc_edata_on = 0;
                    rpc_fail(1, 32603, rm_internal, 16);
                }
                if r == 0 {
                    rjm_put(p0);
                }
            }
            rjm_kc = 0;
            rh_home();
            if r == 0 && rpc_null_at(pr) == 1 {
                rpc_unav = RpcUnav.Unav;
            }
        }
    }
    if rj_full == 1 {
        rj_full = 0;
        r = 1;
        rpc_fail(1, 32008, rm_toobig, 24);
        rpc_set_data(bufaddr(rm_toobig_d), 31);
        rpc_edata_str = 1;
    }
    if r != 0 {
        if rpc_err_unav() == 1 {
            rpc_unav = RpcUnav.Unav;
        }
        rpc_n_err = wadd(rpc_n_err, 1);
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
        let en = rpc_emsg_n;
        if en > 4096 {
            en = 4096; // never: rpc_fail_buf keeps 4096 at most
        }
        let em = en;
        rj_key(rk_message); rj_str(mem_sl(rpc_emsg_mem(), 4096, 0, em), em);
        if rpc_edata_on == 1 {
            let dn = rpc_edata_n;
            if dn > RPC_EDATA_CAP {
                dn = RPC_EDATA_CAP; // never: rpc_set_data keeps RPC_EDATA_CAP at most
            }
            let dl = dn;
            let dd = mem_sl(rpc_edata_mem(), RPC_EDATA_CAP, 0, dl);
            rj_key(rk_data);
            if rpc_edata_str == 1 {
                rj_str(dd, dl);
            } else if rpc_edata_str == 2 {
                rj_json(dd, dl);
            } else {
                rj_hex(dd, dl);
            }
        }
        rj_end_obj();
    }
    rj_end_obj();
    return 0;
}

// A request body a..a+n (one object or a batch) into rj/rj_n.
@span(a, n) fn rpc_handle(a: u64, n: u64) -> u64 {
    rj_init();
    rpc_unav = RpcUnav.Avail;
    rpc_req_base = 0;
    if n > 268435456 {
        // never: a request body is far smaller (rh_serve's RH_BUF)
        rpc_one(a, 0);
        return 0;
    }
    let pi = rq_ws_i(a, n, 0);
    if pi < n && load8(a + pi) == '[' {
        let c = rq_elems(a + pi, n - pi);
        if c == 4294967295 || c == 0 {
            rpc_one(a + pi, 0);
            return 0;
        }
        // a batch's raw transactions go to the sender recovery workers
        // first (node/rpc_pool.tl rpool_prefetch)
        rpool_prefetch(a + pi, n - pi);
        // rq_elems' arrays are reused by every request: walk the batch by
        // skipping value by value instead
        rj_arr();
        let q = rq_ws_i(a, n, pi + 1);
        let i = 0;
        while i < c && i < 1048576 fuel 1048576 {
            let ve = rq_skip_i(a, n, q);
            if ve < q || ve > n || q > n {
                break; // never: rq_elems read every element
            }
            let vn = ve - q;
            rpc_one(mem_sl(a, n, q, vn), vn);
            q = rq_ws_i(a, n, ve);
            if q < n && load8(a + q) == ',' {
                q = rq_ws_i(a, n, q + 1);
            }
            i = i + 1;
        }
        rj_end_arr();
        return 0;
    }
    rpc_one(a, n);
    return 0;
}

// A "J <json>" line (ip after the tag): answered as "rpc <json>" on stdout.
fn rpc_line() -> u64 {
    rpc_init();
    skip_sp();
    let s = ip;
    let e = s;
    while e < in_len && e < IN_CAP && inb[e] != '\n' fuel IN_CAP {
        e = e + 1;
    }
    ip = e;
    if s > e {
        return 0; // never: ip only moves forward
    }
    let len = e - s;
    rpc_handle(mem_sl(bufaddr(inb), IN_CAP, s, len), len);
    put('r'); put('p'); put('c'); put(' ');
    let m = rj_mem();
    let i = 0;
    while i < rj_n && i < RJ_CAP fuel RJ_CAP {
        put(load8(m + i));
        i = i + 1;
    }
    put('\n');
    flush();
    return 0;
}

unitless rpc_root "the pool slot of the decoded block (the root node of its decoded tree), not a trie root";
unitless m_block_by.by_hash "a 0/1 flag: select the block by hash rather than by number, not a hash";
unitless m_count_by.by_hash "a 0/1 flag: select the block by hash rather than by number, not a hash";
unitless m_uncles_by.by_hash "a 0/1 flag: select the block by hash rather than by number, not a hash";
unitless m_tx_by_idx.by_hash "a 0/1 flag: select the block by hash rather than by number, not a hash";

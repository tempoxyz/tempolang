// xe_fin.tl: the JSON-RPC store's side of xe's finalization, prefix xfh_
// (and xfw_). Each block the voter commits goes to the store (node/
// val_rpc.tl vt_committed -> node/rpc.tl rpc_after_block), which took
// every transaction's hash by encoding it again and hashing it. A block
// of xe's own goes there with its transaction hashes from its records
// instead (xfh_load, from src-tl/xe/xe_pipe.tl xfn_hashes: each the hash
// of the raw bytes the block holds), which node/rpc.tl rs_fill takes
// (xfh_get); a peer's block, or one the old path built, is hashed there as
// before. Every XFW_SAY_MS the validator prints
//   node: xfh hashes kept/not <blocks>/<blocks>
// (blocks filed with their records' hashes and without).

const XFW_SAY_MS = 10000;

// The committed block's transaction hashes (xfh_load), for rs_fill.
const XFH_B = 2097152;           // IMP_MAX_TX * 32
const XFH_NONE = 18446744073709551615;
var xfh_h: [u8; XFH_B];
var xfh_n: u64;                  // their count, XFH_NONE none
var xfh_num: u64;                // the block's number
var xfh_n_hit: u64;              // blocks filed with them, without
var xfh_n_miss: u64;
var xfw_said: u64;               // the next stats line (ms)

// node/val_rpc.tl vt_committed: committed block d32 (number num)'s
// transaction hashes from its records, when it is xe's own (xfn_hashes),
// else none.
@span(d32, 32) fn xfh_load(d32: u64, num: u64) -> u64 {
    let n = xfn_hashes(d32, mem_sl(bufaddr(xfh_h), XFH_B, 0, XFN_HKB));
    xfh_n = n;
    xfh_num = num;
    if n == XFN_NONE {
        xfh_n = XFH_NONE;
        xfh_n_miss = wadd(xfh_n_miss, 1);
        return 0;
    }
    xfh_n_hit = wadd(xfh_n_hit, 1);
    return 1;
}

// None kept (node/val_rpc.tl vr_anchor).
fn xfh_clear() -> u64 {
    xfh_n = XFH_NONE;
    return 0;
}

// node/rpc.tl rs_fill: block num's transaction k (of ntx) hash into out32
// when xfh_load kept that block's: 1, else 0.
@span(out32, 32) fn xfh_get(num: u64, ntx: u64, k: u64, out32: u64) -> u64 {
    if xfh_n != ntx || xfh_num != num || k >= ntx || k >= IMP_MAX_TX {
        return 0;
    }
    mem_copy(out32, mem_sl(bufaddr(xfh_h), XFH_B, k * 32, 32), 32);
    return 1;
}

// node/val_rpc.tl vr_poll and vr_poll_until: the stats line when due.
fn xfw_drain() -> u64 {
    let now = imp_now_ms();
    if now >= xfw_said {
        if xfw_said != 0 {
            xfh_line();
        }
        xfw_said = wadd(now, XFW_SAY_MS);
    }
    return 0;
}

var xfh_m_line: [u8; 32] = "node: xfh hashes kept/not ";
fn xfh_line() -> u64 {
    vga_puts(bufaddr(xfh_m_line), 32);
    put_num(xfh_n_hit);
    put('/');
    put_num(xfh_n_miss);
    put(10);
    flush();
    return 0;
}

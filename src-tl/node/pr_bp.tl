// node/pr_bp.tl: the build's block parts (TL_BP=1, "I 1" on the node
// input): the block this validator proposes now leaves for its tempolang
// peers as it executes, through node/val_glue.tl's vg_bp_open / vg_bp_emit /
// vg_bp_close / vg_bp_abort (net/bparts.tl's parts on channel 6), so a peer
// holds most of it before the channel 3 block comes. Linked into the
// validator only (scripts/node-devnet/build-validator.sh, with net/bparts.tl,
// ahead of the glue it calls); every other build that links node/import.tl and
// node/propose.tl links node/pr_bp_none.tl's no-ops (node/sources.sh
// BP_HOOK).
//
// The calls (node/propose.tl and node/import.tl hold only these):
//   pb_open(view, ts_ms)  pr_end, before its first pr_build: the parent is
//     loaded (imp_p_*) and the glue set the consensus context, fee
//     recipient and extra data; opens only while node_propose builds the
//     block it proposes now (pb_now, the glue's), never for the
//     speculative build, a forked child (vg_bp_open's pid check) or the
//     pipelined path's provisional builds (they call pr_build alone).
//   pb_tick(k)  node/import.tl imp_b_clock, the build's deadline check at
//     the top of tx k of imp_execute1's loop (a skipping build with a
//     deadline, once a transaction ran and while none was cut; pr_build
//     gives a streaming build a deadline), while imp_bp_on and k reached
//     imp_bp_k: pr_sel[0..k) have executed or been left out (a later cut
//     only ends the block), so they are emitted
//     every PB_TXS transactions or PB_MS ms, and the part filling goes
//     out every PB_FLUSH_MS ms; until part 0 went out, at every tick
//     (every PB_STEP transactions), so it leaves with the first executed
//     ones rather than PB_MS into the build (a short block's stream led
//     its channel 3 block by about its execution less PB_MS).
//   pb_built(e)  pr_build, after imp_execute and before it compacts pr_sel:
//     e == 0 emits the rest; else the stream is aborted.
//   pb_again(view, ts_ms)  pr_end's retry round, before it executes again:
//     aborted, opened again for the same view.
//   pb_abort()  pr_end's fallback (pr_build_retry) and failures.
//   pb_close(out)  pr_end's success: the final part with the sealed
//     block's digest, only when the stream carried exactly pr_sel's
//     pr_nsel transactions; else aborted.
//   pb_end()  the glue, after node_propose's build: a stream still open
//     is aborted.
//
// TL_BP_CUT=<n> (tests/node/tlnet/bp.sh): of the streams whose first part
// went out before the build ended (the e-th such, counted from 1), with
// c = (e + this validator's index) % (n + 1), each with c == 1 is cut there
// as a retry round cuts it and left aborted (a miss), each with c == 0 cut,
// opened again and its executed transactions emitted again (a hit), the
// rest not cut (n = 1: every such stream is cut, by turns each way); the
// block is sealed and broadcast as always.

const PB_STEP = 64;                // imp_bp_k's stride (transactions)
const PB_TXS = 512;                // emit after this many transactions ...
const PB_MS = 10;                  // ... or this many ms
const PB_FLUSH_MS = 20;            // a part goes out at least this often

var pb_now: u64;                   // 1: node_propose builds the block it proposes now (the glue)
var pb_try: u64;                   // 1: this pr_end's build streams
var pb_live: u64;                  // 1: its stream is open
var pb_pid: u64;
var pb_view: u64;
var pb_ts: u64;
var pb_k: u64;                     // pr_sel[0..pb_k) emitted
var pb_t: u64;                     // the last emit (ms)
var pb_tf: u64;                    // the last part out (ms)
var pb_si: u64;                    // vg_bp_si then
var pb_cfg: u64;
var pb_cut: u64;                   // TL_BP_CUT
var pb_force: u64;                 // 1: this stream may be cut (TL_BP_CUT)
var pb_n_elig: u64;                // streams that could be cut
var pb_n_open: u64;
var pb_n_close: u64;
var pb_n_abort: u64;
var pb_n_again: u64;
var pb_n_cut: u64;
var pb_k_cut: [u8; 16] = "TL_BP_CUT=";
var pb_m: [u8; 48] = " bp build open/close/abort/again/cut ";

@total fn pb_ms() -> u64 {
    return imp_now_us() / 1000;
}

// The stream is gone (closed or aborted): the loop stops calling.
@total fn pb_off() -> u64 {
    pb_live = 0;
    imp_bp_on = 0;
    return 0;
}

// Opens the stream (vg_bp_open's env from the build's context).
fn pb_start(view: u64, ts_ms: u64) -> u64 {
    if vg_bp_open(view, ts_ms) != 1 {
        return pb_off();
    }
    pb_live = 1;
    pb_k = 0;
    pb_t = pb_ms();
    pb_tf = 0;
    pb_si = 0;
    imp_bp_k = PB_STEP;
    imp_bp_on = 1;
    return 1;
}

fn pb_open(view: u64, ts_ms: u64) -> u64 {
    pb_try = 0;
    pb_force = 0;
    if pb_live == 1 {
        pb_abort();
    }
    if pb_now == 0 || vg_bp != 1 {
        return 0;
    }
    if pb_cfg == 0 {
        pb_cfg = 1;
        pb_cut = imp_env(bufaddr(pb_k_cut), 10, 0);
    }
    if pb_start(view, ts_ms) == 0 {
        return 0;
    }
    pb_try = 1;
    pb_pid = nd_getpid();
    pb_view = view;
    pb_ts = ts_ms;
    pb_n_open = wadd(pb_n_open, 1);
    if pb_cut > 0 {
        pb_force = 1;
    }
    return 1;
}

fn pb_abort() -> u64 {
    if pb_live == 0 {
        return 0;
    }
    pb_off();
    pb_n_abort = wadd(pb_n_abort, 1);
    return vg_bp_abort();
}

fn pb_again(view: u64, ts_ms: u64) -> u64 {
    if pb_try == 0 {
        return 0;
    }
    pb_abort();
    pb_n_again = wadd(pb_n_again, 1);
    if view != pb_view || ts_ms != pb_ts || pb_start(view, ts_ms) == 0 {
        pb_try = 0;
        return 0;
    }
    return 1;
}

// pr_sel[pb_k..k) executed: emitted; a part due by time goes out. 0 when the
// stream is gone.
fn pb_emit(k: u64, now: u64) -> u64 {
    if nd_getpid() != pb_pid {
        return pb_off();             // a forked child never sends
    }
    if k > pb_k && vg_bp_emit(pb_k, k) == 0 {
        pb_abort();
        return pb_off();
    }
    pb_k = k;
    pb_t = now;
    if vg_bp_si != pb_si {
        pb_si = vg_bp_si;
        pb_tf = now;
    }
    if vg_bp_son == 1 && vg_bp_sk > 0 && wsub(now, pb_tf) >= PB_FLUSH_MS {
        if vgb_bp_flush(0, bufaddr(vga_bp_z32)) == 0 {
            pb_abort();
            return pb_off();
        }
        pb_si = vg_bp_si;
        pb_tf = now;
    }
    if pb_force == 1 && vg_bp_si > 0 {
        pb_force = 0;
        pb_n_elig = wadd(pb_n_elig, 1);
        let n = pb_cut;
        let m = 1001;
        if n < 1000 {
            m = n + 1;
        }
        let c = wadd(pb_n_elig, vd_me) % m;
        if c <= 1 {
            pb_cut1(k, c);
        }
    }
    return pb_live;
}

// TL_BP_CUT: the stream cut as a retry round cuts it (c == 0: opened again).
fn pb_cut1(k: u64, c: u64) -> u64 {
    pb_n_cut = wadd(pb_n_cut, 1);
    pb_abort();
    if c != 0 {
        pb_try = 0;
        return 0;
    }
    if pb_start(pb_view, pb_ts) == 0 {
        pb_try = 0;
        return 0;
    }
    if k > 0 && vg_bp_emit(0, k) == 0 {
        pb_abort();
        return pb_off();
    }
    pb_k = k;
    return 1;
}

fn pb_tick(k: u64) -> u64 {
    imp_bp_k = wadd(k, PB_STEP);
    if pb_live == 0 {
        return pb_off();
    }
    let now = pb_ms();
    if vg_bp_si != 0 && wsub(k, pb_k) < PB_TXS && wsub(now, pb_t) < PB_MS {
        return 1;
    }
    return pb_emit(k, now);   // part 0 at the first tick that has a transaction for it
}

fn pb_built(e: u64) -> u64 {
    if pb_live == 0 || imp_bp_on == 0 {
        return 0;
    }
    if e != 0 {
        return pb_abort();
    }
    return pb_emit(pr_nsel, pb_ms());
}

@span(out, 32) fn pb_close(out: u64) -> u64 {
    pb_try = 0;
    if pb_live == 0 {
        return 0;
    }
    if nd_getpid() != pb_pid || vg_bp_stot != pr_nsel {
        return pb_abort();
    }
    pb_off();
    if vg_bp_close(out) == 1 {
        pb_n_close = wadd(pb_n_close, 1);
        return 1;
    }
    return 0;
}

fn pb_end() -> u64 {
    pb_now = 0;
    pb_try = 0;
    return pb_abort();
}

// The stat line's sender counts (vg_bp_stats, TL_BP=1).
fn pb_stats() -> u64 {
    if vg_bp != 1 {
        return 0;
    }
    na_eputs(bufaddr(pb_m), 37);
    na_enum(pb_n_open);
    na_eput(47);
    na_enum(pb_n_close);
    na_eput(47);
    na_enum(pb_n_abort);
    na_eput(47);
    na_enum(pb_n_again);
    na_eput(47);
    na_enum(pb_n_cut);
    return 0;
}

// Stub node hooks of drivers/sx_validator.tl (no execution): node_verify
// checks the proposed block from channel 3 (sb_* store: hash, parent and
// TempoConsensusContext), node_certify accepts, node_propose builds nothing
// (a view we lead times out and is nullified), node_finalized prints
// "F <view> <digest>" (" *" when our finalize vote is in it). node_start
// loads nothing (the genesis digest stays zero). A re-proposal of the
// epoch's boundary block (payload = parent, the block at the epoch's last
// height) is valid. node_sync asks for no catch-up (no tip).
// src-tl/node/val_glue.tl replaces this file to run the validator on the
// full state.

fn node_start(gen: u64) -> u64 {
    return 0;
}

// No validator config to read peer addresses from.
fn node_peer_addr(key: u64) -> u64 {
    return U64_ALL;
}

// No validator config to read the active validators from.
fn node_active(out: u64) -> u64 {
    return 0;
}

var vd_lpk: [u8; 32];

fn node_propose(parent: u64, view: u64, ts_ms: u64, out: u64) -> u64 {
    return 0;
}

fn node_verify(parent: u64, digest: u64) -> u64 {
    let e = sb_find(digest);
    if e == U64_ALL {
        vd_wantv = vd_wantv + rv_want(digest, sx_now[0] + vd_fetch);
        return 2;
    }
    // the epoch's boundary block re-proposed in a later view (commonware
    // marshal: no block past an epoch's last height)
    if ep_len != 0 && ns_eq(digest, parent, 32) == 1 && sb_num[e] == ep_last(sx_hook_epoch) {
        vd_ver_ok = vd_ver_ok + 1;
        return 1;
    }
    let ok = 1;
    if ns_eq(sb_parent + 32 * e, parent, 32) == 0 {
        ok = 0;
    }
    if sb_ctx[e] == 0 {
        ok = 0;
    } else {
        if sb_epoch[e] != sx_hook_epoch || sb_view[e] != sx_hook_view || sb_pview[e] != sx_hook_parent_view {
            ok = 0;
        }
        if sx_participant_pk(sx_hook_leader, bufaddr(vd_lpk)) != 1 || ns_eq(bufaddr(vd_lpk), sb_prop + 32 * e, 32) == 0 {
            ok = 0;
        }
    }
    if ok == 1 {
        vd_ver_ok = vd_ver_ok + 1;
    } else {
        vd_ver_no = vd_ver_no + 1;
    }
    return ok;
}

fn node_certify(digest: u64) -> u64 {
    return 1;
}

fn node_sync(tip: u64, now: u64) -> u64 {
    return 0;
}

fn node_sync_commit(digest: u64, h: u64, epoch: u64, view: u64, cert: u64, certlen: u64) -> u64 {
    return 0;
}

fn node_sync_later(vep: u64, later: u64, now: u64) -> u64 {
    return 0;
}

fn node_floor(e: u64) -> u64 {
    return 0;
}

fn node_logs(e: u64) -> u64 {
    return 0;
}

fn node_boundary(e: u64, d: u64, x: u64, cap: u64) -> u64 {
    return 0;
}

fn node_block(digest: u64, bytes: u64, len: u64) -> u64 {
    return 0;
}

// No state to snapshot.
// Between network polls (val_glue: serves the JSON-RPC, node/val_rpc.tl).
fn node_idle(now: u64) -> u64 {
    return 0;
}

// A transaction a tempolang peer gossiped (channel 6): no pool here.
fn node_tx_in(p: u64, n: u64) -> u64 {
    return 0;
}

fn node_stop(path: u64) -> u64 {
    return 0;
}

fn node_finalized(digest: u64, epoch: u64, view: u64, cert: u64, certlen: u64) -> u64 {
    vd_fin = vd_fin + 1;
    let s = sx_slot(view);
    let mine = 0;
    if s != SX_W * SX_NI && sv_myfin[s] != 0 {
        mine = 1;
        vd_fin_mine = vd_fin_mine + 1;
    }
    put('F');
    put(' ');
    put_num(view);
    put(' ');
    vd_puthex(digest, 32);
    if mine == 1 {
        put(' ');
        put('*');
    }
    put(10);
    flush();
    return 0;
}

@legacy;

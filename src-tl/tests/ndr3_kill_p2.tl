// ndr3_kill_p2.tl: SIGKILL of the ndb_r3 relay while main r3 waits in phase 2
// for the external owner's storage root (r3_phase2 -> r3x_root -> ndr_root).
//
// Main r3's worker is a sibling of the relay (not ndr_ppid), so if the relay
// dies abnormally it becomes a zombie until ndr_ppid reaps it. r3_root must
// fail cleanly with R3Err.Ext (nonzero) instead of deadlocking forever.

var kp_hk: [u8; 32];
var kp_slot: [u8; 32];
var kp_val: [u8; 32];
var kp_zero: [u8; 32];
var kp_out: [u8; 32];

@span(hs32, 32, v32, 32) fn ndb_base_at(i: u64, hs32: u64, v32: u64) -> u64 {
    return 0;
}

@span(slot32, 32, val32, 32) fn r3x_put(slot32: u64, val32: u64) -> u64 {
    if ndr_put(slot32, val32) != NdrErr.Ok {
        return 1;
    }
    return 0;
}

fn r3x_close(bn: u64) -> u64 {
    if ndr_close(bn) != NdrErr.Ok {
        return 1;
    }
    return 0;
}

fn r3x_wipe() -> u64 {
    if ndr_wipe() != NdrErr.Ok {
        return 1;
    }
    return 0;
}

// The relay gone: r3's producer asks while it waits on its workers, and
// only it (the relay's parent) can reap it (state_disk3_ndb.tl's seam).
@total fn r3x_dead() -> u64 {
    return ndr_dead();
}

@span(out32, 32) fn r3x_root(bn: u64, out32: u64) -> u64 {
    if ndr_root(bn, out32) != NdrErr.Ok {
        return 1;
    }
    return 0;
}

fn kp_mix(a: u64, b: u64) -> u64 {
    let z = wadd(wmul(a, 0x9E3779B97F4A7C15), wmul(b, 0xBF58476D1CE4E5B9));
    z = wmul(z ^ (z >> 30), 0xBF58476D1CE4E5B9);
    z = wmul(z ^ (z >> 27), 0x94D049BB133111EB);
    return z ^ (z >> 31);
}

@span(p, 32) fn kp_set(p: u64, a: u64, b: u64) -> u64 {
    pf_w64(p, 32, 0, kp_mix(a, b));
    pf_w64(p, 32, 8, kp_mix(b, wadd(a, 13)));
    pf_w64(p, 32, 16, a);
    pf_w64(p, 32, 24, b);
    return 0;
}

fn main() -> u64 {
    kp_set(bufaddr(kp_hk), 1, 0x4e4f4e4345);
    pf_zero(bufaddr(kp_zero), 32);

    // Start ndb_r3 relay first (before main r3_start).
    if ndr_init() != NdrErr.Ok {
        exit(2);
    }
    ndr_config_w(2);
    if ndr_start(0, 0) != NdrErr.Ok {
        exit(3);
    }
    if ndr_base_root(bufaddr(kp_out)) != NdrErr.Ok {
        exit(4);
    }

    // Start main r3 in external-owner mode wired to ndb_r3.
    r3_config_xown(2, bufaddr(kp_hk));
    r3p_empty_on();
    if r3_start(2, 0, 4096) != 0 {
        if ndr_stop() != NdrErr.Ok { exit(9); }
        exit(5);
    }

    let p = r3_prod(0);
    // Block 0: create external account and write 16 slots -> must succeed.
    r3_acct(p, bufaddr(kp_hk), 1, bufaddr(kp_zero), bufaddr(kp_zero), bufaddr(kp_zero));
    let i = 0;
    while i < 16 fuel 16 {
        kp_set(bufaddr(kp_slot), 10, i);
        kp_set(bufaddr(kp_val), 20, wadd(i, 1));
        r3_slot(p, bufaddr(kp_hk), bufaddr(kp_slot), bufaddr(kp_val));
        i = i + 1;
    }
    r3_close(p, 0);
    if r3_root(0, bufaddr(kp_out)) != 0 {
        r3_stop(p);
        if ndr_stop() != NdrErr.Ok { exit(9); }
        exit(6);
    }

    // Block 1: enqueue 40,000 writes so the relay is still processing block 1
    // when r3_close(p, 1) returns, then SIGKILL the relay before it posts root 1.
    let j = 0;
    while j < 40000 fuel 40000 {
        kp_set(bufaddr(kp_slot), 100, j);
        kp_set(bufaddr(kp_val), 200, wadd(j, 1));
        r3_slot(p, bufaddr(kp_hk), bufaddr(kp_slot), bufaddr(kp_val));
        j = j + 1;
    }
    r3_close(p, 1);
    let rpid = ndr_pid();
    r3s_kill(rpid, 9);

    // Must return R3Err.Ext (nonzero) quickly rather than deadlocking in phase 2.
    let rc = r3_root(1, bufaddr(kp_out));
    put('n'); put('d'); put('r'); put('3'); put('_'); put('k'); put('i'); put('l'); put('l'); put('_'); put('p'); put('2');
    put(' '); put('r'); put('c'); put('='); put_num(rc); put(10);
    flush();

    r3_stop(p);
    if ndr_stop() != NdrErr.Ok { exit(9); }
    if rc == 0 {
        // Should not have succeeded if relay was killed before posting; retry or fail.
        exit(7);
    }
    return 0;
}

// An XRANGE (r3_xrange): only disk3's seam publishes one, so here it is a
// wiring error, r3's R3Err.Ext rather than a root without its writes.
@total fn r3x_range(off: u64, n: u64) -> u64 {
    return r3_xfail(10);
}

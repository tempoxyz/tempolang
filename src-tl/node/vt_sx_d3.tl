// node/vt_sx_d3.tl: the streamed verify's child on disk3 (node/vt_sx.tl):
// the store's forked child (node/state_disk3_kid.tl, session D3cKid: one at
// a time), armed on the stream's parent P with kind 2 (a streamed verify;
// a speculative build's take refuses it), claimed by the child at once,
// parked here and released (d3c_reaped) once the child is reaped.
// scripts/node-devnet/build-validator.sh links it with disk3, else
// node/vt_sx_nokid.tl.

// Forks the child on P (p32; the validator stands at P with no block open):
// its pid, 0 when the store refused or the fork failed.
@span(p32, 32) fn vsk_fork(p32: u64) -> u64 {
    let a = d3c_arm(p32);
    if a == 0 {
        return 0;
    }
    flush();
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if pid == 0 {
        d3c_claim(a);
        return vsx_child();         // it exits
    }
    if pid >= 9223372036854775808 {
        d3c_unarm(a);
        return 0;
    }
    d3c_park(a, pid);
    d3c_kind_set(2);
    return pid;
}

// The child reaped (or killed and reaped): its slot free for the next arm.
// Budget: today's static bound, ratchets down (d3c_reaped's unpin).
@insns(577)
fn vsk_done() -> u64 {
    if d3c_kind_of() == 2 {
        d3c_reaped();
    }
    return 0;
}

// 1 when its write set may load (nothing off its path committed meanwhile).
@insns(14) @total fn vsk_ws_ok() -> u64 {
    return d3c_ws_ok();
}

// The child's open block's write set at out (cap bytes): its length, or
// 2^64 - 1 (node/state_disk3_kid.tl ovl_dump of the block, not sealed).
fn vsk_dump(out: u64, cap: u64) -> u64 {
    return ovl_dump(0, out, cap);
}

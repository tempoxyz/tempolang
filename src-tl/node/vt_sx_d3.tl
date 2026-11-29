// node/vt_sx_d3.tl: the streamed verify's child on disk3 (node/vt_sx.tl):
// the store's forked child (node/state_disk3_kid.tl, session D3cKid: one at
// a time), armed on the stream's parent P with kind 2 (a streamed verify;
// a speculative build's take refuses it), claimed by the child at once,
// parked here and released (d3c_reaped) once the child is reaped.
// scripts/node-devnet/build-validator.sh links it with disk3, else
// node/vt_sx_nokid.tl.

var vsk_tc0: u64;                  // the child: its start (us, imp_now_us), before the claim
var vsk_tc1: u64;                  // its claim's end (the base preloaded)
var vsk_cc1: u64;                  // its CPU then (us)

// Diagnostics (wip): the child's start, its claim's end (us), its CPU
// after the claim (us), then its base (node/state_disk3_kid.tl d3c_stat 9
// to 13): us, ops, ring bytes, path slots, ring entries among them.
@insns(70)
fn vsk_pdiag(i: u64) -> u64 {
    if i == 0 {
        return vsk_tc0;
    }
    if i == 1 {
        return vsk_tc1;
    }
    if i == 2 {
        return vsk_cc1;
    }
    if i == 3 {
        return d3c_stat(9) / 1000;
    }
    if i >= 4 && i < 8 {
        return d3c_stat(i + 6);
    }
    return 0;
}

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
        vsk_tc0 = imp_now_us();
        if vsx_scan == 1 {
            v2l_rd_scan();          // before the claim's first view (sd2r_start)
        }
        d3c_claim(a);
        vsk_tc1 = imp_now_us();
        vsk_cc1 = vsx_cpu_us();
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

// Diagnostics (wip): 0 account fills, 1 slot fills, 2 store reads of the
// fills, 3 kind 5 fills, 10 + i the forked reader's counter i, 20 its seen
// answers.
fn vsk_diag(i: u64) -> u64 {
    if i == 0 {
        return d3_stat(3);
    }
    if i == 1 {
        return d3_stat(4);
    }
    if i == 2 {
        return wadd(d3_n_store_a, d3_n_store_s);
    }
    if i == 3 {
        return d3c_fstat(3);
    }
    if i == 4 {
        return d3pf_kstat(3);
    }
    if i == 5 {
        return d3pf_kstat(1);
    }
    if i == 6 {
        return d3c_fstat(0);
    }
    if i == 20 {
        return d3rs_n_ans;
    }
    if i >= 10 && i < 20 {
        return d3r_stat(i - 10);
    }
    return 0;
}

// Diagnostics (wip): this process's CPU (us) and minor faults (getrusage).
var vsk_ru: [u8; 144];
@trusted("wip diagnostics: getrusage(RUSAGE_SELF) into vsk_ru, 144 bytes, the kernel's struct rusage size") fn vsk_rusage() -> u64 {
    return syscall6(98, 0, bufaddr(vsk_ru), 0, 0, 0, 0);
}

fn vsx_cpu_us() -> u64 {
    vsk_rusage();
    let b = bufaddr(vsk_ru);
    let u = wadd(wmul(pf_r64(b, 144, 0), 1000000), pf_r64(b, 144, 8));
    return wadd(u, wadd(wmul(pf_r64(b, 144, 16), 1000000), pf_r64(b, 144, 24)));
}

fn vsx_minflt() -> u64 {
    vsk_rusage();
    return pf_r64(bufaddr(vsk_ru), 144, 64);
}

// The same for this thread (RUSAGE_THREAD), read once for both (vsx_tcpu_us
// reads, vsx_tflt takes its faults).
var vsk_rt: [u8; 144];
@trusted("wip diagnostics: getrusage(RUSAGE_THREAD) into vsk_rt, 144 bytes, the kernel's struct rusage size") fn vsk_rusage_t() -> u64 {
    return syscall6(98, 1, bufaddr(vsk_rt), 0, 0, 0, 0);
}

fn vsx_tcpu_us() -> u64 {
    vsk_rusage_t();
    let b = bufaddr(vsk_rt);
    let u = wadd(wmul(pf_r64(b, 144, 0), 1000000), pf_r64(b, 144, 8));
    return wadd(u, wadd(wmul(pf_r64(b, 144, 16), 1000000), pf_r64(b, 144, 24)));
}

fn vsx_tflt() -> u64 {
    return pf_r64(bufaddr(vsk_rt), 144, 64);
}

// The streamed child's placed transactions k0..k1 (first pool slot t0)
// read ahead (node/state_disk3_pftx.tl d3pf_grow).
fn vsk_grow(t0: u64, k0: u64, k1: u64) -> u64 {
    return d3pf_rd_grow(t0, k0, k1, imp_senders, d3pf_coinbase());
}

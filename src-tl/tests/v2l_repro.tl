// v2l_repro.tl: deterministic zero-load regression test for live delta-layer
// zeroing in store/v2_delta.tl (v2l_oldest + v2l_reclaim).
//
//   v2l_repro MODE PATH [CANARY]
//     MODE 1: reader L advances to a settled view (v2l_n == 0), then calls
//             v2e_reserve() (the dz_rdfork -> d3_xe_reserve path). Checks that
//             the reserved pin is >= the settled next id (catches v2l_canary=4
//             even with the v2l_pzid guard on) and that S's next v2l_reclaim()
//             does not punch live layers or break v2m_merge() (exit 115 on main).
//     MODE 2: reader L writes a stale pin (id 0, as if preempted in
//             v2e_advance_lim before v2l_pin_set) after v2l_pz has advanced
//             past v2l_start(0). Checks that S's next v2l_reclaim() does not
//             take the wrap-punch branch (catches v2l_canary=5; exit 115 on main).

var vr_path: [u8; 4096];
var vr_addr: [u8; 20];
var vr_bal: [u8; 32];
var vr_z: [u8; 32];
var vr_sk: [u8; 32];
var vr_sv: [u8; 32];
var vr_out: [u8; 32];
var vr_ws: [u8; 16];

fn vr_num(idx: u64, def: u64) -> u64 {
    if argc() <= idx {
        return def;
    }
    let n = sys_argv_raw(idx);
    let v = 0;
    let i = 0;
    while i < n && i < 20 fuel 20 {
        let c = sys_arg[i];
        if c < '0' || c > '9' {
            break;
        }
        v = wadd(wmul(v, 10), wsub(c, '0'));
        i = i + 1;
    }
    return v;
}

@span(p, 32) fn vr_u64(p: u64, hi: u64, lo: u64) -> u64 {
    pf_zero(p, 32);
    pf_w64(p, 32, 16, hi);
    pf_w64(p, 32, 24, lo);
    return 0;
}

fn vr_commit(blk: u64, nslots: u64) -> u64 {
    vr_u64(bufaddr(vr_bal), 0, wadd(1000, blk));
    if v2_put_account(bufaddr(vr_addr), blk, bufaddr(vr_bal), bufaddr(v2_kempty), bufaddr(vr_z)) != 0 {
        exit(21);
    }
    let j = 0;
    while j < nslots && j < 256 fuel 256 {
        vr_u64(bufaddr(vr_sk), blk, wadd(j, 1));
        vr_u64(bufaddr(vr_sv), 0xbeef, wadd(wmul(blk, 1000), j));
        if v2_put_slot(bufaddr(vr_addr), bufaddr(vr_sk), bufaddr(vr_sv)) != 0 {
            exit(22);
        }
        j = j + 1;
    }
    if v2_finalize(blk) != 0 {
        exit(23);
    }
    return 0;
}

@span(ctl, 4096) fn vr_cmd(ctl: u64, seq: u64, cmd: u64, arg: u64) -> u64 {
    pf_w64(ctl, 4096, 16, arg);
    pf_w64(ctl, 4096, 0, wadd(wmul(seq, 16), cmd));
    let it = 0;
    while it < 100000000 fuel 100000000 {
        if pf_r64(ctl, 4096, 8) == seq {
            return pf_r64(ctl, 4096, 24);
        }
        v2wd_nap(50);
        it = it + 1;
    }
    exit(29);
    return 0;
}

@span(ctl, 4096) fn vr_reader(ctl: u64, l_slot: u64, can: u64) -> ! {
    v2_rd_on();
    v2_rd_index_only();
    if v2e_hold(l_slot) == 0 {
        exit(31);
    }
    if can == 4 {
        v2l_canary = 4;
    }
    let last = 0;
    let it = 0;
    while it < 100000000 fuel 100000000 {
        let w = pf_r64(ctl, 4096, 0);
        let seq = w / 16;
        if seq != last {
            let cmd = w & 15;
            let arg = pf_r64(ctl, 4096, 16);
            let res = 0;
            if cmd == 1 {
                if v2e_advance(l_slot) != 0 {
                    exit(32);
                }
                res = v2l_count();
            } else if cmd == 2 {
                // Exact d3_xe_reserve() -> v2e_reserve() call from L
                res = v2e_reserve();
            } else if cmd == 3 {
                // Exact stale pin write from v2e_advance_lim preemption before v2l_pin_set
                v2l_pin_set(l_slot - 1, wadd(arg, 1), v2l_getpid());
                res = 1;
            } else if cmd == 4 {
                if v2e_advance(l_slot) != 0 {
                    exit(33);
                }
                vr_u64(bufaddr(vr_sk), 5, 1);
                v2_slot(bufaddr(vr_addr), bufaddr(vr_sk), bufaddr(vr_out));
                res = pf_r64(bufaddr(vr_out), 32, 24);
            } else if cmd == 9 {
                pf_w64(ctl, 4096, 24, 0);
                pf_w64(ctl, 4096, 8, seq);
                exit(0);
            }
            pf_w64(ctl, 4096, 24, res);
            pf_w64(ctl, 4096, 8, seq);
            last = seq;
        } else {
            v2wd_nap(50);
        }
        it = it + 1;
    }
    exit(39);
    return 0;
}

fn main() -> u64 {
    if argc() < 3 {
        exit(2);
    }
    let mode = vr_num(1, 1);
    let pn = sys_argv_raw(2);
    let i = 0;
    while i < pn && i < 4000 fuel 4000 {
        vr_path[i] = sys_arg[i];
        i = i + 1;
    }
    vr_path[i] = 0;
    let can = vr_num(3, 0);

    pf_zero(bufaddr(vr_addr), 20);
    vr_addr[0] = 0x20; vr_addr[1] = 0xc0; vr_addr[19] = 0x42;
    pf_zero(bufaddr(vr_z), 32);

    let ctl = os_shm(4096, 4096, 78);
    pf_zero(ctl, 64);

    if v2_create(bufaddr(vr_path), 1) != 0 {
        exit(10);
    }
    if v2_close() != 0 {
        exit(11);
    }
    if v2w_open(bufaddr(vr_path)) != 0 {
        exit(12);
    }
    // Disable auto background merges so we control exact merge/settle points
    v2w_k = 1000;
    if can == 5 {
        v2l_canary = 5;
    }

    // Reserve L's reader slot at open (v2l_next == 0) and fork L
    let l_slot = v2e_reserve();
    if l_slot == 0 {
        exit(13);
    }
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if pid == 0 {
        vr_reader(ctl, l_slot, can);
    }
    if pid > 18446744073709547520 {
        exit(14);
    }

    // Blocks 1..4: push v2l_hw past >64 KiB (layer ids 0..3)
    vr_commit(1, 128);
    vr_commit(2, 128);
    vr_commit(3, 128);
    vr_commit(4, 128);

    // Inline settle (exact d3x_r3_settle during an r3 restart): drops all layers, v2l_n -> 0
    if v2m_merge() != 0 {
        exit(15);
    }

    // L advances to the settled view (v2l_n == 0 in L, while L's private v2l_next is still 0)
    let ln = vr_cmd(ctl, 1, 1, 0);

    // Blocks 5..6: live layers id=4 and id=5 written at offsets >= v2l_pz.
    // Two v2l_write() calls advance v2l_r0p and v2l_pz past layer 0..3's bytes (>= 64 KiB).
    vr_commit(5, 128);
    vr_commit(6, 128);
    let pz_before = v2l_pz;
    let pun_before = v2l_punched;

    let cslot = 0;
    let cpin = 0;
    if mode == 1 {
        // Bug 1: L calls v2e_reserve() while v2l_n == 0
        cslot = vr_cmd(ctl, 2, 2, 0);
        if cslot == 0 {
            exit(18);
        }
        cpin = v2l_pin(cslot - 1);
    } else {
        // Bug 2: L writes stale pin id=0 as if preempted in v2e_advance_lim before v2l_pin_set
        vr_cmd(ctl, 2, 3, 0);
    }

    // Block 7: v2l_write() calls v2l_reclaim()
    vr_commit(7, 128);
    let pun_after = v2l_punched;
    let delta_punched = wsub(pun_after, pun_before);

    // Ask L to read block 5's slot 1 (expected value: 5000)
    let got_val = vr_cmd(ctl, 3, 4, 0);

    // Inspect live layer 0 (block 5, id=4) slot entry 64's first owner word (past first page boundary)
    let se64 = v2l_se(0, 64);
    let own64 = pf_r64(se64, V2_SSE, 0);

    put('m'); put('o'); put('d'); put('e'); put('='); put_num(mode);
    put(' '); put('c'); put('a'); put('n'); put('='); put_num(can);
    put(' '); put('l'); put('n'); put('='); put_num(ln);
    put(' '); put('c'); put('p'); put('i'); put('n'); put('='); put_num(cpin);
    put(' '); put('p'); put('z'); put('='); put_num(pz_before);
    put(' '); put('p'); put('u'); put('n'); put('_'); put('d'); put('='); put_num(delta_punched);
    put(' '); put('r'); put('d'); put('='); put_num(got_val);
    put(' '); put('o'); put('w'); put('n'); put('6'); put('4'); put('='); put_num(own64);
    put(10);
    flush();

    vr_cmd(ctl, 4, 9, 0);
    syscall6(61, pid, bufaddr(vr_ws), 0, 0, 0, 0);
    if cslot != 0 {
        v2e_release(cslot);
    }
    v2e_release(l_slot);

    // Run v2m_merge() over the live layers: halts with exit 115 when live layers were punched
    if v2m_merge() != 0 {
        exit(16);
    }
    // Mode 1 also verifies v2e_reserve pinned >= settled next id (4 -> cpin >= 5),
    // catching v2l_canary=4 even when v2l_reclaim's v2l_pzid guard blocks the punch.
    if mode == 1 && cpin < 5 {
        exit(19);
    }
    if got_val != 5000 || own64 == 0 || delta_punched > 1073741824 {
        exit(17);
    }
    return 0;
}

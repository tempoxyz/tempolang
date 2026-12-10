// mc_ndr3: the NDB root relay's ring, spill, seqlock results and dump
// protocol (src-tl/store/ndb_r3.tl, r3_sys.tl and pages.tl, run instrumented
// by tests/conc/inst.pl) under the model checker (src-tl/tests/mc.tl).
//
//   mc_ndr3 MODE NBASE NOPS B WIPE PB RUNS TOUT SW SHOW
//
// Participant 0 is the producer (ndr_put, ndr_wipe, ndr_close, ndr_root,
// ndr_stop); participant 1 is the relay (ndr_wmain with inline r3, so r3
// itself forks no workers under mc); in MODE 1 participant 2 is a forked
// reader (ndr_base_root, ndr_root). In MODE 2 the producer also issues a
// dump request (ndr_dump_req / ndr_dump_get).
//
// The oracle computes every block's expected storage root from scratch via
// store/mpt.tl before exploration starts. With NDR_RN=4 and NDR_SPIN=1
// (tests/conc/ndr3.files), NOPS >= 5 fills the ring and spills into ndr_sp,
// exercising ndr_unspill, ndr_room_wait (futex sleep on NDR_C_TAIL) and
// ndr_tail's wake, alongside ndr_sleep/ndr_pub (NDR_C_HEAD) and
// ndr_nap/ndr_posted (NDR_C_SEQ).

var mn_mode: u64;
var mn_nbase: u64;
var mn_nops: u64;
var mn_b: u64;
var mn_wipe: u64;
var mn_exp: u64;                    // oracle roots: 32 bytes per block (0 = base, 1..B = blocks)
var mn_root: u64;                   // run root pid
var mn_k: [u8; 32];
var mn_v: [u8; 32];
var mn_rlp: [u8; 64];
var mn_out: [u8; 32];
var mn_state: [u64; 16];            // oracle model: 16 slots

@trusted("mc harness: deterministic slot key") fn mn_key(id: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        mn_k[i] = ((id * 37 + i * 13 + 7) & 255);
        i = i + 1;
    }
    mn_k[0] = ((id & 15) << 4) | 3;
    return 0;
}

@trusted("mc harness: deterministic slot value") fn mn_val(v: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        mn_v[i] = 0;
        i = i + 1;
    }
    if v != 0 {
        mn_v[31] = (v & 255);
        mn_v[30] = ((v >> 8) & 255);
        if mn_v[31] == 0 && mn_v[30] == 0 {
            mn_v[31] = 1;
        }
    }
    return 0;
}

@trusted("mc harness: base seam for ndr_wmain") @span(hs_out32, 32, val_out32, 32) fn ndb_base_at(i: u64, hs_out32: u64, val_out32: u64) -> u64 {
    if i >= mn_nbase || i >= 16 {
        return 0;
    }
    mn_key(i);
    mn_val(i + 1);
    let j = 0;
    while j < 4 fuel 4 {
        store64(hs_out32 + 8 * j, load64(bufaddr(mn_k) + 8 * j));
        store64(val_out32 + 8 * j, load64(bufaddr(mn_v) + 8 * j));
        j = j + 1;
    }
    return 1;
}

@trusted("mc harness: compute expected storage root from mn_state into dst") fn mn_refroot(dst: u64) -> u64 {
    let m = mpt_mark();
    let i = 0;
    while i < 16 fuel 16 {
        let v = mn_state[i];
        if v != 0 {
            mn_key(i);
            mn_val(v);
            let w = rlp_put_uint_be_s(bufaddr(mn_rlp), 64, 0, bufaddr(mn_v), 32);
            if w <= 33 {
                mpt_put(bufaddr(mn_k), 32, bufaddr(mn_rlp), w);
            }
        }
        i = i + 1;
    }
    mpt_root(m, dst);
    mpt_truncate(m);
    return 0;
}

@trusted("mc harness: precompute expected roots for base and blocks 1..mn_b") fn mn_oracle() -> u64 {
    mn_exp = os_shm(4096, 0, R3S_HALT);
    mpt_init();
    let i = 0;
    while i < 16 fuel 16 {
        mn_state[i] = 0;
        i = i + 1;
    }
    i = 0;
    while i < mn_nbase && i < 16 fuel 16 {
        mn_state[i] = i + 1;
        i = i + 1;
    }
    mn_refroot(mn_exp);
    let b = 1;
    while b <= mn_b && b < 16 fuel 16 {
        if mn_wipe == 1 && b == 2 {
            let z = 0;
            while z < 16 fuel 16 {
                mn_state[z] = 0;
                z = z + 1;
            }
        }
        let k = 0;
        while k < mn_nops && k < 16 fuel 16 {
            let id = (b * 3 + k) & 7;
            let v = b * 16 + k + 1;
            if k == 2 && mn_nops >= 4 {
                v = 0;
            }
            mn_state[id] = v;
            k = k + 1;
        }
        mn_refroot(mn_exp + 32 * b);
        b = b + 1;
    }
    return 0;
}

@trusted("mc harness: compare 32 bytes against expected root slot b") fn mn_chkroot(check: u64, b: u64) -> u64 {
    let k = 0;
    while k < 4 fuel 4 {
        let got = load64(bufaddr(mn_out) + 8 * k);
        let exp = load64(mn_exp + 32 * b + 8 * k);
        if got != exp {
            mc_fail(check, b, k);
        }
        k = k + 1;
    }
    return 0;
}

@trusted("mc harness: participant exit(0) ends participant cleanly") fn mch_exit(code: u64) -> u64 {
    if mc_me != 0 && code == 0 {
        let p = mc_me - 1;
        mc_ev(p, ME_EXIT, 0, 0, 0);
        pws(p, PS_STATE, MCP_DONE);
        mc_sched(p);
        mc_me = 0;
        mc_exit_now(0);
    }
    return 0;
}

@trusted("mc harness: reset shared pages and register mc regions") fn mch_setup() -> u64 {
    mn_root = r3s_getpid();
    ndr_ppid = mn_root;
    pf_zero(mpt_sl(ndr_sh0, NDR_SHB, 0, NDR_RING), NDR_RING);
    pf_zero(mpt_sl(ndr_sh0, NDR_SHB, NDR_RING, 256), 256);
    pf_zero(mpt_sl(ndr_sh0, NDR_SHB, NDR_DMP, 128), 128);
    // Non-zero live pid (the run root) so ndr_dead() treats relay as alive until NDR_C_GONE=1
    ndr_w(NDR_C_PID, mn_root);
    // The table ready at once, as ndr_start leaves it (ndr_start_async's wait
    // for the stager's ndr_signal_ready is not modeled here)
    ndr_w(NDR_C_READY, 1);
    ndr_h = 0;
    ndr_tc = 0;
    ndr_woke = 0;
    ndr_next = 0;
    ndr_pfull = 0;
    ndr_dseq = 0;
    ndr_spi = 0;
    ndr_spn = 0;
    ndr_nsp = 0;

    let sh = ndr_sh0;
    // Control words: HEAD(0), TAIL(64), SLEEP(128), PWAIT(192), ERR(256), PID(320), GONE(384), SEQ(448), BASE(512)
    mc_shared(sh, 520);
    // Base root: 32 bytes written before NDR_C_BASE=1, read after
    mc_data(sh + NDR_C_BROOT, 32);
    // Relay stats counters: quiet (not synchronization)
    mc_quiet(sh + NDR_C_STAT, 72);
    // Result slots 0..15: tag word at +0 is shared (seqlock), root at +8..+40 is data
    let e = 0;
    while e < 16 fuel 16 {
        let eo = NDR_RES + 64 * e;
        mc_shared(sh + eo, 8);
        mc_data(sh + eo + 8, 32);
        e = e + 1;
    }
    // Ring kind bytes (NDR_RN = 4) and record payloads (4 * 64 = 256): data ordered by HEAD/TAIL
    mc_data(sh + NDR_KND, 32);
    mc_data(sh + NDR_RING, 256);
    // Dump header: req seq (+0) and done seq (+64) shared; params (+8..+24) and answer (+72..+104) data
    mc_shared(sh + NDR_DMP, 8);
    mc_data(sh + NDR_DMP + 8, 16);
    mc_shared(sh + NDR_DMP + 64, 8);
    mc_data(sh + NDR_DMP + 72, 32);
    return 0;
}

@trusted("mc harness") fn mch_np() -> u64 {
    if mn_mode == 1 {
        return 3;
    }
    return 2;
}

@trusted("mc harness: producer participant") fn mn_produce() -> u64 {
    pf_w64(ndr_tok, 4096, 0, 1);
    if ndr_run == NdrRun.Off { ndr_run = NdrRun.Started; }
    let h = 0;
    if mn_mode == 2 {
        if ndr_base_root(bufaddr(mn_out)) != NdrErr.Ok {
            mc_fail(2, 0, 0);
        }
        mn_chkroot(1, 0);
        if ndr_dump_req(0, 2) != 1 {
            mc_fail(4, 0, 0);
        }
    }
    let b = 1;
    while b <= mn_b && b < 16 fuel 16 {
        if mn_wipe == 1 && b == 2 {
            if ndr_wipe() != NdrErr.Ok {
                mc_fail(6, b, 0);
            }
        }
        let k = 0;
        while k < mn_nops && k < 16 fuel 16 {
            let id = (b * 3 + k) & 7;
            let v = b * 16 + k + 1;
            if k == 2 && mn_nops >= 4 {
                v = 0;
            }
            mn_key(id);
            mn_val(v);
            if ndr_put(bufaddr(mn_k), bufaddr(mn_v)) != NdrErr.Ok {
                mc_fail(6, b, k + 1);
            }
            k = k + 1;
        }
        if ndr_close(b) != NdrErr.Ok {
            mc_fail(6, b, 99);
        }
        if mn_mode != 1 {
            let rc = ndr_root(b, bufaddr(mn_out));
            if rc != NdrErr.Ok {
                mc_fail(2, b, rc);
            }
            mn_chkroot(1, b);
            h = wadd(wmul(h, 31), load64(bufaddr(mn_out)));
        }
        b = b + 1;
    }
    if mn_mode == 2 {
        let got = ndr_dump_get();
        if got != 2 {
            mc_fail(4, 1, got);
        }
    }
    if ndr_stop() != NdrErr.Ok {
        mc_fail(7, 0, 0);
    }
    mc_result(h);
    return 0;
}

@trusted("mc harness: forked reader participant (MODE 1)") fn mn_reader() -> u64 {
    if ndr_isprod() != 0 {
        mc_fail(5, 0, 0);
    }
    let rb = ndr_base_root(bufaddr(mn_out));
    if rb != NdrErr.Ok {
        mc_fail(3, 0, rb);
    }
    mn_chkroot(3, 0);
    let b = 1;
    while b <= mn_b && b < 16 fuel 16 {
        let rr = ndr_root(b, bufaddr(mn_out));
        if rr != NdrErr.Ok {
            mc_fail(3, b, rr);
        }
        mn_chkroot(3, b);
        b = b + 1;
    }
    return 0;
}

@trusted("mc harness") fn mch_proc(p: u64) -> u64 {
    if p == 0 {
        return mn_produce();
    }
    if p == 1 {
        return ndr_wmain(mn_root, mn_nbase);
    }
    return mn_reader();
}

fn main() -> u64 {
    mn_mode = mv_argnum(1, 0);
    mn_nbase = mv_argnum(2, 1);
    mn_nops = mv_argnum(3, 2);
    mn_b = mv_argnum(4, 1);
    mn_wipe = mv_argnum(5, 0);
    let pb = mv_argnum(6, 2);
    let runs = mv_argnum(7, 1000000);
    let tout = mv_argnum(8, 0);
    let sw = mv_argnum(9, 1);
    mc_set_show(mv_argnum(10, 0));
    mc_spin_sync_only(1);
    if runs == 0 {
        runs = 1000000;
    }
    if mn_mode > 2 || mn_nbase > 8 || mn_nops > 12 || mn_b < 1 || mn_b > 8 {
        return 2;
    }
    mn_oracle();
    if ndr_init() != NdrErr.Ok {
        return 96;
    }
    ndr_config(0, 0);
    ndr_config_w(1);
    mc_set_shard(mv_argnum(18, 0), mv_argnum(19, 1));
    let r = mc_explore(pb, runs, tout, sw);
    if mv_argnum(20, 0) == 1 {
        mc_dump_cov(5);
    }
    return r;
}

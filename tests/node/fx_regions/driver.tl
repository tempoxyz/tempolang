// Speculative build child startup worker-region tests:
//  1. Startup mapping with TL_PX_KRING off (imp_px_r0 == 0, imp_px_c0..c3 mapped).
//  2. Kill mid-worker-execution: child forks two TL_PAR-style workers (setpgid +
//     CLONE_PARENT + PR_SET_PDEATHSIG) actively writing imp_px_mem; parent kills
//     and reaps the child via imp_px_creap and checks immediately (no sleep) that
//     both the child and both workers are reaped (-ESRCH) and the region is free.
//     Repeated 6 times (> PR_FX_Z) checking MADV_REMOVE zeroes every reused region.
//  3. Exhaustion & fallback: holding all PR_FX_Z=4 regions assigns distinct indices
//     0..3, imp_px_cpick returns PR_FX_Z, and a 5th child calling imp_px_own falls
//     back to imp_px_w = 0 without touching parent imp_px_mem; after reaping all 4,
//     region 0 is reused and zeroed.
//  4. Real pr_fx_spawn / pr_fx_park / pr_fx_reap(0) (kill via pr_fx_end) and
//     pr_fx_reap(2) (zpark + pr_fx_zpoll -> pr_fx_reaped -> imp_px_creap) cycles.

var fx_checks: u64;
var fx_failed: u64;
var fx_par: [u8; 32];
var fx_kids: [u64; 4];

@total fn fx_nz(v: u64) -> u64 { if v != 0 { return 1; } return 0; }

fn fx_want(id: u64, got: u64, want: u64) -> u64 {
    fx_checks = wadd(fx_checks, 1);
    if got != want {
        fx_failed = wadd(fx_failed, 1);
        put(70); put(65); put(73); put(76); put(32);
        put_num(id); put(32); put_num(got); put(32); put_num(want); put(10);
    }
    return 0;
}

@total fn fx_sleep_us(us: u64) -> u64 {
    store64(bufaddr(pr_fx_ts), us / 1000000);
    store64(bufaddr(pr_fx_ts) + 8, (us % 1000000) * 1000);
    pr_fx_nap();
    return 0;
}

@pre(idx < 512 && max_ms < 10000) fn fx_wait_nz(idx: u64, max_ms: u64) -> u64 {
    let h = pr_fxm();
    let i = 0;
    let lim = max_ms * 2;
    while i < lim && i < 20000 fuel 20000 {
        let v = mem_ld64(h, PR_FX_SZ / 8, idx);
        if v != 0 {
            return v;
        }
        fx_sleep_us(500);
        i = i + 1;
    }
    return 0;
}

// Worker loop: signals readiness in pr_fxm()[f_idx] and writes into imp_px_mem[m_idx]
// until killed by PR_SET_PDEATHSIG when its parent child dies.
@pre(f_idx < 512 && m_idx < 512) fn fx_spin_worker(f_idx: u64, m_idx: u64, armed: PdArmed) -> ! {
    let me = nd_getpid();
    let m = ipx_mem();
    mem_st64(m, PX_MEMSZ / 8, m_idx, me);
    mem_st64(pr_fxm(), PR_FX_SZ / 8, f_idx, me);
    let step = 0;
    while step < 1000000000 fuel 1000000000 {
        mem_st64(m, PX_MEMSZ / 8, m_idx, wadd(me, step));
        fx_sleep_us(500);
        step = step + 1;
    }
    syscall6(231, 0, 0, 0, 0, 0, 0);
    exit(0);
}

// Child that takes startup region cr via imp_px_own(), verifies it is zeroed,
// writes a sentinel, forks two workers following imp_px_start/imp_px_spawn's
// process-group + CLONE_PARENT + PDEATHSIG protocol, and spins until killed.
fn fx_kill_child(round: u64, armed: PdArmed) -> ! {
    imp_px_proc(109, 0, 0);
    imp_px_own();
    let h = pr_fxm();
    let m = ipx_mem();
    let z = 1;
    if load64(m) != 0 || load64(m + 8) != 0 || load64(m + 4096) != 0 {
        z = 2;
    }
    mem_st64(h, PR_FX_SZ / 8, 34, z);
    mem_st64(h, PR_FX_SZ / 8, 35, m);
    // Dirty the region before spawning workers
    store64(m, wadd(16045690984833335297, round));
    store64(m + 8, wadd(16045690984833335553, round));
    store64(m + 4096, wadd(9999999, round));
    let sl = imp_px_slots();
    store64(sl + PX_PG_OFF, 0);
    let cpid = nd_getpid();
    let w0 = nd_fork();
    if w0 == 0 {
        let a0 = imp_pdeath_lfd(cpid);
        store64(sl + PX_PG_OFF, nd_getpid());
        imp_px_proc(109, 0, 0);
        // Fork worker 1 as sibling child of cpid in worker 0's process group
        let w1 = imp_px_proc(56, 32785, 0);
        if w1 == 0 {
            fx_spin_worker(33, 1, imp_pdeath_lfd(cpid));
        }
        fx_spin_worker(32, 0, imp_pdeath_lfd(cpid));
    }
    if slt(w0, 0) == 0 {
        store64(sl + PX_PG_OFF, w0);
        imp_px_proc(109, w0, w0);
    }
    // Wait until killed by parent
    let k = 0;
    while k < 1000000000 fuel 1000000000 {
        fx_sleep_us(1000);
        k = k + 1;
    }
    syscall6(60, 0, 0, 0, 0, 0, 0);
    exit(0);
}

// Child that takes startup region cr, checks zeroing, marks ready, waits for
// release word, clears region (imp_px_kclear) and exits cleanly.
@pre(slot < PR_FX_Z) fn fx_hold_child(slot: u64, armed: PdArmed) -> ! {
    imp_px_proc(109, 0, 0);
    imp_px_own();
    let h = pr_fxm();
    let m = ipx_mem();
    let z = 1;
    if load64(m) != 0 { z = 2; }
    store64(m, wadd(555000, slot));
    mem_st64(h, PR_FX_SZ / 8, 40 + slot, z);
    mem_st64(h, PR_FX_SZ / 8, 45 + slot, m);
    let k = 0;
    while mem_ld64(h, PR_FX_SZ / 8, 50 + slot) == 0 && k < 20000 fuel 20000 {
        fx_sleep_us(500);
        k = k + 1;
    }
    imp_px_kclear();
    syscall6(60, 0, 0, 0, 0, 0, 0);
    exit(0);
}

// Child spawned when no startup region is free (imp_px_cr == PR_FX_Z):
// imp_px_own must fall back to imp_px_w = 0 and leave parent imp_px_mem intact.
fn fx_fallback_child(parent_mem: u64, armed: PdArmed) -> ! {
    imp_px_own();
    let h = pr_fxm();
    mem_st64(h, PR_FX_SZ / 8, 55, imp_px_w + 1);
    let same = 0;
    if imp_px_mem == parent_mem { same = 1; }
    mem_st64(h, PR_FX_SZ / 8, 56, same + 1);
    imp_px_kclear();   // must be a no-op (must NOT punch parent imp_px_mem)
    syscall6(60, 0, 0, 0, 0, 0, 0);
    exit(0);
}

fn fx_reap_pid(pid: u64) -> u64 {
    syscall6(62, pid, 9, 0, 0, 0, 0);
    let it = 0;
    while it < 1048576 && syscall6(61, pid, bufaddr(pr_fx_wst), 0, 0, 0, 0) == wsub(0, 4) fuel 1048576 {
        it = it + 1;
    }
    imp_px_creap(pid);
    return 0;
}

fn main() -> ! {
    imp_init(imp_sched_builtin(1337));
    pr_fx_init();

    // 1. Startup invariants (TL_PX_KRING off, TL_PAR=2)
    fx_want(10, imp_px_w, 2);
    fx_want(11, imp_px_r0, 0);
    fx_want(12, fx_nz(imp_px_c0), 1);
    fx_want(13, fx_nz(imp_px_c1), 1);
    fx_want(14, fx_nz(imp_px_c2), 1);
    fx_want(15, fx_nz(imp_px_c3), 1);
    let parent_mem = imp_px_mem;
    fx_want(16, fx_nz(parent_mem), 1);
    // Write a canary into parent's imp_px_mem to prove children never punch it
    store64(ipx_mem(), 1311768467294899695);

    let h = pr_fxm();
    let me = nd_getpid();

    // 2. 6x kill-while-workers-active + reap + respawn + reuse + MADV_REMOVE zeroing
    let round = 0;
    while round < 6 fuel 6 {
        mem_st64(h, PR_FX_SZ / 8, 32, 0);
        mem_st64(h, PR_FX_SZ / 8, 33, 0);
        mem_st64(h, PR_FX_SZ / 8, 34, 0);
        mem_st64(h, PR_FX_SZ / 8, 35, 0);
        let cr = imp_px_cpick();
        fx_want(100 + round * 10, cr, 0);
        imp_px_cr = cr;
        let pid = nd_fork();
        if pid == 0 {
            fx_kill_child(round, imp_pdeath_lfd(me));
        }
        fx_want(101 + round * 10, slt(pid, 0), 0);
        imp_px_proc(109, pid, pid);
        imp_px_ctake(cr, pid);

        let w0 = fx_wait_nz(32, 5000);
        let w1 = fx_wait_nz(33, 5000);
        let z = mem_ld64(h, PR_FX_SZ / 8, 34);
        let cm = mem_ld64(h, PR_FX_SZ / 8, 35);
        fx_want(102 + round * 10, fx_nz(w0), 1);
        fx_want(103 + round * 10, fx_nz(w1), 1);
        fx_want(104 + round * 10, z, 1);              // region zeroed by MADV_REMOVE
        fx_want(105 + round * 10, cm, imp_px_c0);     // reused region 0

        // Kill child while both workers are spinning, reap child + workers
        fx_reap_pid(pid);

        // Immediately after reap (no sleep): child and both workers must be gone
        if cr < PR_FX_Z {
            fx_want(106 + round * 10, imp_px_cpid[cr], 0);
            fx_want(110 + round * 10, imp_px_cpg_get(cr), 0);
        }
        fx_want(107 + round * 10, imp_wm_alive(pid), 0);
        fx_want(108 + round * 10, imp_wm_alive(w0), 0);
        fx_want(109 + round * 10, imp_wm_alive(w1), 0);
        round = round + 1;
    }

    // 3. Exhaust all PR_FX_Z=4 regions concurrently, verify distinct allocation,
    //    fallback to imp_px_w=0 when full, then release & reuse region 0
    let s = 0;
    while s < PR_FX_Z fuel PR_FX_Z {
        mem_st64(h, PR_FX_SZ / 8, 40 + s, 0);
        mem_st64(h, PR_FX_SZ / 8, 45 + s, 0);
        mem_st64(h, PR_FX_SZ / 8, 50 + s, 0);
        let cr = imp_px_cpick();
        fx_want(200 + s, cr, s);
        imp_px_cr = cr;
        let pid = nd_fork();
        if pid == 0 {
            fx_hold_child(s, imp_pdeath_lfd(me));
        }
        fx_want(210 + s, slt(pid, 0), 0);
        imp_px_proc(109, pid, pid);
        imp_px_ctake(cr, pid);
        fx_kids[s] = pid;
        let z = fx_wait_nz(40 + s, 5000);
        fx_want(220 + s, z, 1);
        s = s + 1;
    }
    // Distinct addresses for all 4 startup regions
    fx_want(230, mem_ld64(h, PR_FX_SZ / 8, 45), imp_px_c0);
    fx_want(231, mem_ld64(h, PR_FX_SZ / 8, 46), imp_px_c1);
    fx_want(232, mem_ld64(h, PR_FX_SZ / 8, 47), imp_px_c2);
    fx_want(233, mem_ld64(h, PR_FX_SZ / 8, 48), imp_px_c3);
    // Pool is full
    fx_want(234, imp_px_cpick(), PR_FX_Z);

    // 5th child with no free region: must fall back to imp_px_w = 0 and not punch parent_mem
    mem_st64(h, PR_FX_SZ / 8, 55, 0);
    mem_st64(h, PR_FX_SZ / 8, 56, 0);
    imp_px_cr = imp_px_cpick();
    let fb = nd_fork();
    if fb == 0 {
        fx_fallback_child(parent_mem, imp_pdeath_lfd(me));
    }
    fx_want(235, slt(fb, 0), 0);
    let it = 0;
    while it < 1048576 && syscall6(61, fb, bufaddr(pr_fx_wst), 0, 0, 0, 0) == wsub(0, 4) fuel 1048576 {
        it = it + 1;
    }
    fx_want(236, mem_ld64(h, PR_FX_SZ / 8, 55), 1);                 // imp_px_w == 0 (+ 1)
    fx_want(237, mem_ld64(h, PR_FX_SZ / 8, 56), 2);                 // imp_px_mem == parent_mem (+ 1)
    fx_want(238, load64(ipx_mem()), 1311768467294899695);           // parent mapping untouched

    // Release and reap all 4 held children cleanly
    s = 0;
    while s < PR_FX_Z fuel PR_FX_Z {
        mem_st64(h, PR_FX_SZ / 8, 50 + s, 1);
        let p = fx_kids[s];
        let w = 0;
        while w < 1048576 && syscall6(61, p, bufaddr(pr_fx_wst), 0, 0, 0, 0) == wsub(0, 4) fuel 1048576 {
            w = w + 1;
        }
        imp_px_creap(p);
        fx_want(240 + s, imp_px_cpid[s], 0);
        s = s + 1;
    }
    fx_want(245, imp_px_cpick(), 0);

    // 4. Real pr_fx_spawn -> pr_fx_park -> pr_fx_reap(0) (kill via pr_fx_end)
    //    and pr_fx_reap(2) (zpark + pr_fx_zpoll -> pr_fx_reaped -> imp_px_creap)
    let k = 0;
    while k < 6 fuel 6 {
        pr_fx_gen = wadd(pr_fx_gen, 1);
        store64(h, pr_fx_gen);
        store64(h + 8, 1);
        let c = pr_fx_spawn(bufaddr(fx_par), 0, imp_now_ms());
        let ok = 0;
        if c != 0 {
            ok = 1;
            pr_fx_park(c);
            if (k & 1) == 0 {
                // Kill path: pr_fx_reap(0) -> pr_fx_end(c) -> imp_px_creap(c)
                pr_fx_reap(0);
            } else {
                // Finished child path: wait for child to write st >= 2, then zpark
                let w = 0;
                while load64(h + 8) < 2 && w < 10000 fuel 10000 {
                    fx_sleep_us(500);
                    w = w + 1;
                }
                pr_fx_reap(load64(h + 8));
            }
        }
        fx_want(300 + k * 4, ok, 1);
        k = k + 1;
    }
    // Drain any zparked children via pr_fx_zpoll
    let dp = 0;
    while dp < 4000 fuel 4000 {
        pr_fx_zpoll();
        if pr_fx_pid[1] == 0 && pr_fx_pid[2] == 0 && pr_fx_pid[3] == 0 {
            break;
        }
        fx_sleep_us(500);
        dp = dp + 1;
    }
    fx_want(350, pr_fx_pid[0], 0);
    fx_want(351, pr_fx_pid[1], 0);
    fx_want(352, pr_fx_pid[2], 0);
    fx_want(353, pr_fx_pid[3], 0);
    fx_want(354, imp_px_cpid[0], 0);
    fx_want(355, imp_px_cpid[1], 0);
    fx_want(356, imp_px_cpid[2], 0);
    fx_want(357, imp_px_cpid[3], 0);
    fx_want(358, load64(ipx_mem()), 1311768467294899695);

    if fx_failed != 0 {
        px_exit(1);
    }
    // Print summary: "fx_regions ok checks=<N>"
    put(102); put(120); put(95); put(114); put(101); put(103); put(105); put(111); put(110); put(115);
    put(32); put(111); put(107); put(32); put(99); put(104); put(101); put(99); put(107); put(115); put(61);
    put_num(fx_checks); put(10);
    flush();
    px_exit(0);
}

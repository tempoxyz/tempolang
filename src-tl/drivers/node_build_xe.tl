// drivers/node_build.tl's proposal and summary hooks in a STATE_FILES=xe
// build with XE_PIPE=1 (scripts/node-build/build.sh): each proposal through xe's
// pipeline (src-tl/xe/xe_pipe.tl xg_propose: selection popped from xe's
// ready source, fed from the mempool by the v0 feed; execution, seal from
// the kept raw bytes, finalization by refs), the chain printed from xe's
// block bytes (nb_blk), and the RESULT line's xe counters:
//   xpipe=1 xpipe_in= (records fed) xpipe_fin= (refs finalized) xpipe_drop=
//   (dropped after failing XSV_TRIES blocks) xpipe_struck= (failed in a
//   block, retried) xpipe_cut= (left for a later block) xpipe_slow= (blocks
//   verified as a peer's) xpipe_dead= (refs of blocks never finalized, queued
//   again) xpipe_big= (left to the mempool: over a raw cell) xpipe_snd=
//   (senders fed)
var nbx_w: [u8; 128] = "xpipe xpipe_in xpipe_fin xpipe_drop xpipe_struck xpipe_cut xpipe_slow xpipe_dead xpipe_big xpipe_snd ";

// TL_NB_SEENK=<k> (a test knob: tests/node/xe_x3's gsn input): after the
// k-th proposal, "nbx seenk <slot>" with the NonceManager seen slot key of
// its last hot transaction (its record's XR_SEEN: keccak256(replay hash ||
// u(1))), for a genesis that holds that entry.
var nbx_k1: [u8; 16] = "TL_NB_SEENK=";
var nbx_sk: u64;                   // TL_NB_SEENK (read at the first proposal)
var nbx_np: u64;                   // proposals made

@span(parent, 32, out, 32) fn nb_propose(parent: u64, view: u64, ts_ms: u64, out: u64) -> u64 {
    if nbx_np == 0 {
        nbx_sk = imp_env(bufaddr(nbx_k1), 12, 0);
        xrl_start();                 // x3_prep's lanes (xe/xe_rl.tl), forked before the first proposal
        nbh_start();
        // TL_XE_TXRH / TL_XE_SEALH: the seal's helper (xe_pipe.tl
        // xpp_th_start), forked once the v0 feed's slabs are mapped
        // shared (xe_src.tl xsv_init), as node/val_glue.tl node_start
        // starts it on the node path
        xsv_init();
        xpp_th_start();
    }
    let r = xg_propose(parent, view, ts_ms, out);
    nbx_np = wadd(nbx_np, 1);
    if nbx_sk != 0 && nbx_np == nbx_sk && xe_mode == 3 && x3_h > 0 && x3_h <= PR_MAXTX {
        put('n'); put('b'); put('x'); put(' '); put('s'); put('e'); put('e'); put('n'); put('k'); put(' ');
        nb_hex(x3_rec(x3_h - 1) + XR_SEEN, 32);
        put('\n');
    }
    nb_blk = x4_bkp();
    nb_blk_n = xpp_len;
    return r;
}

// Word k of nbx_w, then "=" v.
fn nbx_kw(k: u64, v: u64) -> u64 {
    put(' ');
    let i = 0;
    let w = 0;
    while i < 128 && w <= k fuel 128 {
        let c = nbx_w[i];
        if c == ' ' {
            w = w + 1;
        } else if w == k {
            put(c);
        }
        i = i + 1;
    }
    put('=');
    put_num(v);
    return 0;
}

fn nb_prop_summary() -> u64 {
    nbx_kw(0, 1);
    nbx_kw(1, xsv_n_in);
    nbx_kw(2, xsv_n_fin);
    nbx_kw(3, xsv_n_drop);
    nbx_kw(4, xpp_n_struck);
    nbx_kw(5, xpp_n_cut);
    nbx_kw(6, xpp_n_slow);
    nbx_kw(7, xpp_n_dead);
    nbx_kw(8, xsv_n_big);
    nbx_kw(9, xsv_n_snd);
    x3_result();                     // TL_XE=3 (src-tl/xe/xe_x3.tl): x3_hot= x3_gen= ...
    xfp_result();                    // footprints (src-tl/xe/xe_fp.tl): xfp_n= xfp_keys= ...
    nbh_end();                       // TL_NB_HOG's line
    return 0;
}

// TL_NB_HOG=<k> (a Hand measurement knob, off by default): k processes
// forked at the first proposal that burn CPU in ~20 us quanta beside the
// build (a stand-in for the node's front workers, which the offline
// builder has none of), and with TL_NB_HOG_Y=<n> the first n of them sleep
// while an r3 close is in flight (store/state_r3.tl sr3_fy_wait, the close
// word TL_XE_FYIELD=1 posts). The summary's nbh line: hogs= y= q= (quanta
// done by all, by the yielding ones) yq= slept_ms= sleeps=.
var nbh_k1: [u8; 16] = "TL_NB_HOG=";
var nbh_k2: [u8; 16] = "TL_NB_HOG_Y=";
var nbh_k3: [u8; 24] = "TL_NB_HOG_NICE=";
var nbh_k4: [u8; 16] = "TL_NB_PIN=";
var nbh_pin: u64;                  // TL_NB_PIN=1: the builder (the leader) on CPU 0, the hogs on CPUs 1 ..; 2: r3's workers off CPU 0 too
var nbh_mk: [u8; 128];
var nbh_nice: u64;
var nbh_t0: u64;                   // the first proposal's clock and the builder's process CPU then (nbh line: lwall_ms, lcpu_ms)
var nbh_c0: u64;                 // TL_NB_HOG_NICE=1: the hogs at nice 19 (setpriority), the r3 workers above them
var nbh_n: u64;
var nbh_y: u64;
var nbh_sh: u64;                   // 4 KiB shared: hog h's quanta @64 h, slept ns @64 h + 8, sleeps @64 h + 16; stop @4088
var nbh_buf: [u64; 32768];
var nbh_m: [u8; 8] = "nbh";

@span(return, 4096) fn nbh_shm() -> u64 {
    if nbh_sh == 0 {
        exit(95);
    }
    return nbh_sh;
}

@halts("a hog: runs until its parent stops it or dies") fn nbh_run(h: u64, y: u64, ppid: u64) -> ! {
    xo_pdeath(ppid);
    if nbh_nice == 1 {
        syscall6(141, 0, 0, 19, 0, 0, 0);
    }
    if nbh_pin != 0 {
        nbh_mask(0, 0);
    }
    let x = wadd(h, 88172645463325252);
    let q = 0;
    let it = 0;
    while it < 1099511627776 fuel 1099511627776 {
        it = it + 1;
        let i = 0;
        while i < 4096 fuel 4096 {
            x = wadd(wmul(x, 6364136223846793005), 1442695040888963407);
            let j = (x >> 33) & 32767;
            nbh_buf[j] = nbh_buf[j] ^ x;
            i = i + 1;
        }
        q = wadd(q, 1);
        store64(mem_sl(nbh_shm(), 4096, 64 * (h & 31), 8), q);
        if y == 1 {
            let ns = sr3_fy_wait(20000000);
            if ns != 0 {
                store64(mem_sl(nbh_shm(), 4096, 64 * (h & 31) + 8, 8), wadd(load64(mem_sl(nbh_shm(), 4096, 64 * (h & 31) + 8, 8)), ns));
                store64(mem_sl(nbh_shm(), 4096, 64 * (h & 31) + 16, 8), wadd(load64(mem_sl(nbh_shm(), 4096, 64 * (h & 31) + 16, 8)), 1));
            }
        }
        if load64(mem_sl(nbh_shm(), 4096, 4088, 8)) != 0 {
            exit(0);
        }
    }
    exit(0);
    return 0;
}

// sched_setaffinity(pid) to CPU 0 alone (one 1) or to the builder's
// allowed CPUs (nbh_am, read before it pinned itself) less CPU 0 (one 0).
var nbh_am: [u8; 128];
fn nbh_mask(pid: u64, one: u64) -> u64 {
    let i = 0;
    while i < 128 fuel 128 {
        nbh_mk[i] = nbh_am[i];
        if one == 1 {
            nbh_mk[i] = 0;
        }
        i = i + 1;
    }
    if one == 1 {
        nbh_mk[0] = 1;
    } else {
        nbh_mk[0] = nbh_am[0] & 254;
    }
    return syscall6(203, pid, 128, bufaddr(nbh_mk), 0, 0, 0);
}

fn nbh_start() -> u64 {
    nbh_pin = imp_env(bufaddr(nbh_k4), 10, 0);
    nbh_t0 = xo_now();
    nbh_c0 = xo_cpu();
    if nbh_pin != 0 {
        syscall6(204, 0, 128, bufaddr(nbh_am), 0, 0, 0);
        nbh_mask(0, 1);
        if nbh_pin == 2 {
            let w = 0;
            while w < 16 fuel 16 {
                let pid = sr3_wpid(w);
                if pid != 0 {
                    nbh_mask(pid, 0);
                }
                w = w + 1;
            }
        }
    }
    nbh_n = imp_env(bufaddr(nbh_k1), 10, 0);
    nbh_y = imp_env(bufaddr(nbh_k2), 12, 0);
    nbh_nice = imp_env(bufaddr(nbh_k3), 15, 0);
    if nbh_n == 0 {
        return 0;
    }
    if nbh_n > 32 {
        nbh_n = 32;
    }
    nbh_sh = os_shm(4096, 0, 95);
    let ppid = xo_getpid();
    let h = 0;
    while h < nbh_n fuel 32 {
        if xo_fork() == 0 {
            let y = 0;
            if h < nbh_y {
                y = 1;
            }
            nbh_run(h, y, ppid);
            exit(0);
        }
        h = h + 1;
    }
    return 0;
}

fn nbh_end() -> u64 {
    put('\n');
    put('n'); put('b'); put('l'); put(' '); put('l'); put('w'); put('a'); put('l'); put('l'); put('_'); put('m'); put('s'); put('=');
    put_num(wsub(xo_now(), nbh_t0) / 1000000);
    put(' '); put('l'); put('c'); put('p'); put('u'); put('_'); put('m'); put('s'); put('=');
    put_num(wsub(xo_cpu(), nbh_c0) / 1000000);
    if nbh_n == 0 {
        return 0;
    }
    store64(mem_sl(nbh_shm(), 4096, 4088, 8), 1);
    let q = 0;
    let yq = 0;
    let ns = 0;
    let k = 0;
    let h = 0;
    let sh = nbh_shm();
    while h < 32 fuel 32 {
        if h < nbh_n {
            let v = load64(mem_sl(sh, 4096, 64 * h, 8));
            q = wadd(q, v);
            if h < nbh_y {
                yq = wadd(yq, v);
            }
            ns = wadd(ns, load64(mem_sl(sh, 4096, 64 * h + 8, 8)));
            k = wadd(k, load64(mem_sl(sh, 4096, 64 * h + 16, 8)));
        }
        h = h + 1;
    }
    put('\n');
    put('n'); put('b'); put('h'); put(' '); put('h'); put('o'); put('g'); put('s'); put('=');
    put_num(nbh_n);
    put(' '); put('y'); put('='); put_num(nbh_y);
    put(' '); put('q'); put('='); put_num(q);
    put(' '); put('y'); put('q'); put('='); put_num(yq);
    put(' '); put('s'); put('l'); put('e'); put('p'); put('t'); put('_'); put('m'); put('s'); put('='); put_num(ns / 1000000);
    put(' '); put('s'); put('l'); put('e'); put('e'); put('p'); put('s'); put('='); put_num(k);
    return 0;
}


// TL_NB_XFEED=1 (scripts/node-build/bench.sh's XE_PIPE arm sets it): the
// input's admission off L, as in the node, where front workers and the
// admission process (src-tl/xe/xe_in.tl) hand L ready records: a feeder
// process forked before the clock reads the input (nb_more) and makes each
// transaction's record (src-tl/xe/xe_src.tl xsv_xf_take: raw copied, hash,
// gas), L takes them off the ready ring in its feed; the mempool stays empty.
// L takes at most FEED records a block (the arrivals the mempool feed gives,
// two before the first), the feeder keeps TL_NB_XFEED_AHEAD (default two
// FEEDs; none past XSV_N) written ahead of what L took, so their bytes are
// still in cache when L reads them. L waits for that many (or all) before
// the clock, and in the loop, with nothing ready, for the feeder (that wait
// counts as admit).
var nbf_k: [u8; 16] = "TL_NB_XFEED=";
var nbf_ka: [u8; 24] = "TL_NB_XFEED_AHEAD=";
var nbf_feed: u64;

@halts("the feeder: exits once every input transaction is ready") fn nbf_run(ppid: u64) -> ! {
    xo_pdeath(ppid);
    xsv_xf = 2;
    let sk = 0;
    let it = 0;
    while it < 1099511627776 fuel 1099511627776 {
        it = it + 1;
        if nb_more() == 0 {
            break;
        }
        let j = wsub(nb_used, nb_w0);
        if j >= NB_TXN {
            xo_exit(70);
        }
        let n = nb_len[j];
        let t = xsv_xf_take(mem_sl(nb_txbm(), NB_TXB, nb_off[j], n), n, nb_used);
        if t == 2 {
            xsv_xf_pubr();
            if xsv_xf_reap() == 0 {
                rcw_nap(5000);
            }
            continue;
        }
        if t == 0 {
            sk = wadd(sk, 1);
            xsv_xf_set(8, sk);
        }
        nb_used = wadd(nb_used, 1);
        if (nb_used & 63) == 0 {
            xsv_xf_pubr();
            xsv_xf_reap();
        }
    }
    xsv_xf_pubr();
    xsv_xf_set(24, nb_used);
    xsv_xf_set(16, 1);
    xo_exit(0);
}

// 1 with the feeder started (TL_NB_XFEED=1), else 0.
fn nb_xf_start(feed: u64) -> u64 {
    if imp_env(bufaddr(nbf_k), 12, 0) != 1 {
        return 0;
    }
    nbf_feed = feed;
    let ahd = imp_env(bufaddr(nbf_ka), 18, wmul(feed, 2));
    if ahd == 0 || ahd > XSV_N - 1 {
        ahd = XSV_N - 1;
    }
    xsv_xf_ahd = ahd;
    xsv_xf_lim = feed;
    if xsv_xf_init() != 0 {
        xo_exit(70);
    }
    // the feeder forked without L's big private mappings (xe_x4.tl
    // x4_fork_skip, as r3's workers and the lanes are), so a page L writes
    // in one is not copied at its first write after the fork; the input
    // window it reads is shared (nb_txb_new)
    let ppid = xo_getpid();
    flush();
    x4_fork_skip(1);
    if xo_fork() == 0 {
        nbf_run(ppid);
    }
    x4_fork_skip(0);
    nb_used = nb_n;                  // the feeder's from here (L reads no more input)
    let it = 0;
    while it < 100000000 fuel 100000000 {
        it = it + 1;
        if xsv_xf_w(16) == 1 || wadd(xsv_xf_w(0), xsv_xf_w(8)) >= ahd {
            break;
        }
        rcw_nap(100000);
    }
    return 1;
}

// In the loop: waits while nothing is ready and the feeder runs; then the
// transactions no block has taken yet (0: the loop ends, as the default
// node's does with its mempool empty: xsv_xf_todo).
fn nb_xf_wait() -> u64 {
    if nbf_feed != 0 {
        xsv_xf_lim = wadd(xsv_xf_lim, nbf_feed);
    }
    let it = 0;
    while it < 1000000000 fuel 1000000000 {
        it = it + 1;
        if xsv_xf_any() == 1 || xsv_xf_w(16) == 1 {
            break;
        }
        rcw_nap(10000);
    }
    return xsv_xf_todo();
}

fn nb_xf_left() -> u64 {
    return xsv_xf_todo();
}

// The input window's mapping: shared with TL_NB_XFEED=1 (the feeder forks
// without L's private mappings), else private.
@span(return, NB_TXB) fn nb_txb_new() -> u64 {
    if imp_env(bufaddr(nbf_k), 12, 0) == 1 {
        return xo_map(NB_TXB, 0);
    }
    return nd_alloc(NB_TXB);
}

// mc_xseal: xe_seal's root helper (src-tl/xe/xe_seal.tl xsl_start,
// xsl_hpost, xsl_hwait, xsl_serve, xsl_stop; the file run instrumented by
// tests/conc/inst.pl) under the model checker (src-tl/tests/mc.tl). Every
// schedule up to PB preemptions of the real xsl_ code:
//
//   mc_xseal B N PB RUNS TOUT DIE RC
//     the caller (participant 0) seals B blocks of N transactions through
//     xsl_block (which posts the block's raw bytes to the helper,
//     xsl_hpost, computes the receipts root itself and waits for the
//     helper's transactions root, xsl_hwait), then stops the helper
//     (xsl_stop); the helper (participant 1) runs xsl_serve. Before each
//     block the caller rewrites the raw bytes in place (one buffer, as the
//     records' slots are reused). DIE b: the helper dies just before it
//     answers block b: the caller must see it (xsl_hwait's wait4 poll,
//     past its timeouts: TOUT 1) and compute the root itself. RC 1: before
//     each xsl_block the caller also puts a receipts trie of N entries
//     into mpt.tl, posts it (xsl_rpost: its values copied into the
//     shared region), closes it (mpt_truncate, the arena reused) and,
//     once xsl_block returned, waits for its root (xsl_rwait), so both
//     kinds of post are outstanding at once on the doorbell; with the
//     helper dead the caller roots its copy (xsl_rlocal), or, when no post
//     was taken, the entries (xsl_mpt_root); every receipts root checked
//     against xsl_mpt_root's (main, before the runs). RC 2: the receipts
//     trie posted once xsl_block returned instead, and waited for at once
//     (so the caller waits on the helper's receipts answer, as on its
//     transactions answer).
//
// Checks: the raw bytes, the block's pairs (XSL_S_N, XSL_S_TP, XSL_S_TL)
// and the answer (XSL_S_ERR, XSL_S_ROOT) are data (races: the caller
// rewrites a block's bytes and pairs only once the helper answered it, and
// reads the answer only once it is there); every shared word has one
// writer; check 1: xsl_block failed; check 2: a transactions or receipts
// root differs from the one xsl_block computes without the helper (main,
// before the runs).
//
// Shims (tests/conc/xseal.files): xsl_start's fork returns a fake pid (the
// model checker forks the helper), xsl_serve returns on XSL_STOP instead
// of exiting, xsl_hwait's wait4 poll of the helper reads the participant's
// state, and a hook before the helper's answer lets a run kill it there.

const MX_TL = 40;           // bytes a transaction
var mx_b: u64;
var mx_n: u64;
var mx_die: u64;
var mx_raw: u64;            // the shared raw bytes: transaction k at 64 k
var mx_exp: [u8; 4096];     // block b's roots (transactions, receipts) at 64 (b - 1)
var mx_priv: [u8; 4096];    // the raw bytes for the reference roots (private)
var mx_q: [u8; 64];         // every transaction's receipt bytes
var mx_bloom: [u8; 256];
var mx_out: [u8; 320];
var mx_rc: u64;
var mx_rexp: [u8; 512];     // block b's receipts trie's root at 32 (b - 1)
var mx_rv: [u8; 16];        // a receipts entry's value
var mx_rout: [u8; 32];

// ---- shims the instrumented xe_seal.tl calls ----

@trusted("mc harness: xsl_start's fork: the model checker forks the helper; a pid that is not 0") fn mch_fork() -> u64 {
    return 1000001;
}

// A reaped exit orders everything the helper did before the reaper's next
// step (its vector clock joins the caller's), as wait4 does.
@trusted("mc harness: xsl_hwait's wait4(helper, WNOHANG): the helper's pid once its participant died") fn mch_reaped(pid: u64) -> u64 {
    if mc_alive(1) == 0 {
        if mc_me != 0 {
            mc_join(mc_me - 1, MC_PB0 + MC_PBW + PS_VC);
        }
        return pid;
    }
    return 0;
}

@trusted("mc harness: the helper dies just before it answers block DIE") fn mch_hdie(r: u64) -> u64 {
    if mx_die != 0 && r == mx_die {
        mc_die();
    }
    return 0;
}

// ---- the blocks ----

// Word w of transaction k of block b (any bytes: xsl_root hashes values as
// they are).
@trusted("mc harness") fn mx_word(b: u64, k: u64, w: u64) -> u64 {
    return mc_mix(wadd(wmul(b, 1000003), wadd(wmul(k, 101), w)));
}

@trusted("mc harness: block b's puts (its raw bytes at raw + 64 k, already written) and its xsl_block into mx_out") fn mx_block(b: u64, raw: u64) -> u64 {
    let k = 0;
    while k < mx_n && k < 32 fuel 32 {
        if xsl_put_gen(k, raw + 64 * k, MX_TL, bufaddr(mx_q), 10, wadd(21000, k), bufaddr(mx_bloom)) != 0 {
            mc_fail(1, b, k);
        }
        k = k + 1;
    }
    return xsl_block(mx_n, bufaddr(mx_out));
}

// Block b's receipts trie (RC): N entries put into mpt.tl since a new mark,
// keys rlp(k), each value 12 bytes of block b's words: the mark.
@trusted("mc harness") fn mx_rput(b: u64) -> u64 {
    let m = mpt_mark();
    let k = 0;
    while k < mx_n && k < 32 fuel 32 {
        store64(bufaddr(mx_rv), mx_word(wadd(b, 100), k, 0));
        store64(bufaddr(mx_rv) + 8, mx_word(wadd(b, 100), k, 1));
        enc_init();
        enc_u64(k);
        let kl = wp;
        mpt_put(enc_at(0, kl), kl, bufaddr(mx_rv), 12);
        k = k + 1;
    }
    return m;
}

// Block b's receipts trie posted (xsl_rpost), then closed: the post, or 0
// with the entries rooted here into mx_rout (no helper by now).
@trusted("mc harness") fn mx_rpost(b: u64) -> u64 {
    let rm = mx_rput(b);
    let rq = xsl_rpost(rm);
    if rq == 0 {
        if xsl_mpt_root(rm, bufaddr(mx_rout)) != 1 {
            mc_fail(3, b, 0);
        }
    }
    mpt_truncate(rm);
    return rq;
}

@trusted("mc harness: the reference roots of every block, without the helper (before the runs)") fn mx_ref() -> u64 {
    let b = 1;
    while b <= mx_b && b < 64 fuel 64 {
        let k = 0;
        while k < mx_n && k < 32 fuel 32 {
            let w = 0;
            while w < MX_TL / 8 fuel 8 {
                store64(bufaddr(mx_priv) + 64 * k + 8 * w, mx_word(b, k, w));
                w = w + 1;
            }
            k = k + 1;
        }
        if mx_block(b, bufaddr(mx_priv)) != 0 {
            exit(96);
        }
        let i = 0;
        while i < 64 fuel 64 {
            mx_exp[64 * (b - 1) + i] = mx_out[i];
            i = i + 1;
        }
        if mx_rc != 0 {
            let m = mx_rput(b);
            if xsl_mpt_root(m, bufaddr(mx_rout)) != 1 {
                exit(96);
            }
            mpt_truncate(m);
            i = 0;
            while i < 32 fuel 32 {
                mx_rexp[32 * (b - 1) + i] = mx_rout[i];
                i = i + 1;
            }
        }
        b = b + 1;
    }
    return 0;
}

@trusted("mc harness: the run root's setup with the real xe_seal code: the helper's region (xsl_start, its fork shimmed), the raw bytes; then the ranges") fn mch_setup() -> u64 {
    if xsl_start() != 0 {
        mc_exit_now(96);
    }
    mx_raw = xo_map(4096, XO_POP);
    let sh = xsl_shp();
    // the control words (the doorbell and the receipts' request and
    // answer among them, on the request's and the answer's lines)
    mc_shared(sh, XSL_S_N);
    mc_data(sh + XSL_S_N, 8);
    mc_data(sh + XSL_S_ERR, 8);
    mc_data(sh + XSL_S_ROOT, 32);
    mc_data(sh + XSL_S_TP, 8 * mx_n);
    mc_data(sh + XSL_S_TL, 8 * mx_n);
    mc_data(mx_raw, 64 * mx_n);
    if mx_rc != 0 {
        mc_data(sh + XSL_S_RN, 8);
        mc_data(sh + XSL_S_RERR, 8);
        mc_data(sh + XSL_S_RROOT, 32);
        mc_data(sh + XSL_S_RL, 8 * mx_n);
        mc_data(sh + XSL_S_RV, 12 * mx_n);
    }
    return 0;
}

@trusted("mc harness") fn mch_np() -> u64 {
    return 2;
}

@trusted("mc harness: the caller on the real xe_seal code") fn mx_caller() -> u64 {
    let h = 0;
    let b = 1;
    while b <= mx_b && b < 64 fuel 64 {
        let k = 0;
        while k < mx_n && k < 32 fuel 32 {
            let w = 0;
            while w < MX_TL / 8 fuel 8 {
                mc_hst(mx_raw + 64 * k + 8 * w, mx_word(b, k, w));
                w = w + 1;
            }
            k = k + 1;
        }
        // RC: the receipts trie posted, then closed (its arena reused)
        let rq = 0;
        if mx_rc == 1 {
            rq = mx_rpost(b);
        }
        let e = mx_block(b, mx_raw);
        if e != 0 {
            mc_fail(1, b, e);
        }
        if mx_rc == 2 {
            rq = mx_rpost(b);
        }
        if mx_rc != 0 {
            if rq != 0 && xsl_rwait(rq, bufaddr(mx_rout)) != 0 {
                if xsl_rlocal(bufaddr(mx_rout)) != 0 {
                    mc_fail(3, b, 1);
                }
            }
            let j = 0;
            while j < 32 fuel 32 {
                if mx_rout[j] != mx_rexp[32 * (b - 1) + j] {
                    mc_fail(4, b, j);
                }
                h = wadd(wmul(h, 31), mx_rout[j]);
                j = j + 1;
            }
        }
        let i = 0;
        while i < 64 fuel 64 {
            if mx_out[i] != mx_exp[64 * (b - 1) + i] {
                mc_fail(2, b, i);
            }
            h = wadd(wmul(h, 31), mx_out[i]);
            i = i + 1;
        }
        b = b + 1;
    }
    xsl_stop();
    mc_result(h);
    return 0;
}

@trusted("raw syscall: getppid") fn mx_ppid() -> u64 {
    return syscall6(110, 0, 0, 0, 0, 0, 0);
}

@trusted("mc harness") fn mch_proc(p: u64) -> u64 {
    if p == 0 {
        return mx_caller();
    }
    return xsl_serve(mx_ppid());
}

fn main() -> u64 {
    mx_b = mv_argnum(1, 2);
    mx_n = mv_argnum(2, 2);
    let pb = mv_argnum(3, 2);
    let runs = mv_argnum(4, 1000000);
    let tout = mv_argnum(5, 0);
    mx_die = mv_argnum(6, 0);
    mx_rc = mv_argnum(7, 0);
    if mx_b == 0 || mx_b > 16 || mx_n == 0 || mx_n > 32 || mx_rc > 2 {
        return 2;
    }
    if runs == 0 {
        runs = 1000000;
    }
    let i = 0;
    while i < 10 fuel 10 {
        mx_q[i] = wadd(i, 0xc0) & 255;
        i = i + 1;
    }
    xsl_init();
    if mx_rc != 0 {
        mpt_init();
    }
    mx_ref();
    mc_set_shard(mv_argnum(18, 0), mv_argnum(19, 1));
    let r = mc_explore(pb, runs, tout, 1);
    if mv_argnum(20, 0) == 1 {
        mc_dump_cov(2);
    }
    return r;
}

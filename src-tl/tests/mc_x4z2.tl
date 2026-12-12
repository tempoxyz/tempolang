// mc_x4z2: TL_XE4_Z2's second sealer Z2 and its sealer Z (src-tl/xe/xe_x4.tl:
// x4_zroot on Z; x4_z2main and x4_z2half on Z2), the real functions at
// their own lines (tests/conc/x4z2.files), under the model checker
// (src-tl/tests/mc.tl). Every schedule up to PB preemptions:
//
//   mc_x4z2 B N PB RUNS TOUT DIE REFUSE
//     Z (participant 0) roots B blocks of N receipt values as x4_zserve
//     does: each value written into its value buffer (x4_vb, shared with
//     Z2), xsl_val, then x4_zroot (the values' places into Z2's table, the
//     post, its own lower half of the deepest level, the wait for Z2's
//     answer, Z2's references or the upper half itself, the levels above).
//     After the last block Z posts X4_STOP (the node's Z2 dies with Z).
//     Z2 (participant 1) runs x4_z2main as it is. DIE b: Z2 dies just
//     before it answers its b-th post: Z must root the block itself once
//     its bounded wait runs out (TOUT 1: a wait times out only when nothing
//     else can move, so each of its 40 tries times out). REFUSE 1: Z2 answers every post with an error: Z
//     roots the upper half itself.
//
// Checks: the table, X4_Z2_N, Z2's answer words (ERR, MID) and references
// and the values are data (races: Z writes the table and values only
// before its post or once Z2 answered the last one; Z reads the answer
// only after X4_Z2_DONE); REQ and DONE have one writer each; check 1: the
// root Z took is not the one its own values give; check 4: Z rooted the
// upper half itself although Z2 was alive, answered without error and no
// wait timed out (TOUT 0), or did not when Z2 refused.
//
// Not modelled: the trie's bytes and its levels (xsl_shape, xsl_r2cut,
// xsl_hlev, xsl_hash, xsl_root, xsl_val: a root node over one level of
// leaves, each leaf a hash of exactly the value words the real ones read,
// so a stale or torn read changes the root), x4_z2start's fork and
// mappings (the setup's), x4_zserve's receipts (x4_mc covers them). A Z2
// that is only late (TOUT with no DIE) while Z posts its next block reads
// a table Z is rewriting: its answer carries the old sequence number, which
// Z ignores; the checker reports that race, so no case lets a wait time out
// while Z2 can still move.
// Shims (tests/conc/x4z2.files): X4_Z2MIN is 2; mem_copy goes through the hooks (mx_cpy); a hook before
// Z2's answer lets a run kill it there (mch_z2die) or turn its answer
// into a refusal (mch_z2err).

const PR_MAXTX = 32768;
const X3_U32 = 4294967295;
const IMP_KEPT_REC = 2097152;
const IMP_MAX_TX = 65536;
const XR_K_SHIFT = 4;
const XR_K_MEMO = 2;
const XM_BASEFEE = 16;
const XM_PARTS = 40;
const XP_FEE = 1;
const XI_MAX = 2097152;
const XI_REC = 256;
const XE_NTOK = 4;
const XT_REC = 256;
const XSV_RAWC = 512;
const XBG_MAX = 131072;
const XM_R_RECS = 1;
const XE_RES = 8;
const XR_SZ = 256;
const XPP_CAP = 8388608;
const MX_MAXN = 8;           // values a block, at most
const MX_VS = 64;            // value k at MX_VS * k in the value buffer

// xe_seal.tl's names x4_zroot and x4_z2half use (the stub's sizes)
const XSL_MAXND = 64;
const XSL_RE = 48;
const XSL_REB = 3072;        // XSL_MAXND * XSL_RE
const XSL_NLEV = 40;
const XSL_E_N = 1;
var xsl_lev: [u64; XSL_NLEV];
var xsl_nlev: u64;
var xsl_ref: [u8; XSL_REB];
var xsl_tp: [u64; PR_MAXTX];
var xsl_tl: [u64; PR_MAXTX];
var xsl_bad: u64;

var xe_x4: u64;
var imp_bm_skip: u64;
var xm_base: u64;

var mx_b: u64;
var mx_n: u64;
var mx_tout: u64;
var mx_die: u64;
var mx_refuse: u64;
var mx_z2n: u64;            // Z2: posts it reached the answer of
var mx_self: u64;           // Z: 1 when it rooted the upper half itself this block
var mx_out: [u8; 32];       // Z: x4_zroot's root

// ---- stubs and shims ----

@trusted("mc harness") fn mx_f(a: u64, b: u64) -> u64 {
    return mc_mix(wadd(wmul(a, 1099511628211), b));
}

@trusted("mc harness: lib/mem.tl's mem_copy through the hooks (whole words)") fn mx_cpy(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i + 8 <= n && i < 4096 fuel 512 {
        mc_hst(d + i, mc_hld(s + i));
        i = i + 8;
    }
    return 0;
}

@trusted("mc harness: xsl_val's stub: value k's place") fn xsl_val(k: u64, p: u64, l: u64) -> u64 {
    if k >= XSL_MAXND || l == 0 {
        xsl_bad = 1;
        return 2;
    }
    xsl_tp[k] = p;
    xsl_tl[k] = l;
    return 0;
}

// The stub's layout of n values: level 0 the root (node 0), level 1 the
// leaves (nodes 1 .. n).
@trusted("mc harness: xsl_shape's stub: two levels") fn xsl_shape(n: u64) -> u64 {
    if n == 0 || n + 1 > XSL_MAXND {
        return XSL_E_N;
    }
    xsl_nlev = 2;
    xsl_lev[0] = 0;
    xsl_lev[1] = 1;
    xsl_lev[2] = n + 1;
    return 0;
}

@trusted("mc harness: xsl_r2cut's stub: the leaves split in two") fn xsl_r2cut() -> u64 {
    let lv = xsl_nlev;
    if lv == 0 || lv >= XSL_NLEV {
        return 0;
    }
    let x0 = xsl_lev[lv - 1];
    let x1 = xsl_lev[lv];
    if x1 > XSL_MAXND || x0 >= x1 || x1 - x0 < 2 {
        return 0;
    }
    let mid = x0 + (x1 - x0) / 2;
    return x0 | (mid << 20) | (x1 << 40);
}

// Leaf x's reference: a hash of value x - 1's words, read through the
// hooks (the buffer is shared); the root: a hash of the leaves'
// references, into out.
@trusted("mc harness: xsl_hlev's stub over exactly its inputs") fn xsl_hlev(t: u64, xa: u64, e: u64, out: u64) -> u64 {
    let lf = xsl_lev[1];
    let x = xa;
    while x < e && x < XSL_MAXND fuel XSL_MAXND {
        if x >= lf {
            let k = x - lf;
            let h = mx_f(k, xsl_tl[k]);
            let i = 0;
            while i < xsl_tl[k] && i < 64 fuel 8 {
                h = mx_f(h, mc_hld(xsl_tp[k] + i));
                i = i + 8;
            }
            store64(bufaddr(xsl_ref) + XSL_RE * x, h);
        } else {
            let h = 0;
            let y = lf;
            while y < xsl_lev[2] && y < XSL_MAXND fuel XSL_MAXND {
                h = mx_f(h, load64(bufaddr(xsl_ref) + XSL_RE * y));
                y = y + 1;
            }
            store64(out, h);
            store64(out + 8, xsl_lev[2] - lf);
        }
        x = x + 1;
    }
    if mc_me == 1 && xa > lf && xa < xsl_lev[2] {
        mx_self = 1;
    }
    return 0;
}

@trusted("mc harness: xsl_hash's stub: every level, deepest first") fn xsl_hash(t: u64, out: u64) -> u64 {
    let lv = xsl_nlev;
    while lv > 0 fuel XSL_NLEV {
        lv = lv - 1;
        xsl_hlev(t, xsl_lev[lv], xsl_lev[lv + 1], out);
    }
    return 0;
}

@trusted("mc harness: xsl_root's stub") fn xsl_root(n: u64, out: u64) -> u64 {
    if xsl_bad != 0 {
        xsl_bad = 0;
        return 2;
    }
    let e = xsl_shape(n);
    if e != 0 {
        return e;
    }
    return xsl_hash(0, out);
}

@trusted("mc harness: Z2 dies just before it answers its DIE-th post") fn mch_z2die() -> u64 {
    mx_z2n = wadd(mx_z2n, 1);
    if mx_die != 0 && mx_z2n >= mx_die {
        mc_die();
    }
    return 0;
}

@trusted("mc harness: REFUSE 1 turns Z2's answer into an error") fn mch_z2err(e: u64) -> u64 {
    if mx_refuse != 0 {
        return 7;
    }
    return e;
}

// ---- the run ----

@trusted("mc harness: the run root's setup as x4_zmain and x4_z2start make it (x4_vb shared, REQ and DONE 0, Z2 on); then the ranges") fn mch_setup() -> u64 {
    xe_x4 = 1;
    x4_z2want = 1;
    x4_vb = xo_map(X4_VBT, 0);
    let z2 = x4_vb + X4_VB;
    x4_z2wr(X4_Z2_REQ, 0);
    x4_z2wr(X4_Z2_DONE, 0);
    x4_z2seq = 0;
    x4_z2 = X4Z2.On;
    x4_z2pid = 1000002;
    mc_shared(z2 + X4_Z2_REQ, 8);
    mc_shared(z2 + X4_Z2_DONE, 8);
    mc_data(z2 + X4_Z2_N, 24);                       // N, ERR, MID
    mc_data(z2 + X4_Z2_TAB, 16 * MX_MAXN);
    mc_data(z2 + X4_Z2_REF, XSL_RE * XSL_MAXND);
    mc_data(x4_vb, MX_VS * MX_MAXN);
    mc_data_sc(1);
    return 0;
}

@trusted("mc harness") fn mch_np() -> u64 {
    return 2;
}

@trusted("mc harness: value k of block b") fn mx_val(b: u64, k: u64) -> u64 {
    return mx_f(wadd(b, 0x5151), k);
}

@trusted("mc harness: Z's block b on the real x4_zroot") fn mx_block(b: u64) -> u64 {
    let n = mx_n;
    let vb = x4_vbm();
    let k = 0;
    while k < n && k < MX_MAXN fuel MX_MAXN {
        mc_hst(vb + MX_VS * k, mx_val(b, k));
        xsl_val(k, vb + MX_VS * k, 8);
        k = k + 1;
    }
    mx_self = 0;
    let e = x4_zroot(n, bufaddr(mx_out));
    if e != 0 {
        mc_fail(1, b, e);
    }
    // the root Z's own values give
    let h = 0;
    k = 0;
    while k < n && k < MX_MAXN fuel MX_MAXN {
        h = mx_f(h, mx_f(mx_f(k, 8), mx_val(b, k)));
        k = k + 1;
    }
    if load64(bufaddr(mx_out)) != h || load64(bufaddr(mx_out) + 8) != n {
        mc_fail(1, b, load64(bufaddr(mx_out)));
    }
    if mx_refuse != 0 && mx_self == 0 {
        mc_fail(4, b, 1);
    }
    if mx_refuse == 0 && mx_die == 0 && mx_tout == 0 && mx_self == 1 {
        mc_fail(4, b, 2);
    }
    return h;
}

@trusted("mc harness: Z on the real x4_zroot") fn mx_z() -> u64 {
    let r = 0;
    let b = 1;
    while b <= mx_b && b < 16 fuel 16 {
        r = mx_f(r, mx_block(b));
        b = b + 1;
    }
    mc_result(r);
    // the harness's stop (the node's Z2 dies with Z)
    let z2 = x4_vb + X4_VB;
    mc_hst(z2 + X4_Z2_REQ, X4_STOP);
    mc_wake(0, z2 + X4_Z2_REQ, 1);
    return 0;
}

@trusted("raw syscall: getppid") fn mx_ppid() -> u64 {
    return syscall6(110, 0, 0, 0, 0, 0, 0);
}

@trusted("mc harness") fn mch_proc(p: u64) -> u64 {
    if p == 0 {
        return mx_z();
    }
    return x4_z2main(mx_ppid());
}

fn main() -> u64 {
    mx_b = mv_argnum(1, 2);
    mx_n = mv_argnum(2, 4);
    let pb = mv_argnum(3, 2);
    let runs = mv_argnum(4, 1000000);
    mx_tout = mv_argnum(5, 0);
    mx_die = mv_argnum(6, 0);
    mx_refuse = mv_argnum(7, 0);
    if mx_b == 0 || mx_b > 15 || mx_n < 2 || mx_n > MX_MAXN {
        return 2;
    }
    if runs == 0 {
        runs = 1000000;
    }
    mc_set_shard(mv_argnum(18, 0), mv_argnum(19, 1));
    let r = mc_explore(pb, runs, mx_tout, 1);
    if mv_argnum(20, 0) == 1 {
        mc_dump_cov(2);
    }
    return r;
}

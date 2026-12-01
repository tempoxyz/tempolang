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

// TL_NB_RCPT=1 (a test knob: tests/node/xe_x3's jgti and jlti inputs): the
// receipts kept (imp_keep on from the first proposal, as the RPC keeps
// them), and after each proposal "Q <number> <k> <status> <gas used>
// <cumulative gas>" for each of its transactions k in block order, so a
// test reads named transactions' receipts on every path (TL_XE unset, 3, 4,
// TL_XE_SHARD) and compares them.
var nbx_k2: [u8; 16] = "TL_NB_RCPT=";
var nbx_rc: u64;                   // TL_NB_RCPT (read at the first proposal)

fn nbx_rcpt() -> u64 {
    if imp_keep != 1 || imp_kept_over != 0 || imp_kept_num == 0 {
        return 0;
    }
    let n = imp_kept_n;
    let k = 0;
    while k < n && k < IMP_MAX_TX fuel IMP_MAX_TX {
        let r = imp_kept_m() + k * 32;
        put('Q'); put(' ');
        put_num(wsub(imp_kept_num, 1));
        put(' '); put_num(k);
        put(' '); put_num(load64(r));
        put(' '); put_num(load64(r + 16));
        put(' '); put_num(load64(r + 8));
        put('
');
        k = k + 1;
    }
    return 0;
}

@span(parent, 32, out, 32) fn nb_propose(parent: u64, view: u64, ts_ms: u64, out: u64) -> u64 {
    if nbx_np == 0 {
        nbx_sk = imp_env(bufaddr(nbx_k1), 12, 0);
        nbx_rc = imp_env(bufaddr(nbx_k2), 11, 0);
        if nbx_rc == 1 {
            imp_keep = 1;
        }
    }
    let r = xg_propose(parent, view, ts_ms, out);
    nbx_np = wadd(nbx_np, 1);
    if nbx_rc == 1 && r == 1 {
        nbx_rcpt();
    }
    if nbx_sk != 0 && nbx_np == nbx_sk && xe_mode == 3 && x3_h > 0 && x3_h <= PR_MAXTX {
        put('n'); put('b'); put('x'); put(' '); put('s'); put('e'); put('e'); put('n'); put('k'); put(' ');
        nb_hex(x3_rec(x3_h - 1) + XR_SEEN, 32);
        put('\n');
    }
    nb_blk = xpp_buf;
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
    return 0;
}

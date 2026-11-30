// wb's binding and desugaring commands (after wb/main.tl's):
//
//   wb resolve SYN BIND     every word token: ordinal, line, text, and D
//                           (a declaration), R and the declaration's
//                           ordinal (a reference), P (a prelude name),
//                           U (unresolved) or - (neither)
//   wb names SYN BIND       the name errors (unresolved, duplicate); exit
//                           1 if there is one
//   wb rename SYN BIND      the program printed (lines kept) with every
//                           declaration renamed NAME_wK and each reference
//                           with it (prelude and keep names stay)
//   wb desugar SYN DS       the program rewritten by the .ds rules
//                           (wb/rewrite.tl) and printed, lines kept,
//                           brackets added where levels need them
//   wb names2 SYN BIND DS   the name errors of the desugared program

var wb_cmds2: [u8; 64] = "resolve names rename desugar names2 ";
var wb_cmo2: [u64; 8];
var wb_cml2: [u64; 8];
var wo: [u64; WT_CAP];

@total fn wb_is2(a: u64, k: u64) -> u64 {
    if k >= 8 || a > 140737488355328 {
        return 0;
    }
    let i = 0;
    let n = 0;
    let s = 0;
    while i < 64 fuel 64 {
        let c = wb_cmds2[i];
        if c == 0 {
            break;
        }
        if c == ' ' {
            if n == k {
                let j = 0;
                while s + j < i && j < 16 fuel 16 {
                    let x = s + j;
                    if x >= 64 {
                        return 0;
                    }
                    if load8(a + j) != wb_cmds2[x] {
                        return 0;
                    }
                    j = j + 1;
                }
                return load8(a + j) == 0;
            }
            if n < 64 {
                n = n + 1;
            }
            s = i + 1;
        }
        i = i + 1;
    }
    return 0;
}

@total fn wb_word(t: u64) -> u64 {
    if t >= n_wt || t >= WT_CAP {
        return 0;
    }
    return wt_k[t] < WT_LIT0 && wb_isal(wl_src(wt_s[t]));
}

fn wb_resolve_out() -> u64 {
    let n = 0;
    let t = 0;
    while t < n_wt && t < WT_CAP fuel WT_CAP {
        if wb_word(t) {
            wo[t] = n;
            if n < WT_CAP {
                n = n + 1;
            }
        }
        t = t + 1;
    }
    t = 0;
    while t < n_wt && t < WT_CAP fuel WT_CAP {
        if wb_word(t) {
            put_num(wo[t]);
            put(' ');
            put_num(wt_line[t]);
            put(' ');
            wl_put_tok(t);
            put(' ');
            let d = tk_dc[t];
            let r = tk_rf[t];
            if d != 0 {
                put('D');
            } else if r != 0 && r <= WB_RF {
                let x = rf_dc[r - 1];
                if x == WG_NONE || x >= WB_DC {
                    put('U');
                } else {
                    let dt = dc_tok[x];
                    if dt >= WT_CAP {
                        put('P');
                    } else {
                        put('R');
                        put(' ');
                        put_num(wo[dt]);
                    }
                }
            } else {
                put('-');
            }
            put('\n');
        }
        t = t + 1;
    }
    return 0;
}

var wb_un: [u8; 16] = "unresolved ";
var wb_du: [u8; 16] = "duplicate ";

fn wb_names_out() -> u64 {
    let bad = 0;
    let i = 0;
    while i < n_rf && i < WB_RF fuel WB_RF {
        if rf_dc[i] == WG_NONE {
            let t = rf_tok[i];
            if t < WT_CAP {
                let j = 0;
                while j < 11 fuel 11 {
                    put(wb_un[j]);
                    j = j + 1;
                }
                put_num(wt_line[t]);
                put(' ');
                wl_put_tok(t);
                put('\n');
                bad = 1;
            }
        }
        i = i + 1;
    }
    let k = 0;
    while k < bn_ndup && k < 4096 fuel 4096 {
        let t = bn_dup_tok[k];
        if t < WT_CAP {
            let j = 0;
            while j < 10 fuel 10 {
                put(wb_du[j]);
                j = j + 1;
            }
            put_num(wt_line[t]);
            put(' ');
            wl_put_tok(t);
            put('\n');
            bad = 1;
        }
        k = k + 1;
    }
    return bad;
}

// Give declaration d its new name NAME_wD in the grammar pool.
@total fn wb_newname(d: u64) -> u64 {
    if d >= WB_DC || d >= WT_CAP {
        return 0;
    }
    let t = dc_tok[d];
    if t >= WT_CAP {
        return 0;
    }
    let nm = dc_nm[d];
    if nm < WB_NM && nm_keep[nm] {
        return 0;
    }
    let p = wg_npool;
    let s = wt_s[t];
    let e = wt_e[t];
    let i = s;
    while i < e && i < MAX_SRC fuel MAX_SRC {
        wg_put(src[i]);
        i = i + 1;
    }
    wg_put('_');
    wg_put('w');
    // d in decimal.
    let dv = 1;
    let it = 0;
    while dv <= d / 10 && it < 20 fuel 20 {
        it = it + 1;
        dv = dv * 10;
    }
    let it2 = 0;
    while it2 < 20 fuel 20 {
        it2 = it2 + 1;
        wg_put('0' + (d / dv) % 10);
        if dv < 10 {
            break;
        }
        dv = dv / 10;
    }
    if wg_npool < p {
        return 0;
    }
    wq_rn_s[d] = p;
    wq_rn_l[d] = wg_npool - p;
    return d + 1;
}

fn wb_rename() -> u64 {
    let d = 0;
    while d < n_dc && d < WB_DC fuel WB_DC {
        let x = wb_newname(d);
        let t = dc_tok[d];
        if x != 0 && t < WT_CAP {
            wq_ren[t] = x;
        }
        d = d + 1;
    }
    let i = 0;
    while i < n_rf && i < WB_RF fuel WB_RF {
        let x = rf_dc[i];
        let t = rf_tok[i];
        if x < WB_DC && x < WT_CAP && t < WT_CAP && wq_rn_l[x] != 0 {
            wq_ren[t] = x + 1;
        }
        i = i + 1;
    }
    wq_renon = 1;
    return 0;
}

fn wb_cli2(cmd: u64, r0: u64) -> u64 {
    if argc() < 4 {
        exit(2);
    }
    let r = r0;
    if wb_is2(cmd, 3) {
        rw_load(sys_argv(3));
        let x = rw_run(r);
        wq_keep = 1;
        wq_paren = 3;
        wq_node(WQ_DEPTH, x, 0);
        wq_finish();
        flush();
        return 0;
    }
    if wb_is2(cmd, 4) {
        if argc() < 5 {
            exit(2);
        }
        rw_load(sys_argv(4));
        r = rw_run(r);
        bb_load(sys_argv(3));
        bn_run(r);
        let bad = wb_names_out();
        flush();
        return bad;
    }
    bb_load(sys_argv(3));
    bn_run(r);
    if wb_is2(cmd, 0) {
        wb_resolve_out();
    } else if wb_is2(cmd, 1) {
        let bad = wb_names_out();
        flush();
        return bad;
    } else if wb_is2(cmd, 2) {
        wb_rename();
        wq_keep = 1;
        wq_node(WQ_DEPTH, r, 0);
        wq_finish();
    } else {
        exit(2);
    }
    flush();
    return 0;
}

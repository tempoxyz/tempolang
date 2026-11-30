// wb embed: load the tables wb emit wrote (a generated module's we_hex,
// src-tl/wb/gen/*.tl) into wb/gram.tl's arrays, in place of reading a .syn
// file: the generated lexer and parser of one language, built in.

var wx_at: u64;

@total fn wx_nib(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    wg_fail(40, 0);
    return 0;
}

@total fn wx_byte() -> u64 {
    let i = wx_at;
    if i + 1 >= WE_HEX {
        wg_fail(41, 0);
    }
    let v = wx_nib(we_hex[i]) * 16 + wx_nib(we_hex[i + 1]);
    wx_at = i + 2;
    return v;
}

@total fn wx_word() -> u64 {
    let v = 0;
    let k = 0;
    while k < 8 fuel 8 {
        v = (v << 8) | wx_byte();
        k = k + 1;
    }
    return v;
}

// A count read from the tables, at most cap.
@total fn wx_count(cap: u64) -> u64 {
    let n = wx_word();
    if n > cap {
        wg_fail(42, 0);
    }
    return n;
}

fn wg_embed() -> u64 {
    wx_at = 0;
    let ns = wx_word();
    if ns > WG_NAMES {
        wg_fail(42, 0);
    }
    n_gs = ns;
    let i = 0;
    while i < ns && i < WG_NAMES fuel WG_NAMES {
        let v_gs_s = wx_word();
        if v_gs_s > WG_POOL {
            wg_fail(43, 0);
        }
        gs_s[i] = v_gs_s;
        gs_l[i] = wx_word();
        gs_kind[i] = wx_word() & 255;
        gs_p0[i] = wx_word();
        gs_pl[i] = wx_word();
        gs_re[i] = wx_word();
        i = i + 1;
    }
    let np = wx_word();
    if np > WG_PRODS {
        wg_fail(42, 0);
    }
    n_gp = np;
    let p = 0;
    while p < np && p < WG_PRODS fuel WG_PRODS {
        gp_sort[p] = wx_word();
        let v_gp_cs = wx_word();
        if v_gp_cs > WG_POOL {
            wg_fail(43, 0);
        }
        gp_cs[p] = v_gp_cs;
        gp_cl[p] = wx_word();
        let v_gp_y0 = wx_word();
        if v_gp_y0 > WG_SYMS {
            wg_fail(43, 0);
        }
        gp_y0[p] = v_gp_y0;
        let v_gp_ny = wx_word();
        if v_gp_ny > WG_SYMS {
            wg_fail(43, 0);
        }
        gp_ny[p] = v_gp_ny;
        gp_op[p] = wx_word() & 255;
        gp_lv[p] = wx_word();
        gp_as[p] = wx_word() & 255;
        gp_next[p] = wx_word();
        gp_br[p] = wx_word() & 255;
        p = p + 1;
    }
    let ny = wx_word();
    if ny > WG_SYMS {
        wg_fail(42, 0);
    }
    n_gy = ny;
    let y = 0;
    while y < ny && y < WG_SYMS fuel WG_SYMS {
        gy_k[y] = wx_word() & 255;
        gy_a[y] = wx_word();
        gy_lit[y] = wx_word() & 255;
        gy_sep[y] = wx_word();
        gy_sepn[y] = wx_word() & 255;
        y = y + 1;
    }
    let nl = wx_word();
    if nl > WG_LITS {
        wg_fail(42, 0);
    }
    n_gl = nl;
    let l = 0;
    while l < nl && l < WG_LITS fuel WG_LITS {
        let v_gl_s = wx_word();
        if v_gl_s > WG_POOL {
            wg_fail(43, 0);
        }
        gl_s[l] = v_gl_s;
        let v_gl_l = wx_word();
        if v_gl_l > WG_POOL {
            wg_fail(43, 0);
        }
        gl_l[l] = v_gl_l;
        gl_word[l] = wx_word() & 255;
        gl_res[l] = wx_word() & 255;
        l = l + 1;
    }
    let nr = wx_word();
    if nr > WG_RE {
        wg_fail(42, 0);
    }
    n_gr = nr;
    let r = 0;
    while r < nr && r < WG_RE fuel WG_RE {
        gr_k[r] = wx_word() & 255;
        gr_a[r] = wx_word();
        gr_b[r] = wx_word();
        gr_next[r] = wx_word();
        r = r + 1;
    }
    let nc = wx_word();
    if nc > WG_CLS / 4 {
        wg_fail(42, 0);
    }
    n_gc = nc;
    let c = 0;
    while c < 4 * nc && c < WG_CLS fuel WG_CLS {
        gc_bits[c] = wx_word();
        c = c + 1;
    }
    let nz = wx_word();
    if nz > WG_LAYOUT {
        wg_fail(42, 0);
    }
    n_gz = nz;
    let z = 0;
    while z < nz && z < WG_LAYOUT fuel WG_LAYOUT {
        gz_re[z] = wx_word();
        z = z + 1;
    }
    g_start = wx_word();
    g_maxlv = wx_word();
    let nb = wx_word();
    if nb > WG_POOL {
        wg_fail(42, 0);
    }
    wg_npool = nb;
    let b = 0;
    while b < nb && b < WG_POOL fuel WG_POOL {
        wg_pool[b] = wx_byte();
        b = b + 1;
    }
    return 0;
}

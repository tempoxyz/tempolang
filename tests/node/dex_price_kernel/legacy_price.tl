// Exact helper source from 76628c9e3dd6d6417d703ff6ef66f06beb2c4659 src-tl/node/pc_dex.tl.
// Reference fixture ONLY, never linked into the node.
@trusted("bump allocation inside dx_heap; halts (exit 93) past DX_HEAP") @span(return, n) fn dx_alloc(n: u64) -> u64 {
    if dx_hp + n + 64 > DX_HEAP {
        exit(93);
    }
    let p = dx_heap + dx_hp;
    dx_hp = dx_hp + (n + 7) / 8 * 8;
    hd_zero(p, n);
    return p;
}

@total @span(return, 32) fn dx_w() -> u64 {
    return dx_alloc(32);
}

@total @span(w, 32) fn dx_fits128(w: u64) -> u64 {
    return load64(w + 16) == 0 && load64(w + 24) == 0;
}

fn dx_b2q(out: u64, base: u64, tb: u64, up: u64) -> u64 {
    let p = dx_w();
    w_set64(p, 67232 + tb);
    let num = dx_w();
    w_mul(num, base, p);
    let s = dx_w();
    w_set64(s, 100000);
    if up {
        let one = dx_w();
        w_set64(one, 99999);
        w_add(num, num, one);
    }
    w_div(out, num, s);
    return dx_fits128(out);
}

fn dx_q2b(out: u64, q: u64, tb: u64, up: u64) -> u64 {
    let p = dx_w();
    w_set64(p, 67232 + tb);
    let s = dx_w();
    w_set64(s, 100000);
    let num = dx_w();
    w_mul(num, q, s);
    if up {
        let pm = dx_w();
        w_set64(pm, 67232 + tb - 1);
        w_add(num, num, pm);
    }
    w_div(out, num, p);
    return dx_fits128(out);
}


// Loops that step their index more than once a pass, window guards and
// returns past a halt (tl0c/safety.tl sf_inc_multi, sf_win; tl0c/region.tl
// rg_win_at, rg_return). sum steps i by 2 in a branch that continues, then
// by 1: every pass steps i up, so the fuel of 32 bounds it. cpf copies a
// window (rlp.tl's rlp_copy_from): the failed guard "n > cap - o" leaves
// o + n <= cap, so buf + o has n bytes. sl returns a window (lib/mem.tl's
// mem_sl); its "return 0" after the halt is unreachable. win checks the
// same window the other way round (consensus/codec.tl's cw_win: "m - off <
// len" false). Runs: exit 42.
@span(a, n) @pre(n <= 32) fn sum(a: u64, n: u64) -> u64 {
    let i = 0;
    let s = 0;
    while i < n fuel 32 {
        s = s | load8(a + i);
        if s > 9 { i = i + 2; continue; }
        i = i + 1;
    }
    return s;
}

@span(dst, n, src, n) fn cpy(dst: u64, src: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 64 {
        store8(dst + i, load8(src + i));
        i = i + 1;
    }
    return 0;
}

fn halt() -> u64 {
    exit(3);
    return 0;
}

@span(buf, cap, src, sn) fn cpf(buf: u64, cap: u64, o: u64, src: u64, sn: u64, i: u64, n: u64) -> u64 {
    if o > cap || n > cap - o || i > sn || n > sn - i {
        return halt();
    }
    return cpy(buf + o, src + i, n);
}

@span(base, n, return, k) fn sl(base: u64, n: u64, off: u64, k: u64) -> u64 {
    if off > n || k > n - off {
        halt();
        return 0;
    }
    return base + off;
}

@span(b, m, return, len) fn win(b: u64, m: u64, off: u64, len: u64) -> u64 {
    if off > m || m - off < len {
        halt();
        return 0;
    }
    return b + off;
}

var xa: [u8; 32];
var xb: [u8; 32];

fn main() -> u64 {
    store8(bufaddr(xb) + 2, 7);
    cpf(bufaddr(xa), 32, 4, bufaddr(xb), 32, 2, 8);
    let s = load8(sl(bufaddr(xa), 32, 4, 4)) + load8(win(bufaddr(xa), 32, 31, 1));
    if sum(bufaddr(xb), 4) != 7 {
        return 1;
    }
    return s + 35;
}

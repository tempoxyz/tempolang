// Declared span global arrays ("@span(K) var a: [u64; N];", tl0c/region.tl
// rg_gspans, rg_gstore, rg_let): every element of a is 0 or the base of K
// mapped bytes. Every store a[i] = v proves v has K bytes (an allocation,
// a parameter span, a global array, another span array entry or 0); a
// stable local loaded from a[i] gets K bytes once checked nonzero.
// Runs: exit 0.
const K = 32;
@span(K) var g_tab: [u64; 8];
@span(20) var g_dst: [u64; 8];
var g_arr: [u8; 32];

@span(return, n) fn t_alloc(n: u64) -> u64 {
    return arena_alloc(n);
}

@span(out20, 20) @pre(i < 8) fn queue(i: u64, out20: u64) -> u64 {
    g_dst[i] = out20;
    return 0;
}

fn fill() -> u64 {
    g_tab[0] = t_alloc(64);
    g_tab[1] = bufaddr(g_arr);
    g_tab[2] = 0;
    g_dst[1] = g_tab[0];
    return 0;
}

@pre(i < 8) fn copy_back(i: u64) -> u64 {
    let p = g_tab[i];
    if p != 0 {
        store64(p + 24, 7);
    }
    return 0;
}

fn main() -> u64 {
    fill();
    queue(0, t_alloc(20));
    copy_back(0);
    let d = g_dst[0];
    if d == 0 {
        return 1;
    }
    store8(d + 19, 9);
    let q = g_tab[0];
    if q == 0 {
        return 1;
    }
    let v = load64(q + 24) ^ load8(d + 19);
    return (v ^ 14) & 0;
}

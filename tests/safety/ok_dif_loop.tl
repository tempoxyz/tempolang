// Difference facts and head relations (tl0c/safety.tl sf_atom_dif,
// sf_rel_step, sf_hc_fix, sf_dif_iters): the sponge's absorb shape over a
// span, with no guard but the loop conditions. "while n - off >= R" keeps
// off <= n at its head (it holds on entry and "off = off + R" keeps it
// under the condition's off + R <= n), so n - off never borrows; its trips
// are at most n / R (n < 2^47 by the span); on exit n - off < R, so the
// word loop runs at most R / 8 times and the byte loop at most 7, and i
// and sh stay inside st and the shift. Runs: exit 42.
var st: [u64; 25];
var buf: [u8; 300];

@total @span(src, n) fn absorb(src: u64, n: u64) -> u64 {
    let off = 0;
    while n - off >= 136 fuel 1099511627776 {
        st[0] = st[0] ^ load64(src + off);
        off = off + 136;
    }
    let i = 0;
    while n - off >= 8 fuel 16 {
        st[i] = st[i] ^ load64(src + off);
        off = off + 8;
        i = i + 1;
    }
    let t = 0;
    let sh = 0;
    while off < n fuel 7 {
        t = t | (load8(src + off) << sh);
        off = off + 1;
        sh = sh + 8;
    }
    st[i] = st[i] ^ t ^ (1 << sh);
    return i;
}

@total fn main() -> u64 {
    let i = 0;
    while i < 300 fuel 300 {
        buf[i] = i & 255;
        i = i + 1;
    }
    let w = absorb(bufaddr(buf), 300);
    if w != 3 || st[3] == 0 {
        return 1;
    }
    return 42;
}

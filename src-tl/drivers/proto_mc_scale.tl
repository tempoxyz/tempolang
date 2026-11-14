// Exact model check of Simplex finalization with reductions (built from
// rt.tl proto/simplex.tl proto/mc.tl proto/simplex_sym.tl
// drivers/proto_mc_scale.tl; proto/mc_hooks.tl in place of simplex_sym.tl
// gives the plain search). argv: views (default 2), only_mutant (99 = all),
// only_leader_offset (99 = all), vmin (default 1), flags (bit 0 symmetry,
// bit 1 partial-order reduction; default 0), log2 cap (default 23, the old
// 8,388,608; memory is mmap'd, 48 bytes per state at KW = 4).
// Prints one line per run, a concrete counterexample trace for each
// mutant's first violation, and a summary. Exits 1 when the protocol
// (mutant 0) violates safety or any protocol run is truncated.

var argbuf: [u8; 24];

fn arg_num(i: u64, dflt: u64) -> u64 {
    if argc() <= i {
        return dflt;
    }
    let n = argv(i, argbuf, 0, 24);
    let v = 0;
    let k = 0;
    while k < n fuel 24 {
        v = v * 10 + argbuf[k] - '0';
        k = k + 1;
    }
    return v;
}

fn main() -> u64 {
    let views = arg_num(1, 2);
    let only_m = arg_num(2, 99);
    let only_off = arg_num(3, 99);
    let vmin = arg_num(4, 1);
    let flags = arg_num(5, 0);
    let cap = 1 << arg_num(6, 23);
    mc_sym = flags & 1;
    mc_por = (flags >> 1) & 1;
    let total = 0;
    let viol = 0;
    let trunc = 0;
    let caught = 0;
    let m = 0;
    while m <= N_MUTANTS fuel 64 {
        let found = 0;
        let off = 0;
        while off < N && (only_m == 99 || only_m == m) fuel N {
            let v = vmin;
            while v <= views && (only_off == 99 || only_off == off) fuel VMAX {
                proto_setup(v, off, m);
                let bad = mc_run(cap);
                put_word(0x2074756d20636d);
                put_num(m);
                put_word(0x206461656c20);
                put_num(leader(1));
                put_word(0x20737765697620);
                put_num(v);
                put_word(0x2073657461747320);
                put_num(mc_n);
                put_word(0x20736567646520);
                put_num(mc_edges);
                put_word(0x20687470656420);
                put_num(mc_depth_max);
                put_word(0x206c6f697620);
                put_num(bad);
                put_word(0x20656c706d6120);
                put_num(mc_ample);
                put_word(0x20746e6f726620);
                put_num(mc_peak_front);
                if mc_truncated == 1 {
                    put_word(0x434e55525420);
                    if m == 0 {
                        trunc = trunc + 1;
                    }
                }
                put('\n');
                if m == 0 {
                    total = total + mc_n;
                    viol = viol + bad;
                }
                if bad == 1 && found == 0 {
                    found = 1;
                    mc_put_trace();
                }
                flush();
                v = v + 1;
            }
            off = off + 1;
        }
        if m > 0 && found == 1 {
            caught = caught + 1;
        }
        m = m + 1;
    }
    put_word(0x636d206f746f7270);
    put_word(0x2073657461747320);
    put_num(total);
    put_word(0x206c6f697620);
    put_num(viol);
    put_word(0x2074686775616320);
    put_num(caught);
    put_word(0x20666f20);
    put_num(N_MUTANTS);
    put_word(0x207367616c6620);
    put_num(flags);
    put_word(0x636e75727420);
    put_num(trunc);
    put('\n');
    flush();
    if viol != 0 || trunc != 0 {
        return 1;
    }
    return 0;
}
@legacy;

// tests/layout.tl: lib/layout.tl's plan on made-up machines (the probe
// itself reads this machine: "probe" prints its line, which varies).
//   layout plans    the plans of the machines below
//   layout probe    this machine's startup line

// A machine of n CPUs: cores of t SMT threads (CPU c's core is c mod
// (n/t), Linux's numbering), CPUs per L3 of l3n cores; the quota q (0
// none), memory m MiB.
fn tl_machine(n: u64, t: u64, l3n: u64, q: u64, m: u64) -> u64 {
    ly_done = 1;
    ly_n = n;
    ly_q = q;
    ly_mem = m;
    ly_nr = 0;
    let r = 0;
    while r < LY_RMAX fuel 4 {
        ly_rcpu[r] = LY_NONE;
        ly_rcore[r] = LY_NONE;
        r = r + 1;
    }
    let p = 0;
    while p < LY_NP fuel 11 {
        ly_act[p] = 0;
        p = p + 1;
    }
    let cores = n / t;
    let k = 0;
    while k < n && k < LY_CMAX fuel 1024 {
        ly_cpu[k] = k;
        ly_core[k] = k % cores;
        ly_l3v[k] = (k % cores) / l3n;
        k = k + 1;
    }
    ly_topo();
    return 0;
}

// hot: 0 nothing reserved, 1 the leader, 2 the leader and admission (xe's
// intake), 3 and the sealer
fn tl_show(n: u64, t: u64, l3n: u64, q: u64, m: u64, hot: u64) -> u64 {
    tl_machine(n, t, l3n, q, m);
    if hot >= 1 {
        ly_hot(LY_R_LEADER);
    }
    if hot >= 2 {
        ly_hot(LY_R_ADM);
    }
    if hot >= 3 {
        ly_hot(LY_R_SEAL);
    }
    ly_report_to(1);
    return 0;
}

fn main() -> u64 {
    let a = sys_argv_raw(1);
    if a == 5 && sys_arg[0] == 'p' && sys_arg[1] == 'r' {
        ly_report_to(1);
        return 0;
    }
    // a Hand: 4 CPUs, one L3, too few cores to reserve any
    tl_show(4, 1, 8, 0, 32768, 2);
    // the bench node: 8 CPUs of an EPYC 9254 (6 cores a CCD), 24G; a build
    // that reserves nothing, the leader alone, xe's intake
    tl_show(8, 1, 6, 0, 24576, 0);
    tl_show(8, 1, 6, 0, 24576, 1);
    tl_show(8, 1, 6, 0, 24576, 2);
    // the same under a 4-CPU quota
    tl_show(8, 1, 6, 4, 24576, 2);
    // a whole m4-metal-large: 48 CPUs, 24 cores, SMT, 512G; L, A and Z
    tl_show(48, 2, 6, 0, 524288, 3);
    // 16 CPUs with 8G
    tl_show(16, 1, 8, 0, 8192, 2);
    // 8 cores: a sealer would hold more than a third of them (none), 9
    // cores: it gets one
    tl_show(8, 1, 6, 0, 65536, 3);
    tl_show(9, 1, 6, 0, 65536, 3);
    return 0;
}

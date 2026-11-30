// tvx per-function comparison (prefix tvc_): the effects and outcome each
// side records on a path, and their comparison.
//
// Side API (both src.tl and x86s.tl call these; side is TVC_X86 or
// TVC_SRC):
//   tvc_load(side, addr, size) -> term     a non-frame load (size 1, 2, 4, 8)
//   tvc_eff_store(side, addr, size, val)   a non-frame store
//   tvc_arg(side, t); tvc_eff_call(side, f) -> term
//                                          an opaque call of function index f
//                                          (fl index, i < n_fl) with the args
//                                          pushed in source order; returns
//                                          its result term
//   tvc_arg(side, t)...; tvc_eff_sys(side, nr) -> term   a syscall
//   tvc_out(side, kind, val)               the run's outcome (TVO_*); the
//                                          first one counts, a run stops at it
//   tvc_done(side) -> 1 once the outcome is set
// Memory model: a load returns the value of this side's latest store at
// the very same address term and size since the last call or syscall
// (stopping at any other store), else the shared unknown
// LOAD(epoch, addr, size), where the epoch is the number of this side's
// effects (stores, calls, syscalls) so far. Both sides use the same rule,
// so equal store sequences give equal loads; stores, calls and syscalls are
// compared in order.

const TVC_X86 = 0;
const TVC_SRC = 1;

// outcomes
const TVO_NONE = 0;
const TVO_RET = 1;    // val = the return value (rax)
const TVO_TRAP = 2;   // the trap (ud2 / a source trap)
const TVO_DTRAP = 3;  // x86: the call-depth guard trapped (accepted)
const TVO_EXIT = 4;   // exit(val)
const TVO_SKIP = 5;   // val = a reason code: outside the fragment
const TVO_BAD = 6;    // val = a reason code: the side found the code wrong

// effect kinds
const TVE_STORE = 1;  // a = addr, b = size, c = val
const TVE_CALL = 2;   // a = fn index, b = first arg slot, c = nargs
const TVE_SYS = 3;    // a = nr term, b = first arg slot, c = nargs

const TVC_NE = 4096;
const TVC_NA = 16384;

var tvc_ek: [u64; 8192];
var tvc_ea: [u64; 8192];
var tvc_eb: [u64; 8192];
var tvc_ec: [u64; 8192];
var tvc_ne: [u64; 2];
var tvc_av: [u64; 32768];
var tvc_na: [u64; 2];
var tvc_pa: [u64; 2];   // args pushed for the next call (count)
var tvc_ok: [u64; 2];   // outcome kind
var tvc_ov: [u64; 2];   // outcome value
var tvc_ncall: [u64; 2];
var tvc_nhv: [u64; 2];  // fresh unknowns made by tvc_havoc
var tvc_full: u64;
var tvc_trap_pos: u64;  // the code offset of tl0c's trap (ud2)

fn tvc_side_reset(s: u64) -> u64 {
    if s > 1 {
        return 0;
    }
    tvc_ne[s] = 0;
    tvc_na[s] = 0;
    tvc_pa[s] = 0;
    tvc_ok[s] = TVO_NONE;
    tvc_ov[s] = 0;
    tvc_ncall[s] = 0;
    tvc_nhv[s] = 0;
    return 0;
}

@total fn tvc_done(s: u64) -> u64 {
    if s > 1 {
        return 1;
    }
    return tvc_ok[s] != TVO_NONE;
}

fn tvc_out(s: u64, kind: u64, val: u64) -> u64 {
    if s > 1 {
        return 0;
    }
    if tvc_ok[s] == TVO_NONE {
        tvc_ok[s] = kind;
        tvc_ov[s] = val;
    }
    return 0;
}

fn tvc_skip(s: u64, code: u64) -> u64 {
    return tvc_out(s, TVO_SKIP, code);
}

// A fresh unknown for side s (a clobbered register, ...).
fn tvc_havoc(s: u64) -> u64 {
    if s > 1 {
        return 0;
    }
    let n = tvc_nhv[s];
    tvc_nhv[s] = wadd(n, 1);
    return tvt_havoc(s, n);
}

@total fn tvc_epoch(s: u64) -> u64 {
    if s > 1 {
        return 0;
    }
    return tvc_ne[s];
}

// Effect slot of side s number i.
@total fn tvc_ei(s: u64, i: u64) -> u64 {
    return (s & 1) * TVC_NE + (i & (TVC_NE - 1));
}

fn tvc_push(s: u64, k: u64, a: u64, b: u64, c: u64) -> u64 {
    if s > 1 {
        return 0;
    }
    let n = tvc_ne[s];
    if n >= TVC_NE {
        tvc_full = 1;
        return 0;
    }
    let i = tvc_ei(s, n);
    tvc_ek[i] = k;
    tvc_ea[i] = a;
    tvc_eb[i] = b;
    tvc_ec[i] = c;
    tvc_ne[s] = n + 1;
    return 0;
}

fn tvc_eff_store(s: u64, addr: u64, size: u64, val: u64) -> u64 {
    let v = val;
    if size == 1 {
        v = tvt_zx8(val);
    } else if size == 2 {
        v = tvt_and(val, tvt_k(0xffff));
    } else if size == 4 {
        v = tvt_zx32(val);
    }
    return tvc_push(s, TVE_STORE, addr, size, v);
}

fn tvc_load(s: u64, addr: u64, size: u64) -> u64 {
    if s > 1 {
        return 0;
    }
    let n = tvc_ne[s];
    if n > TVC_NE {
        return 0;
    }
    let i = n;
    while i > 0 fuel TVC_NE {
        i = i - 1;
        let e = tvc_ei(s, i);
        if tvc_ek[e] != TVE_STORE {
            break;
        }
        if tvc_ea[e] == addr && tvc_eb[e] == size {
            return tvc_ec[e];
        }
        if tvc_ea[e] != addr {
            break;
        }
    }
    return tvt_loadvar(n, addr, size);
}

fn tvc_arg(s: u64, t: u64) -> u64 {
    if s > 1 {
        return 0;
    }
    let n = tvc_na[s];
    if n >= TVC_NA {
        tvc_full = 1;
        return 0;
    }
    tvc_av[(s & 1) * TVC_NA + n] = t;
    tvc_na[s] = n + 1;
    tvc_pa[s] = wadd(tvc_pa[s], 1);
    return 0;
}

// A call or syscall with the args pushed since the last one: the result
// is CALLRES(n), n counting this side's calls and syscalls.
fn tvc_ecall(s: u64, k: u64, f: u64) -> u64 {
    if s > 1 {
        return 0;
    }
    let np = tvc_pa[s];
    let na = tvc_na[s];
    if np > na {
        tvc_full = 1;
        return 0;
    }
    tvc_push(s, k, f, na - np, np);
    tvc_pa[s] = 0;
    let n = tvc_ncall[s];
    tvc_ncall[s] = wadd(n, 1);
    return tvt_callres(n);
}

fn tvc_eff_call(s: u64, f: u64) -> u64 {
    return tvc_ecall(s, TVE_CALL, f);
}

fn tvc_eff_sys(s: u64, nr: u64) -> u64 {
    return tvc_ecall(s, TVE_SYS, nr);
}

// Number of non-ghost parameters of function i (the x86 side's np).
fn tvc_fn_np(i: u64) -> u64 {
    if i >= MAX_FN {
        return 0;
    }
    let s = fl_sym[i];
    if s >= SYM_CAP {
        return 0;
    }
    return md_np(s);
}


// tl-exec aot_prof.tl: per-contract profile of the EVM interpreter, the
// first step of ahead-of-time compiling the hottest bytecodes (which codes
// are worth it). Off unless the environment has TL_EVPROF set to something
// other than empty or 0 (read once from /proc/self/environ at the first
// frame, so off costs one read a process and one compare a frame).
//
// On, ev_exec_frame calls ap_enter before ev_run and ap_leave after it;
// each frame adds to its code's row (keyed by the analysed copy's address,
// which for code loaded from the state is one per code hash, evm.tl
// ev_pac_get): frames, gas used (all of it on an exceptional halt),
// inclusive and self nanoseconds (CLOCK_MONOTONIC; self leaves out child
// frames but keeps the precompiles and state access ev_run calls). At the
// 2^k-th top-level frame up to 4096 and then every 4096 it rewrites ./tl-evprof.txt: a total line, then the
// top 64 codes by self time, one "<code hash> <length> <frames> <gas>
// <self ns> <incl ns>" line each.
//
// Needs rt.tl's builtins and keccak256_mem (crypto/keccak.tl).

const AP_N = 8192;               // table entries (power of two)
const AP_TOP = 64;

// 0 not read yet, 1 off, 2 on
var ap_state: u64;
var ap_env_path: [u8; 24] = "/proc/self/environ";
var ap_key: [u8; 16] = "TL_EVPROF=";
var ap_out_path: [u8; 16] = "tl-evprof.txt";
var ap_hdr: [u8; 16] = "total frames=";
var ap_ts: [u8; 16];
var ap_t0: [u64; 1026];
var ap_child: [u64; 1026];
var ap_k: [u64; AP_N];
var ap_len: [u64; AP_N];
var ap_fr: [u64; AP_N];
var ap_gas: [u64; AP_N];
var ap_self: [u64; AP_N];
var ap_incl: [u64; AP_N];
var ap_used: u64;
var ap_lost: u64;                // frames whose code found no free row
var ap_top_frames: u64;
var ap_tot_self: u64;
var ap_tot_gas: u64;
var ap_tot_fr: u64;
var ap_line: [u8; 256];
var ap_ll: u64;
var ap_d: [u8; 24];
var ap_pick: [u64; AP_TOP];

fn ap_env_on(e: u64, n: u64) -> u64 {
    if n < 11 {
        return 0;
    }
    let i = 0;
    while i < 10 fuel 10 {
        if load8(e + i) != ap_key[i] {
            return 0;
        }
        i = i + 1;
    }
    if n == 11 && load8(e + 10) == '0' {
        return 0;
    }
    return 1;
}

fn ap_read_env() -> u64 {
    ap_state = 1;
    let cap = 1048576;
    let b = mmap(cap);
    let n = 0;
    let fd = syscall6(2, bufaddr(ap_env_path), 0, 0, 0, 0, 0);
    if slt(fd, 0) == 1 {
        return 0;
    }
    let more = 1;
    while more == 1 && n < cap - 1 fuel 1048576 {
        let r = syscall6(0, fd, b + n, cap - 1 - n, 0, 0, 0);
        if r == 0 || slt(r, 0) == 1 {
            more = 0;
        } else {
            n = n + r;
        }
    }
    syscall6(3, fd, 0, 0, 0, 0, 0);
    store8(b + n, 0);
    let s = 0;
    let i = 0;
    while i <= n fuel 1048577 {
        if load8(b + i) == 0 {
            if i > s && ap_env_on(b + s, i - s + 1) == 1 {
                ap_state = 2;
            }
            s = i + 1;
        }
        i = i + 1;
    }
    return 0;
}

fn ap_now() -> u64 {
    syscall6(228, 1, bufaddr(ap_ts), 0, 0, 0, 0);
    let p = bufaddr(ap_ts);
    return load64(p) * 1000000000 + load64(p + 8);
}

// Before ev_run of a frame at depth.
fn ap_enter(depth: u64) -> u64 {
    if ap_state == 0 {
        ap_read_env();
    }
    if ap_state != 2 || depth > 1024 {
        return 0;
    }
    ap_child[depth] = 0;
    ap_t0[depth] = ap_now();
    return 0;
}

// After ev_run: the code and length the frame ran, the gas it started with
// and the gas it left (0 after an exceptional halt).
fn ap_leave(depth: u64, code: u64, clen: u64, gin: Gas, left: Gas) -> u64 {
    if ap_state != 2 || depth > 1024 {
        return 0;
    }
    let dt = ap_now() - ap_t0[depth];
    let me = 0;
    if dt > ap_child[depth] {
        me = dt - ap_child[depth];
    }
    if depth > 0 {
        ap_child[depth - 1] = ap_child[depth - 1] + dt;
    }
    let used = 0;
    if gin > left {
        used = gin - left;
    }
    ap_tot_fr = ap_tot_fr + 1;
    ap_tot_self = ap_tot_self + me;
    ap_tot_gas = ap_tot_gas + used;
    let h = (wmul(code >> 3, 2654435761) >> 7) & (AP_N - 1);
    let k = 0;
    let row = AP_N;
    while k < 64 fuel 64 {
        let e = (h + k) & (AP_N - 1);
        if ap_k[e] == code && ap_len[e] == clen {
            row = e;
            break;
        }
        if ap_k[e] == 0 {
            ap_k[e] = code;
            ap_len[e] = clen;
            ap_used = ap_used + 1;
            row = e;
            break;
        }
        k = k + 1;
    }
    if row == AP_N {
        ap_lost = ap_lost + 1;
    } else {
        ap_fr[row] = ap_fr[row] + 1;
        ap_gas[row] = ap_gas[row] + used;
        ap_self[row] = ap_self[row] + me;
        ap_incl[row] = ap_incl[row] + dt;
    }
    if depth == 0 {
        ap_top_frames = ap_top_frames + 1;
        if (ap_top_frames & (ap_top_frames - 1)) == 0 || (ap_top_frames & 4095) == 0 {
            ap_dump();
        }
    }
    return 0;
}

fn ap_c(c: u64) -> u64 {
    if ap_ll < 255 {
        ap_line[ap_ll] = c;
        ap_ll = ap_ll + 1;
    }
    return 0;
}

fn ap_num(v: u64) -> u64 {
    let n = 0;
    if v == 0 {
        ap_c('0');
        return 0;
    }
    while v > 0 fuel 24 {
        ap_d[n] = '0' + v % 10;
        v = v / 10;
        n = n + 1;
    }
    while n > 0 fuel 24 {
        n = n - 1;
        ap_c(ap_d[n]);
    }
    return 0;
}

// a space, then key=v (key: the first n bytes of ap_hdr's labels)
fn ap_kv(c0: u64, c1: u64, v: u64) -> u64 {
    ap_c(' ');
    ap_c(c0);
    ap_c(c1);
    ap_c('=');
    ap_num(v);
    return 0;
}

fn ap_hexb(v: u64) -> u64 {
    let hi = (v >> 4) & 15;
    let lo = v & 15;
    if hi < 10 { ap_c('0' + hi); } else { ap_c('a' + hi - 10); }
    if lo < 10 { ap_c('0' + lo); } else { ap_c('a' + lo - 10); }
    return 0;
}

fn ap_flush_line(fd: u64) -> u64 {
    ap_c(10);
    syscall6(1, fd, bufaddr(ap_line), ap_ll, 0, 0, 0);
    ap_ll = 0;
    return 0;
}

// The total line: frames=, tf= top-level frames, cd= codes, lo= frames
// without a row, gs= gas, ns= self nanoseconds.
fn ap_dump() -> u64 {
    let fd = syscall6(2, bufaddr(ap_out_path), 577, 420, 0, 0, 0);
    if slt(fd, 0) == 1 {
        return 0;
    }
    ap_ll = 0;
    let i = 0;
    while i < 13 fuel 13 {
        ap_c(ap_hdr[i]);
        i = i + 1;
    }
    ap_num(ap_tot_fr);
    ap_kv('t', 'f', ap_top_frames);
    ap_kv('c', 'd', ap_used);
    ap_kv('l', 'o', ap_lost);
    ap_kv('g', 's', ap_tot_gas);
    ap_kv('n', 's', ap_tot_self);
    ap_flush_line(fd);
    // the top AP_TOP rows by self time, by repeated selection
    let np = 0;
    while np < AP_TOP fuel AP_TOP {
        let best = AP_N;
        let e = 0;
        while e < AP_N fuel AP_N {
            if ap_k[e] != 0 && (best == AP_N || ap_self[e] > ap_self[best]) {
                let taken = 0;
                let q = 0;
                while q < np fuel AP_TOP {
                    if ap_pick[q] == e {
                        taken = 1;
                    }
                    q = q + 1;
                }
                if taken == 0 {
                    best = e;
                }
            }
            e = e + 1;
        }
        if best == AP_N {
            break;
        }
        ap_pick[np] = best;
        np = np + 1;
        keccak256_mem(ap_k[best], ap_len[best]);
        ap_ll = 0;
        ap_c('0');
        ap_c('x');
        let j = 0;
        while j < 32 fuel 32 {
            ap_hexb(kout[j]);
            j = j + 1;
        }
        ap_c(' ');
        ap_num(ap_len[best]);
        ap_c(' ');
        ap_num(ap_fr[best]);
        ap_c(' ');
        ap_num(ap_gas[best]);
        ap_c(' ');
        ap_num(ap_self[best]);
        ap_c(' ');
        ap_num(ap_incl[best]);
        ap_flush_line(fd);
    }
    syscall6(3, fd, 0, 0, 0, 0, 0);
    return 0;
}
@legacy;

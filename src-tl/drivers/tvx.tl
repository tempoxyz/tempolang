// tvx: translation validation of tl0c's x86-64 output against tl0 source
// semantics, function by function (src-tl/tvx/*.tl).
//
//   tvx LIST [-v]   LIST: a build list (paths under src-tl/), or '-' for
//                   the exact tlc build0 input on stdin (files separated by
//                   \034)
// It runs tl0c's passes in process as ctx86's cx_compile does, then for
// every function i < n_fl validates asm_code[ic_fp0[i]..ic_fp1[i]) against
// the function's tokens and prints one line per function and a summary;
// exit 1 when a function fails. TVX_MUT=k flips the k-th conditional jump
// (counting jcc fixups in order) first and validates only the function
// holding it; TVX_MUT=0 prints "tvx: jcc sites J" (with -v, first one
// "tvx: jcc K NAME" line a site) and validates nothing; k > J exits 2.

var tvx_arg: [u8; 512];
var tvx_list: [u8; 65536];
var tvx_path: [u8; 512];
var tvx_pre: [u8; 16] = "src-tl/";
var tvx_env_p: [u8; 24] = "/proc/self/environ\0";
var tvx_env: [u8; 65536];
var tvx_mut: u64;
var tvx_mut_set: u64;
var tvx_mut_fn: u64;
var tvx_verbose: u64;
// Modular @span contracts (tvx/src.tl tvs_contract), per function: its
// ok result's paths and first-run assumptions, whether only its contract
// made it strict (md), a callee some call did not discharge (cbad), a
// caller whose undischarged calls overflowed (call), the verdict (st).
var tvx_ok: [u8; MAX_FN];
var tvx_pth: [u64; MAX_FN];
var tvx_asm: [u64; MAX_FN];
var tvx_md: [u8; MAX_FN];
var tvx_cbad: [u8; MAX_FN];
var tvx_call: [u8; MAX_FN];
var tvx_st: [u8; MAX_FN];
var tvx_stg1: [u64; 4096];

// src.tl's eqx-mode hook (tvx/eq.tl tvs_eqret): tvx never sets tvs_eqx.
fn tvs_eqret(f: u64, r: u64) -> u64 {
    return 0;
}

// Commit the staged undischarged calls of caller i's chosen run.
fn tvx_commit(i: u64, n: u64, from1: u64, ovf: u64) -> u64 {
    if ovf && i < MAX_FN {
        tvx_call[i] = 1;
    }
    let k = 0;
    while k < n && k < 4096 fuel 4096 {
        let f = tvs_stg[k];
        if from1 {
            f = tvx_stg1[k];
        }
        if f < MAX_FN {
            tvx_cbad[f] = 1;
            if tvx_verbose && i < MAX_FN {
                // an undischarged call: caller, callee
                tvx_pfx();
                put('c');
                put(' ');
                tvx_put_fn(i);
                put(' ');
                tvx_put_fn(f);
                put(10);
            }
        }
        k = k + 1;
    }
    return 0;
}

// The verdicts: a function only its contract made strict stays strict
// while every call of it was discharged and every caller (sf_edge) is
// strict and staged nothing past its cap; to the greatest fixed point.
fn tvx_fix() -> u64 {
    let n = n_fl;
    if n > MAX_FN || n > SF_FN {
        return 0;
    }
    let i = 0;
    while i < n && i < MAX_FN fuel MAX_FN {
        tvx_st[i] = tvx_ok[i] != 0 && ((tvx_asm[i] == 0 && tvx_md[i] == 0) || (tvx_md[i] != 0 && tvx_cbad[i] == 0));
        i = i + 1;
    }
    let ch = 1;
    let r = 0;
    while ch && r < MAX_FN fuel MAX_FN {
        ch = 0;
        let c = 0;
        while c < n && c < SF_FN && c < MAX_FN fuel MAX_FN {
            let e0 = sf_ef[c];
            let ne = sf_en[c];
            let k = 0;
            while k < ne && k < SF_MAXE fuel SF_MAXE {
                let q = wadd(e0, k);
                if q >= SF_MAXE {
                    break;
                }
                let j = sf_edge[q];
                if j < n && j < MAX_FN && tvx_md[j] != 0 && tvx_st[j] != 0 && (tvx_st[c] == 0 || tvx_call[c] != 0) {
                    tvx_st[j] = 0;
                    ch = 1;
                }
                k = k + 1;
            }
            c = c + 1;
        }
        r = r + 1;
    }
    return 0;
}

// Argument k into tvx_arg (through sys.tl's sys_argv_raw); its length, or
// 512 when it does not fit.
fn tvx_argv(k: u64) -> u64 {
    let n = sys_argv_raw(k);
    if n > 511 {
        return 512;
    }
    let i = 0;
    while i < n fuel 512 {
        tvx_arg[i] = sys_arg[i];
        i = i + 1;
    }
    return n;
}

fn tvx_put_sym(s: u64) -> u64 {
    if s >= SYM_CAP {
        return 0;
    }
    let a = sym_start[s];
    let n = sym_len[s];
    if a >= POOL_CAP || n > POOL_CAP - a {
        return 0;
    }
    let i = 0;
    while i < n && i < 4096 fuel 4096 {
        let j = a + i;
        if j >= POOL_CAP {
            return 0;
        }
        put(sym_pool[j]);
        i = i + 1;
    }
    return 0;
}

fn tvx_put_fn(i: u64) -> u64 {
    if i >= MAX_FN {
        return 0;
    }
    return tvx_put_sym(fl_sym[i]);
}

fn tvx_pfx() -> u64 {
    put('t');
    put('v');
    put('x');
    put(':');
    put(' ');
    return 0;
}

fn tvx_str(a: u64, n: u64) -> u64 {
    return 0;
}

fn tvx_rd(fd: u64, off: u64) -> u64 {
    if off > MAX_SRC {
        return 0;
    }
    return read(fd, src, off, MAX_SRC - off);
}

// Append the file at tvx_path to src, then a newline and 0x1c.
fn tvx_add_file() -> u64 {
    let l = len;
    if l >= MAX_SRC - 2 {
        rt_fatal(3);
    }
    let fd = sys_open(bufaddr(tvx_path), 0, 0);
    if fd >= 0x8000000000000000 {
        rt_fatal(2);
    }
    let it = 0;
    while it < MAX_SRC fuel MAX_SRC {
        if l >= MAX_SRC - 2 {
            rt_fatal(3);
        }
        let r = tvx_rd(fd, l);
        if r == 0 {
            break;
        }
        if r > MAX_SRC - l {
            rt_fatal(2);
        }
        l = l + r;
        it = it + 1;
    }
    sys_close(fd);
    if l >= MAX_SRC - 2 {
        rt_fatal(3);
    }
    src[l] = '\n';
    src[l + 1] = 28;
    len = l + 2;
    return 0;
}

// The build list at tvx_arg: its files into src.
fn tvx_read_list() -> u64 {
    let fd = sys_open(bufaddr(tvx_arg), 0, 0);
    if fd >= 0x8000000000000000 {
        rt_fatal(2);
    }
    let m = read(fd, tvx_list, 0, 65535);
    sys_close(fd);
    if m > 65535 {
        rt_fatal(2);
    }
    let i = 0;
    let t = 0;
    while t < 65536 && i < m fuel 65536 {
        while i < m && i < 65535 && (tvx_list[i] == ' ' || tvx_list[i] == '\n' || tvx_list[i] == '\t') fuel 65536 {
            i = i + 1;
        }
        if i >= m {
            break;
        }
        let k = 0;
        if tvx_list[i] != '/' {
            while k < 7 fuel 8 {
                tvx_path[k] = tvx_pre[k];
                k = k + 1;
            }
        }
        while i < m && i < 65535 && tvx_list[i] != ' ' && tvx_list[i] != '\n' && tvx_list[i] != '\t' && k < 511 fuel 65536 {
            tvx_path[k] = tvx_list[i];
            k = k + 1;
            i = i + 1;
        }
        if k > 511 {
            rt_fatal(2);
        }
        tvx_path[k] = 0;
        tvx_add_file();
        t = t + 1;
    }
    return 0;
}

// TVX_MUT=k from /proc/self/environ (0 when unset).
fn tvx_read_env() -> u64 {
    let fd = sys_open(bufaddr(tvx_env_p), 0, 0);
    if fd >= 0x8000000000000000 {
        return 0;
    }
    let n = read(fd, tvx_env, 0, 65535);
    sys_close(fd);
    if n > 65535 {
        return 0;
    }
    let i = 0;
    while i + 8 < n && i < 65520 fuel 65536 {
        if (i == 0 || tvx_env[i - 1] == 0) && tvx_env[i] == 'T' && tvx_env[i + 1] == 'V' && tvx_env[i + 2] == 'X' && tvx_env[i + 3] == '_' && tvx_env[i + 4] == 'M' && tvx_env[i + 5] == 'U' && tvx_env[i + 6] == 'T' && tvx_env[i + 7] == '=' {
            let j = i + 8;
            let v = 0;
            let w = 0;
            while w < 12 fuel 12 {
                if j >= n || j >= 65535 {
                    break;
                }
                let d = tvx_env[j];
                if d < '0' || d > '9' || v >= 100000000000 {
                    break;
                }
                v = v * 10 + (d - '0');
                j = j + 1;
                w = w + 1;
            }
            tvx_mut = v;
            tvx_mut_set = 1;
            return 0;
        }
        i = i + 1;
    }
    return 0;
}

// The function whose code range holds offset p: index + 1, 0 if none.
fn tvx_fn_at(p: u64) -> u64 {
    let i = 0;
    while i < n_fl && i < MAX_FN fuel MAX_FN {
        if ic_fp0[i] <= p && p < ic_fp1[i] {
            return i + 1;
        }
        i = i + 1;
    }
    return 0;
}

// ---- equivalent jcc sites (tvx_jmap's " eq") ----
// The byte of asm_code at p (0 past ASM_CAP).
fn tvx_b(p: u64) -> u64 {
    if p >= ASM_CAP {
        return 0;
    }
    return asm_code[p];
}

// The signed rel32 at p added to e (wadd(p, 4) for a jump's own end).
fn tvx_rel(p: u64, e: u64) -> u64 {
    let r = tvx_b(p) | (tvx_b(wadd(p, 1)) << 8) | (tvx_b(wadd(p, 2)) << 16) | (tvx_b(wadd(p, 3)) << 24);
    if r >= 2147483648 {
        return wsub(e, 4294967296 - r);
    }
    return wadd(e, r);
}

// Whether rax and the flags are both dead at t: walking forward, each is
// written before anything reads it, through push imm, push of a register
// other than rax, mov rax/eax from an immediate or an absolute address,
// cmp rax, imm32 and add r10, 1, and a call (which writes the flags in the
// callee's prologue only once they are dead here, and reads rax only when
// the callee takes 1 to 3 register arguments). Any other instruction ends
// the walk with 0.
fn tvx_dead_af(t: u64) -> u64 {
    let ra = 0;
    let fl = 0;
    let p = t;
    let g = 0;
    while g < 32 fuel 32 {
        g = g + 1;
        if ra && fl {
            return 1;
        }
        let b = tvx_b(p);
        if b == 0x68 {
            p = wadd(p, 5);
        } else if b == 0x6a {
            p = wadd(p, 2);
        } else if b >= 0x51 && b <= 0x57 {
            p = wadd(p, 1);
        } else if b == 0x41 && tvx_b(wadd(p, 1)) >= 0x50 && tvx_b(wadd(p, 1)) <= 0x57 {
            p = wadd(p, 2);
        } else if b == 0xb8 {
            ra = 1;
            p = wadd(p, 5);
        } else if b == 0x48 && tvx_b(wadd(p, 1)) == 0x8b && tvx_b(wadd(p, 2)) == 0x04 && tvx_b(wadd(p, 3)) == 0x25 {
            ra = 1;
            p = wadd(p, 8);
        } else if b == 0x48 && tvx_b(wadd(p, 1)) == 0x3d {
            if ra == 0 {
                return 0;
            }
            fl = 1;
            p = wadd(p, 6);
        } else if b == 0x49 && tvx_b(wadd(p, 1)) == 0x83 && tvx_b(wadd(p, 2)) == 0xc2 {
            fl = 1;
            p = wadd(p, 4);
        } else if (b == 0x48 || b == 0x49 || b == 0x4c || b == 0x4d) && (tvx_b(wadd(p, 1)) == 0x89 || tvx_b(wadd(p, 1)) == 0x8b) && tvx_b(wadd(p, 2)) >= 0xc0 {
            // mov r64, r64: its source and destination (REX.R extends reg,
            // REX.B rm; 0x89 moves reg to rm, 0x8b rm to reg)
            let m = tvx_b(wadd(p, 2));
            let rg = ((m >> 3) & 7) + 8 * ((b >> 2) & 1);
            let rm = (m & 7) + 8 * (b & 1);
            let src = rg;
            let dst = rm;
            if tvx_b(wadd(p, 1)) == 0x8b {
                src = rm;
                dst = rg;
            }
            if src == 0 && ra == 0 {
                return 0;
            }
            if dst == 0 {
                ra = 1;
            }
            p = wadd(p, 3);
        } else if b == 0xe8 {
            let c = tvx_rel(wadd(p, 1), wadd(p, 5));
            let h = tvx_fn_at(c);
            if h == 0 || h > MAX_FN || ic_fp0[h - 1] != c {
                return 0;
            }
            let y = fl_sym[h - 1];
            if y >= SYM_CAP || (ra == 0 && fn_np[y] >= 1 && fn_np[y] <= 3) {
                return 0;
            }
            if fl == 0 && tvx_entry_fl(c) == 0 {
                return 0;
            }
            ra = 1;
            fl = 1;
            p = wadd(p, 5);
        } else {
            return 0;
        }
    }
    return 0;
}

// Whether flipping the jcc whose rel32 is at a is an equivalent edit
// because both edges reach its target T: the fall-through is exactly
// mov eax, 0; test rax, rax; je T, and rax and the flags (the two the
// edges leave different) are dead at T (tvx_dead_af).
fn tvx_eqfall(a: u64) -> u64 {
    let t = tvx_rel(a, wadd(a, 4));
    let f = wadd(a, 4);
    if tvx_b(f) != 0xb8 || tvx_b(wadd(f, 1)) != 0 || tvx_b(wadd(f, 2)) != 0 || tvx_b(wadd(f, 3)) != 0 || tvx_b(wadd(f, 4)) != 0 {
        return 0;
    }
    if tvx_b(wadd(f, 5)) != 0x48 || tvx_b(wadd(f, 6)) != 0x85 || tvx_b(wadd(f, 7)) != 0xc0 || tvx_b(wadd(f, 8)) != 0x0f || tvx_b(wadd(f, 9)) != 0x84 {
        return 0;
    }
    if tvx_rel(wadd(f, 10), wadd(f, 14)) != t {
        return 0;
    }
    return tvx_dead_af(t);
}


// Where code from p goes without writing anything but rax and the flags:
// following jmp rel32, mov rax/eax from an immediate or an absolute
// address, cmp r64 with an imm32, test rax, rax, and a jcc whose two edges
// reach the same place through jmps alone; the first other instruction's
// position. With w < 2 it records the positions it passes, in order, in
// tvx_jw[w * 64 ..] (tvx_jn[w] of them).
var tvx_jw: [u64; 128];
var tvx_jn: [u64; 2];
// Where a chain of jmp rel32 from p ends.
fn tvx_jmps(p: u64) -> u64 {
    let g = 0;
    while g < 8 && tvx_b(p) == 0xe9 fuel 8 {
        p = tvx_rel(wadd(p, 1), wadd(p, 5));
        g = g + 1;
    }
    return p;
}

fn tvx_join(p: u64, w: u64) -> u64 {
    let g = 0;
    while g < 48 fuel 48 {
        g = g + 1;
        if w < 2 {
            let n = tvx_jn[w];
            let q = wadd(wmul(w, 64), n);
            if n < 64 && q < 128 {
                tvx_jw[q] = p;
                tvx_jn[w] = n + 1;
            }
        }
        let b = tvx_b(p);
        let b1 = tvx_b(wadd(p, 1));
        if b == 0xe9 {
            p = tvx_rel(wadd(p, 1), wadd(p, 5));
        } else if b == 0xb8 {
            p = wadd(p, 5);
        } else if b == 0x48 && b1 == 0x8b && tvx_b(wadd(p, 2)) == 0x04 && tvx_b(wadd(p, 3)) == 0x25 {
            p = wadd(p, 8);
        } else if b == 0x48 && b1 == 0x3d {
            p = wadd(p, 6);
        } else if (b == 0x48 || b == 0x49) && b1 == 0x81 && tvx_b(wadd(p, 2)) >= 0xf8 {
            p = wadd(p, 7);
        } else if b == 0x48 && b1 == 0x85 && tvx_b(wadd(p, 2)) == 0xc0 {
            p = wadd(p, 3);
        } else if b == 0x0f && (b1 & 0xf0) == 0x80 {
            // a jcc both of whose edges reach the same place through
            // nothing but jmps: no state differs, walk on from there
            let tg = tvx_jmps(tvx_rel(wadd(p, 2), wadd(p, 6)));
            if tvx_jmps(wadd(p, 6)) != tg {
                return p;
            }
            p = tg;
        } else {
            return p;
        }
    }
    return p;
}

// Whether flipping the jcc whose rel32 is at a is an equivalent edit:
// tvx_eqfall's shape, or both edges reach the same place (tvx_join) and
// rax and the flags are dead at the first position both walks pass
// (tvx_dead_af).
fn tvx_eqsite(a: u64) -> u64 {
    if tvx_eqfall(a) {
        return 1;
    }
    tvx_jn[0] = 0;
    tvx_jn[1] = 0;
    let x = tvx_join(tvx_rel(a, wadd(a, 4)), 0);
    let y = tvx_join(wadd(a, 4), 1);
    if x != y {
        return 0;
    }
    let i = 0;
    while i < tvx_jn[0] && i < 64 fuel 64 {
        let m = tvx_jw[i];
        let j = 0;
        while j < tvx_jn[1] && j < 64 fuel 64 {
            if tvx_jw[64 + j] == m {
                return tvx_dead_af(m);
            }
            j = j + 1;
        }
        i = i + 1;
    }
    return 0;
}

// Whether the function at c writes the flags before reading them: its
// prologue (push rbp; mov rbp, rsp) then sub rsp, imm or the leaf depth
// guard cmp r10, imm32.
fn tvx_entry_fl(c: u64) -> u64 {
    let p = c;
    if tvx_b(p) == 0x55 {
        p = wadd(p, 1);
    }
    if tvx_b(p) == 0x48 && tvx_b(wadd(p, 1)) == 0x89 && tvx_b(wadd(p, 2)) == 0xe5 {
        p = wadd(p, 3);
    }
    let b1 = tvx_b(wadd(p, 1));
    let b2 = tvx_b(wadd(p, 2));
    return (tvx_b(p) == 0x48 && (b1 == 0x81 || b1 == 0x83) && b2 == 0xec) || (tvx_b(p) == 0x49 && b1 == 0x81 && b2 == 0xfa);
}

// tvx --eqtest: tvx_eqsite on planted byte strings (asm_code from 0, no
// program), segment k of tvx_eqt at 64 k: 0 the tvx_eqfall shape with rax
// and the flags dead at T (1); 1 T reads rax first (0); 2 the je goes
// elsewhere (0); 3 T reads the flags first (0); 4 jcc L; jmp L; L writes
// rax then the flags (1); 5 the same with L reading rax first (0); 6 the
// edges meet only after a load, a cmp and a jcc whose edges meet (1).
// Prints "tvx: eqtest ok" or "tvx: eqtest FAIL k + 1".
var tvx_eqt: [u8; 640] = "0f850e000000b80000000048 85c00f8400000000 488b042500000010483d01000000|0f850e000000b80000000048 85c00f8400000000 483d0100000025000000104800|0f850e000000b80000000048 85c00f8400050000 488b042500000010483d01000000|0f850e000000b80000000048 85c00f8400000000 0f8400000000|0f8505000000e900000000488b042500000010483d01000000|0f8505000000e900000000483d01000000488b042500000010|0f8405000000e919000000488b042500000010483d000000000f8505000000e900000000488b042500000010483d01000000|";
fn tvx_eqput(at: u64, k: u64) -> u64 {
    if at >= ASM_CAP - 128 {
        return 0;
    }
    let seg = 0;
    let s = 0;
    let i = 0;
    let p = at;
    while i < 640 && p < ASM_CAP - 2 fuel 640 {
        let c = tvx_eqt[i];
        if c == 0 {
            break;
        }
        if c == '|' {
            seg = seg + 1;
        } else if c != ' ' && seg == k {
            let v = wsub(c, 48) & 15;
            if c >= 'a' {
                v = wsub(c, 87) & 15;
            }
            if s == 0 {
                asm_code[p] = (v << 4) & 255;
                s = 1;
            } else {
                asm_code[p] = asm_code[p] | v;
                s = 0;
                p = p + 1;
            }
        }
        i = i + 1;
    }
    return 0;
}

fn tvx_eqtest() -> u64 {
    let k = 0;
    let bad = 0;
    while k < 7 fuel 7 {
        let at = 128 * k;
        tvx_eqput(at, k);
        let want = k == 0 || k == 4 || k == 6;
        if tvx_eqsite(at + 2) != want {
            bad = k + 1;
        }
        k = k + 1;
    }
    tvx_pfx();
    put('e');
    put('q');
    put('t');
    put('e');
    put('s');
    put('t');
    put(' ');
    if bad == 0 {
        put('o');
        put('k');
    } else {
        put('F');
        put('A');
        put('I');
        put('L');
        put(' ');
        put_num(bad);
    }
    put(10);
    flush();
    return bad;
}

// Flip the k-th jcc (fixup order) in asm_code.
fn tvx_mutate(k: u64) -> u64 {
    let c = 0;
    let f = 0;
    while f < asm_n_fixups && f < ASM_MAX_FIXUPS fuel ASM_MAX_FIXUPS {
        let at = asm_fix_at[f];
        if at >= 2 && at < ASM_CAP && asm_code[at - 2] == 0x0f && (asm_code[at - 1] & 0xf0) == 0x80 {
            c = wadd(c, 1);
            if c == k && at < ASM_CAP - 4 {
                asm_code[at - 1] = asm_code[at - 1] ^ 1;
                let rel = asm_code[at] | asm_code[at + 1] | asm_code[at + 2] | asm_code[at + 3];
                tvx_pfx();
                put('m');
                put('u');
                put('t');
                put('a');
                put('n');
                put('t');
                put(' ');
                put_num(k);
                tvx_lit(0);
                put_num(at - 2);
                put(' ');
                put('i');
                put('n');
                put(' ');
                let g = tvx_fn_at(at - 2);
                tvx_mut_fn = g;
                tvx86_mpos = at - 1;
                if g != 0 {
                    tvx_put_fn(g - 1);
                } else {
                    put('?');
                }
                if rel == 0 {
                    tvx_lit(13);
                }
                put(10);
                return 1;
            }
        }
        f = f + 1;
    }
    tvx_njcc = c;
    return 0;
}

var tvx_njcc: u64;

// TVX_MUT=0 with -v: one line a jcc site, in tvx_mutate's order,
// "tvx: jcc K NAME" for the function holding it, " eq" after it when
// flipping it is an equivalent edit: its rel32 is 0, or both edges reach
// its target (tvx_eqfall). The functions' code ranges
// come in fixup order, so one cursor walks them; a site out of that order is
// looked up from the start.
fn tvx_jmap() -> u64 {
    let c = 0;
    let g = 0;
    let f = 0;
    while f < asm_n_fixups && f < ASM_MAX_FIXUPS fuel ASM_MAX_FIXUPS {
        let at = asm_fix_at[f];
        if at >= 2 && at < ASM_CAP && asm_code[at - 2] == 0x0f && (asm_code[at - 1] & 0xf0) == 0x80 {
            c = wadd(c, 1);
            let p = at - 2;
            while g < n_fl && g < MAX_FN && ic_fp1[g] <= p fuel MAX_FN {
                g = g + 1;
            }
            let h = 0;
            if g < n_fl && g < MAX_FN && ic_fp0[g] <= p && p < ic_fp1[g] {
                h = g + 1;
            } else {
                h = tvx_fn_at(p);
            }
            tvx_pfx();
            tvx_lit(15);
            put_num(c);
            put(' ');
            if h != 0 {
                tvx_put_fn(h - 1);
            } else {
                put('?');
            }
            let eq = 0;
            if at < ASM_CAP - 4 {
                eq = (asm_code[at] | asm_code[at + 1] | asm_code[at + 2] | asm_code[at + 3]) == 0;
                if eq == 0 {
                    eq = tvx_eqsite(at);
                }
            }
            if eq {
                put(' ');
                put('e');
                put('q');
            }
            put(10);
        }
        f = f + 1;
    }
    return 0;
}
var tvx_lits: [u8; 320] = " flips the jcc at offset | ok (| paths| assumed| FAIL | on path | skip |/| functions validated (| strict, | with checker facts assumed; | skipped, | failed; | (equivalent: target is the fall-through)|jcc sites |jcc |mutant | equivalent: no path reaches it|";
fn tvx_lit(k: u64) -> u64 {
    let n = 0;
    let i = 0;
    while i < 320 fuel 320 {
        let c = tvx_lits[i];
        if c == 0 {
            return 0;
        }
        if c == '|' {
            n = n + 1;
            if n > k {
                return 0;
            }
        } else if n == k {
            put(c);
        }
        i = i + 1;
    }
    return 0;
}

// tvx -v on a failure: both sides' outcomes and effects.
fn tvx_dump() -> u64 {
    let sd = 0;
    while sd < 2 fuel 2 {
        put(10);
        put(' ');
        put(' ');
        if sd == 0 {
            put('x');
        } else {
            put('s');
        }
        put(' ');
        put_num(tvc_ok[sd]);
        put(' ');
        tvt_put(10, tvc_ov[sd]);
        let n = tvc_ne[sd];
        let j = 0;
        while j < n && j < TVC_NE fuel TVC_NE {
            let e = tvc_ei(sd, j);
            put(10);
            put(' ');
            put(' ');
            put(' ');
            put_num(tvc_ek[e]);
            put(' ');
            if tvc_ek[e] == TVE_CALL {
                tvx_put_fn(tvc_ea[e]);
                put('(');
                let a0 = tvc_eb[e];
                let na = tvc_ec[e];
                let k = 0;
                while k < na && k < 16 fuel 16 {
                    let ai = wadd(wadd(a0, k), sd * TVC_NA);
                    if ai < 32768 {
                        tvt_put(5, tvc_av[ai]);
                    }
                    put(',');
                    k = k + 1;
                }
                put(')');
            } else {
                tvt_put(6, tvc_ea[e]);
                put(' ');
                put_num(tvc_eb[e]);
                put(' ');
                tvt_put(6, tvc_ec[e]);
            }
            j = j + 1;
        }
        sd = sd + 1;
    }
    put(10);
    put(' ');
    put(' ');
    put('x');
    put('n');
    put(' ');
    put_num(tvs_xnl);
    let f = 0;
    while f < tvp_nl && f < TVP_DV fuel TVP_DV {
        put(10);
        put(' ');
        put(' ');
        put('f');
        put(' ');
        put_num(tvp_lv[f]);
        put(' ');
        tvt_put(6, tvp_lp[f]);
        f = f + 1;
    }
    return 0;
}

fn main() -> u64 {
    let n = tvx_argv(1);
    if n == 0 || n > 511 {
        rt_fatal(2);
    }
    tvx_arg[n] = 0;
    if n == 8 && tvx_arg[0] == '-' && tvx_arg[1] == '-' && tvx_arg[2] == 'e' && tvx_arg[3] == 'q' && tvx_arg[4] == 't' && tvx_arg[5] == 'e' && tvx_arg[6] == 's' && tvx_arg[7] == 't' {
        if tvx_eqtest() != 0 {
            exit(1);
        }
        return 0;
    }
    if argc() > 2 {
        tvx_verbose = 1;
    }
    tvx_read_env();
    if n == 1 && tvx_arg[0] == '-' {
        read_all();
    } else {
        tvx_read_list();
    }
    asm_reset();
    lx_init();
    t0_lex();
    t0_enum();
    t0_scope();
    decls();
    en_post();
    sf_rep = 1;
    sf_check();
    sf_pv_final();
    gen_program();
    if t0_g_trap < ASM_MAX_LABELS {
        let v = asm_label_pos[t0_g_trap];
        if v != 0 {
            tvc_trap_pos = v - 1;
        }
    }
    if tvx_mut_set != 0 {
        if tvx_mutate(tvx_mut) == 0 {
            if tvx_mut == 0 {
                if tvx_verbose {
                    tvx_jmap();
                }
                tvx_pfx();
                tvx_lit(14);
                put_num(tvx_njcc);
                put(10);
                flush();
                return 0;
            }
            flush();
            exit(2);
        }
    }
    tvh_index_fns();
    let nv = 0;
    let ns = 0;
    let na = 0;
    let nk = 0;
    let nf = 0;
    let np = 0;
    let i = 0;
    while i < n_fl && i < MAX_FN fuel MAX_FN {
        let doit = tvx_mut_set == 0 || wadd(i, 1) == tvx_mut_fn;
        if doit {
            let mdl = tvx_mut_set == 0;
            tvs_cmode = mdl;
            tvs_stgr = wadd(wmul(i, 2), 1);
            tvs_nstg = 0;
            tvs_stgo = 0;
            let r = tvc_fn(i);
            if mdl && r == 0 {
                tvx_ok[i] = 1;
                tvx_pth[i] = tvc_paths;
                tvx_asm[i] = tvc_assumed;
                let n1 = tvs_nstg;
                let o1 = tvs_stgo;
                let use1 = 1;
                if tvc_assumed != 0 && tvs_cfn(i) {
                    let k = 0;
                    while k < n1 && k < 4096 fuel 4096 {
                        tvx_stg1[k] = tvs_stg[k];
                        k = k + 1;
                    }
                    tvs_cmode = 2;
                    tvs_stgr = wadd(wmul(i, 2), 2);
                    tvs_nstg = 0;
                    tvs_stgo = 0;
                    let r2 = tvc_fn(i);
                    if r2 == 0 && tvc_assumed == 0 {
                        tvx_md[i] = 1;
                        tvx_pth[i] = tvc_paths;
                        use1 = 0;
                        tvx_commit(i, tvs_nstg, 0, tvs_stgo);
                    }
                }
                if use1 {
                    tvx_commit(i, n1, 1, o1);
                }
                tvs_cmode = 0;
                r = 9;
            }
            tvs_cmode = 0;
            if r != 9 {
                tvx_pfx();
                tvx_put_fn(i);
                if r == 0 {
                    nv = wadd(nv, 1);
                    np = wadd(np, tvc_paths);
                    tvx_lit(1);
                    put_num(tvc_paths);
                    tvx_lit(2);
                    if tvc_assumed != 0 {
                        na = wadd(na, 1);
                        put(',');
                        put(' ');
                        put_num(tvc_assumed);
                        tvx_lit(3);
                    } else {
                        ns = wadd(ns, 1);
                    }
                    put(')');
                    if tvx86_mpos != 0 && tvx86_mhit == 0 {
                        // no path of the function reaches the flipped jcc
                        put(10);
                        tvx_pfx();
                        tvx_lit(16);
                        put_num(tvx_mut);
                        tvx_lit(17);
                    }
                } else if r == 1 {
                    nk = wadd(nk, 1);
                    tvx_lit(6);
                    tvc_putskip();
                } else {
                    nf = wadd(nf, 1);
                    tvx_lit(4);
                    if tvc_why == TVF_X86 {
                        put('x');
                        put('8');
                        put('6');
                        put('-');
                        tvx86_rname(tvc_ov[0]);
                    } else {
                        tvh_putsel(bufaddr(tvc_fmsgs), 128, tvc_why);
                    }
                    if tvc_why == TVF_OUT {
                        put(' ');
                        put('x');
                        put('8');
                        put('6');
                        put('=');
                        put_num(tvc_ok[0]);
                        put(' ');
                        put('s');
                        put('r');
                        put('c');
                        put('=');
                        put_num(tvc_ok[1]);
                    }
                    tvx_lit(5);
                    tvp_put_path();
                    if tvx_verbose {
                        tvx_dump();
                    }
                }
                put(10);
            }
        }
        i = i + 1;
    }
    if tvx_mut_set == 0 {
        tvx_fix();
        if tvx_verbose {
            // the modular contracts' verdicts: md, cbad, st
            let j0 = 0;
            while j0 < n_fl && j0 < MAX_FN fuel MAX_FN {
                let ys = fl_sym[j0];
                if ys < SYM_CAP && rg_spn[ys] != 0 {
                    // every function with a @span: ok, md, cbad, st, and
                    // whether its @span is a modular contract (no entry check)
                    tvx_pfx();
                    put('m');
                    put(' ');
                    tvx_put_fn(j0);
                    put(' ');
                    put_num(tvx_ok[j0]);
                    put_num(tvx_md[j0]);
                    put_num(tvx_cbad[j0]);
                    put_num(tvx_st[j0]);
                    put_num(tvs_cfn(j0));
                    put(10);
                }
                j0 = j0 + 1;
            }
        }
        let j = 0;
        while j < n_fl && j < MAX_FN fuel MAX_FN {
            if tvx_ok[j] != 0 {
                nv = wadd(nv, 1);
                np = wadd(np, tvx_pth[j]);
                tvx_pfx();
                tvx_put_fn(j);
                tvx_lit(1);
                put_num(tvx_pth[j]);
                tvx_lit(2);
                if tvx_st[j] == 0 {
                    na = wadd(na, 1);
                    put(',');
                    put(' ');
                    let a1 = tvx_asm[j];
                    if a1 == 0 {
                        a1 = 1;
                    }
                    put_num(a1);
                    tvx_lit(3);
                } else {
                    ns = wadd(ns, 1);
                }
                put(')');
                put(10);
            }
            j = j + 1;
        }
    }
    tvx_pfx();
    put_num(nv);
    tvx_lit(7);
    put_num(n_fl);
    tvx_lit(8);
    put_num(ns);
    tvx_lit(9);
    put_num(na);
    tvx_lit(10);
    put_num(nk);
    tvx_lit(11);
    put_num(nf);
    tvx_lit(12);
    put_num(np);
    put(' ');
    put('p');
    put('a');
    put('t');
    put('h');
    put('s');
    put(')');
    put(10);
    flush();
    if nf > 0 {
        return 1;
    }
    return 0;
}

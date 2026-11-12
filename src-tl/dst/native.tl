// The native side of the DST: the x86-64 code tlc emits for the program
// (tlc gen prog.tl code.bin), mapped executable and called through call2,
// as src/exec.rs's Native does. The code's entry offsets, cell slots and
// error names come from tlc gen's listing, resolved against parse.tl's
// tables. Each op is f(cells, args) with SysV rdi = an array of pointers to
// its slots' cells, rsi = its U256 arguments; it returns 0 or a 1-based
// error index. Needs rt.tl, u256.tl, parse.tl and dst/store.tl.

const DST_MAX_OPS = 64;
const DST_MAX_SLOTS = 64;
const DST_MAX_ERRS = 64;

var dst_code: u64;
var dst_code_len: u64;
var dst_op_off: [u64; DST_MAX_OPS];
var dst_op_ns: [u64; DST_MAX_OPS];
var dst_n_lops: u64;
var dst_sl_st: [u64; 4096];
var dst_sl_k0: [u64; 4096];
var dst_sl_k1: [u64; 4096];
var dst_err_s: [u64; DST_MAX_ERRS];
var dst_err_e: [u64; DST_MAX_ERRS];
var dst_n_err: u64;
var dst_argi: [u64; 8];
var dst_cellp: u64;
var dst_args: u64;
var dst_p: u64;

fn is_ident_byte(c: u64) -> u64 {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_';
}

fn bytes_eq(s1: u64, e1: u64, s2: u64, e2: u64) -> u64 {
    if e1 - s1 != e2 - s2 {
        return 0;
    }
    let i = 0;
    while i < e1 - s1 fuel 1048576 {
        if src[s1 + i] != src[s2 + i] {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn skip_spaces() -> u64 {
    while src[dst_p] == ' ' fuel 1048576 {
        dst_p = dst_p + 1;
    }
    return 0;
}

fn skip_ident() -> u64 {
    while is_ident_byte(src[dst_p]) fuel 1048576 {
        dst_p = dst_p + 1;
    }
    return dst_p;
}

fn hex_digit(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    return 99;
}

fn state_named(s: u64, e: u64) -> u64 {
    let i = 0;
    while i < n_states fuel MAX_STATES {
        if bytes_eq(st_s[i], st_e[i], s, e) {
            return i;
        }
        i = i + 1;
    }
    exit(73);
    return 0;
}

fn param_named(op: u64, s: u64, e: u64) -> u64 {
    let j = 0;
    while j < op_np[op] fuel MAX_PARAMS {
        let p = op_p0[op] + j;
        if bytes_eq(pa_s[p], pa_e[p], s, e) {
            return j;
        }
        j = j + 1;
    }
    exit(74);
    return 0;
}

// One "  0xOFF  LEN bytes  NAME  cells: [a[x], b, ...]" line at dst_p.
fn listing_op() -> u64 {
    let op = dst_n_lops;
    if op >= n_ops || op >= DST_MAX_OPS {
        exit(75);
    }
    dst_p = dst_p + 4;
    let off = 0;
    while hex_digit(src[dst_p]) < 16 fuel 16 {
        off = off * 16 + hex_digit(src[dst_p]);
        dst_p = dst_p + 1;
    }
    skip_spaces();
    skip_ident();
    skip_spaces();
    skip_ident();
    skip_spaces();
    let ns = dst_p;
    let ne = skip_ident();
    if !bytes_eq(op_s[op], op_e[op], ns, ne) {
        exit(76);
    }
    while src[dst_p] != '[' fuel 64 {
        dst_p = dst_p + 1;
    }
    dst_p = dst_p + 1;
    let n = 0;
    while src[dst_p] != ']' fuel DST_MAX_SLOTS {
        let k = op * DST_MAX_SLOTS + n;
        let s = dst_p;
        let e = skip_ident();
        dst_sl_st[k] = state_named(s, e);
        dst_sl_k0[k] = NO_KEY;
        dst_sl_k1[k] = NO_KEY;
        if src[dst_p] == '[' {
            dst_p = dst_p + 1;
            s = dst_p;
            e = skip_ident();
            dst_sl_k0[k] = param_named(op, s, e);
            dst_p = dst_p + 1;
        }
        if src[dst_p] == '[' {
            dst_p = dst_p + 1;
            s = dst_p;
            e = skip_ident();
            dst_sl_k1[k] = param_named(op, s, e);
            dst_p = dst_p + 1;
        }
        if src[dst_p] == ',' {
            dst_p = dst_p + 2;
        }
        n = n + 1;
    }
    dst_op_off[op] = off;
    dst_op_ns[op] = n;
    dst_n_lops = op + 1;
    return 0;
}

// Read tlc gen's listing in src[s..e]: op entries and error names.
fn load_listing(s: u64, e: u64) -> u64 {
    dst_p = s;
    while dst_p < e fuel 1048576 {
        if src[dst_p] == ' ' && src[dst_p + 1] == ' ' && src[dst_p + 2] == '0' && src[dst_p + 3] == 'x' {
            listing_op();
        } else if src[dst_p] == ' ' && src[dst_p + 1] == ' ' && src[dst_p + 2] == 'e' {
            dst_p = dst_p + 8;
            skip_ident();
            dst_p = dst_p + 2;
            if dst_n_err == DST_MAX_ERRS {
                exit(77);
            }
            dst_err_s[dst_n_err] = dst_p;
            dst_err_e[dst_n_err] = skip_ident();
            dst_n_err = dst_n_err + 1;
        }
        while dst_p < e && src[dst_p] != '\n' fuel 1048576 {
            dst_p = dst_p + 1;
        }
        dst_p = dst_p + 1;
    }
    if dst_n_lops != n_ops {
        exit(78);
    }
    return 0;
}

// Copy src[s..e] into fresh pages and make them read-only and executable.
fn map_code(s: u64, e: u64) -> u64 {
    dst_code_len = e - s;
    let n = (dst_code_len / 4096 + 1) * 4096;
    dst_code = mmap(n);
    let i = 0;
    while i < dst_code_len fuel 1048576 {
        store8(dst_code + i, src[s + i]);
        i = i + 1;
    }
    mprotect(dst_code, n, 5);
    dst_cellp = arena_alloc(DST_MAX_SLOTS * 8);
    dst_args = arena_alloc(8 * 32);
    return 0;
}

// Run op natively on the store with arguments SL_ARG0.. (addresses are
// pool indices dst_argi): 0 or the 1-based error index.
fn native_run(op: u64) -> u64 {
    let i = 0;
    while i < dst_op_ns[op] fuel DST_MAX_SLOTS {
        let k = op * DST_MAX_SLOTS + i;
        let a = 0;
        let b = 0;
        if dst_sl_k0[k] != NO_KEY {
            a = dst_argi[dst_sl_k0[k]];
        }
        if dst_sl_k1[k] != NO_KEY {
            b = dst_argi[dst_sl_k1[k]];
        }
        store64(dst_cellp + i * 8, cell_addr(dst_sl_st[k], a, b));
        i = i + 1;
    }
    let j = 0;
    while j < op_np[op] * 4 fuel 32 {
        store64(dst_args + j * 8, limb[SL_ARG0 * 4 + j]);
        j = j + 1;
    }
    return call2(dst_code + dst_op_off[op], dst_cellp, dst_args);
}


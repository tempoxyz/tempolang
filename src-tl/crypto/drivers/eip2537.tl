// EIP-2537 / hash_to_G2 test driver (no Python): reads a vector file on
// stdin and checks every record.
//   eip2537 OP < FILE.json   OP = the precompile, 11..17 (0x0b..0x11): the
//       EIP-2537 / go-ethereum JSON test format, a list of objects with
//       "Input" (hex), "Name" and either "Expected" (hex output) or
//       "ExpectedError" (the call must fail).
//   eip2537 rfc < rfc9380_g2.txt   RFC 9380 J.10.1: a "dst DST" line, then
//       per message "msg P.x0 P.x1 P.y0 P.y1 u0.0 u0.1 u1.0 u1.1 Q0.x0 Q0.x1
//       Q0.y0 Q0.y1 Q1.x0 Q1.x1 Q1.y0 Q1.y1" (msg "-" is empty): checks
//       hash_to_G2(msg) = P and map_to_curve(u_i) = Q_i before cofactor
//       clearing (three records per line).
// Prints "fail <record> <op> <err> <name>" per mismatch and
// "pass <n> fail <m>"; exits 1 on a failure. Inputs up to 16 MiB
// (tests/crypto/eip2537/run.sh pipes the .json.gz sets through gzip -dc).
// The entry is eip2537_drv_main: src-tl/tests/crypto_eip2537.tl sets dv_op
// (0 for rfc) before calling it; run.sh links a main that reads argv.

const DV_CAP = 16777216;

var dv_op: u64;
var dv_arg: [u8; 16];
var dv_buf: u64;
var dv_n: u64;
var dv_pos: u64;
var dv_pass: u64;
var dv_fail: u64;
var dv_rec: u64;
var dv_in: u64;
var dv_exp: u64;
var dv_dst: u64;
var dv_out: u64;
var dv_tok: u64;
var dv_name: u64;
var dv_nlen: u64;

fn dv_read() -> u64 {
    dv_buf = arena_alloc(DV_CAP);
    dv_n = 0;
    while 1 fuel DV_CAP {
        let r = syscall6(0, 0, dv_buf + dv_n, DV_CAP - dv_n, 0, 0, 0);
        if r >= 0x8000000000000000 {
            if r != wsub(0, 4) && r != wsub(0, 11) {
                exit(2);
            }
            continue;
        }
        if r == 0 {
            break;
        }
        dv_n = dv_n + r;
        if dv_n == DV_CAP {
            exit(3);
        }
    }
    return 0;
}

fn dv_c(i: u64) -> u64 {
    return load8(dv_buf + i);
}

// The hex digits at s..e as bytes at a; returns the byte count.
fn dv_hex(a: u64, s: u64, e: u64) -> u64 {
    let n = 0;
    let i = s;
    while i + 1 < e fuel DV_CAP {
        store8(a + n, hexval(dv_c(i)) * 16 + hexval(dv_c(i + 1)));
        n = n + 1;
        i = i + 2;
    }
    return n;
}

// A hex field element token s..e as a 64-byte big-endian Fp at a.
fn dv_fp64(a: u64, s: u64, e: u64) -> u64 {
    let i = 0;
    while i < 64 fuel 64 {
        store8(a + i, 0);
        i = i + 1;
    }
    let k = e;
    let j = 63;
    while k > s fuel 256 {
        let v = hexval(dv_c(k - 1));
        if k - 1 > s {
            v = v + 16 * hexval(dv_c(k - 2));
            k = k - 2;
        } else {
            k = k - 1;
        }
        store8(a + j, v);
        if j == 0 {
            break;
        }
        j = j - 1;
    }
    return 0;
}

fn dv_same(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1048576 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

@slots(fe, a)
fn dv_g2_out(addr: u64, a: u64) -> u64 {
    let i = 0;
    while i < 4 fuel 4 {
        ep_fp_out(addr + 64 * i, a + i);
        i = i + 1;
    }
    return 0;
}

fn dv_result(good: u64, op: u64) -> u64 {
    if good == 1 {
        dv_pass = dv_pass + 1;
    } else {
        dv_fail = dv_fail + 1;
        put('f'); put('a'); put('i'); put('l'); put(' ');
        put_num(dv_rec);
        put(' ');
        put_num(op);
        put(' ');
        put_num(ep_err);
        put(' ');
        let i = 0;
        while i < dv_nlen fuel 4096 {
            put(dv_c(dv_name + i));
            i = i + 1;
        }
        put(10);
        flush();
    }
    dv_rec = dv_rec + 1;
    return 0;
}

// ---- JSON: strings are "..." without escapes; a string followed by ':' is
// a key. Each object's Input / Expected / ExpectedError / Name are taken,
// other values skipped; the record runs at its closing brace.
fn dv_json() -> u64 {
    let key = 0;
    let have_in = 0;
    let ok = 0;
    let n1 = 0;
    let n2 = 0;
    let i = 0;
    while i < dv_n fuel DV_CAP {
        let c = dv_c(i);
        if c == '{' {
            have_in = 0;
            ok = 0;
            n2 = 0;
            dv_nlen = 0;
            key = 0;
            i = i + 1;
            continue;
        }
        if c == '}' {
            if have_in == 1 {
                let r = bls2537_call(dv_op, dv_in, n1, dv_out);
                let good = 0;
                if ok == 1 {
                    if r == n2 && dv_same(dv_out, dv_exp, n2) == 1 {
                        good = 1;
                    }
                } else {
                    if r == 0 && ep_err != 0 {
                        good = 1;
                    }
                }
                dv_result(good, dv_op);
            }
            have_in = 0;
            i = i + 1;
            continue;
        }
        if c != '"' {
            i = i + 1;
            continue;
        }
        let s = i + 1;
        let e = s;
        while e < dv_n && dv_c(e) != '"' fuel DV_CAP {
            e = e + 1;
        }
        i = e + 1;
        let j = i;
        while j < dv_n && (dv_c(j) == ' ' || dv_c(j) == 10 || dv_c(j) == 13 || dv_c(j) == 9) fuel 64 {
            j = j + 1;
        }
        if j < dv_n && dv_c(j) == ':' {
            // key: 1 Input, 2 Expected, 3 ExpectedError, 4 Name
            key = 0;
            let kl = e - s;
            if kl == 5 && dv_c(s) == 'I' {
                key = 1;
            }
            if kl == 8 && dv_c(s) == 'E' {
                key = 2;
            }
            if kl == 13 && dv_c(s) == 'E' {
                key = 3;
            }
            if kl == 4 && dv_c(s) == 'N' {
                key = 4;
            }
            i = j + 1;
            continue;
        }
        if key == 1 {
            n1 = dv_hex(dv_in, s, e);
            have_in = 1;
        }
        if key == 2 {
            n2 = dv_hex(dv_exp, s, e);
            ok = 1;
        }
        if key == 3 {
            ok = 0;
        }
        if key == 4 {
            dv_name = s;
            dv_nlen = e - s;
        }
        key = 0;
    }
    return 0;
}

// ---- RFC 9380 J.10.1 lines.
var dv_ts: [u64; 20];
var dv_te: [u64; 20];

fn dv_rfc() -> u64 {
    let i = 0;
    // "dst DST"
    while i < dv_n && dv_c(i) != ' ' fuel 64 {
        i = i + 1;
    }
    i = i + 1;
    let dlen = 0;
    while i < dv_n && dv_c(i) != 10 fuel 256 {
        store8(dv_dst + dlen, dv_c(i));
        dlen = dlen + 1;
        i = i + 1;
    }
    while i < dv_n fuel 4096 {
        // split the next line into tokens
        let nt = 0;
        while i < dv_n && dv_c(i) != 10 fuel 65536 {
            if dv_c(i) == ' ' {
                i = i + 1;
                continue;
            }
            let s = i;
            while i < dv_n && dv_c(i) != ' ' && dv_c(i) != 10 fuel 65536 {
                i = i + 1;
            }
            if nt < 20 {
                dv_ts[nt] = s;
                dv_te[nt] = i;
            }
            nt = nt + 1;
        }
        i = i + 1;
        if nt == 0 {
            continue;
        }
        dv_name = dv_ts[0];
        dv_nlen = dv_te[0] - dv_ts[0];
        if dv_nlen > 16 {
            dv_nlen = 16;
        }
        if nt != 17 {
            dv_result(0, 32);
            continue;
        }
        let mlen = 0;
        if !(dv_te[0] == dv_ts[0] + 1 && dv_c(dv_ts[0]) == '-') {
            let k = dv_ts[0];
            while k < dv_te[0] fuel 65536 {
                store8(dv_in + mlen, dv_c(k));
                mlen = mlen + 1;
                k = k + 1;
            }
        }
        let t = 0;
        while t < 4 fuel 4 {
            dv_fp64(dv_exp + 64 * t, dv_ts[1 + t], dv_te[1 + t]);
            t = t + 1;
        }
        hash_to_g2(E_T + 30, dv_in, mlen, dv_dst, dlen);
        dv_g2_out(dv_out, E_T + 30);
        dv_result(dv_same(dv_out, dv_exp, 256), 32);
        let q = 0;
        while q < 2 fuel 2 {
            dv_fp64(dv_in, dv_ts[5 + 2 * q], dv_te[5 + 2 * q]);
            dv_fp64(dv_in + 64, dv_ts[6 + 2 * q], dv_te[6 + 2 * q]);
            t = 0;
            while t < 4 fuel 4 {
                dv_fp64(dv_exp + 64 * t, dv_ts[9 + 4 * q + t], dv_te[9 + 4 * q + t]);
                t = t + 1;
            }
            ep_fp_in(E_T + 20, dv_in);
            ep_fp_in(E_T + 21, dv_in + 64);
            h2g_map(E_T + 30, E_T + 20);
            dv_g2_out(dv_out, E_T + 30);
            dv_result(dv_same(dv_out, dv_exp, 256), 33);
            q = q + 1;
        }
    }
    return 0;
}

fn eip2537_drv_main() -> u64 {
    if argc() > 1 {
        let n = argv(1, dv_arg, 0, 16);
        dv_op = 0;
        if dv_arg[0] >= '0' && dv_arg[0] <= '9' {
            let k = 0;
            while k < n && dv_arg[k] >= '0' && dv_arg[k] <= '9' fuel 16 {
                dv_op = dv_op * 10 + dv_arg[k] - '0';
                k = k + 1;
            }
        }
    }
    dv_in = arena_alloc(1048576);
    dv_exp = arena_alloc(4096);
    dv_dst = arena_alloc(512);
    dv_out = arena_alloc(4096);
    dv_pass = 0;
    dv_fail = 0;
    dv_rec = 0;
    dv_read();
    bls2537_init();
    if dv_op == 0 {
        dv_rfc();
    } else {
        dv_json();
    }
    put('p'); put('a'); put('s'); put('s'); put(' ');
    put_num(dv_pass);
    put(' '); put('f'); put('a'); put('i'); put('l'); put(' ');
    put_num(dv_fail);
    put(10);
    flush();
    if dv_fail != 0 {
        return 1;
    }
    return 0;
}
@legacy;

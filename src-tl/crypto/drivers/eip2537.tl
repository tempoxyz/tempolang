// EIP-2537 / hash_to_G2 test driver: reads binary records from stdin
// (tests/crypto/eip2537/gen.py bin): op(1) ok(1) n1(4) b1 n2(4) b2 n3(4) b3.
// op 0x0b..0x11: bls2537_call on b1, expecting output b2 (ok = 1) or a
// failure (ok = 0); op 0x20: hash_to_g2(msg b1, dst b3) == b2; op 0x21:
// h2g_map(u b1) == b2 (affine, before cofactor clearing); op 0x30 (bench):
// b3 = inner op (1 byte) and a count (4 bytes big-endian), runs
// bls2537_call(inner, b1) count times and expects output b2 when n2 > 0
// (tests/crypto/eip2537/bench.py). Prints
// "fail <record> <op> <err>" per mismatch and "pass <n> fail <m>".

var dv_pos: u64;
var dv_pass: u64;
var dv_fail: u64;
var dv_in: u64;
var dv_exp: u64;
var dv_dst: u64;
var dv_out: u64;

fn dv_u32() -> u64 {
    let v = (src[dv_pos] << 24) | (src[dv_pos + 1] << 16) | (src[dv_pos + 2] << 8) | src[dv_pos + 3];
    dv_pos = dv_pos + 4;
    return v;
}

// Copy the next length-prefixed field to arena address a; returns its length.
fn dv_field(a: u64) -> u64 {
    let n = dv_u32();
    let i = 0;
    while i < n fuel 1048576 {
        store8(a + i, src[dv_pos + i]);
        i = i + 1;
    }
    dv_pos = dv_pos + n;
    return n;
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

fn dv_g2_out(addr: u64, a: u64) -> u64 {
    let i = 0;
    while i < 4 fuel 4 {
        ep_fp_out(addr + 64 * i, a + i);
        i = i + 1;
    }
    return 0;
}

fn dv_fail_line(rec: u64, op: u64) -> u64 {
    put('f'); put('a'); put('i'); put('l'); put(' ');
    put_num(rec);
    put(' ');
    put_num(op);
    put(' ');
    put_num(ep_err);
    put(10);
    flush();
    return 0;
}

fn main() -> u64 {
    dv_in = arena_alloc(1048576);
    dv_exp = arena_alloc(4096);
    dv_dst = arena_alloc(512);
    dv_out = arena_alloc(4096);
    read_all();
    bls2537_init();
    let rec = 0;
    while dv_pos < len fuel 1000000 {
        let op = src[dv_pos];
        let ok = src[dv_pos + 1];
        dv_pos = dv_pos + 2;
        let n1 = dv_field(dv_in);
        let n2 = dv_field(dv_exp);
        let n3 = dv_field(dv_dst);
        let good = 0;
        if op < 32 {
            let r = bls2537_call(op, dv_in, n1, dv_out);
            if ok == 1 {
                if r == n2 && dv_same(dv_out, dv_exp, n2) == 1 {
                    good = 1;
                }
            } else {
                if r == 0 && ep_err != 0 {
                    good = 1;
                }
            }
        }
        if op == 32 {
            hash_to_g2(E_T + 30, dv_in, n1, dv_dst, n3);
            dv_g2_out(dv_out, E_T + 30);
            good = dv_same(dv_out, dv_exp, 256);
        }
        if op == 33 {
            ep_fp_in(E_T + 20, dv_in);
            ep_fp_in(E_T + 21, dv_in + 64);
            h2g_map(E_T + 30, E_T + 20);
            dv_g2_out(dv_out, E_T + 30);
            good = dv_same(dv_out, dv_exp, 256);
        }
        if op == 48 {
            let iop = load8(dv_dst);
            let cnt = (load8(dv_dst + 1) << 24) | (load8(dv_dst + 2) << 16) | (load8(dv_dst + 3) << 8) | load8(dv_dst + 4);
            good = 1;
            let it = 0;
            while it < cnt fuel 1000000 {
                let r = bls2537_call(iop, dv_in, n1, dv_out);
                if r == 0 || (n2 > 0 && (r != n2 || dv_same(dv_out, dv_exp, n2) == 0)) {
                    good = 0;
                }
                it = it + 1;
            }
        }
        if good == 1 {
            dv_pass = dv_pass + 1;
        } else {
            dv_fail = dv_fail + 1;
            dv_fail_line(rec, op);
        }
        rec = rec + 1;
    }
    put('p'); put('a'); put('s'); put('s'); put(' ');
    put_num(dv_pass);
    put(' '); put('f'); put('a'); put('i'); put('l'); put(' ');
    put_num(dv_fail);
    put(10);
    flush();
    if dv_fail != 0 {
        exit(1);
    }
    return 0;
}


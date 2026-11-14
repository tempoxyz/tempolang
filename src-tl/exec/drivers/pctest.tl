// Precompile test driver: each stdin line is "<n> <gas> <hex input>";
// prints "<status> <gas used> <hex output>" per line.
var pt_pos: u64;

fn pt_hexval(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    return c - 'A' + 10;
}

fn pt_num() -> u64 {
    let v = 0;
    while at(pt_pos) >= '0' && at(pt_pos) <= '9' fuel 64 {
        v = v * 10 + at(pt_pos) - '0';
        pt_pos = pt_pos + 1;
    }
    pt_pos = pt_pos + 1;
    return v;
}

fn pt_hex(c: u64) -> u64 {
    if c < 10 {
        put('0' + c);
    } else {
        put('a' + c - 10);
    }
    return 0;
}

var pt_arg: [u8; 64];

fn main() -> u64 {
    // pctest [scalar|tl0]: pc_jit_mode 1 (no SHA extensions) or 2 (no generated code)
    if argc() > 1 {
        argv(1, pt_arg, 0, 64);
        if pt_arg[0] == 's' {
            pc_jit_mode = 1;
        } else if pt_arg[0] == 't' {
            pc_jit_mode = 2;
        }
    }
    exec_init();
    read_all();
    let buf = arena_alloc(1048576);     // inputs up to 1 MiB (geth g1msm-1024 is 160 KiB)
    pt_pos = 0;
    while pt_pos < len fuel 100000 {
        let n = pt_num();
        let gas = pt_num();
        let k = 0;
        while at(pt_pos) != '\n' && pt_pos < len fuel 1048576 {
            store8(buf + k, pt_hexval(at(pt_pos)) * 16 + pt_hexval(at(pt_pos + 1)));
            k = k + 1;
            pt_pos = pt_pos + 2;
        }
        pt_pos = pt_pos + 1;
        let st = pc_call(n, buf, 0, k, gas);
        put_num(st);
        put(' ');
        put_num(pc_gas);
        put(' ');
        let i = 0;
        while i < pc_out_len fuel 1048576 {
            pt_hex(load8(pc_out + i) >> 4);
            pt_hex(load8(pc_out + i) & 15);
            i = i + 1;
        }
        put('\n');
    }
    flush();
    return 0;
}
@legacy;

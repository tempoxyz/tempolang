// Command-line helpers for src-tl/net drivers (after rt.tl and sys.tl).
//   na_hex(i, dst) -> bytes       argument i as hex ("-" is empty)
//   na_num(i) -> u64              decimal argument i
//   na_ip(i) -> u32 a.b.c.d as (a<<24)|(b<<16)|(c<<8)|d
//   na_eputs(s) / na_enum(v) / na_eflush()   diagnostics on stderr

var na_a: [u8; 4096];
var na_e: [u8; 4096];
var na_en: u64;

fn na_nib(c: u64) -> u64 {
    if c >= 97 {
        return c - 87;
    }
    if c >= 65 {
        return c - 55;
    }
    return c - 48;
}

fn na_hex(i: u64, dst: u64) -> u64 {
    let n = argv(i, na_a, 0, 4095);
    if n == 1 && na_a[0] == 45 {
        return 0;
    }
    let k = 0;
    while k < n / 2 fuel 2048 {
        store8(dst + k, na_nib(na_a[2 * k]) * 16 + na_nib(na_a[2 * k + 1]));
        k = k + 1;
    }
    return n / 2;
}

fn na_num(i: u64) -> u64 {
    let n = argv(i, na_a, 0, 4095);
    let v = 0;
    let k = 0;
    while k < n fuel 32 {
        v = v * 10 + na_a[k] - 48;
        k = k + 1;
    }
    return v;
}

fn na_ip(i: u64) -> u64 {
    let n = argv(i, na_a, 0, 4095);
    let ip = 0;
    let part = 0;
    let k = 0;
    while k < n fuel 32 {
        if na_a[k] == 46 {
            ip = (ip << 8) | part;
            part = 0;
        } else {
            part = part * 10 + na_a[k] - 48;
        }
        k = k + 1;
    }
    return (ip << 8) | part;
}

fn na_eflush() -> u64 {
    write(2, na_e, 0, na_en);
    na_en = 0;
    return 0;
}

fn na_eput(c: u64) -> u64 {
    if na_en == 4096 {
        na_eflush();
    }
    na_e[na_en] = c;
    na_en = na_en + 1;
    return 0;
}

fn na_eputs(s: u64) -> u64 {
    let i = 0;
    while load8(s + i) != 0 fuel 4096 {
        na_eput(load8(s + i));
        i = i + 1;
    }
    return 0;
}

fn na_enum(v: u64) -> u64 {
    if v >= 10 {
        na_enum(v / 10);
    }
    na_eput(48 + v % 10);
    return 0;
}
@legacy;

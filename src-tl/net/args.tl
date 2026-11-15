// Command-line helpers for src-tl/net drivers (after rt.tl, lib/mem.tl and
// sys.tl).
//   na_hex(i, dst) -> bytes       argument i as hex ("-" is empty)
//   na_num(i) -> u64              decimal argument i
//   na_ip(i) -> u32 a.b.c.d as (a<<24)|(b<<16)|(c<<8)|d
//   na_eputs(s) / na_enum(v) / na_eflush()   diagnostics on stderr

var na_a: [u8; 4096];
var na_e: [u8; 4096];
@range(4096) var na_en: u64;
// na_enum's digits, the last one at na_dg[19]
var na_dg: [u8; 20];

// Argument i into na_a: its length (at most 4095).
@trusted("argv: copies argument i into na_a[0..4095)") fn na_arg(i: u64) -> u64 {
    return argv(i, na_a, 0, 4095);
}

fn na_nib(c: u64) -> u64 {
    if c >= 97 {
        return c - 87;
    }
    if c >= 65 {
        return c - 55;
    }
    if c >= 48 {
        return c - 48;
    }
    // c - 48 trapped
    rt_fatal(70);
    return 0;
}

// v * 10 + c - 48 (a decimal digit c appended to v); halts where that
// trapped (and within 255 of 2^64).
fn na_dec(v: u64, c: u64) -> u64 {
    if v <= 1844674407370955161 && c <= 255 {
        let t = v * 10;
        if t <= 18446744073709551360 {
            let u = t + c;
            if u >= 48 {
                return u - 48;
            }
        }
    }
    rt_fatal(70);
    return 0;
}

// na_hex into dst, a span of dn bytes (an argument longer than it halts).
@span(dst, dn) fn na_hex_s(i: u64, dst: u64, dn: u64) -> u64 {
    let n = na_arg(i);
    if n > 4095 {
        rt_fatal(70);
        return 0;
    }
    if n == 1 && na_a[0] == 45 {
        return 0;
    }
    let h = n / 2;
    let k = 0;
    while k < h fuel 2048 {
        let hi = na_nib(na_a[2 * k]) & 255;
        let lo = na_nib(na_a[2 * k + 1]) & 255;
        mem_st8(dst, dn, k, (hi * 16 + lo) & 255);
        k = k + 1;
    }
    return h;
}

@trusted("na_hex's contract: dst holds the argument's bytes, half its hex digits (at most 2047; na_hex_s halts past them)") fn na_hex(i: u64, dst: u64) -> u64 {
    return na_hex_s(i, dst, 2048);
}

fn na_num(i: u64) -> u64 {
    let n = na_arg(i);
    if n > 4095 {
        rt_fatal(70);
        return 0;
    }
    let v = 0;
    let k = 0;
    while k < n fuel 4096 {
        if k == 32 {
            // the old loop's fuel ran out
            rt_fatal(70);
            return 0;
        }
        v = na_dec(v, na_a[k]);
        k = k + 1;
    }
    return v;
}

fn na_ip(i: u64) -> u64 {
    let n = na_arg(i);
    if n > 4095 {
        rt_fatal(70);
        return 0;
    }
    let ip = 0;
    let part = 0;
    let k = 0;
    while k < n fuel 4096 {
        if k == 32 {
            // the old loop's fuel ran out
            rt_fatal(70);
            return 0;
        }
        if na_a[k] == 46 {
            ip = (ip << 8) | part;
            part = 0;
        } else {
            part = na_dec(part, na_a[k]);
        }
        k = k + 1;
    }
    return (ip << 8) | part;
}

@trusted("write(2) of na_e[0..n), n <= 4096") fn na_write(n: u64) -> u64 {
    write(2, na_e, 0, n);
    return 0;
}

fn na_eflush() -> u64 {
    na_write(na_en);
    na_en = 0;
    return 0;
}

fn na_eput(c: u64) -> u64 {
    if na_en == 4096 {
        na_eflush();
    }
    let n = na_en;
    if n < 4096 && c <= 255 {
        na_e[n] = c;
        na_en = n + 1;
        return 0;
    }
    // the byte store trapped
    rt_fatal(70);
    return 0;
}

@trusted("na_eputs's contract: s is a NUL-terminated string of at most 4096 bytes (the callers' global byte arrays)") fn na_eputs(s: u64) -> u64 {
    let i = 0;
    while i < 4096 fuel 4096 {
        let c = mem_ld8(s, 4096, i);
        if c == 0 {
            return 0;
        }
        na_eput(c);
        i = i + 1;
    }
    if mem_ld8(s, 4097, 4096) != 0 {
        // the old loop's fuel ran out
        rt_fatal(70);
    }
    return 0;
}

fn na_enum(v: u64) -> u64 {
    let x = v;
    let k = 0;
    while k < 20 fuel 20 {
        na_dg[19 - k] = 48 + x % 10;
        x = x / 10;
        k = k + 1;
        if x == 0 {
            break;
        }
    }
    if k > 20 {
        rt_fatal(70);
        return 0;
    }
    let j = 20 - k;
    while j < 20 fuel 20 {
        na_eput(na_dg[j]);
        j = j + 1;
    }
    return 0;
}

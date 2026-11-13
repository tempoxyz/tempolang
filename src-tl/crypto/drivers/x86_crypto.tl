// Driver for src-tl/crypto/x86_crypto.tl and crypto/x86_jit.tl (build: tlc
// build0 rt.tl x86.tl crypto/x86_crypto.tl crypto/x86_jit.tl
// crypto/drivers/x86_crypto.tl -o x). "x asm" prints
// a GNU as (AT&T) listing of pseudo-random instances of every form; "x hex"
// prints the bytes this encoder produces for the same instances, as hex.
// tests/crypto/x86/run.sh assembles the listing and compares.

var mode: [u8; 8];
var rng: u64;
var gname: [u8; 32] = "raxrcxrdxrbxrsprbprsirdi";

fn next(n: u64) -> u64 {
    rng = wadd(wmul(rng, 6364136223846793005), 1442695040888963407);
    return (rng >> 33) % n;
}

fn put_s3(a: u64, b: u64, c: u64) -> u64 {
    put(a);
    put(b);
    return put(c);
}

fn put_g(r: u64) -> u64 {
    put('%');
    if r < 8 {
        put(gname[3 * r]);
        put(gname[3 * r + 1]);
        return put(gname[3 * r + 2]);
    }
    put('r');
    return put_num(r);
}

fn put_z(r: u64) -> u64 {
    put('%');
    put_s3('z', 'm', 'm');
    return put_num(r);
}

fn put_imm(v: u64) -> u64 {
    put('$');
    return put_num(v);
}

fn cm() -> u64 {
    put(',');
    return put(' ');
}

var names: [u8; 256] = "mulx adcx adox vpmadd52luq vpmadd52huq vpxorq vpandq vpaddq vpternlogq vprolq vpsrlq vpsllq vmovdqu64 vmovdqu64 ";

fn put_name(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while w < k fuel 16 {
        while names[i] != ' ' fuel 256 {
            i = i + 1;
        }
        i = i + 1;
        w = w + 1;
    }
    while names[i] != ' ' fuel 256 {
        put(names[i]);
        i = i + 1;
    }
    return put(' ');
}

fn main() -> u64 {
    argv(1, mode, 0, 8);
    let asm = mode[0] == 'a';
    rng = 12345;
    let n = 0;
    dbuf = arena_alloc(64);
    while n < 3400 fuel 3400 {
      if n >= 1400 {
        if !asm {
            xj_code = dbuf;
            xj_pos = 0;
        }
        xj_case((n - 1400) % 20, asm);
        if !asm {
            let i = 0;
            while i < xj_pos fuel 32 {
                put(hexd(load8(dbuf + i) >> 4));
                put(hexd(load8(dbuf + i) & 15));
                i = i + 1;
            }
        }
      } else {
        let k = n % 14;
        let a = next(32);
        let b = next(32);
        let c = next(32);
        let imm = next(64);
        if !asm {
            asm_reset();
        }
        if k <= 2 {
            a = a % 16;
            b = b % 16;
            c = c % 16;
            if k == 0 {
                // mulx needs distinct hi and lo
                if a == b {
                    b = (b + 1) % 16;
                }
                if asm {
                    put_name(k);
                    put_g(c);
                    cm();
                    put_g(b);
                    cm();
                    put_g(a);
                } else {
                    asm_mulx(a, b, c);
                }
            } else if asm {
                put_name(k);
                put_g(b);
                cm();
                put_g(a);
            } else if k == 1 {
                asm_adcx(a, b);
            } else {
                asm_adox(a, b);
            }
        } else if k <= 8 {
            if asm {
                put_name(k);
                if k == 8 {
                    put_imm(imm);
                    cm();
                }
                put_z(c);
                cm();
                put_z(b);
                cm();
                put_z(a);
            } else if k == 3 {
                asm_vpmadd52luq(a, b, c);
            } else if k == 4 {
                asm_vpmadd52huq(a, b, c);
            } else if k == 5 {
                asm_vpxorq(a, b, c);
            } else if k == 6 {
                asm_vpandq(a, b, c);
            } else if k == 7 {
                asm_vpaddq(a, b, c);
            } else {
                asm_vpternlogq(a, b, c, imm);
            }
        } else if k <= 11 {
            if asm {
                put_name(k);
                put_imm(imm);
                cm();
                put_z(b);
                cm();
                put_z(a);
            } else if k == 9 {
                asm_vprolq(a, b, imm);
            } else if k == 10 {
                asm_vpsrlq(a, b, imm);
            } else {
                asm_vpsllq(a, b, imm);
            }
        } else {
            let base = c % 16;
            if base % 8 == 4 {
                base = base + 1;
            }
            let disp = imm * 64;
            if asm {
                put('{');
                put_s3('d', 'i', 's');
                put_s3('p', '3', '2');
                put('}');
                put(' ');
                put_name(k);
                if k == 12 {
                    put_num(disp);
                    put('(');
                    put_g(base);
                    put(')');
                    cm();
                    put_z(a);
                } else {
                    put_z(a);
                    cm();
                    put_num(disp);
                    put('(');
                    put_g(base);
                    put(')');
                }
            } else if k == 12 {
                asm_vmovdqu64_load(a, base, disp);
            } else {
                asm_vmovdqu64_store(base, disp, a);
            }
        }
        if !asm {
            let i = 0;
            while i < asm_len fuel 32 {
                put(hexd(asm_code[i] >> 4));
                put(hexd(asm_code[i] & 15));
                i = i + 1;
            }
        }
      }
        put('\n');
        n = n + 1;
    }
    flush();
    return 0;
}

fn hexd(v: u64) -> u64 {
    if v < 10 {
        return '0' + v;
    }
    return 'a' + v - 10;
}

// ---- crypto/x86_jit.tl forms (20 kinds, instances 1400..3399)

var xj_opn: [u8; 20] = "addor andxormov";
var xj_shn: [u8; 12] = "rolrorshlshr";
var r32n: [u8; 24] = "eaxecxedxebxespebpesiedi";
var dbuf: u64;

fn xj_opc(i: u64) -> u64 {
    if i == 0 {
        return 0x01;
    }
    if i == 1 {
        return 0x09;
    }
    if i == 2 {
        return 0x21;
    }
    if i == 3 {
        return 0x31;
    }
    return 0x89;
}

// shift ext of rol ror shl shr
fn xj_shext(i: u64) -> u64 {
    if i < 2 {
        return i;
    }
    return i + 2;
}

fn put_g32(r: u64) -> u64 {
    put('%');
    if r < 8 {
        put(r32n[3 * r]);
        put(r32n[3 * r + 1]);
        return put(r32n[3 * r + 2]);
    }
    put('r');
    put_num(r);
    return put('d');
}

fn put_gw(w: u64, r: u64) -> u64 {
    if w == 1 {
        return put_g(r);
    }
    return put_g32(r);
}

fn put_opn(i: u64) -> u64 {
    put(xj_opn[3 * i]);
    put(xj_opn[3 * i + 1]);
    if xj_opn[3 * i + 2] != ' ' {
        put(xj_opn[3 * i + 2]);
    }
    return 0;
}

fn put_wsuf(w: u64) -> u64 {
    if w == 1 {
        return put('q');
    }
    return put('l');
}

// signed value: magnitude m, negative when neg.
fn put_sn(m: u64, neg: u64) -> u64 {
    if neg == 1 && m != 0 {
        put('-');
    }
    return put_num(m);
}

fn put_d32() -> u64 {
    put('{');
    put_s3('d', 'i', 's');
    put_s3('p', '3', '2');
    put('}');
    return put(' ');
}

fn put_mem(dm: u64, dneg: u64, base: u64) -> u64 {
    put_sn(dm, dneg);
    put('(');
    put_g(base);
    return put(')');
}

fn sval(m: u64, neg: u64) -> u64 {
    if neg == 1 {
        return wsub(0, m);
    }
    return m;
}

fn xj_case(k: u64, asm: u64) -> u64 {
    let a = next(16);
    let b = next(16);
    let w = 1 - (k % 2);           // even kinds 64-bit, odd 32-bit (k < 12)
    let oi = next(5);
    let op = xj_opc(oi);
    let dm = next(2147483648);
    let dneg = next(2);
    if next(4) == 0 {
        dm = next(256);
    }
    let disp = sval(dm, dneg);
    if k <= 1 {
        if asm {
            put_opn(oi);
            put_wsuf(w);
            put(' ');
            put_gw(w, b);
            cm();
            return put_gw(w, a);
        }
        if w == 1 {
            return xj_asm_rr64(op, a, b);
        }
        return xj_asm_rr32(op, a, b);
    }
    if k <= 5 {
        // k 2: load64, 3: store64, 4: load32, 5: store32
        let load = k % 2 == 0;
        w = 0;
        if k <= 3 {
            w = 1;
        }
        if asm {
            put_d32();
            put_opn(oi);
            put_wsuf(w);
            put(' ');
            if load {
                put_mem(dm, dneg, b);
                cm();
                return put_gw(w, a);
            }
            put_gw(w, a);
            cm();
            return put_mem(dm, dneg, b);
        }
        if load {
            op = op + 2;
        }
        if w == 1 {
            return xj_asm_m64(op, a, b, disp);
        }
        return xj_asm_m32(op, a, b, disp);
    }
    if k <= 9 {
        let si = next(4);
        let ext = xj_shext(si);
        if k == 6 || k == 8 {
            w = 1;
        } else {
            w = 0;
        }
        let n = 1 + next(31 + 32 * w);
        if asm {
            if k >= 8 {
                put_d32();
            }
            put(xj_shn[3 * si]);
            put(xj_shn[3 * si + 1]);
            put(xj_shn[3 * si + 2]);
            put_wsuf(w);
            put(' ');
            put('$');
            put_num(n);
            cm();
            if k >= 8 {
                return put_mem(dm, dneg, b);
            }
            return put_gw(w, a);
        }
        if k == 6 {
            return xj_asm_sh64(ext, a, n);
        }
        if k == 7 {
            return xj_asm_sh32(ext, a, n);
        }
        if k == 8 {
            return xj_asm_sh64_m(ext, b, disp, n);
        }
        return xj_asm_sh32_m(ext, b, disp, n);
    }
    if k <= 11 {
        w = 11 - k;
        let im = next(2147483648);
        let sel = next(3);
        if sel == 0 {
            im = next(129);
        }
        if sel == 1 {
            im = next(40000);
        }
        let ineg = next(2);
        if asm {
            put_s3('a', 'd', 'd');
            put_wsuf(w);
            put(' ');
            put('$');
            put_sn(im, ineg);
            cm();
            return put_gw(w, a);
        }
        if w == 1 {
            return xj_asm_addi64(a, sval(im, ineg));
        }
        return xj_asm_addi32(a, sval(im, ineg) & 4294967295);
    }
    if k <= 13 {
        w = 13 - k;
        if asm {
            put_s3('b', 's', 'w');
            put_s3('a', 'p', ' ');
            return put_gw(w, a);
        }
        if w == 1 {
            return xj_asm_bswap64(a);
        }
        return xj_asm_bswap32(a);
    }
    if k <= 15 {
        if asm {
            if k == 14 {
                put_s3('p', 'u', 's');
                put_s3('h', 'q', ' ');
            } else {
                put_s3('p', 'o', 'p');
                put_s3('q', ' ', ' ');
            }
            return put_g(a);
        }
        if k == 14 {
            return xj_asm_push(a);
        }
        return xj_asm_pop(a);
    }
    if k <= 17 {
        w = 17 - k;
        if asm {
            put_d32();
            put_s3('d', 'e', 'c');
            put_wsuf(w);
            put(' ');
            return put_mem(dm, dneg, b);
        }
        if w == 1 {
            return xj_asm_dec64_m(b, disp);
        }
        return xj_asm_dec32_m(b, disp);
    }
    if k == 18 {
        let jm = next(1048576);
        let jneg = next(2);
        if asm {
            put_d32();
            put_s3('j', 'n', 'z');
            put_s3(' ', '.', '+');
            if jneg == 1 {
                put('0');
            }
            return put_sn(jm, jneg);
        }
        return xj_asm_jnz32(sval(jm, jneg));
    }
    if asm {
        return put_s3('r', 'e', 't');
    }
    return xj_asm_ret();
}

// register name without the leading '%'.
fn put_rn(r: u64) -> u64 {
    if r < 8 {
        put(gname[3 * r]);
        put(gname[3 * r + 1]);
        return put(gname[3 * r + 2]);
    }
    put('r');
    return put_num(r);
}

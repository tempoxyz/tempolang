// Driver for src-tl/crypto/x86_crypto.tl (build: tlc build0 rt.tl x86.tl
// crypto/x86_crypto.tl crypto/drivers/x86_crypto.tl -o x). "x asm" prints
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
    while n < 1400 fuel 1400 {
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

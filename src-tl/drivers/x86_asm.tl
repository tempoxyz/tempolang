// Driver for tests/selfhost_x86.rs: reads an instruction script on stdin,
// encodes it with src-tl/x86.tl and prints the code as lowercase hex.
// Built from rt.tl x86.tl drivers/x86_asm.tl. One instruction per line, a
// form number and its decimal arguments (a displacement or patch value may
// be negative):
//
//   0 load dst base disp     6 jcc cc label         12 xor_eax_eax
//   1 store base disp src    7 jmp label            13 leave_ret
//   2 alu opcode dst src     8 push_rbp             14 ud2
//   3 mov_imm dst v          9 mov_rbp_rsp          15 align n
//   4 label                 10 sub_rsp
//   5 bind label            11 patch_i32 pos v
//
// Labels are numbered in creation order. An unknown form exits 20.

var p: u64;
var neg: u64;

fn skip_ws() -> u64 {
    while p < len && (src[p] == ' ' || src[p] == '\n' || src[p] == '\r' || src[p] == '\t') fuel MAX_SRC {
        p = p + 1;
    }
    return 0;
}

// The next decimal number's magnitude; neg says whether a '-' led it.
fn num() -> u64 {
    skip_ws();
    neg = 0;
    if p < len && src[p] == '-' {
        neg = 1;
        p = p + 1;
    }
    if p >= len || src[p] < '0' || src[p] > '9' {
        exit(21);
    }
    let v = 0;
    while p < len && src[p] >= '0' && src[p] <= '9' fuel 32 {
        v = v * 10 + (src[p] - '0');
        p = p + 1;
    }
    return v;
}

// The next number as an i32 in two's complement.
fn num32() -> u64 {
    let m = num();
    if neg == 1 {
        return asm_neg32(m);
    }
    return m;
}

fn hex(d: u64) -> u64 {
    if d < 10 {
        put('0' + d);
    } else {
        put('a' + d - 10);
    }
    return 0;
}

fn main() -> u64 {
    read_all();
    asm_reset();
    while 1 fuel MAX_SRC {
        skip_ws();
        if p >= len {
            break;
        }
        let f = num();
        if f == 0 {
            let d = num();
            let b = num();
            asm_load(d, b, num32());
        } else if f == 1 {
            let b = num();
            let d = num32();
            asm_store(b, d, num());
        } else if f == 2 {
            let o = num();
            let d = num();
            asm_alu(o, d, num());
        } else if f == 3 {
            let d = num();
            asm_mov_imm(d, num());
        } else if f == 4 {
            asm_label();
        } else if f == 5 {
            asm_bind(num());
        } else if f == 6 {
            let c = num();
            asm_jcc(c, num());
        } else if f == 7 {
            asm_jmp(num());
        } else if f == 8 {
            asm_push_rbp();
        } else if f == 9 {
            asm_mov_rbp_rsp();
        } else if f == 10 {
            asm_sub_rsp();
        } else if f == 11 {
            let q = num();
            asm_patch_i32(q, num32());
        } else if f == 12 {
            asm_xor_eax_eax();
        } else if f == 13 {
            asm_leave_ret();
        } else if f == 14 {
            asm_ud2();
        } else if f == 15 {
            asm_align(num());
        } else {
            exit(20);
        }
    }
    asm_finish();
    let i = 0;
    while i < asm_len fuel ASM_CAP {
        hex(asm_code[i] >> 4);
        hex(asm_code[i] & 15);
        i = i + 1;
    }
    put('\n');
    flush();
    return 0;
}

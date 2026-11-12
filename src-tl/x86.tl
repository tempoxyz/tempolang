// x86-64 encoder in tl0: a port of Asm in src/x86.rs, byte for byte
// (tests/selfhost_x86.rs encodes random instruction sequences both ways).
// The encoder is global state, as tl0 has no heap: the code buffer
// asm_code[0..asm_len], the label table and the fixup list. Labels are
// numbers from asm_label(); jumps to a label are rel32 fixups resolved by
// asm_finish().
//
// Registers are their x86 numbers (RAX = 0 .. R15 = 15), masked exactly as
// src/x86.rs masks them. A displacement or 32-bit immediate is a value in
// 0..2^32 holding the i32 in two's complement (tl0 values are u64 and its
// subtraction traps below zero): -200 is asm_neg32(200). asm_off32 adds a
// non-negative offset to one, wrapping like i32 addition.
//
// Where src/x86.rs panics (a label bound twice, an rsp/r12 base, an unbound
// label at finish, a patch past the end), this file exits with a code
// 10..19 instead; both refuse the same inputs.

const RAX = 0;
const RCX = 1;
const RDX = 2;
const RSP = 4;
const RBP = 5;
const RSI = 6;
const RDI = 7;
const R8 = 8;
const R9 = 9;
const R10 = 10;
const R11 = 11;

// Condition codes for jcc.
const CC_B = 2;
const CC_AE = 3;
const CC_E = 4;
const CC_NE = 5;

// ALU opcodes, r/m64 <- r/m64 op r64.
const ALU_ADD = 0x01;
const ALU_ADC = 0x11;
const ALU_SUB = 0x29;
const ALU_SBB = 0x19;
const ALU_XOR = 0x31;
const ALU_OR = 0x09;

const ASM_CAP = 4194304;
const ASM_MAX_LABELS = 262144;
const ASM_MAX_FIXUPS = 1048576;
const ASM_M32 = 4294967295;
const ASM_2_32 = 4294967296;

var asm_code: [u8; ASM_CAP];
var asm_len: u64;
// A label's bound position plus one; 0 while unbound.
var asm_label_pos: [u64; ASM_MAX_LABELS];
var asm_n_labels: u64;
var asm_fix_at: [u64; ASM_MAX_FIXUPS];
var asm_fix_label: [u64; ASM_MAX_FIXUPS];
var asm_n_fixups: u64;

fn asm_reset() -> u64 {
    asm_len = 0;
    asm_n_labels = 0;
    asm_n_fixups = 0;
    return 0;
}

// -m as an i32 in two's complement, for 0 <= m <= 2^31.
fn asm_neg32(m: u64) -> u64 {
    return (ASM_2_32 - m) & ASM_M32;
}

// The i32 d plus the offset k, wrapped to 32 bits.
fn asm_off32(d: u64, k: u64) -> u64 {
    return (d + k) & ASM_M32;
}

fn asm_byte(b: u64) -> u64 {
    if asm_len == ASM_CAP {
        exit(13);
    }
    asm_code[asm_len] = b;
    asm_len = asm_len + 1;
    return 0;
}

// The low 32 bits of v at pos, little-endian.
fn asm_set32(pos: u64, v: u64) -> u64 {
    asm_code[pos] = v & 255;
    asm_code[pos + 1] = (v >> 8) & 255;
    asm_code[pos + 2] = (v >> 16) & 255;
    asm_code[pos + 3] = (v >> 24) & 255;
    return 0;
}

fn asm_u32(v: u64) -> u64 {
    asm_byte(v & 255);
    asm_byte((v >> 8) & 255);
    asm_byte((v >> 16) & 255);
    asm_byte((v >> 24) & 255);
    return 0;
}

fn asm_u64(v: u64) -> u64 {
    asm_u32(v & ASM_M32);
    asm_u32(v >> 32);
    return 0;
}

fn asm_label() -> u64 {
    if asm_n_labels == ASM_MAX_LABELS {
        exit(14);
    }
    asm_label_pos[asm_n_labels] = 0;
    asm_n_labels = asm_n_labels + 1;
    return asm_n_labels - 1;
}

fn asm_bind(l: u64) -> u64 {
    if l >= asm_n_labels {
        exit(19);
    }
    if asm_label_pos[l] != 0 {
        exit(10);
    }
    asm_label_pos[l] = asm_len + 1;
    return 0;
}

// REX prefix, omitted when it would be a bare 0x40.
fn asm_rex(w: u64, reg: u64, base: u64) -> u64 {
    let v = 0x40 | (w << 3) | (((reg >> 3) & 1) << 2) | ((base >> 3) & 1);
    if v != 0x40 {
        asm_byte(v);
    }
    return 0;
}

// ModRM for [base + disp], without SIB (base is never rsp or r12).
fn asm_mem(reg: u64, base: u64, disp: u64) -> u64 {
    if (base & 7) == RSP {
        exit(11);
    }
    if disp > ASM_M32 {
        exit(17);
    }
    let r = (reg & 7) << 3;
    let b = base & 7;
    if disp == 0 && b != RBP {
        asm_byte(r | b);
    } else if disp <= 127 || disp >= 0xffffff80 {
        asm_byte(0x40 | r | b);
        asm_byte(disp & 255);
    } else {
        asm_byte(0x80 | r | b);
        asm_u32(disp);
    }
    return 0;
}

// mov dst, [base + disp]
fn asm_load(dst: u64, base: u64, disp: u64) -> u64 {
    asm_rex(1, dst, base);
    asm_byte(0x8b);
    asm_mem(dst, base, disp);
    return 0;
}

// mov [base + disp], src
fn asm_store(base: u64, disp: u64, src_reg: u64) -> u64 {
    asm_rex(1, src_reg, base);
    asm_byte(0x89);
    asm_mem(src_reg, base, disp);
    return 0;
}

// op dst, src (64-bit register to register).
fn asm_alu(opcode: u64, dst: u64, src_reg: u64) -> u64 {
    asm_rex(1, src_reg, dst);
    asm_byte(opcode);
    asm_byte(0xc0 | ((src_reg & 7) << 3) | (dst & 7));
    return 0;
}

// mov dst, imm: mov r32, imm32 (zero-extends) when it fits, else movabs.
fn asm_mov_imm(dst: u64, v: u64) -> u64 {
    if v <= ASM_M32 {
        asm_rex(0, 0, dst);
        asm_byte(0xb8 + (dst & 7));
        asm_u32(v);
    } else {
        asm_rex(1, 0, dst);
        asm_byte(0xb8 + (dst & 7));
        asm_u64(v);
    }
    return 0;
}

fn asm_rel32(l: u64) -> u64 {
    if l >= asm_n_labels {
        exit(19);
    }
    if asm_n_fixups == ASM_MAX_FIXUPS {
        exit(14);
    }
    asm_fix_at[asm_n_fixups] = asm_len;
    asm_fix_label[asm_n_fixups] = l;
    asm_n_fixups = asm_n_fixups + 1;
    asm_u32(0);
    return 0;
}

fn asm_jcc(cc: u64, l: u64) -> u64 {
    asm_byte(0x0f);
    asm_byte(0x80 | cc);
    asm_rel32(l);
    return 0;
}

fn asm_jmp(l: u64) -> u64 {
    asm_byte(0xe9);
    asm_rel32(l);
    return 0;
}

fn asm_push_rbp() -> u64 {
    asm_byte(0x55);
    return 0;
}

fn asm_mov_rbp_rsp() -> u64 {
    asm_byte(0x48);
    asm_byte(0x89);
    asm_byte(0xe5);
    return 0;
}

// sub rsp, imm32; returns the immediate's position for asm_patch_i32.
fn asm_sub_rsp() -> u64 {
    asm_byte(0x48);
    asm_byte(0x81);
    asm_byte(0xec);
    let pos = asm_len;
    asm_u32(0);
    return pos;
}

fn asm_patch_i32(pos: u64, v: u64) -> u64 {
    if pos + 4 > asm_len {
        exit(18);
    }
    asm_set32(pos, v);
    return 0;
}

fn asm_xor_eax_eax() -> u64 {
    asm_byte(0x31);
    asm_byte(0xc0);
    return 0;
}

fn asm_leave_ret() -> u64 {
    asm_byte(0xc9);
    asm_byte(0xc3);
    return 0;
}

fn asm_ud2() -> u64 {
    asm_byte(0x0f);
    asm_byte(0x0b);
    return 0;
}

// Pad with int3 to a multiple of n (n >= 1).
fn asm_align(n: u64) -> u64 {
    while asm_len % n != 0 fuel ASM_CAP {
        asm_byte(0xcc);
    }
    return 0;
}

// Resolve every jump: rel32 = target - (fixup + 4), within 2 GiB.
fn asm_finish() -> u64 {
    let i = 0;
    while i < asm_n_fixups fuel ASM_MAX_FIXUPS {
        let pos = asm_fix_at[i];
        let t = asm_label_pos[asm_fix_label[i]];
        if t == 0 {
            exit(12);
        }
        t = t - 1;
        let next = pos + 4;
        let rel = 0;
        if t >= next {
            rel = t - next;
            if rel > 2147483647 {
                exit(15);
            }
        } else {
            if next - t > 2147483648 {
                exit(15);
            }
            rel = asm_neg32(next - t);
        }
        asm_set32(pos, rel);
        i = i + 1;
    }
    return 0;
}

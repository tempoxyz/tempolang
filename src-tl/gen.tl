// The tl-ledger x86-64 code generator in tl0: a port of Gen and compile in
// src/x86.rs over the flat AST of parse.tl, emitting through x86.tl's
// encoder. Built from rt.tl u256.tl lex.tl parse.tl x86.tl gen.tl and a
// driver (drivers/gen.tl prints what tlc gen prints; tests/selfhost_gen.rs
// diffs the two byte for byte).
//
// The code model is src/x86.rs's: one SysV function per operation,
// rdi = cell pointers (one per slot, in order of first use), rsi = the
// arguments (32 bytes each), rax = 0 or the 1-based index of the failing
// require's error. Locals and temporaries are 32-byte frame cells below rbp.
//
// An operand is one u64: its kind times 2^32 plus its value. Kinds: 0 a
// frame cell (the value is the rbp displacement, an i32 in two's
// complement), 1 an argument (its index), 2 a cell (its slot index), 3 an
// immediate (the expression id, whose limbs are in the u256 pool).
//
// A slot is one u64 too: a scalar is its state index; a map entry is
// 2^32 + state * 2^20 + k0 * 2^10 + k1, the keys parse.tl's KeyRef codes
// (a param index, NO_KEY, KEY_CONST + c or KEY_CELL + state * 8 + param),
// each below 1024.

const G_MAX_SLOTS = 64;
// Slots collected per op before the 64-cell limit is checked.
const G_SLOT_CAP = 1024;
const G_ALL_SLOTS = 262144;
const G_2_32 = 4294967296;
const G_MAP = 4294967296;

const G_FRAME = 0;
const G_ARG = 1;
const G_CELL = 2;
const G_IMM = 3;

// Result limbs, low to high: rax, rcx, r10, r11.
const G_LPTR = 9;
const G_RPTR = 2;
const G_SCR = 8;

// Every require's error name in order of first appearance (Program::errors),
// as source ranges, and each require statement's 1-based error index.
var g_err_s: [u64; MAX_STMTS];
var g_err_e: [u64; MAX_STMTS];
var g_n_errs: u64;
var g_req_k: [u64; MAX_STMTS];

// The current op's slots.
var g_slot: [u64; G_SLOT_CAP];
var g_n_slots: u64;

// Every compiled op's offset, length and slots.
var g_op_off: [u64; MAX_OPS];
var g_op_len: [u64; MAX_OPS];
var g_op_s0: [u64; MAX_OPS];
var g_op_ns: [u64; MAX_OPS];
var g_all_slot: [u64; G_ALL_SLOTS];
var g_n_all: u64;

var g_n_locals: u64;
var g_temps: u64;
var g_max_temps: u64;
var g_trap: u64;
var g_rev_label: [u64; MAX_STMTS];
var g_rev_k: [u64; MAX_STMTS];
var g_n_revs: u64;

// Why compile failed: 1 a require after a write (g_fail_stmt), 2 more than
// 64 cells; g_fail_op is the op.
var g_fail: u64;
var g_fail_op: u64;
var g_fail_stmt: u64;

fn g_res(i: u64) -> u64 {
    if i == 0 {
        return RAX;
    }
    if i == 1 {
        return RCX;
    }
    if i == 2 {
        return R10;
    }
    return R11;
}

// --- Program::errors ---

fn g_errors(st: u64) -> u64 {
    while st != NIL fuel MAX_STMTS {
        if sk[st] == 0 {
            let k = 0;
            while k < g_n_errs && !src_eq(g_err_s[k], g_err_e[k], s_c[st], s_d[st]) fuel MAX_STMTS {
                k = k + 1;
            }
            if k == g_n_errs {
                g_err_s[k] = s_c[st];
                g_err_e[k] = s_d[st];
                g_n_errs = g_n_errs + 1;
            }
            g_req_k[st] = k + 1;
        } else if sk[st] == 3 {
            g_errors(s_c[st]);
            g_errors(s_d[st]);
        }
        st = s_next[st];
    }
    return 0;
}

// --- collect_slots ---

fn g_add_slot(sl: u64) -> u64 {
    let i = 0;
    while i < g_n_slots fuel G_SLOT_CAP {
        if g_slot[i] == sl {
            return 0;
        }
        i = i + 1;
    }
    if g_n_slots == G_SLOT_CAP {
        exit(30);
    }
    g_slot[g_n_slots] = sl;
    g_n_slots = g_n_slots + 1;
    return 0;
}

fn g_map_slot(st: u64, k0: u64, k1: u64) -> u64 {
    return G_MAP + (st << 20) + (k0 << 10) + k1;
}

// A slot's state and keys (a scalar's keys are NO_KEY).
fn g_sl_st(sl: u64) -> u64 {
    if sl < G_MAP {
        return sl;
    }
    return (sl - G_MAP) >> 20;
}

fn g_sl_k0(sl: u64) -> u64 {
    if sl < G_MAP {
        return NO_KEY;
    }
    return ((sl - G_MAP) >> 10) & 1023;
}

fn g_sl_k1(sl: u64) -> u64 {
    if sl < G_MAP {
        return NO_KEY;
    }
    return (sl - G_MAP) & 1023;
}

// A key as Program::key_text renders it: a param or const by name, a cell
// as state[param].
fn g_put_key(op: u64, k: u64) -> u64 {
    if k >= KEY_CELL {
        let c = k - KEY_CELL;
        put_src(st_s[c / 8], st_e[c / 8]);
        put('[');
        put_src(pa_s[op_p0[op] + (c & 7)], pa_e[op_p0[op] + (c & 7)]);
        put(']');
    } else if k >= KEY_CONST {
        put_src(cn_s[k - KEY_CONST], cn_e[k - KEY_CONST]);
    } else if k != NO_KEY {
        put_src(pa_s[op_p0[op] + k], pa_e[op_p0[op] + k]);
    }
    return 0;
}

// A slot as tlc gen's listing prints it: the state's name, or
// Program::map_text of the map access.
fn g_put_slot(op: u64, sl: u64) -> u64 {
    let st = g_sl_st(sl);
    put_src(st_s[st], st_e[st]);
    if sl < G_MAP {
        return 0;
    }
    put('[');
    g_put_key(op, g_sl_k0(sl));
    put(']');
    if g_sl_k1(sl) != NO_KEY {
        put('[');
        g_put_key(op, g_sl_k1(sl));
        put(']');
    }
    return 0;
}

fn g_collect_expr(id: u64) -> u64 {
    let k = ek[id];
    if k == 3 {
        g_add_slot(e_a[id]);
    } else if k == 4 {
        g_add_slot(g_map_slot(e_a[id], e_b[id], e_c[id]));
    } else if k == 5 || k == 6 {
        g_collect_expr(e_a[id]);
        g_collect_expr(e_b[id]);
    }
    return 0;
}

fn g_collect_cond(a0: u64, n: u64) -> u64 {
    let k = a0;
    while k < a0 + n fuel MAX_ATOMS {
        if ak[k] == 0 {
            g_collect_expr(a_y[k]);
            g_collect_expr(a_z[k]);
        }
        k = k + 1;
    }
    return 0;
}

// The slot an assignment writes.
fn g_target(st: u64) -> u64 {
    if s_a[st] == 0 {
        return s_b[st];
    }
    return g_map_slot(s_b[st], s_c[st], s_d[st]);
}

fn g_collect(st: u64) -> u64 {
    while st != NIL fuel MAX_STMTS {
        let k = sk[st];
        if k == 0 {
            g_collect_cond(s_a[st], s_b[st]);
        } else if k == 1 {
            g_collect_expr(s_b[st]);
        } else if k == 2 {
            g_collect_expr(s_f[st]);
            g_add_slot(g_target(st));
        } else {
            g_collect_cond(s_a[st], s_b[st]);
            g_collect(s_c[st]);
            g_collect(s_d[st]);
        }
        st = s_next[st];
    }
    return 0;
}

// --- check_effects: no require may follow a write on any path ---

// Whether the block may write, or 2 when a require follows a write.
fn g_effects(st: u64, written: u64) -> u64 {
    while st != NIL fuel MAX_STMTS {
        let k = sk[st];
        if k == 0 && written {
            g_fail = 1;
            g_fail_stmt = st;
            return 2;
        }
        if k == 2 {
            written = 1;
        } else if k == 3 {
            let t = g_effects(s_c[st], written);
            if t == 2 {
                return 2;
            }
            let e2 = g_effects(s_d[st], written);
            if e2 == 2 {
                return 2;
            }
            written = t || e2;
        }
        st = s_next[st];
    }
    return written;
}

// --- Gen ---

fn g_slot_of(sl: u64) -> u64 {
    let i = 0;
    while i < g_n_slots fuel G_SLOT_CAP {
        if g_slot[i] == sl {
            return i;
        }
        i = i + 1;
    }
    exit(31);
    return 0;
}

fn g_opnd(kind: u64, v: u64) -> u64 {
    return kind * G_2_32 + v;
}

fn g_local(l: u64) -> u64 {
    return g_opnd(G_FRAME, asm_neg32(32 * (l + 1)));
}

fn g_temp() -> u64 {
    let t = g_temps;
    g_temps = g_temps + 1;
    if g_temps > g_max_temps {
        g_max_temps = g_temps;
    }
    return g_opnd(G_FRAME, asm_neg32(32 * (g_n_locals + t + 1)));
}

// Load a cell operand's pointer into ptr.
fn g_prep(o: u64, ptr: u64) -> u64 {
    if o / G_2_32 == G_CELL {
        asm_load(ptr, RDI, 8 * (o & ASM_M32));
    }
    return 0;
}

fn g_limb(reg: u64, o: u64, i: u64, ptr: u64) -> u64 {
    let kind = o / G_2_32;
    let v = o & ASM_M32;
    if kind == G_FRAME {
        asm_load(reg, RBP, asm_off32(v, 8 * i));
    } else if kind == G_ARG {
        asm_load(reg, RSI, 32 * v + 8 * i);
    } else if kind == G_CELL {
        asm_load(reg, ptr, 8 * i);
    } else {
        asm_mov_imm(reg, limb[v * 4 + i]);
    }
    return 0;
}

fn g_load_res(o: u64) -> u64 {
    g_prep(o, G_LPTR);
    let i = 0;
    while i < 4 fuel 4 {
        g_limb(g_res(i), o, i, G_LPTR);
        i = i + 1;
    }
    return 0;
}

fn g_store_res(o: u64) -> u64 {
    g_prep(o, G_LPTR);
    let kind = o / G_2_32;
    let v = o & ASM_M32;
    let i = 0;
    while i < 4 fuel 4 {
        if kind == G_FRAME {
            asm_store(RBP, asm_off32(v, 8 * i), g_res(i));
        } else if kind == G_CELL {
            asm_store(G_LPTR, 8 * i, g_res(i));
        } else {
            exit(32);
        }
        i = i + 1;
    }
    return 0;
}

// RES = l + r (or l - r); traps on carry or borrow.
fn g_arith(add: u64, l: u64, r: u64) -> u64 {
    g_prep(l, G_LPTR);
    g_prep(r, G_RPTR);
    let i = 0;
    while i < 4 fuel 4 {
        g_limb(g_res(i), l, i, G_LPTR);
        g_limb(G_SCR, r, i, G_RPTR);
        let opc = ALU_SBB;
        if add && i == 0 {
            opc = ALU_ADD;
        } else if add {
            opc = ALU_ADC;
        } else if i == 0 {
            opc = ALU_SUB;
        }
        asm_alu(opc, g_res(i), G_SCR);
        i = i + 1;
    }
    asm_jcc(CC_B, g_trap);
    return 0;
}

// Carry set iff a < b.
fn g_sub_chain(a: u64, b: u64) -> u64 {
    g_prep(a, G_LPTR);
    g_prep(b, G_RPTR);
    let i = 0;
    while i < 4 fuel 4 {
        g_limb(RAX, a, i, G_LPTR);
        g_limb(G_SCR, b, i, G_RPTR);
        if i == 0 {
            asm_alu(ALU_SUB, RAX, G_SCR);
        } else {
            asm_alu(ALU_SBB, RAX, G_SCR);
        }
        i = i + 1;
    }
    return 0;
}

// Zero flag set iff a == b.
fn g_eq_chain(a: u64, b: u64) -> u64 {
    g_prep(a, G_LPTR);
    g_prep(b, G_RPTR);
    g_limb(RAX, a, 0, G_LPTR);
    g_limb(G_SCR, b, 0, G_RPTR);
    asm_alu(ALU_XOR, RAX, G_SCR);
    let i = 1;
    while i < 4 fuel 4 {
        g_limb(R10, a, i, G_LPTR);
        g_limb(G_SCR, b, i, G_RPTR);
        asm_alu(ALU_XOR, R10, G_SCR);
        asm_alu(ALU_OR, RAX, R10);
        i = i + 1;
    }
    return 0;
}

fn g_eval(id: u64) -> u64 {
    let k = ek[id];
    if k == 0 {
        return g_opnd(G_IMM, id);
    }
    if k == 1 {
        return g_opnd(G_ARG, e_a[id]);
    }
    if k == 2 {
        return g_local(e_a[id]);
    }
    if k == 3 {
        return g_opnd(G_CELL, g_slot_of(e_a[id]));
    }
    if k == 4 {
        return g_opnd(G_CELL, g_slot_of(g_map_slot(e_a[id], e_b[id], e_c[id])));
    }
    let l = g_eval(e_a[id]);
    let r = g_eval(e_b[id]);
    g_arith(k == 5, l, r);
    let t = g_temp();
    g_store_res(t);
    return t;
}

// Fall through when every atom holds, else jump to f.
fn g_cond(a0: u64, n: u64, f: u64) -> u64 {
    let k = a0;
    while k < a0 + n fuel MAX_ATOMS {
        if ak[k] == 1 {
            g_eq_chain(g_opnd(G_ARG, a_y[k]), g_opnd(G_ARG, a_z[k]));
            if a_x[k] {
                asm_jcc(CC_NE, f);
            } else {
                asm_jcc(CC_E, f);
            }
        } else {
            let l = g_eval(a_y[k]);
            let r = g_eval(a_z[k]);
            let c = a_x[k];
            if c == 1 {
                g_sub_chain(l, r);
                asm_jcc(CC_AE, f);
            } else if c == 2 {
                g_sub_chain(l, r);
                asm_jcc(CC_B, f);
            } else if c == 3 {
                g_sub_chain(r, l);
                asm_jcc(CC_AE, f);
            } else if c == 0 {
                g_sub_chain(r, l);
                asm_jcc(CC_B, f);
            } else if c == 4 {
                g_eq_chain(l, r);
                asm_jcc(CC_NE, f);
            } else {
                g_eq_chain(l, r);
                asm_jcc(CC_E, f);
            }
        }
        k = k + 1;
    }
    return 0;
}

fn g_stmts(st: u64) -> u64 {
    while st != NIL fuel MAX_STMTS {
        g_temps = 0;
        let k = sk[st];
        if k == 0 {
            let f = asm_label();
            g_cond(s_a[st], s_b[st], f);
            g_rev_label[g_n_revs] = f;
            g_rev_k[g_n_revs] = g_req_k[st];
            g_n_revs = g_n_revs + 1;
        } else if k == 1 {
            let v = g_eval(s_b[st]);
            g_load_res(v);
            g_store_res(g_local(s_a[st]));
        } else if k == 2 {
            let v = g_eval(s_f[st]);
            let cell = g_opnd(G_CELL, g_slot_of(g_target(st)));
            if s_e[st] == 0 {
                g_load_res(v);
            } else {
                g_arith(s_e[st] == 1, cell, v);
            }
            g_store_res(cell);
        } else {
            let f = asm_label();
            g_cond(s_a[st], s_b[st], f);
            g_stmts(s_c[st]);
            if s_d[st] == NIL {
                asm_bind(f);
            } else {
                let end = asm_label();
                asm_jmp(end);
                asm_bind(f);
                g_stmts(s_d[st]);
                asm_bind(end);
            }
        }
        st = s_next[st];
    }
    return 0;
}

// Compile every op of the parsed program: 0 on success (code in
// asm_code[0..asm_len], ops in g_op_*), else 1 with g_fail set.
fn compile() -> u64 {
    asm_reset();
    g_n_errs = 0;
    g_n_all = 0;
    let o = 0;
    while o < n_ops fuel MAX_OPS {
        g_errors(op_body[o]);
        o = o + 1;
    }
    o = 0;
    while o < n_ops fuel MAX_OPS {
        g_fail_op = o;
        if g_effects(op_body[o], 0) == 2 {
            return 1;
        }
        g_n_slots = 0;
        g_collect(op_body[o]);
        if g_n_slots > G_MAX_SLOTS {
            g_fail = 2;
            return 1;
        }
        asm_align(16);
        let off = asm_len;
        asm_push_rbp();
        asm_mov_rbp_rsp();
        let frame_at = asm_sub_rsp();
        // A let declared in a branch the path skips reads 0, as in the
        // interpreter and the checker: zero every local's slot up front
        // (src/x86.rs compile, since tempolang#1).
        if op_nl[o] > 0 {
            asm_xor_eax_eax();
            let l = 0;
            while l < op_nl[o] fuel MAX_LOCALS {
                let limb = 0;
                while limb < 4 fuel 4 {
                    asm_store(RBP, asm_neg32(32 * (l + 1) - 8 * limb), RAX);
                    limb = limb + 1;
                }
                l = l + 1;
            }
        }
        let epilogue = asm_label();
        g_trap = asm_label();
        g_n_locals = op_nl[o];
        g_temps = 0;
        g_max_temps = 0;
        g_n_revs = 0;
        g_stmts(op_body[o]);
        asm_xor_eax_eax();
        asm_bind(epilogue);
        asm_leave_ret();
        let i = 0;
        while i < g_n_revs fuel MAX_STMTS {
            asm_bind(g_rev_label[i]);
            asm_mov_imm(RAX, g_rev_k[i]);
            asm_jmp(epilogue);
            i = i + 1;
        }
        asm_bind(g_trap);
        asm_ud2();
        asm_patch_i32(frame_at, 32 * (g_n_locals + g_max_temps));
        g_op_off[o] = off;
        g_op_len[o] = asm_len - off;
        g_op_s0[o] = g_n_all;
        g_op_ns[o] = g_n_slots;
        i = 0;
        while i < g_n_slots fuel G_MAX_SLOTS {
            g_all_slot[g_n_all] = g_slot[i];
            g_n_all = g_n_all + 1;
            i = i + 1;
        }
        o = o + 1;
    }
    asm_finish();
    return 0;
}

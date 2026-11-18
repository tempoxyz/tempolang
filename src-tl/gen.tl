// The tl-ledger x86-64 code generator in tl0: a port of Gen and compile in
// src/x86.rs over the flat AST of parse.tl, emitting through x86.tl's
// encoder. Built from rt.tl u256.tl lex.tl parse.tl x86.tl gen.tl and a
// driver (drivers/gen.tl prints what tlc gen prints; tests/selfhost_gen.rs
// diffs the two byte for byte).
//
// The code model is src/x86.rs's: one SysV function per operation,
// rdi = cell pointers (one per slot, in order of first use), rsi = the
// arguments (32 bytes each), rax = 0 or the 1-based index of the failing
// require's error. Locals and temporaries are 32-byte frame cells below rbp;
// an op with neither has no frame (no push rbp / leave).
//
// Code quality (no longer byte-identical to src/x86.rs, so
// tests/selfhost_gen.rs's golden diff no longer holds; correctness rests on
// the DST and src-tl/tv.tl): ALU forms take memory sources (op r64, [m]);
// cell pointers stay in r9/rdx until a label; a sum or difference stays in
// the result registers (operand kind G_RES) instead of a frame temporary;
// and an assignment cell -= v right after a require that checked v <= cell
// reuses the require's difference, skipping the second chain and its trap.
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
@capacity(MAX_STMTS, fatal) var g_n_errs: u64;
var g_req_k: [u64; MAX_STMTS];

// The current op's slots.
var g_slot: [u64; G_SLOT_CAP];
// G_UWORDS: guard bounds as named consts (check0 reads a const, not an expression, in a condition).
const G_UWORDS = U_LIMBS / 4;

@capacity(G_SLOT_CAP, fatal) var g_n_slots: u64;

// Every compiled op's offset, length and slots.
var g_op_off: [u64; MAX_OPS];
var g_op_len: [u64; MAX_OPS];
var g_op_s0: [u64; MAX_OPS];
var g_op_ns: [u64; MAX_OPS];
var g_all_slot: [u64; G_ALL_SLOTS];
// Batched entries: set g_batch before compile to also emit, after every op,
// one batch entry per op at g_op_boff (see g_batch_op).
var g_batch: u64;
var g_op_boff: [u64; MAX_OPS];
@capacity(G_ALL_SLOTS, fatal) var g_n_all: u64;

var g_n_locals: u64;
var g_temps: u64;
var g_max_temps: u64;
var g_trap: u64;
var g_rev_label: [u64; MAX_STMTS];
var g_rev_k: [u64; MAX_STMTS];
@capacity(MAX_STMTS, fatal) var g_n_revs: u64;

// Why compile failed: 1 a require after a write (g_fail_stmt), 2 more than
// 64 cells; g_fail_op is the op.
var g_fail: u64;
// The oracle's native side (oracle/native.tl) sets g_skip_ok: an op gen.tl
// leaves to gen0 (a for loop, a rollback op) is then skipped, g_op_skip[o]
// = 1 and no code, instead of refusing the program.
var g_skip_ok: u64;
var g_op_skip: [u64; MAX_OPS];
var g_fail_op: u64;
var g_fail_stmt: u64;

@total fn g_res(i: u64) -> u64 {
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
    return g_errors_d(ASM_MAX_DEPTH, st);
}

// g_errors with a depth budget dep, which the call-depth trap (ASM_MAX_DEPTH frames) bounds anyway.
@rec(ASM_MAX_DEPTH) fn g_errors_d(dep: u64, st: u64) -> u64 {
    if dep == 0 {
        rt_fatal(2);
    }
    let fk104 = 0;
    while fk104 < MAX_STMTS && st < MAX_STMTS fuel MAX_STMTS {
        if sk[st] == 0 {
            let k = 0;
            while k < g_n_errs && !src_eq(g_err_s[k], g_err_e[k], s_c[st], s_d[st]) fuel MAX_STMTS {
                k = k + 1;
            }
            if k == g_n_errs {
                if g_n_errs == MAX_STMTS {
                    rt_fatal(30);
                }
                g_err_s[g_n_errs] = s_c[st];
                g_err_e[g_n_errs] = s_d[st];
                g_n_errs = g_n_errs + 1;
            }
            g_req_k[st] = k + 1;
        } else if sk[st] == 3 {
            g_errors_d(dep - 1, s_c[st]);
            g_errors_d(dep - 1, s_d[st]);
        } else if sk[st] == 4 {
            // a for loop's body (lang3; gen0 compiles it)
            g_errors_d(dep - 1, s_c[st]);
        }
        st = s_next[st];
        fk104 = fk104 + 1;
    }
    if fk104 >= MAX_STMTS {
        if st < MAX_STMTS {
            fail(K_LIMIT, 0);
        }
    }
    return 0;
}

// --- collect_slots ---

@total fn g_add_slot(sl: u64) -> u64 {
    let i = 0;
    while i < g_n_slots fuel G_SLOT_CAP {
        if g_slot[i] == sl {
            return 0;
        }
        i = i + 1;
    }
    if g_n_slots == G_SLOT_CAP {
        rt_fatal(30);
    }
    g_slot[g_n_slots] = sl;
    g_n_slots = g_n_slots + 1;
    return 0;
}

@total fn g_map_slot(st: u64, k0: u64, k1: u64) -> u64 {
    if st >= 1048576 || k0 >= 1073741824 || k1 >= 1073741824 {
        fail(K_LIMIT, 0);
    }
    return G_MAP + (st << 20) + (k0 << 10) + k1;
}

// A slot's state and keys (a scalar's keys are NO_KEY).
@total fn g_sl_st(sl: u64) -> u64 {
    if sl < G_MAP {
        return sl;
    }
    return (sl - G_MAP) >> 20;
}

@total fn g_sl_k0(sl: u64) -> u64 {
    if sl < G_MAP {
        return NO_KEY;
    }
    return ((sl - G_MAP) >> 10) & 1023;
}

@total fn g_sl_k1(sl: u64) -> u64 {
    if sl < G_MAP {
        return NO_KEY;
    }
    return (sl - G_MAP) & 1023;
}

// A key as Program::key_text renders it: a param or const by name, a cell
// as state[param].
fn g_put_key(op: u64, k: u64) -> u64 {
    return put_keyref(op, k);
}

// A slot as tlc gen's listing prints it: the state's name, or
// Program::map_text of the map access.
fn g_put_slot(op: u64, sl: u64) -> u64 {
    let st = g_sl_st(sl);
    if st >= MAX_STATES {
        fail(K_LIMIT, 0);
    }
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
    return g_collect_expr_d(ASM_MAX_DEPTH, id);
}

// g_collect_expr with a depth budget dep, which the call-depth trap (ASM_MAX_DEPTH frames) bounds anyway.
@rec(ASM_MAX_DEPTH) fn g_collect_expr_d(dep: u64, id: u64) -> u64 {
    if dep == 0 {
        rt_fatal(2);
    }
    if id >= MAX_EXPRS {
        fail(K_LIMIT, 0);
    }
    let k = ek[id];
    if k == 3 {
        g_add_slot(e_a[id]);
    } else if k == 4 {
        if id >= MAX_EXPRS {
            fail(K_LIMIT, 0);
        }
        g_add_slot(g_map_slot(e_a[id], e_b[id], e_c[id]));
    } else if k == 5 || k == 6 || k == 11 || k == 12 {
        if id >= MAX_EXPRS {
            fail(K_LIMIT, 0);
        }
        g_collect_expr_d(dep - 1, e_a[id]);
        g_collect_expr_d(dep - 1, e_b[id]);
    } else if k == 9 || k == 10 {
        if id >= MAX_EXPRS {
            fail(K_LIMIT, 0);
        }
        g_collect_expr_d(dep - 1, e_a[id]);
    }
    return 0;
}

fn g_collect_cond(a0: u64, n: u64) -> u64 {
    let k = a0;
    let ke = MAX_ATOMS;
    if a0 <= MAX_ATOMS && n <= MAX_ATOMS {
        ke = a0 + n;
    }
    while k < ke && k < MAX_ATOMS fuel MAX_ATOMS {
        if ak[k] == 0 {
            g_collect_expr(a_y[k]);
            g_collect_expr(a_z[k]);
        }
        k = k + 1;
    }
    return 0;
}

// The slot an assignment writes.
@total fn g_target(st: u64) -> u64 {
    if st >= MAX_STMTS {
        fail(K_LIMIT, 0);
    }
    if s_a[st] == 0 {
        return s_b[st];
    }
    return g_map_slot(s_b[st], s_c[st], s_d[st]);
}

fn g_collect(st: u64) -> u64 {
    return g_collect_d(ASM_MAX_DEPTH, st);
}

// g_collect with a depth budget dep, which the call-depth trap (ASM_MAX_DEPTH frames) bounds anyway.
@rec(ASM_MAX_DEPTH) fn g_collect_d(dep: u64, st: u64) -> u64 {
    if dep == 0 {
        rt_fatal(2);
    }
    let fk254 = 0;
    while fk254 < MAX_STMTS && st < MAX_STMTS fuel MAX_STMTS {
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
            g_collect_d(dep - 1, s_c[st]);
            g_collect_d(dep - 1, s_d[st]);
        }
        st = s_next[st];
        fk254 = fk254 + 1;
    }
    if fk254 >= MAX_STMTS {
        if st < MAX_STMTS {
            fail(K_LIMIT, 0);
        }
    }
    return 0;
}

// --- check_effects: no require may follow a write on any path ---

// Whether the block may write, or 2 when a require follows a write.
fn g_effects(st: u64, written: u64) -> u64 {
    return g_effects_d(ASM_MAX_DEPTH, st, written);
}

// g_effects with a depth budget dep, which the call-depth trap (ASM_MAX_DEPTH frames) bounds anyway.
@rec(ASM_MAX_DEPTH) fn g_effects_d(dep: u64, st: u64, written: u64) -> u64 {
    if dep == 0 {
        rt_fatal(2);
    }
    let fk277 = 0;
    while fk277 < MAX_STMTS && st < MAX_STMTS fuel MAX_STMTS {
        let k = sk[st];
        if k == 0 && written {
            g_fail = 1;
            g_fail_stmt = st;
            return 2;
        }
        if k == 2 {
            written = 1;
        } else if k == 3 {
            let t = g_effects_d(dep - 1, s_c[st], written);
            if t == 2 {
                return 2;
            }
            let e2 = g_effects_d(dep - 1, s_d[st], written);
            if e2 == 2 {
                return 2;
            }
            written = t || e2;
        }
        st = s_next[st];
        fk277 = fk277 + 1;
    }
    if fk277 >= MAX_STMTS {
        if st < MAX_STMTS {
            fail(K_LIMIT, 0);
        }
    }
    return written;
}

// --- Gen ---

@total fn g_slot_of(sl: u64) -> u64 {
    let i = 0;
    while i < g_n_slots fuel G_SLOT_CAP {
        if g_slot[i] == sl {
            return i;
        }
        i = i + 1;
    }
    rt_fatal(31);
    return 0;
}

@total fn g_opnd(kind: u64, v: u64) -> u64 {
    if kind >= 65536 || v >= G_2_32 {
        fail(K_LIMIT, 0);
    }
    return kind * G_2_32 + v;
}

@total fn g_local(l: u64) -> u64 {
    if l >= MAX_ALL_LOCALS {
        fail(K_LIMIT, 0);
    }
    return g_opnd(G_FRAME, asm_neg32(32 * (l + 1)));
}

@total fn g_temp() -> u64 {
    let t = g_temps;
    if t >= 1048576 || g_n_locals >= 1048576 {
        fail(K_LIMIT, 0);
    }
    g_temps = t + 1;
    if g_temps > g_max_temps {
        g_max_temps = g_temps;
    }
    return g_opnd(G_FRAME, asm_neg32(32 * (g_n_locals + t + 1)));
}

// Operand kind 4: the value in the result registers (rax, rcx, r10, r11),
// as g_eval leaves a sum or difference rather than spilling it.
const G_RES_K = 4;
const G_RES = 17179869184;
const G_NOPTR = 99;

// Register state within straight-line code, forgotten at every label:
// which slot's pointer r9 and rdx hold (slot + 1, 0 none) and which was used
// last; whether r8 holds the immediate g_scr_v; and whether the result
// registers hold l - r or l + r (g_rd_op 2 or 1, 0 nothing) of the operands
// g_rd_l, g_rd_r, computed without borrow or carry since the last store.
// Cell pointers never change during an op, so the pointer cache needs no
// invalidation on stores; the value is dropped on any store, since aliased
// keys share a cell.
var g_pc9: u64;
var g_pcd: u64;
var g_pc_last: u64;
var g_scr_ok: u64;
var g_scr_v: u64;
var g_rd_op: u64;
var g_rd_l: u64;
var g_rd_r: u64;
var g_pl: u64;
var g_pr: u64;
// 1 while compiling an op that needs no frame (no locals, no temporaries).
var g_frameless: u64;

@total fn g_forget() -> u64 {
    g_pc9 = 0;
    g_pcd = 0;
    g_scr_ok = 0;
    g_rd_op = 0;
    return 0;
}

@total fn g_bind(l: u64) -> u64 {
    asm_bind(l);
    g_forget();
    return 0;
}

// The register holding cell operand o's pointer (r9 or rdx), loading it if
// needed into a register other than avoid.
@total fn g_ptr(o: u64, avoid: u64) -> u64 {
    let s = (o & ASM_M32) + 1;
    if g_pc9 == s {
        g_pc_last = R9;
        return R9;
    }
    if g_pcd == s {
        g_pc_last = RDX;
        return RDX;
    }
    let r = R9;
    if avoid == R9 {
        r = RDX;
    } else if avoid == RDX {
        r = R9;
    } else if g_pc9 == 0 {
        r = R9;
    } else if g_pcd == 0 {
        r = RDX;
    } else if g_pc_last == R9 {
        r = RDX;
    }
    asm_load(r, RDI, 8 * (s - 1));
    if r == R9 {
        g_pc9 = s;
    } else {
        g_pcd = s;
    }
    g_pc_last = r;
    return r;
}

// Cell operand o's pointer in r9, for the mul and div chains that use rdx:
// moved there when rdx already holds it, since g_ptr's avoid only steers a
// load.
@total fn g_ptr9(o: u64) -> u64 {
    let p = g_ptr(o, RDX);
    if p == RDX {
        asm_mov_rr(R9, RDX);
        g_pc9 = g_pcd;
        g_pc_last = R9;
        return R9;
    }
    return p;
}

// Pointers for both operands of a binary form into g_pl and g_pr.
@total fn g_prep2(l: u64, r: u64) -> u64 {
    g_pl = G_NOPTR;
    g_pr = G_NOPTR;
    if l / G_2_32 == G_CELL {
        g_pl = g_ptr(l, G_NOPTR);
    }
    if r / G_2_32 == G_CELL {
        g_pr = g_ptr(r, g_pl);
    }
    return 0;
}

@total fn g_mbase(o: u64, ptr: u64) -> u64 {
    let kind = o / G_2_32;
    if kind == G_FRAME {
        return RBP;
    }
    if kind == G_ARG {
        return RSI;
    }
    return ptr;
}

@total fn g_mdisp(o: u64, i: u64) -> u64 {
    if i >= 268435456 {
        fail(K_LIMIT, 0);
    }
    let kind = o / G_2_32;
    let v = o & ASM_M32;
    if kind == G_FRAME {
        return asm_off32(v, 8 * i);
    }
    if kind == G_ARG {
        return 32 * v + 8 * i;
    }
    return 8 * i;
}

// r8 = v, unless it holds v already.
@total fn g_scr(v: u64) -> u64 {
    if g_scr_ok == 0 || g_scr_v != v {
        asm_mov_imm(G_SCR, v);
        g_scr_ok = 1;
        g_scr_v = v;
    }
    return 0;
}

@total fn g_limb(reg: u64, o: u64, i: u64, ptr: u64) -> u64 {
    if o / G_2_32 == G_IMM {
        let s = o & ASM_M32;
        if s >= G_UWORDS || i >= 4 {
            fail(K_LIMIT, 0);
        }
        let v = limb[s * 4 + i];
        if reg == G_SCR {
            g_scr(v);
        } else {
            asm_mov_imm(reg, v);
        }
    } else {
        if reg == G_SCR {
            g_scr_ok = 0;
        }
        asm_load(reg, g_mbase(o, ptr), g_mdisp(o, i));
    }
    return 0;
}

// dst = dst op limb i of o: the memory-source form, or through r8 for an
// immediate.
@total fn g_opr(opc: u64, dst: u64, o: u64, i: u64, ptr: u64) -> u64 {
    if o / G_2_32 == G_IMM {
        let s = o & ASM_M32;
        if s >= G_UWORDS || i >= 4 {
            fail(K_LIMIT, 0);
        }
        g_scr(limb[s * 4 + i]);
        asm_alu(opc, dst, G_SCR);
    } else {
        asm_alu_mem(opc, dst, g_mbase(o, ptr), g_mdisp(o, i));
    }
    return 0;
}

@total fn g_load_res(o: u64) -> u64 {
    if o == G_RES {
        return 0;
    }
    g_rd_op = 0;
    let p = G_NOPTR;
    if o / G_2_32 == G_CELL {
        p = g_ptr(o, G_NOPTR);
    }
    let i = 0;
    while i < 4 fuel 4 {
        g_limb(g_res(i), o, i, p);
        i = i + 1;
    }
    return 0;
}

@total fn g_store_res(o: u64) -> u64 {
    g_rd_op = 0;
    let kind = o / G_2_32;
    let v = o & ASM_M32;
    let p = G_NOPTR;
    if kind == G_CELL {
        p = g_ptr(o, G_NOPTR);
    }
    let i = 0;
    while i < 4 fuel 4 {
        if kind == G_FRAME {
            asm_store(RBP, asm_off32(v, 8 * i), g_res(i));
        } else if kind == G_CELL {
            asm_store(p, 8 * i, g_res(i));
        } else {
            rt_fatal(32);
        }
        i = i + 1;
    }
    return 0;
}

// RES = l + r (add) or l - r, as an add/adc or sub/sbb chain; flags as the
// chain leaves them. Either operand may be G_RES; the operands keep their
// source order (the translation validator matches a + b, not b + a), so a
// G_RES right side goes through r8.
@total fn g_chain(add: u64, l: u64, r: u64) -> u64 {
    g_rd_op = 0;
    g_prep2(l, r);
    let i = 0;
    while i < 4 fuel 4 {
        let opc = ALU_SBB;
        if add && i == 0 {
            opc = ALU_ADD;
        } else if add {
            opc = ALU_ADC;
        } else if i == 0 {
            opc = ALU_SUB;
        }
        if l == G_RES {
            g_opr(opc, g_res(i), r, i, g_pr);
        } else if r == G_RES {
            g_limb(G_SCR, l, i, g_pl);
            asm_alu(opc, G_SCR, g_res(i));
            g_scr_ok = 0;
            asm_mov_rr(g_res(i), G_SCR);
        } else {
            g_limb(g_res(i), l, i, g_pl);
            g_opr(opc, g_res(i), r, i, g_pr);
        }
        i = i + 1;
    }
    return 0;
}

// Remember that RES holds l op r, exact (no carry or borrow on this path).
@total fn g_remember(add: u64, l: u64, r: u64) -> u64 {
    if l != G_RES && r != G_RES {
        if add > 2 {
            fail(K_LIMIT, 0);
        }
        g_rd_op = 2 - add;
        g_rd_l = l;
        g_rd_r = r;
    }
    return 0;
}

// RES = l + r (or l - r); traps on carry or borrow.
@total fn g_arith(add: u64, l: u64, r: u64) -> u64 {
    g_chain(add, l, r);
    asm_jcc(CC_B, g_trap);
    g_remember(add, l, r);
    return 0;
}

// Carry set iff a < b (RES = a - b).
@total fn g_sub_chain(a: u64, b: u64) -> u64 {
    g_chain(0, a, b);
    return 0;
}

// Zero flag set iff a == b.
@total fn g_eq_chain(a: u64, b: u64) -> u64 {
    g_rd_op = 0;
    g_prep2(a, b);
    let i = 0;
    while i < 4 fuel 4 {
        if a == G_RES {
            g_opr(ALU_XOR, g_res(i), b, i, g_pr);
        } else if b == G_RES {
            g_limb(G_SCR, a, i, g_pl);
            asm_alu(ALU_XOR, G_SCR, g_res(i));
            g_scr_ok = 0;
            asm_mov_rr(g_res(i), G_SCR);
        } else {
            g_limb(g_res(i), a, i, g_pl);
            g_opr(ALU_XOR, g_res(i), b, i, g_pr);
        }
        i = i + 1;
    }
    asm_alu(ALU_OR, RAX, RCX);
    asm_alu(ALU_OR, RAX, R10);
    asm_alu(ALU_OR, RAX, R11);
    return 0;
}

@total fn g_compound(id: u64) -> u64 {
    if id >= MAX_EXPRS {
        fail(K_LIMIT, 0);
    }
    let k = ek[id];
    return k == 5 || k == 6 || k == 9 || k == 10 || k == 11 || k == 12;
}

// l, or a frame temp holding it when l is RES (whose registers the mul and
// div chains use).
@total fn g_unres(l: u64) -> u64 {
    if l == G_RES {
        let t = g_temp();
        g_store_res(t);
        return t;
    }
    return l;
}

// The operand of the right side after the left side l: spills l to a
// temporary first when the right side is a sum, difference, product or
// quotient too.
@total fn g_eval2(l: u64, rid: u64) -> u64 {
    if l == G_RES && g_compound(rid) {
        let t = g_temp();
        g_store_res(t);
        return t;
    }
    return l;
}

// A frame temp = l * c for a u64 immediate c: a mul chain from the low
// limb (rdx:rax = limb * c, plus the carry in r10), trapping when a carry
// leaves the top limb. It uses rax, rcx, rdx, r10 and r11, so a RES operand
// is spilled first, a cell's pointer is held in r9, and the result
// registers and rdx's pointer are forgotten.
@total fn g_mul_imm(l: u64, c: u64) -> u64 {
    l = g_unres(l);
    let t = g_temp();
    let v = t & ASM_M32;
    let p = G_NOPTR;
    if l / G_2_32 == G_CELL {
        p = g_ptr9(l);
    }
    asm_alu(ALU_XOR, R10, R10);
    asm_alu(ALU_XOR, R11, R11);
    let i = 0;
    while i < 4 fuel 4 {
        g_limb(RAX, l, i, p);
        asm_mov_imm(RCX, c);
        asm_mul_rcx();
        asm_alu(ALU_ADD, RAX, R10);
        asm_alu(ALU_ADC, RDX, R11);
        asm_store(RBP, asm_off32(v, 8 * i), RAX);
        asm_alu(ALU_MOV, R10, RDX);
        i = i + 1;
    }
    g_pcd = 0;
    g_rd_op = 0;
    asm_alu(ALU_OR, R10, R10);
    asm_jcc(CC_NE, g_trap);
    return t;
}

// A frame temp = floor(l / d) for a u64 immediate d > 0: four chained
// div r64 from the top limb, the remainder carried in rdx. Registers as
// g_mul_imm.
@total fn g_div_imm(l: u64, d: u64) -> u64 {
    l = g_unres(l);
    let t = g_temp();
    let v = t & ASM_M32;
    let p = G_NOPTR;
    if l / G_2_32 == G_CELL {
        p = g_ptr9(l);
    }
    asm_mov_imm(RCX, d);
    asm_xor_edx_edx();
    let k = 0;
    while k < 4 fuel 4 {
        let i = 3 - k;
        k = k + 1;
        g_limb(RAX, l, i, p);
        asm_div_rcx();
        asm_store(RBP, asm_off32(v, 8 * i), RAX);
    }
    g_pcd = 0;
    g_rd_op = 0;
    return t;
}

// lang3: operand o in a frame temp (RES, or a cell, copied since the mul
// and div sequences use the result registers, rdx and r9), else o itself.
@total fn g_spill(o: u64) -> u64 {
    if o == G_RES {
        let t = g_temp();
        g_store_res(t);
        return t;
    }
    if o / G_2_32 != G_CELL {
        return o;
    }
    g_load_res(o);
    let t = g_temp();
    g_store_res(t);
    return t;
}

// Frame temp t's limb i into or out of reg.
@total fn g_tl(reg: u64, t: u64, i: u64) -> u64 {
    if i >= 268435456 {
        fail(K_LIMIT, 0);
    }
    asm_load(reg, RBP, asm_off32(t & ASM_M32, 8 * i));
    return 0;
}

@total fn g_ts(t: u64, i: u64, reg: u64) -> u64 {
    if i >= 268435456 {
        fail(K_LIMIT, 0);
    }
    asm_store(RBP, asm_off32(t & ASM_M32, 8 * i), reg);
    return 0;
}

// lang3 (MulV): a frame temp = l * r, schoolbook over the 16 limb
// products (rdx:rax = a_i * b_j); a product at or past limb 4, a high half
// into limb 4 or a carry out of limb 3 traps.
@total fn g_mulv(l0: u64, r0: u64) -> u64 {
    let l = g_spill(l0);
    let r = g_spill(r0);
    let t = g_temp();
    asm_alu(ALU_XOR, R10, R10);
    let i = 0;
    while i < 4 fuel 4 {
        g_ts(t, i, R10);
        i = i + 1;
    }
    asm_alu(ALU_XOR, R11, R11);
    i = 0;
    while i < 4 fuel 4 {
        let j = 0;
        while j < 4 fuel 4 {
            g_limb(RAX, l, i, G_LPTR);
            g_limb(RCX, r, j, G_RPTR);
            asm_mul_rcx();
            if i + j >= 4 {
                asm_alu(ALU_OR, R11, RAX);
                asm_alu(ALU_OR, R11, RDX);
            } else {
                let k = i + j;
                asm_alu(ALU_XOR, G_SCR, G_SCR);
                g_tl(R10, t, k);
                asm_alu(ALU_ADD, R10, RAX);
                g_ts(t, k, R10);
                if k == 3 {
                    asm_jcc(CC_B, g_trap);
                    asm_alu(ALU_OR, R11, RDX);
                } else {
                    g_tl(R10, t, k + 1);
                    asm_alu(ALU_ADC, R10, RDX);
                    g_ts(t, k + 1, R10);
                    let m = k + 2;
                    while m < 4 fuel 4 {
                        g_tl(R10, t, m);
                        asm_alu(ALU_ADC, R10, G_SCR);
                        g_ts(t, m, R10);
                        m = m + 1;
                    }
                    asm_jcc(CC_B, g_trap);
                }
            }
            j = j + 1;
        }
        i = i + 1;
    }
    asm_alu(ALU_OR, R11, R11);
    asm_jcc(CC_NE, g_trap);
    // It used every scratch register: forget backend3's register state.
    g_forget();
    return t;
}

// lang3 (DivV): a frame temp = floor(l / r), traps when r == 0. Restoring
// division over 256 rounds: (rem, q) shifts left one bit (q starts as l, so
// l's bits enter rem from the top while quotient bits enter q from the
// bottom), and rem - r replaces rem whenever it does not borrow (or rem
// carried out of 256 bits).
@total fn g_divv(l0: u64, r0: u64) -> u64 {
    let l = g_spill(l0);
    let r = g_spill(r0);
    let q = g_temp();
    let rem = g_temp();
    let tr = g_temp();
    // r == 0 traps.
    g_limb(RAX, r, 0, G_LPTR);
    let i = 1;
    while i < 4 fuel 4 {
        g_limb(G_SCR, r, i, G_LPTR);
        asm_alu(ALU_OR, RAX, G_SCR);
        i = i + 1;
    }
    asm_jcc(CC_E, g_trap);
    asm_alu(ALU_XOR, R10, R10);
    i = 0;
    while i < 4 fuel 4 {
        g_limb(RAX, l, i, G_LPTR);
        g_ts(q, i, RAX);
        g_ts(rem, i, R10);
        g_limb(RAX, r, i, G_LPTR);
        g_ts(tr, i, RAX);
        i = i + 1;
    }
    asm_mov_imm(R11, 256);
    let top = asm_label();
    let keep = asm_label();
    let take = asm_label();
    asm_bind(top);
    // (rem, q) <<= 1; the bit out of rem into rdx (0 or 1).
    asm_alu(ALU_XOR, RDX, RDX);
    i = 0;
    while i < 8 fuel 8 {
        if i < 4 {
            g_tl(RAX, q, i);
        } else {
            g_tl(RAX, rem, i - 4);
        }
        if i == 0 {
            asm_alu(ALU_ADD, RAX, RAX);
        } else {
            asm_alu(ALU_ADC, RAX, RAX);
        }
        if i < 4 {
            g_ts(q, i, RAX);
        } else {
            g_ts(rem, i - 4, RAX);
        }
        i = i + 1;
    }
    asm_alu(ALU_ADC, RDX, RDX);
    // rax, rcx, r10, r9 = rem - r; borrow in CF.
    g_tl(RAX, rem, 0);
    g_tl(G_SCR, tr, 0);
    asm_alu(ALU_SUB, RAX, G_SCR);
    g_tl(RCX, rem, 1);
    g_tl(G_SCR, tr, 1);
    asm_alu(ALU_SBB, RCX, G_SCR);
    g_tl(R10, rem, 2);
    g_tl(G_SCR, tr, 2);
    asm_alu(ALU_SBB, R10, G_SCR);
    g_tl(R9, rem, 3);
    g_tl(G_SCR, tr, 3);
    asm_alu(ALU_SBB, R9, G_SCR);
    // A borrow with no bit out of rem keeps rem.
    asm_jcc(CC_AE, take);
    asm_alu(ALU_OR, RDX, RDX);
    asm_jcc(CC_E, keep);
    asm_bind(take);
    g_ts(rem, 0, RAX);
    g_ts(rem, 1, RCX);
    g_ts(rem, 2, R10);
    g_ts(rem, 3, R9);
    g_tl(RAX, q, 0);
    asm_mov_imm(G_SCR, 1);
    asm_alu(ALU_OR, RAX, G_SCR);
    g_ts(q, 0, RAX);
    asm_bind(keep);
    asm_mov_imm(G_SCR, 1);
    asm_alu(ALU_SUB, R11, G_SCR);
    asm_jcc(CC_NE, top);
    g_forget();
    return q;
}

fn g_eval(id: u64) -> u64 {
    return g_eval_d(ASM_MAX_DEPTH, id);
}

// g_eval with a depth budget dep, which the call-depth trap (ASM_MAX_DEPTH frames) bounds anyway.
@rec(ASM_MAX_DEPTH) fn g_eval_d(dep: u64, id: u64) -> u64 {
    if dep == 0 {
        rt_fatal(2);
    }
    if id >= MAX_EXPRS {
        fail(K_LIMIT, 0);
    }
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
    if k == 9 {
        let lb = e_b[id];
        if lb >= PA_UWORDS {
            fail(K_LIMIT, 0);
        }
        return g_mul_imm(g_eval_d(dep - 1, e_a[id]), limb[lb * 4]);
    }
    if k == 10 {
        let lb = e_b[id];
        if lb >= PA_UWORDS {
            fail(K_LIMIT, 0);
        }
        return g_div_imm(g_eval_d(dep - 1, e_a[id]), limb[lb * 4]);
    }
    if k == 11 || k == 12 {
        // a leaves RES before b is evaluated.
        let a = g_spill(g_eval_d(dep - 1, e_a[id]));
        let b = g_eval_d(dep - 1, e_b[id]);
        if k == 11 {
            return g_mulv(a, b);
        }
        return g_divv(a, b);
    }
    let l = g_eval2(g_eval_d(dep - 1, e_a[id]), e_b[id]);
    let r = g_eval_d(dep - 1, e_b[id]);
    g_arith(k == 5, l, r);
    return G_RES;
}

// Fall through when every atom holds, else jump to f.
fn g_cond(a0: u64, n: u64, f: u64) -> u64 {
    let k = a0;
    let ke = MAX_ATOMS;
    if a0 <= MAX_ATOMS && n <= MAX_ATOMS {
        ke = a0 + n;
    }
    while k < ke && k < MAX_ATOMS fuel MAX_ATOMS {
        if ak[k] == 1 {
            g_eq_chain(g_opnd(G_ARG, a_y[k]), g_opnd(G_ARG, a_z[k]));
            if a_x[k] {
                asm_jcc(CC_NE, f);
            } else {
                asm_jcc(CC_E, f);
            }
        } else {
            let l = g_eval2(g_eval(a_y[k]), a_z[k]);
            let r = g_eval(a_z[k]);
            let c = a_x[k];
            if c == 1 {
                g_sub_chain(l, r);
                asm_jcc(CC_AE, f);
            } else if c == 2 {
                g_sub_chain(l, r);
                asm_jcc(CC_B, f);
                g_remember(0, l, r);
            } else if c == 3 {
                g_sub_chain(r, l);
                asm_jcc(CC_AE, f);
            } else if c == 0 {
                g_sub_chain(r, l);
                asm_jcc(CC_B, f);
                g_remember(0, r, l);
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
    return g_stmts_d(ASM_MAX_DEPTH, st);
}

// g_stmts with a depth budget dep, which the call-depth trap (ASM_MAX_DEPTH frames) bounds anyway.
@rec(ASM_MAX_DEPTH) fn g_stmts_d(dep: u64, st: u64) -> u64 {
    if dep == 0 {
        rt_fatal(2);
    }
    let fk998 = 0;
    while fk998 < MAX_STMTS && st < MAX_STMTS fuel MAX_STMTS {
        g_temps = 0;
        let k = sk[st];
        if k == 0 {
            let f = asm_label();
            g_cond(s_a[st], s_b[st], f);
            if g_n_revs == MAX_STMTS {
                rt_fatal(30);
            }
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
                let add = s_e[st] == 1;
                // A require just computed this exact sum or difference.
                if !(g_rd_op == 2 - add && g_rd_l == cell && g_rd_r == v) {
                    g_arith(add, cell, v);
                }
            }
            // A u128 cell: trap when limb 2 or 3 of the value is nonzero.
            let sb = s_b[st];
            if sb >= MAX_STATES {
                fail(K_LIMIT, 0);
            }
            if st_u128[sb] {
                asm_alu(ALU_MOV, G_SCR, R10);
                asm_alu(ALU_OR, G_SCR, R11);
                asm_jcc(CC_NE, g_trap);
            }
            g_store_res(cell);
        } else {
            let f = asm_label();
            g_cond(s_a[st], s_b[st], f);
            g_stmts_d(dep - 1, s_c[st]);
            if s_d[st] == NIL {
                g_bind(f);
            } else {
                let end = asm_label();
                asm_jmp(end);
                g_bind(f);
                g_stmts_d(dep - 1, s_d[st]);
                g_bind(end);
            }
        }
        st = s_next[st];
        fk998 = fk998 + 1;
    }
    if fk998 >= MAX_STMTS {
        if st < MAX_STMTS {
            fail(K_LIMIT, 0);
        }
    }
    return 0;
}

@total fn g_ret() -> u64 {
    if g_frameless == 0 {
        asm_byte(0xc9);
    }
    asm_ret();
    return 0;
}

// One op's function at asm_len.
fn g_op(o: u64) -> u64 {
    g_forget();
    let frame_at = 0;
    if g_frameless == 0 {
        asm_push_rbp();
        asm_mov_rbp_rsp();
        frame_at = asm_sub_rsp();
    }
    // A let declared in a branch the path skips reads 0, as in the
    // interpreter and the checker: zero every local's slot up front.
    if op_nl[o] != 0 {
        asm_xor_eax_eax();
        let l = 0;
        let fk1074 = 0;
        while fk1074 < MAX_LOCALS && l < op_nl[o] fuel MAX_LOCALS {
            let limb = 0;
            while limb < 4 fuel 4 {
                asm_store(RBP, asm_neg32(32 * (l + 1) - 8 * limb), RAX);
                limb = limb + 1;
            }
            l = l + 1;
            fk1074 = fk1074 + 1;
        }
        if fk1074 >= MAX_LOCALS {
            if l < op_nl[o] {
                fail(K_LIMIT, 0);
            }
        }
    }
    g_trap = asm_label();
    g_n_locals = op_nl[o];
    g_temps = 0;
    g_max_temps = 0;
    g_n_revs = 0;
    g_stmts(op_body[o]);
    asm_xor_eax_eax();
    g_ret();
    let i = 0;
    while i < g_n_revs fuel MAX_STMTS {
        g_bind(g_rev_label[i]);
        asm_mov_imm(RAX, g_rev_k[i]);
        g_ret();
        i = i + 1;
    }
    g_bind(g_trap);
    asm_ud2();
    if g_frameless == 0 {
        asm_patch_i32(frame_at, 32 * (g_n_locals + g_max_temps));
    }
    return 0;
}

// The batched entry of op o at asm_len, emitted after every op so the ops'
// offsets and bytes are those of the single-call build. SysV rdi = records,
// rsi = n. Record r is at rdi + r * stride, stride = 8 * ns + 32 * np: the
// op's ns cell pointers (the single call's rdi array) then its np 32-byte
// arguments (its rsi). It calls the unchanged single entry on each record
// in order and stops at the first nonzero result: rax = that record's
// index, or n when all succeed; rdx = its 1-based error (0 when rax = n).
// rbx, r12 and r13 are saved; three pushes keep each call 16-byte aligned.
fn g_batch_op(o: u64) -> u64 {
    let stride = 8 * g_op_ns[o] + 32 * op_np[o];
    asm_byte(0x53);
    asm_b2(0x41, 0x54);
    asm_b2(0x41, 0x55);
    asm_b3(0x48, 0x89, 0xfb);
    asm_b3(0x49, 0x89, 0xf4);
    asm_b3(0x45, 0x31, 0xed);
    let top = asm_len;
    // cmp r13, r12; jae done
    asm_b3(0x4d, 0x39, 0xe5);
    asm_b2(0x0f, 0x83);
    let jdone = asm_len;
    asm_u32(0);
    // mov rdi, rbx; lea rsi, [rbx + 8 * ns]; call op
    asm_b3(0x48, 0x89, 0xdf);
    asm_b3(0x48, 0x8d, 0xb3);
    asm_u32(8 * g_op_ns[o]);
    asm_byte(0xe8);
    let ga = asm_len + 4;
    let go = g_op_off[o];
    if ga < go {
        fail(K_LIMIT, 0);
    }
    asm_u32(asm_neg32(ga - go));
    // mov rdx, rax; test rax, rax; jnz out
    asm_b3(0x48, 0x89, 0xc2);
    asm_b3(0x48, 0x85, 0xc0);
    asm_b2(0x0f, 0x85);
    let jout = asm_len;
    asm_u32(0);
    // add rbx, stride; inc r13; jmp top
    asm_b3(0x48, 0x81, 0xc3);
    asm_u32(stride);
    asm_b3(0x49, 0xff, 0xc5);
    asm_byte(0xe9);
    let gt = asm_len + 4;
    if gt < top {
        fail(K_LIMIT, 0);
    }
    asm_u32(asm_neg32(gt - top));
    // done: xor edx, edx
    let g_jdone = asm_len;
    let g_jdone4 = jdone + 4;
    if g_jdone < g_jdone4 {
        fail(K_LIMIT, 0);
    }
    asm_set32(jdone, g_jdone - g_jdone4);
    asm_b2(0x31, 0xd2);
    // out: mov rax, r13; pop r13; pop r12; pop rbx; ret
    let g_jout = asm_len;
    let g_jout4 = jout + 4;
    if g_jout < g_jout4 {
        fail(K_LIMIT, 0);
    }
    asm_set32(jout, g_jout - g_jout4);
    asm_b3(0x4c, 0x89, 0xe8);
    asm_b2(0x41, 0x5d);
    asm_b2(0x41, 0x5c);
    asm_byte(0x5b);
    asm_ret();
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
        g_op_skip[o] = 0;
        // for loops (lang3) are gen0's alone, and so is a rollback op's
        // revert after writes: this code writes cells in place, with no
        // journal to roll back
        if has_for(op_body[o]) || op_rollback(o) {
            if g_skip_ok {
                g_op_skip[o] = 1;
                g_op_off[o] = 0;
                g_op_len[o] = 0;
                g_op_s0[o] = g_n_all;
                g_op_ns[o] = 0;
                o = o + 1;
                continue;
            }
            g_fail = 3;
            return 1;
        }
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
        let nl0 = asm_n_labels;
        let nf0 = asm_n_fixups;
        g_frameless = 0;
        g_op(o);
        // No locals and no temporaries: emit it again without a frame.
        if op_nl[o] == 0 && g_max_temps == 0 {
            asm_len = off;
            asm_n_labels = nl0;
            asm_n_fixups = nf0;
            g_frameless = 1;
            g_op(o);
        }
        g_op_off[o] = off;
        let gl = asm_len;
        if gl < off {
            fail(K_LIMIT, 0);
        }
        g_op_len[o] = gl - off;
        g_op_s0[o] = g_n_all;
        g_op_ns[o] = g_n_slots;
        let i = 0;
        while i < g_n_slots fuel G_MAX_SLOTS {
            if g_n_all == G_ALL_SLOTS {
                rt_fatal(30);
            }
            g_all_slot[g_n_all] = g_slot[i];
            g_n_all = g_n_all + 1;
            i = i + 1;
        }
        o = o + 1;
    }
    if g_batch != 0 {
        o = 0;
        while o < n_ops fuel MAX_OPS {
            asm_align(16);
            g_op_boff[o] = asm_len;
            if !g_op_skip[o] {
                g_batch_op(o);
            }
            o = o + 1;
        }
    }
    asm_finish();
    return 0;
}
@legacy;

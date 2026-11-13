// tl0c code generator: pass 2 of the tl0 compiler, a port of Gen in
// src/tl0/mod.rs (program, runtime, func, block, stmt, place, expr, call)
// emitting the same bytes through x86.tl's stage0 forms.
//
// stage0's code generator is syntax-directed (every construct's code is
// its parts' code in source order around fixed glue), so pass 2 compiles
// each body while it parses it, with no AST. The one place stage0's code
// depends on more than what precedes it is a name or place expression,
// which compiles differently as a value, as an assignment target and as
// the base of a[i] or s.f. So an expression's parse returns a lazy result:
//   K_VAL    the value is in rax (its code is emitted);
//   K_NAME   a bare name r_sym, nothing emitted yet;
//   K_PLACE  rax holds the address of a place of type r_ty (the code up to
//            stage0's place() is emitted, the load is not).
// gen_value finishes either as stage0's expr() would, gen_to_place as its
// place() would, and an assignment uses the K_NAME / K_PLACE directly.
// A while loop's fuel follows its condition in the source but its counter
// is set up before the condition's code, so it is found by scanning ahead
// to the first fuel keyword (which cannot appear inside an expression).

const K_VAL = 0;
const T0_K_NAME = 1;
const K_PLACE = 2;
const MAX_LOC = 65536;
const MAX_LOOPS = 65536;
const T0_ARENA_SIZE = 17179869184;

var r_sym: u64;
// The code length right after the last comparison's movzx, and its cc.
var t0_cc_end: u64;
var t0_cc: u64;
var r_ty: u64;

var t0_g_trap: u64;
var g_ret: u64;
var l_arena: u64;
var l_mmap: u64;
var l_argv: u64;

// Locals in scope (symbol, frame displacement as an i32), newest last.
var loc_sym: [u64; MAX_LOC];
var loc_disp: [u64; MAX_LOC];
var n_loc: u64;
var n_slots: u64;
var max_slots: u64;
// Enclosing loops innermost last: continue target (head), break target.
var loop_head: [u64; MAX_LOOPS];
var loop_end: [u64; MAX_LOOPS];
var n_loops: u64;

// A local's displacement + 1, or 0 when s is not a local.
fn gen_local(s: u64) -> u64 {
    let i = n_loc;
    while i > 0 fuel MAX_LOC {
        i = i - 1;
        if loc_sym[i] == s {
            return loc_disp[i] + 1;
        }
    }
    return 0;
}

fn gen_push_local(s: u64, d: u64) -> u64 {
    if n_loc == MAX_LOC {
        t0_fail(45);
    }
    loc_sym[n_loc] = s;
    loc_disp[n_loc] = d;
    n_loc = n_loc + 1;
    return 0;
}

fn gen_slot() -> u64 {
    n_slots = n_slots + 1;
    if n_slots > max_slots {
        max_slots = n_slots;
    }
    return asm_neg32(8 * n_slots);
}

// ---- locals in registers ----
// Each function is compiled twice. The first pass (rc_mode 1) only counts
// the accesses to every frame slot and parameter, weighted by loop depth;
// its code is thrown away (asm_len, labels and fixups rewound). The second
// keeps the RC_NREG hottest of them in rbx, r12, r13, r14 and r15 for the
// whole function: saved to extra frame slots after the prologue and restored
// at the ret label, parameters loaded once. tl0 locals have no address and
// calls cannot reach the caller's frame, so a local never needs writing
// back; tl0c functions save what they use, syscalls keep these registers,
// and call2 (foreign code) is wrapped in push/pop. Every place that touched
// a local's [rbp + disp32] goes through t0_loc_*.

const RC_SLOTS = 8192;
const RC_N = 8448;
const RC_NREG = 9;
var rc_mode: u64;
var rc_cnt: [u64; RC_N];
var rc_reg: [u8; RC_N];
var rc_list: [u64; RC_N];
var rc_n: u64;
var rc_used: [u64; 16];
var rc_nused: u64;
// Pass 2: the frame slots pass 1 found; the saved registers go after them.
var rc_save_base: u64;

// The counter index of displacement d (slots 1.., then parameters), or RC_N.
fn rc_key(d: u64) -> u64 {
    if d >= 0x80000000 {
        let k = (0x100000000 - d) / 8;
        if k < RC_SLOTS {
            return k;
        }
        return RC_N;
    }
    let k = (d - 16) / 8;
    if k < RC_N - RC_SLOTS {
        return RC_SLOTS + k;
    }
    return RC_N;
}

// The register (number + 1) holding the local at d, or 0 (counts it in the
// first pass).
fn rc_use(d: u64) -> u64 {
    let k = rc_key(d);
    if k == RC_N {
        return 0;
    }
    if rc_mode == 1 {
        let sh = 3 * n_loops;
        if sh > 30 {
            sh = 30;
        }
        if rc_cnt[k] == 0 {
            rc_list[rc_n] = k;
            rc_n = rc_n + 1;
        }
        rc_cnt[k] = rc_cnt[k] + (1 << sh);
        return 0;
    }
    return rc_reg[k];
}

// rax = the local at d.
fn t0_loc_load(d: u64) -> u64 {
    let r = rc_use(d);
    if r == 0 {
        asm_frame_load(d);
        return 0;
    }
    r = r - 1;
    asm_rex(1, r, 0);
    asm_byte(0x89);
    asm_byte(0xc0 | ((r & 7) << 3));
    return 0;
}

// The local at d = rax.
fn t0_loc_store(d: u64) -> u64 {
    let r = rc_use(d);
    if r == 0 {
        asm_frame_store(d);
        return 0;
    }
    r = r - 1;
    asm_rex(1, 0, r);
    asm_byte(0x89);
    asm_byte(0xc0 | (r & 7));
    return 0;
}

// op rax, the local at d (op one of the REX.W r64, r/m64 opcodes).
fn t0_loc_op(op: u64, d: u64) -> u64 {
    let r = rc_use(d);
    if r == 0 {
        asm_b3(0x48, op, 0x85);
        asm_u32(d);
        return 0;
    }
    r = r - 1;
    asm_rex(1, 0, r);
    asm_byte(op);
    asm_byte(0xc0 | (r & 7));
    return 0;
}

// rcx = the local at d.
fn t0_loc_rcx(d: u64) -> u64 {
    let r = rc_use(d);
    if r == 0 {
        asm_b3(0x48, 0x8b, 0x8d);
        asm_u32(d);
        return 0;
    }
    r = r - 1;
    asm_rex(1, 1, r);
    asm_byte(0x8b);
    asm_byte(0xc8 | (r & 7));
    return 0;
}

// A loop's fuel step on the counter at d: 0 traps, else it goes down by 1.
fn t0_loc_fuel(d: u64) -> u64 {
    let r = rc_use(d);
    if r == 0 {
        asm_fuel_step(d, t0_g_trap);
        return 0;
    }
    r = r - 1;
    // test r, r; jz trap; sub r, 1
    asm_rex(1, r, r);
    asm_byte(0x85);
    asm_byte(0xc0 | ((r & 7) << 3) | (r & 7));
    asm_jcc(CC_E, t0_g_trap);
    asm_rex(1, 0, r);
    asm_byte(0x83);
    asm_byte(0xe8 | (r & 7));
    asm_byte(1);
    return 0;
}

// mov [rbp + d], r (save 1) or mov r, [rbp + d] (save 0).
fn rc_frame_reg(save: u64, r: u64, d: u64) -> u64 {
    asm_rex(1, r, 0);
    if save {
        asm_byte(0x89);
    } else {
        asm_byte(0x8b);
    }
    asm_byte(0x85 | ((r & 7) << 3));
    asm_u32(d);
    return 0;
}

// Around code that clobbers r8-r11 (syscalls, the runtime routines,
// syscall6's argument registers): push (1) or pop (0) all of r8-r11, since
// any caller up the stack may keep a local (or the carry) in them; with
// full, also rbx and r12-r15 (call2's foreign code need not keep them).
// Emitted before the arguments are evaluated and after the operation, so
// popped arguments never overwrite a live register.
// Register j of rbx, r12, r13, r14, r15, r8, r9, r10, r11.
fn rc_vol_reg(j: u64) -> u64 {
    if j == 0 {
        return 3;
    }
    if j < 5 {
        return 11 + j;
    }
    return j + 3;
}
fn rc_save_vol(push: u64, full: u64) -> u64 {
    let first = 5;
    if full {
        first = 0;
    }
    let i = 0;
    while i < 9 - first fuel 9 {
        let j = first + i;
        if push == 0 {
            j = 8 - i;
        }
        let r = rc_vol_reg(j);
        asm_rex(0, 0, r);
        if push {
            asm_byte(0x50 | (r & 7));
        } else {
            asm_byte(0x58 | (r & 7));
        }
        i = i + 1;
    }
    return 0;
}

// After the counting pass: the hottest counters get registers.
fn rc_assign() -> u64 {
    rc_nused = 0;
    while rc_nused < RC_NREG fuel RC_NREG {
        let best = RC_N;
        let bc = 3;
        let i = 0;
        while i < rc_n fuel RC_N {
            let k = rc_list[i];
            if rc_reg[k] == 0 && rc_cnt[k] > bc {
                bc = rc_cnt[k];
                best = k;
            }
            i = i + 1;
        }
        if best == RC_N {
            break;
        }
        // rbx, r12-r15, then r8-r10, and r11 unless it holds the carry.
        if rc_nused == 8 && cy_used {
            break;
        }
        let r = 3;
        if rc_nused > 0 && rc_nused < 5 {
            r = 11 + rc_nused;
        } else if rc_nused >= 5 {
            r = rc_nused + 3;
        }
        rc_reg[best] = r + 1;
        rc_used[rc_nused] = r;
        rc_nused = rc_nused + 1;
    }
    return 0;
}

fn rc_clear() -> u64 {
    let i = 0;
    while i < rc_n fuel RC_N {
        rc_cnt[rc_list[i]] = 0;
        rc_reg[rc_list[i]] = 0;
        i = i + 1;
    }
    rc_n = 0;
    rc_nused = 0;
    return 0;
}

// rax = the address of global s (Gen::place on a name); its type.
fn gen_place_global(s: u64) -> u64 {
    if gv_def[s] == 0 {
        t0_fail(30);
    }
    asm_movabs_rax(gv_addr[s]);
    return gv_ty[s];
}

fn gen_load(t: u64) -> u64 {
    let k = ty_kind[t];
    if k == TYK_U64 {
        asm_load_rax_mrax();
    } else if k == TYK_U8 {
        asm_movzx_eax_mrax();
    } else {
        t0_fail(35);
    }
    return 0;
}

// Finish a lazy result as a value in rax.
fn gen_value(k: u64) -> u64 {
    if k == T0_K_NAME {
        let s = r_sym;
        let d = gen_local(s);
        if d != 0 {
            t0_loc_load(d - 1);
            return 0;
        }
        if cn_def[s] {
            asm_movabs_rax(cn_val[s]);
            return 0;
        }
        gen_load(gen_place_global(s));
        return 0;
    }
    if k == K_PLACE {
        gen_load(r_ty);
    }
    return 0;
}

// Finish a lazy result as a place: rax = its address; its type.
fn gen_to_place(k: u64) -> u64 {
    if k == T0_K_NAME {
        return gen_place_global(r_sym);
    }
    if k != K_PLACE {
        t0_fail(34);
    }
    return r_ty;
}

// ---- expressions ----

// The binary operator at tp: its precedence level + 1, or 0.
fn gen_binop() -> u64 {
    if tok_kind[tp] != TK_P {
        return 0;
    }
    let p = tok_val[tp];
    if p == P_OROR {
        return 1;
    }
    if p == P_ANDAND {
        return 2;
    }
    if p == P_EQEQ || p == P_NE || p == P_LT || p == P_LE || p == P_GT || p == P_GE {
        return 3;
    }
    if p == P_PIPE {
        return 4;
    }
    if p == P_CARET {
        return 5;
    }
    if p == P_AMP {
        return 6;
    }
    if p == P_SHL || p == P_SHR {
        return 7;
    }
    if p == P_PLUS || p == P_MINUS {
        return 8;
    }
    if p == P_STAR || p == P_SLASH || p == P_PCT {
        return 9;
    }
    return 0;
}

// rax = rax op rcx.
fn gen_op(op: u64) -> u64 {
    if op == P_PLUS {
        asm_add_checked(t0_g_trap);
    } else if op == P_MINUS {
        asm_sub_checked(t0_g_trap);
    } else if op == P_STAR {
        asm_mul_checked(t0_g_trap);
    } else if op == P_SLASH {
        asm_divmod(0, t0_g_trap);
    } else if op == P_PCT {
        asm_divmod(1, t0_g_trap);
    } else if op == P_AMP {
        asm_and_rax_rcx();
    } else if op == P_PIPE {
        asm_or_rax_rcx();
    } else if op == P_CARET {
        asm_xor_rax_rcx();
    } else if op == P_SHL {
        asm_shift(1, t0_g_trap);
    } else if op == P_SHR {
        asm_shift(0, t0_g_trap);
    } else if op == P_EQEQ {
        asm_cmp_set(CC_E);
    } else if op == P_NE {
        asm_cmp_set(CC_NE);
    } else if op == P_LT {
        asm_cmp_set(CC_B);
    } else if op == P_LE {
        asm_cmp_set(ASM_CC_BE);
    } else if op == P_GT {
        asm_cmp_set(ASM_CC_A);
    } else {
        asm_cmp_set(CC_AE);
    }
    let cc = t0_op_cc(op);
    if cc != 99 {
        t0_cc_end = asm_len;
        t0_cc = cc;
    }
    return 0;
}

// ---- immediate / memory right operands ----
// When a binary operator's right operand is a lone number, const or local
// (no postfix, and no tighter operator follows), it is used in place: an
// imm32 or [rbp + disp32] operand, or loaded straight into rcx, instead of
// push rax / eval / mov rcx, rax / pop rax. Traps are unchanged: add and
// sub still jc on the carry, shifts by a constant > 63 and every other
// case still go through gen_op.

// The simple right operand at tp for an operator of level lv: 1 = an
// immediate (r_sym holds the value), 2 = a local (r_sym holds disp), 0 = none.
fn t0_simple_rhs(lv: u64) -> u64 {
    let k = tok_kind[tp];
    if k != TK_NUM && k != TK_IDENT {
        return 0;
    }
    let save = tp;
    tp = tp + 1;
    let nlv = gen_binop();
    let nk = tok_kind[tp];
    let nv = tok_val[tp];
    tp = save;
    if nlv > lv {
        return 0;
    }
    if nk == TK_P && (nv == P_LS || nv == P_DOT || nv == P_LP) {
        return 0;
    }
    if k == TK_NUM {
        r_sym = tok_val[tp];
        return 1;
    }
    let s = tok_val[tp];
    if s <= S_CONTINUE {
        return 0;
    }
    let d = gen_local(s);
    if d != 0 {
        r_sym = d - 1;
        return 2;
    }
    if cn_def[s] {
        r_sym = cn_val[s];
        return 1;
    }
    return 0;
}

// The REX.W opcode of op rax, r/m64 (mem form) for op, or 0.
fn t0_op_rm(op: u64) -> u64 {
    if op == P_PLUS {
        return 0x03;
    }
    if op == P_MINUS {
        return 0x2b;
    }
    if op == P_AMP {
        return 0x23;
    }
    if op == P_PIPE {
        return 0x0b;
    }
    if op == P_CARET {
        return 0x33;
    }
    if op == P_EQEQ || op == P_NE || op == P_LT || op == P_LE || op == P_GT || op == P_GE {
        return 0x3b;
    }
    return 0;
}

// The condition code of a comparison operator, or 99.
fn t0_op_cc(op: u64) -> u64 {
    if op == P_EQEQ {
        return CC_E;
    }
    if op == P_NE {
        return CC_NE;
    }
    if op == P_LT {
        return CC_B;
    }
    if op == P_LE {
        return ASM_CC_BE;
    }
    if op == P_GT {
        return ASM_CC_A;
    }
    if op == P_GE {
        return CC_AE;
    }
    return 99;
}

// After rax op= operand: the trap check or the comparison's setcc.
fn t0_op_tail(op: u64) -> u64 {
    if op == P_PLUS || op == P_MINUS {
        asm_jcc(CC_B, t0_g_trap);
        return 0;
    }
    let cc = t0_op_cc(op);
    if cc != 99 {
        asm_setcc(cc);
        asm_movzx_eax_al();
        t0_cc_end = asm_len;
        t0_cc = cc;
    }
    return 0;
}

// Jump to l when rax is false. Right after a comparison's setcc; movzx
// (nothing bound or emitted since) those 6 bytes are dropped and the
// comparison's flags jump directly: jcc (not cc), l.
fn t0_jfalse(l: u64) -> u64 {
    if t0_cc_end != 0 && t0_cc_end == asm_len {
        asm_len = asm_len - 6;
        t0_cc_end = 0;
        asm_jcc(t0_cc ^ 1, l);
        return 0;
    }
    asm_test_rax();
    asm_jcc(CC_E, l);
    return 0;
}

// rax = rax op (the simple operand of kind sk, value v).
fn t0_gen_op_simple(op: u64, sk: u64, v: u64) -> u64 {
    let rm = t0_op_rm(op);
    if sk == 2 {
        if rm != 0 {
            t0_loc_op(rm, v);
            t0_op_tail(op);
            return 0;
        }
        t0_loc_rcx(v);
        gen_op(op);
        return 0;
    }
    if op == P_AMP && v == 0xffffffff {
        // mov eax, eax
        asm_b2(0x89, 0xc0);
        return 0;
    }
    if rm != 0 && v < 0x80000000 {
        // op rax, imm32: the rax-only opcode is rm + 2 (05 2d 25 0d 35 3d).
        asm_b2(0x48, rm + 2);
        asm_u32(v);
        t0_op_tail(op);
        return 0;
    }
    if (op == P_SHL || op == P_SHR) && v < 64 {
        if op == P_SHL {
            asm_b3(0x48, 0xc1, 0xe0);
        } else {
            asm_b3(0x48, 0xc1, 0xe8);
        }
        asm_byte(v);
        return 0;
    }
    if v < 0x80000000 {
        // mov ecx, imm32
        asm_byte(0xb9);
        asm_u32(v);
    } else {
        asm_movabs_rcx(v);
    }
    gen_op(op);
    return 0;
}

// Precedence climbing (levels shifted by one: gen_expr(1) is stage0's
// expr(0)); a lazy result.
fn gen_expr(min: u64) -> u64 {
    let k = gen_unary();
    while 1 fuel MAX_TOK {
        let lv = gen_binop();
        if lv == 0 || lv < min {
            break;
        }
        let op = tok_val[tp];
        tp = tp + 1;
        if op == P_ANDAND || op == P_OROR {
            let short = asm_label();
            let end = asm_label();
            gen_value(k);
            asm_test_rax();
            if op == P_ANDAND {
                asm_jcc(CC_E, short);
            } else {
                asm_jcc(CC_NE, short);
            }
            gen_value(gen_expr(lv + 1));
            asm_truthy();
            asm_jmp(end);
            asm_bind(short);
            if op == P_ANDAND {
                asm_movabs_rax(0);
            } else {
                asm_movabs_rax(1);
            }
            asm_bind(end);
        } else {
            // A local on the left can be loaded after the right operand: a
            // tl0 expression cannot change a local (calls cannot reach the
            // caller's frame), and the load cannot trap.
            let ld = 0;
            if k == T0_K_NAME {
                ld = gen_local(r_sym);
            }
            let sk = 0;
            if ld == 0 {
                gen_value(k);
                sk = t0_simple_rhs(lv);
            } else {
                sk = t0_simple_rhs(lv);
                if sk != 0 {
                    t0_loc_load(ld - 1);
                    ld = 0;
                }
            }
            if ld != 0 {
                gen_value(gen_expr(lv + 1));
                let rm = t0_op_rm(op);
                if op == P_PLUS || op == P_AMP || op == P_PIPE || op == P_CARET {
                    t0_loc_op(rm, ld - 1);
                    t0_op_tail(op);
                } else {
                    asm_mov_rcx_rax();
                    t0_loc_load(ld - 1);
                    gen_op(op);
                }
            } else if sk != 0 {
                t0_gen_op_simple(op, sk, r_sym);
                tp = tp + 1;
            } else {
                asm_push_rax();
                gen_value(gen_expr(lv + 1));
                asm_bin_operands();
                gen_op(op);
            }
        }
        k = K_VAL;
    }
    return k;
}

// "!" unary, a number, ( expr ), a call or a name, then postfix [i] and .f.
fn gen_unary() -> u64 {
    if eat_p(P_BANG) {
        gen_value(gen_unary());
        asm_not();
        return K_VAL;
    }
    let k = K_VAL;
    if tok_kind[tp] == TK_NUM {
        asm_movabs_rax(tok_val[tp]);
        tp = tp + 1;
    } else if eat_p(P_LP) {
        k = gen_expr(1);
        want_p(P_RP);
    } else {
        let n = p_ident();
        if eat_p(P_LP) {
            gen_call(n);
        } else {
            k = T0_K_NAME;
            r_sym = n;
        }
    }
    while 1 fuel MAX_TOK {
        if eat_p(P_LS) {
            let t = gen_to_place(k);
            if ty_kind[t] != TYK_ARR {
                t0_fail(31);
            }
            let e = ty_a[t];
            let n = ty_b[t];
            let sz = ty_size(e);
            asm_push_rax();
            gen_value(gen_expr(1));
            want_p(P_RS);
            asm_index(n, sz, t0_g_trap);
            k = K_PLACE;
            r_ty = e;
        } else if eat_p(P_DOT) {
            let t = gen_to_place(k);
            let f = p_ident();
            if ty_kind[t] != TYK_STRUCT {
                t0_fail(32);
            }
            let r = st_of[ty_a[t]];
            if r == 0 {
                t0_fail(24);
            }
            let i = st_first[r - 1];
            let e = i + st_nf[r - 1];
            while i < e && fd_sym[i] != f fuel MAX_FD {
                i = i + 1;
            }
            if i == e {
                t0_fail(33);
            }
            asm_field(fd_off[i]);
            k = K_PLACE;
            r_ty = fd_ty[i];
        } else {
            return k;
        }
    }
    return k;
}

// A global [u8; N] named by a buffer argument (Gen::byte_buf): its type.
fn gen_byte_buf(buf: u64) -> u64 {
    if gv_def[buf] == 0 {
        t0_fail(41);
    }
    let t = gv_ty[buf];
    if ty_kind[t] != TYK_ARR || ty_kind[ty_a[t]] != TYK_U8 {
        t0_fail(42);
    }
    return t;
}

// A function's argument: a global array or struct (a bare name that is not
// a local or const) or an aggregate place (g.arr, a[i] of struct type)
// passes its address; anything else is a value as gen_value makes it.
fn gen_arg(k: u64) -> u64 {
    if k == T0_K_NAME {
        let s = r_sym;
        if gen_local(s) == 0 && cn_def[s] == 0 && gv_def[s] != 0 {
            if ty_aggregate(gv_ty[s]) {
                asm_movabs_rax(gv_addr[s]);
                return 0;
            }
        }
    } else if k == K_PLACE {
        if ty_aggregate(r_ty) {
            return 0;
        }
    }
    gen_value(k);
    return 0;
}

fn ty_aggregate(t: u64) -> u64 {
    let k = ty_kind[t];
    return k == TYK_ARR || k == TYK_ARRN || k == TYK_STRUCT;
}

// ---- simple intrinsic arguments ----
// A two-argument intrinsic (rax, rcx) or adc/sbb (rax, rcx, rdx) whose
// later arguments are each a lone number, const or local (or, for adc/sbb's
// carry-in, carry()) loads them straight into rcx and rdx after the first
// argument's value, instead of push / eval / pop. Such arguments have no
// effects and cannot trap, and carry() is still read after the first
// argument, so the result is unchanged; a carry-in read from carry() is
// 0 or 1 by construction, so its range check is dropped.

var sa_k: u64;
var sa_v: u64;

// The token ending the argument starting at token t: its "," or ")".
fn t0_arg_end(t: u64) -> u64 {
    let depth = 0;
    while tok_kind[t] != TK_EOF fuel MAX_TOK {
        if tok_kind[t] == TK_P {
            let v = tok_val[t];
            if v == P_LP || v == P_LS {
                depth = depth + 1;
            } else if v == P_RP || v == P_RS {
                if depth == 0 {
                    return t;
                }
                depth = depth - 1;
            } else if v == P_COMMA && depth == 0 {
                return t;
            }
        }
        t = t + 1;
    }
    return t;
}

// Whether token t is a simple argument followed by end (P_COMMA or P_RP):
// sa_k 1 an immediate sa_v, 2 a local at displacement sa_v.
fn t0_simple_at(t: u64, end: u64) -> u64 {
    if tok_kind[t + 1] != TK_P || tok_val[t + 1] != end {
        return 0;
    }
    if tok_kind[t] == TK_NUM {
        sa_k = 1;
        sa_v = tok_val[t];
        return 1;
    }
    if tok_kind[t] != TK_IDENT || tok_val[t] <= S_CONTINUE {
        return 0;
    }
    let d = gen_local(tok_val[t]);
    if d != 0 {
        sa_k = 2;
        sa_v = d - 1;
        return 1;
    }
    if cn_def[tok_val[t]] {
        sa_k = 1;
        sa_v = cn_val[tok_val[t]];
        return 1;
    }
    return 0;
}

// Whether tokens t.. are carry() then ")" (carry the intrinsic).
fn t0_carry_at(t: u64) -> u64 {
    return tok_kind[t] == TK_IDENT && tok_val[t] == S_CARRY && fn_def[S_CARRY] == 0 && tok_kind[t + 1] == TK_P && tok_val[t + 1] == P_LP && tok_kind[t + 2] == TK_P && tok_val[t + 2] == P_RP && tok_kind[t + 3] == TK_P && tok_val[t + 3] == P_RP;
}

// Register dst (1 rcx, 2 rdx) = the simple argument at token t (re-read).
fn t0_load_simple(t: u64, end: u64, dst: u64) -> u64 {
    t0_simple_at(t, end);
    if sa_k == 1 {
        if sa_v < 0x80000000 {
            asm_byte(0xb8 | dst);
            asm_u32(sa_v);
        } else {
            asm_b2(0x48, 0xb8 | dst);
            asm_u64(sa_v);
        }
        return 0;
    }
    let r = rc_use(sa_v);
    if r == 0 {
        asm_b3(0x48, 0x8b, 0x85 | (dst << 3));
        asm_u32(sa_v);
        return 0;
    }
    r = r - 1;
    asm_rex(1, dst, r);
    asm_byte(0x8b);
    asm_byte(0xc0 | (dst << 3) | (r & 7));
    return 0;
}

// A call after "(": an intrinsic or a function; rax = its result.
fn gen_call(n: u64) -> u64 {
    // 0 a function, 1 one argument, 2 two (rax, rcx), 3 (x, buf, y, z), 4 argc,
    // 5 three pushed (mprotect, call2), 6 seven pushed (syscall6), 7 a buffer
    // (bufaddr).
    let kind = 0;
    if n == S_NOT || n == S_ARENA_RESERVE {
        kind = 1;
    } else if n == S_MULHI || n == S_ROTL || n == S_ROTR {
        kind = 2;
    } else if n == S_ADC || n == S_SBB {
        kind = 5;
    } else if n == S_CARRY {
        kind = 4;
    } else if n == S_EXIT || n == S_NEG || n == S_ARENA || n == S_MMAP || n == S_LOAD64 || n == S_LOAD8 {
        kind = 1;
    } else if n == S_WADD || n == S_WSUB || n == S_WMUL || n == S_SAR || n == S_SLT || n == S_STORE64 || n == S_STORE8 {
        kind = 2;
    } else if n == S_READ || n == S_WRITE || n == S_ARGV {
        kind = 3;
    } else if n == S_ARGC {
        kind = 4;
    } else if n == S_MPROTECT || n == S_CALL2 {
        kind = 5;
    } else if n == S_SYSCALL6 {
        kind = 6;
    } else if n == S_BUFADDR {
        kind = 7;
    } else if fn_def[n] == 0 {
        t0_fail(43);
    }
    let na = 0;
    let buf = 0;
    // The intrinsics that clobber r8-r11.
    let vol = 0;
    if kind == 3 || kind == 6 || n == S_ARENA || n == S_MMAP || ((n == S_MPROTECT || n == S_CALL2) && kind == 5) {
        vol = 1;
        if n == S_CALL2 {
            vol = 2;
        }
        rc_save_vol(1, vol == 2);
    }
    // 1: rax, rcx loaded directly; 2: rax, rcx, rdx; 3: and rdx = carry().
    let fast = 0;
    if kind == 2 || (kind == 5 && (n == S_ADC || n == S_SBB)) {
        let e0 = t0_arg_end(tp);
        if tok_kind[e0] == TK_P && tok_val[e0] == P_COMMA && e0 > tp {
            let a1 = e0 + 1;
            if kind == 2 && t0_simple_at(a1, P_RP) {
                gen_value(gen_expr(1));
                want_p(P_COMMA);
                t0_load_simple(a1, P_RP, 1);
                tp = a1 + 2;
                na = 2;
                fast = 1;
            } else if kind == 5 && t0_simple_at(a1, P_COMMA) {
                let a2 = a1 + 2;
                if t0_simple_at(a2, P_RP) {
                    fast = 2;
                } else if t0_carry_at(a2) {
                    fast = 3;
                }
                if fast != 0 {
                    gen_value(gen_expr(1));
                    want_p(P_COMMA);
                    t0_load_simple(a1, P_COMMA, 1);
                    if fast == 2 {
                        t0_load_simple(a2, P_RP, 2);
                        tp = a2 + 2;
                    } else {
                        // The carry-in is r11 itself (below).
                        tp = a2 + 4;
                    }
                    na = 3;
                }
            }
        }
    }
    while fast == 0 && eat_p(P_RP) == 0 fuel MAX_TOK {
        let k = gen_expr(1);
        if (kind == 3 && na == 1) || (kind == 7 && na == 0) {
            if k != T0_K_NAME {
                t0_fail(40);
            }
            buf = r_sym;
        } else {
            if kind == 0 {
                gen_arg(k);
            } else {
                gen_value(k);
            }
            if kind == 0 || kind == 3 || kind == 5 || kind == 6 || (kind == 2 && na == 0) {
                asm_push_rax();
            }
        }
        na = na + 1;
        if eat_p(P_COMMA) == 0 {
            want_p(P_RP);
            break;
        }
    }
    if kind == 1 {
        if na != 1 {
            t0_fail(39);
        }
        if n == S_EXIT {
            asm_sys_exit();
        } else if n == S_NEG {
            asm_b3(0x48, 0xf7, 0xd8);
        } else if n == S_ARENA {
            asm_call(l_arena);
        } else if n == S_MMAP {
            asm_call(l_mmap);
        } else if n == S_LOAD64 {
            asm_load_rax_mrax();
        } else if n == S_NOT {
            // not rax
            asm_b3(0x48, 0xf7, 0xd0);
        } else if n == S_ARENA_RESERVE {
            // Trap on 0 bytes or an arena already mapped; [rt_vars + 24] =
            // rax; rax = 0.
            asm_test_rax();
            asm_jcc(CC_E, t0_g_trap);
            asm_movabs_rcx(rt_vars);
            asm_b2(0x48, 0x83);
            asm_b2(0x39, 0x00);
            asm_jcc(CC_NE, t0_g_trap);
            asm_b2(0x48, 0x89);
            asm_b2(0x41, 0x18);
            asm_movabs_rax(0);
        } else {
            asm_movzx_eax_mrax();
        }
    } else if kind == 2 {
        if na != 2 {
            t0_fail(39);
        }
        if fast == 0 {
            asm_bin_operands();
        }
        if n == S_WADD {
            asm_add_rax_rcx();
        } else if n == S_WSUB {
            asm_sub_rax_rcx();
        } else if n == S_WMUL {
            asm_b2(0x48, 0x0f);
            asm_b2(0xaf, 0xc1);
        } else if n == S_SAR {
            asm_cmp_rcx_63();
            asm_jcc(ASM_CC_A, t0_g_trap);
            asm_b3(0x48, 0xd3, 0xf8);
        } else if n == S_SLT {
            asm_cmp_set(12);
        } else if n == S_MULHI {
            // mul rcx; mov rax, rdx
            asm_b3(0x48, 0xf7, 0xe1);
            asm_b3(0x48, 0x89, 0xd0);
        } else if n == S_ROTL || n == S_ROTR {
            asm_cmp_rcx_63();
            asm_jcc(ASM_CC_A, t0_g_trap);
            if n == S_ROTL {
                asm_b3(0x48, 0xd3, 0xc0);
            } else {
                asm_b3(0x48, 0xd3, 0xc8);
            }
        } else if n == S_STORE64 {
            asm_b2(0x48, 0x91);
            asm_store_mrcx_rax();
        } else {
            asm_b2(0x48, 0x91);
            asm_store_u8(t0_g_trap);
        }
    } else if kind == 3 {
        if na != 4 {
            t0_fail(39);
        }
        let t = gen_byte_buf(buf);
        if n == S_ARGV {
            asm_pop_rdx();
            asm_pop_rsi();
            asm_pop_rdi();
            asm_mov_rax_rsi();
            asm_add_rax_rdx();
            asm_jcc(CC_B, t0_g_trap);
            asm_movabs_rcx(ty_b[t]);
            asm_cmp_rax_rcx();
            asm_jcc(ASM_CC_A, t0_g_trap);
            asm_movabs_rax(gv_addr[buf]);
            asm_add_rsi_rax();
            asm_call(l_argv);
        } else if n == S_READ {
            asm_sys_rw(ASM_SYS_READ, ty_b[t], gv_addr[buf], t0_g_trap);
        } else {
            asm_sys_rw(ASM_SYS_WRITE, ty_b[t], gv_addr[buf], t0_g_trap);
        }
    } else if kind == 5 {
        if na != 3 {
            t0_fail(39);
        }
        if n == S_ADC || n == S_SBB {
            // pop rdx (c); pop rcx (b); pop rax (a); c > 1 traps;
            // shr edx, 1 (CF = c); adc/sbb rax, rcx; setb dl; movzx edx, dl;
            // [cy_addr] = rdx.
            if fast == 0 {
                asm_pop_rdx();
                asm_pop_rcx();
                asm_pop_rax();
            }
            if fast != 3 {
                asm_b2(0x48, 0x83);
                asm_b2(0xfa, 0x01);
                asm_jcc(ASM_CC_A, t0_g_trap);
            }
            // CF = the carry-in: shr r11d, 1 (carry() itself, 0 or 1) or
            // shr edx, 1; adc/sbb rax, rcx; r11 = CF: setb r11b; movzx
            // r11d, r11b. The carry lives in r11, which no local uses
            // when the program calls adc, sbb or carry.
            if fast == 3 {
                asm_b3(0x41, 0xd1, 0xeb);
            } else {
                asm_b2(0xd1, 0xea);
            }
            if n == S_ADC {
                asm_b3(0x48, 0x11, 0xc8);
            } else {
                asm_b3(0x48, 0x19, 0xc8);
            }
            asm_b2(0x41, 0x0f);
            asm_b2(0x92, 0xc3);
            asm_b2(0x45, 0x0f);
            asm_b2(0xb6, 0xdb);
        } else if n == S_MPROTECT {
            // pop rdx; pop rsi; pop rdi; mov eax, 10; syscall; a negative
            // result (js) traps.
            asm_pop_rdx();
            asm_pop_rsi();
            asm_pop_rdi();
            asm_byte(0xb8);
            asm_u32(10);
            asm_syscall();
            asm_test_rax();
            asm_jcc(8, t0_g_trap);
        } else {
            // pop rsi; pop rdi; pop rax; mov rdx, rsp; and rsp, -16;
            // push rdx; push rdx; call rax; pop rsp.
            asm_pop_rsi();
            asm_pop_rdi();
            asm_pop_rax();
            asm_b3(0x48, 0x89, 0xe2);
            asm_b2(0x48, 0x83);
            asm_b2(0xe4, 0xf0);
            asm_b3(0x52, 0x52, 0xff);
            asm_b2(0xd0, 0x5c);
        }
    } else if kind == 6 {
        if na != 7 {
            t0_fail(39);
        }
        // pop r9; pop r8; pop r10; pop rdx; pop rsi; pop rdi; pop rax; syscall
        asm_b2(0x41, 0x59);
        asm_b2(0x41, 0x58);
        asm_b2(0x41, 0x5a);
        asm_pop_rdx();
        asm_pop_rsi();
        asm_pop_rdi();
        asm_pop_rax();
        asm_syscall();
    } else if kind == 7 {
        if na != 1 {
            t0_fail(39);
        }
        gen_byte_buf(buf);
        asm_movabs_rax(gv_addr[buf]);
    } else if kind == 4 {
        if na != 0 {
            t0_fail(39);
        }
        if n == S_CARRY {
            // mov rax, r11
            asm_b3(0x4c, 0x89, 0xd8);
        } else {
            asm_movabs_rcx(rt_vars + 16);
            asm_b3(0x48, 0x8b, 0x01);
            asm_load_rax_mrax();
        }
    } else {
        if na != fn_np[n] {
            t0_fail(44);
        }
        asm_call_args(fn_label[n], na);
    }
    if vol {
        rc_save_vol(0, vol == 2);
    }
    return 0;
}

// ---- statements ----

fn gen_block() -> u64 {
    want_p(P_LB);
    let nl = n_loc;
    let ns = n_slots;
    while eat_p(P_RB) == 0 fuel MAX_TOK {
        if tok_kind[tp] == TK_EOF {
            t0_fail(16);
        }
        gen_stmt();
    }
    n_loc = nl;
    n_slots = ns;
    return 0;
}

// After "if": cond, block, then else block or else if.
fn gen_if() -> u64 {
    let f = asm_label();
    let end = asm_label();
    gen_value(gen_expr(1));
    t0_jfalse(f);
    gen_block();
    asm_jmp(end);
    asm_bind(f);
    if eat_kw(S_ELSE) {
        if eat_kw(S_IF) {
            let nl = n_loc;
            let ns = n_slots;
            gen_if();
            n_loc = nl;
            n_slots = ns;
        } else {
            gen_block();
        }
    }
    asm_bind(end);
    return 0;
}

// After "while": cond "fuel" (number | const) block.
fn gen_while() -> u64 {
    let j = tp;
    while !(tok_kind[j] == TK_IDENT && tok_val[j] == S_FUEL) fuel MAX_TOK {
        if tok_kind[j] == TK_EOF {
            t0_fail(11);
        }
        j = j + 1;
    }
    let fv = 0;
    let fk = tok_kind[j + 1];
    let fs = tok_val[j + 1];
    if fk == TK_NUM {
        fv = fs;
    } else if fk == TK_IDENT && fs > S_CONTINUE {
        if cn_def[fs] == 0 {
            t0_fail(38);
        }
        fv = cn_val[fs];
    } else {
        t0_fail(12);
    }
    let fd = gen_slot();
    asm_movabs_rax(fv);
    t0_loc_store(fd);
    let head = asm_label();
    let end = asm_label();
    asm_bind(head);
    gen_value(gen_expr(1));
    want_kw(S_FUEL);
    tp = tp + 1;
    t0_jfalse(end);
    t0_loc_fuel(fd);
    if n_loops == MAX_LOOPS {
        t0_fail(45);
    }
    loop_head[n_loops] = head;
    loop_end[n_loops] = end;
    n_loops = n_loops + 1;
    gen_block();
    n_loops = n_loops - 1;
    asm_jmp(head);
    asm_bind(end);
    n_slots = n_slots - 1;
    return 0;
}

fn gen_stmt() -> u64 {
    if eat_kw(S_LET) {
        let n = p_ident();
        if eat_p(P_COLON) {
            p_ty();
        }
        want_p(P_EQ);
        gen_value(gen_expr(1));
        want_p(P_SEMI);
        let d = gen_slot();
        t0_loc_store(d);
        gen_push_local(n, d);
        return 0;
    }
    if eat_kw(S_IF) {
        gen_if();
        return 0;
    }
    if eat_kw(S_WHILE) {
        gen_while();
        return 0;
    }
    if eat_kw(S_RETURN) {
        if eat_p(P_SEMI) {
            asm_movabs_rax(0);
        } else {
            gen_value(gen_expr(1));
            want_p(P_SEMI);
        }
        asm_jmp(g_ret);
        return 0;
    }
    if eat_kw(S_BREAK) {
        want_p(P_SEMI);
        if n_loops == 0 {
            t0_fail(37);
        }
        asm_jmp(loop_end[n_loops - 1]);
        return 0;
    }
    if eat_kw(S_CONTINUE) {
        want_p(P_SEMI);
        if n_loops == 0 {
            t0_fail(37);
        }
        asm_jmp(loop_head[n_loops - 1]);
        return 0;
    }
    let k = gen_expr(1);
    if eat_p(P_EQ) {
        if k == T0_K_NAME {
            let d = gen_local(r_sym);
            if d != 0 {
                gen_value(gen_expr(1));
                want_p(P_SEMI);
                t0_loc_store(d - 1);
                return 0;
            }
        }
        let t = gen_to_place(k);
        asm_push_rax();
        gen_value(gen_expr(1));
        want_p(P_SEMI);
        asm_pop_rcx();
        let tk = ty_kind[t];
        if tk == TYK_U64 {
            asm_store_mrcx_rax();
        } else if tk == TYK_U8 {
            asm_store_u8(t0_g_trap);
        } else {
            t0_fail(36);
        }
        return 0;
    }
    gen_value(k);
    want_p(P_SEMI);
    return 0;
}

// ---- functions and the program ----

// Function i of the source: prologue, depth guard, parameters, body,
// rax = 0, the ret label, epilogue; the frame size patched last.
fn gen_func(i: u64) -> u64 {
    let s = fl_sym[i];
    asm_bind(fn_label[s]);
    // Pass 1 counts local accesses; its code is rewound.
    let a_len = asm_len;
    let a_labels = asm_n_labels;
    let a_fix = asm_n_fixups;
    rc_mode = 1;
    gen_func_body(i);
    let slots = max_slots;
    asm_len = a_len;
    asm_n_labels = a_labels;
    asm_n_fixups = a_fix;
    t0_cc_end = 0;
    rc_mode = 0;
    rc_assign();
    rc_save_base = slots;
    gen_func_body(i);
    if max_slots != slots {
        t0_fail(45);
    }
    rc_clear();
    return 0;
}

fn gen_func_body(i: u64) -> u64 {
    let s = fl_sym[i];
    tp = fl_tok[i];
    g_ret = asm_label();
    let frame_at = asm_prologue();
    asm_depth_guard(t0_g_trap);
    n_loc = 0;
    let np = fn_np[s];
    let k = 0;
    want_p(P_LP);
    while eat_p(P_RP) == 0 fuel MAX_TOK {
        let p = p_ident();
        want_p(P_COLON);
        p_ty();
        gen_push_local(p, 16 + 8 * (np - 1 - k));
        k = k + 1;
        if eat_p(P_COMMA) == 0 {
            want_p(P_RP);
            break;
        }
    }
    if eat_p(P_ARROW) {
        p_ty();
    }
    // The registers in use: saved after the frame's slots, then the
    // parameters that live in one loaded.
    let base = rc_save_base;
    let j = 0;
    while j < rc_nused fuel 16 {
        rc_frame_reg(1, rc_used[j], asm_neg32(8 * (base + 1 + j)));
        j = j + 1;
    }
    k = 0;
    while k < np && rc_mode == 0 fuel MAX_TOK {
        let d = 16 + 8 * k;
        let r = rc_reg[rc_key(d)];
        if r != 0 {
            rc_frame_reg(0, r - 1, d);
        }
        k = k + 1;
    }
    n_slots = 0;
    max_slots = 0;
    gen_block();
    asm_movabs_rax(0);
    asm_bind(g_ret);
    j = 0;
    while j < rc_nused fuel 16 {
        rc_frame_reg(0, rc_used[j], asm_neg32(8 * (base + 1 + j)));
        j = j + 1;
    }
    asm_epilogue();
    if rc_mode == 1 {
        asm_patch_i32(frame_at, asm_frame_size(max_slots));
    } else {
        asm_patch_i32(frame_at, asm_frame_size(base + rc_nused));
    }
    return 0;
}

// The shared routines the intrinsics call (Gen::runtime): mmap,
// arena_alloc and argv.
fn gen_runtime() -> u64 {
    // mmap: rax = len -> rax = a fresh zeroed private mapping.
    asm_bind(l_mmap);
    asm_b3(0x48, 0x89, 0xc6);
    asm_b2(0x31, 0xff);
    asm_byte(0xba);
    asm_u32(3);
    asm_b3(0x41, 0xba, 0x22);
    asm_b3(0x40, 0, 0);
    asm_b3(0x49, 0xc7, 0xc0);
    asm_u32(0xffffffff);
    asm_b3(0x45, 0x31, 0xc9);
    asm_byte(0xb8);
    asm_u32(9);
    asm_syscall();
    asm_b3(0x48, 0x3d, 0x00);
    asm_b3(0xf0, 0xff, 0xff);
    asm_jcc(ASM_CC_A, t0_g_trap);
    asm_ret();
    // arena_alloc: rax = bytes -> rax = zeroed, 8-aligned memory.
    let have = asm_label();
    asm_bind(l_arena);
    asm_b2(0x48, 0x83);
    asm_b2(0xc0, 0x07);
    asm_jcc(CC_B, t0_g_trap);
    asm_b2(0x48, 0x83);
    asm_b2(0xe0, 0xf8);
    asm_b3(0x48, 0x89, 0xc2);
    asm_movabs_rcx(rt_vars);
    asm_b3(0x48, 0x8b, 0x01);
    asm_test_rax();
    asm_jcc(CC_NE, have);
    asm_byte(0x52);
    if rs_used {
        // The size: [rt_vars + 24] (arena_reserve's), 1 GiB when 0, kept
        // there: movabs rcx, rt_vars; mov rax, [rcx + 24]; test rax, rax;
        // jne sized; movabs rax, size; mov [rcx + 24], rax; sized:
        let sized = asm_label();
        asm_movabs_rcx(rt_vars);
        asm_b2(0x48, 0x8b);
        asm_b2(0x41, 0x18);
        asm_test_rax();
        asm_jcc(CC_NE, sized);
        asm_movabs_rax(T0_ARENA_SIZE);
        asm_b2(0x48, 0x89);
        asm_b2(0x41, 0x18);
        asm_bind(sized);
    } else {
        asm_movabs_rax(T0_ARENA_SIZE);
    }
    asm_call(l_mmap);
    asm_pop_rdx();
    asm_movabs_rcx(rt_vars);
    asm_b3(0x48, 0x89, 0x01);
    if rs_used {
        // mov rcx, [rcx + 24]
        asm_b2(0x48, 0x8b);
        asm_b2(0x49, 0x18);
    } else {
        asm_movabs_rcx(T0_ARENA_SIZE);
    }
    asm_b2(0x48, 0x8d);
    asm_b2(0x34, 0x08);
    asm_movabs_rcx(rt_vars);
    asm_b2(0x48, 0x89);
    asm_b2(0x71, 0x08);
    asm_bind(have);
    asm_b3(0x48, 0x89, 0xc6);
    asm_b3(0x48, 0x01, 0xd6);
    asm_jcc(CC_B, t0_g_trap);
    asm_b2(0x48, 0x3b);
    asm_b2(0x71, 0x08);
    asm_jcc(ASM_CC_A, t0_g_trap);
    asm_b3(0x48, 0x89, 0x31);
    asm_ret();
    // argv: rdi = i, rsi = destination, rdx = cap -> rax = bytes copied.
    let top = asm_label();
    let done = asm_label();
    asm_bind(l_argv);
    asm_movabs_rcx(rt_vars + 16);
    asm_b3(0x48, 0x8b, 0x09);
    asm_b3(0x48, 0x8b, 0x01);
    asm_b3(0x48, 0x39, 0xc7);
    asm_jcc(CC_AE, t0_g_trap);
    asm_b3(0x4c, 0x8b, 0x44);
    asm_b2(0xf9, 0x08);
    asm_b2(0x31, 0xc0);
    asm_bind(top);
    asm_b3(0x45, 0x0f, 0xb6);
    asm_b2(0x0c, 0x00);
    asm_b3(0x45, 0x85, 0xc9);
    asm_jcc(CC_E, done);
    asm_b3(0x48, 0x39, 0xd0);
    asm_jcc(CC_AE, t0_g_trap);
    asm_b3(0x44, 0x88, 0x0c);
    asm_byte(0x06);
    asm_b2(0x48, 0x83);
    asm_b2(0xc0, 0x01);
    asm_jmp(top);
    asm_bind(done);
    asm_ret();
    return 0;
}

// Gen::program: _start, the trap, the runtime, every function, fixups.
fn gen_program() -> u64 {
    t0_g_trap = asm_label();
    l_arena = asm_label();
    l_mmap = asm_label();
    l_argv = asm_label();
    // _start: save the initial rsp (only with the runtime); rax = main();
    // exit(rax); then the trap and the runtime routines.
    if rt_used {
        asm_movabs_rcx(rt_vars + 16);
        asm_b3(0x48, 0x89, 0x21);
    }
    if cy_used {
        // The carry register starts at 0: xor r11d, r11d.
        asm_b3(0x45, 0x31, 0xdb);
    }
    asm_start(fn_label[S_MAIN], t0_g_trap);
    if rt_used {
        gen_runtime();
    }
    let i = 0;
    while i < n_fl fuel MAX_FN {
        gen_func(i);
        i = i + 1;
    }
    asm_finish();
    return 0;
}

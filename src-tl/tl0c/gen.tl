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
            asm_frame_load(d - 1);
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
            gen_value(k);
            asm_push_rax();
            gen_value(gen_expr(lv + 1));
            asm_bin_operands();
            gen_op(op);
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

// A call after "(": an intrinsic or a function; rax = its result.
fn gen_call(n: u64) -> u64 {
    // 0 a function, 1 one argument, 2 two (rax, rcx), 3 (x, buf, y, z), 4 argc,
    // 5 three pushed (mprotect, call2), 6 seven pushed (syscall6), 7 a buffer
    // (bufaddr).
    let kind = 0;
    if fn_def[n] != 0 && n >= S_ARENA_RESERVE && n <= S_NW_LAST {
        // A program's own function wins over a post-seed intrinsic.
        kind = 0;
    } else if n == S_NOT || n == S_ARENA_RESERVE {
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
    while eat_p(P_RP) == 0 fuel MAX_TOK {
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
        asm_bin_operands();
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
            asm_pop_rdx();
            asm_pop_rcx();
            asm_pop_rax();
            asm_b2(0x48, 0x83);
            asm_b2(0xfa, 0x01);
            asm_jcc(ASM_CC_A, t0_g_trap);
            asm_b2(0xd1, 0xea);
            if n == S_ADC {
                asm_b3(0x48, 0x11, 0xc8);
            } else {
                asm_b3(0x48, 0x19, 0xc8);
            }
            asm_b3(0x0f, 0x92, 0xc2);
            asm_b3(0x0f, 0xb6, 0xd2);
            asm_movabs_rcx(cy_addr);
            asm_b3(0x48, 0x89, 0x11);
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
            asm_movabs_rcx(cy_addr);
            asm_b3(0x48, 0x8b, 0x01);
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
    asm_test_rax();
    asm_jcc(CC_E, f);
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
    asm_frame_store(fd);
    let head = asm_label();
    let end = asm_label();
    asm_bind(head);
    gen_value(gen_expr(1));
    want_kw(S_FUEL);
    tp = tp + 1;
    asm_test_rax();
    asm_jcc(CC_E, end);
    asm_fuel_step(fd, t0_g_trap);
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
        asm_frame_store(d);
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
                asm_frame_store(d - 1);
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
    tp = fl_tok[i];
    asm_bind(fn_label[s]);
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
    n_slots = 0;
    max_slots = 0;
    gen_block();
    asm_movabs_rax(0);
    asm_bind(g_ret);
    asm_epilogue();
    asm_patch_i32(frame_at, asm_frame_size(max_slots));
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
        // The size: [rt_vars + 24] (arena_reserve's), 16 GiB when 0, kept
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

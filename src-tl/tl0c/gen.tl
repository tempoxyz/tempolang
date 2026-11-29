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
// Token limits as one token, for loop conditions the checker reads.
const T0_TOK1 = MAX_TOK - 1;
const T0_TOK2 = MAX_TOK - 2;
const MAX_LOOPS = 65536;
const T0_ARENA_SIZE = 17179869184;

var r_sym: u64;
// The code length right after the last comparison's movzx, and its cc.
var t0_cc_end: u64;
var t0_cc: u64;
// The code length right after the last store of rax to a local, and the
// local's displacement: a load of that local right there is dropped when
// no label was bound there (rax still holds it).
var t0_st_end: u64;
var t0_st_d: u64;
var r_ty: u64;

var t0_g_trap: u64;
var g_ret: u64;
// A leaf (a function whose body, inlined bodies included, makes no call
// and reads no calldepth()): pass 1 notes any call in t0_ncall, and pass 2
// gives a leaf the depth check alone (t0_leaf), without the increment and
// the epilogue's decrement: the same trap at the same depth.
var t0_ncall: u64;
var t0_leaf: u64;
// The inlined calls' depth guards: r10 holds the same depth all through a
// function's body (a real call gives it back), so pass 1 notes the deepest
// inline level a guard asks for (t0_ilx) and pass 2 folds them all into the
// prologue's compare (t0_depth_guard, il_guard emits none then): a call at
// the depth limit traps at its entry instead of at the inlined call, never
// deeper. ~42k guards were 5% of the follower's instructions.
var t0_ilx: u64;
var t0_ilh: u64;              // pass 2: the guards are in the prologue
var l_arena: u64;
var l_mmap: u64;
var l_argv: u64;

// Locals in scope (symbol, frame displacement as an i32), newest last.
var loc_sym: [u64; MAX_LOC];
var loc_disp: [u64; MAX_LOC];
@capacity(MAX_LOC, fatal) var n_loc: u64;
var n_slots: u64;
var max_slots: u64;
// Enclosing loops innermost last: continue target (head), break target.
var loop_head: [u64; MAX_LOOPS];
var loop_end: [u64; MAX_LOOPS];
@capacity(MAX_LOOPS, fatal) var n_loops: u64;

// A local's displacement + 1, or 0 when s is not a local.
@total fn gen_local(s: u64) -> u64 {
    let i = n_loc;
    if i > MAX_LOC {
        fail_at(1, 0);
    }
    let k = 0;
    while k < MAX_LOC && i > il_lb && i <= MAX_LOC fuel MAX_LOC {
        k = k + 1;
        i = i - 1;
        if loc_sym[i] == s {
            let d = loc_disp[i];
            if d >= T0_U64_MAX {
                fail_at(1, 0);
            }
            return d + 1;
        }
    }
    return 0;
}

@total fn gen_push_local(s: u64, d: u64) -> u64 {
    if n_loc == MAX_LOC {
        t0_lim(10);
    }
    loc_sym[n_loc] = s;
    loc_disp[n_loc] = d;
    n_loc = n_loc + 1;
    return 0;
}

// rt_vars + k (the runtime's words lie in the data segment).
@total fn t0_rt_at(k: u64) -> u64 {
    let r = rt_vars;
    if r >= T0_DATA_BASE + T0_MAX_DATA || k > 4096 {
        fail_at(1, 0);
    }
    return r + k;
}

// x86-64 frame slots are 8 bytes: past this count 8 * n would wrap.
const T0_SLOT_MAX = 2305843009213693951;

@total fn gen_slot() -> u64 {
    let ns = n_slots;
    if ns >= T0_SLOT_MAX {
        fail_at(1, 0);
    }
    let n1 = ns + 1;
    n_slots = n1;
    if n1 > max_slots {
        max_slots = n1;
    }
    return asm_neg32(8 * n1);
}

// ---- locals in registers ----
// Each function is compiled twice. The first pass (rc_mode 1) only counts
// the accesses to every frame slot and parameter, weighted by loop depth;
// its code is thrown away (asm_len, labels and fixups rewound). The second
// keeps the RC_NREG hottest of them in rbx, r12-r15, r8, r9, r11 for the
// whole function: saved to extra frame slots after the prologue and restored
// at the ret label, parameters loaded once. tl0 locals have no address and
// calls cannot reach the caller's frame, so a local never needs writing
// back; tl0c functions save what they use, syscalls keep these registers,
// and call2 (foreign code) is wrapped in push/pop. Every place that touched
// a local's [rbp + disp32] goes through t0_loc_*.

const RC_SLOTS = 8192;
const RC_N = 8448;
const RC_NREG = 8;
var rc_mode: u64;
var rc_cnt: [u64; RC_N];
var rc_reg: [u8; RC_N];
var rc_list: [u64; RC_N];
var rc_n: u64;
var rc_used: [u64; 16];
@capacity(RC_NREG, drop) var rc_nused: u64;
// Pass 2: the frame slots pass 1 found; the saved registers go after them.
var rc_save_base: u64;

// The counter index of displacement d (slots 1.., then parameters), or RC_N.
@total fn rc_key(d: u64) -> u64 {
    if d >= 0x80000000 {
        if d > 0x100000000 {
            fail_at(1, 0);
        }
        let k = (0x100000000 - d) / 8;
        if k < RC_SLOTS {
            return k;
        }
        return RC_N;
    }
    if d < 16 {
        fail_at(1, 0);
    }
    let k = (d - 16) / 8;
    if k < RC_N - RC_SLOTS {
        return RC_SLOTS + k;
    }
    return RC_N;
}

// The register (number + 1) holding the local at d, or 0 (counts it in the
// first pass).
@total fn rc_use(d: u64) -> u64 {
    let k = rc_key(d);
    if k == RC_N {
        return 0;
    }
    if rc_mode == 1 {
        let sh = n_loops;         // 2x per enclosing loop
        if sh > 30 {
            sh = 30;
        }
        if rc_cnt[k] == 0 {
            let n = rc_n;
            if n >= RC_N {
                fail_at(1, 0);
            }
            rc_list[n] = k;
            rc_n = n + 1;
        }
        let c = rc_cnt[k];
        if c >= SF_INF {
            fail_at(1, 0);
        }
        rc_cnt[k] = c + (1 << sh);
        return 0;
    }
    return rc_reg[k];
}

// rax = the local at d.
@total fn t0_loc_load(d: u64) -> u64 {
    if t0_st_end != 0 && t0_st_end == asm_len && t0_st_d == d && asm_bound_at != asm_len + 1 {
        return 0;
    }
    let r = rc_use(d);
    if r == 0 {
        asm_frame_load(d);
        return 0;
    }
    r = r - 1;
    asm_rex(1, r, 0);
    asm_byte(0x89);
    asm_byte(0xc0 | ((r & 7) << 3));
    t0_rl_end = asm_len;
    t0_rl_r = r;
    return 0;
}

// Where t0_loc_load's mov rax, r (a local in register r) ended, and r.
var t0_rl_end: u64;
var t0_rl_r: u64;

// asm_len after a store intrinsic's mov rax, rcx (its value).
var t0_sv_end: u64;
// rax = v (a number or const); a store right after takes v itself.
var t0_im_end: u64;
var t0_im_v: u64;
// Where a "+ C" the checks proved (add rax, imm32 without its jb trap,
// t0_gen_op_simple) ended: a load64 / load8 / store64 / store8 right after
// it takes C as its displacement instead (t0_ad_take).
var t0_ad_end: u64;
// After t0_ad_take: the register + 1 the address's base is in when the add
// came right after t0_loc_load's mov rax, r (dropped too), else 0 (rax).
var t0_ad_r: u64;
@total fn t0_imm(v: u64) -> u64 {
    asm_mov_imm(RAX, v);
    t0_ub_set(v);
    t0_im_end = 0;
    if v < 0x80000000 {
        t0_im_end = asm_len;
        t0_im_v = v;
    }
    return 0;
}

// The local at d = rax.
@total fn t0_loc_store(d: u64) -> u64 {
    let r = rc_use(d);
    if t0_im_end != 0 && t0_im_end == asm_len && asm_bound_at != asm_len + 1 && asm_len >= 5 && asm_code[asm_len - 5] == 0xb8 {
        // rax = imm32 just before (5 bytes): mov the local, imm32 instead,
        // and rax holds nothing known.
        asm_len = asm_len - 5;
        t0_im_end = 0;
        t0_ub_end = 0;
        t0_st_end = 0;
        if r == 0 {
            asm_b3(0x48, 0xc7, 0x85);
            asm_u32(d);
            asm_u32(t0_im_v);
        } else {
            asm_mov_imm(r - 1, t0_im_v);
        }
        return 0;
    }
    if r == 0 {
        asm_frame_store(d);
    } else {
        r = r - 1;
        asm_rex(1, 0, r);
        asm_byte(0x89);
        asm_byte(0xc0 | (r & 7));
    }
    t0_st_end = asm_len;
    t0_st_d = d;
    return 0;
}

// mul the local at d (rdx:rax = rax * it); the high half traps: jc.
@total fn t0_loc_mul(d: u64) -> u64 {
    let r = rc_use(d);
    if r == 0 {
        asm_b3(0x48, 0xf7, 0xa5);
        asm_u32(d);
    } else {
        r = r - 1;
        asm_rex(1, 0, r);
        asm_byte(0xf7);
        asm_byte(0xe0 | (r & 7));
    }
    if t0_nc == 0 {
        asm_jcc(CC_B, t0_g_trap);
    }
    return 0;
}

// eax = the low 32 bits of the local at d (rax = local & 0xffffffff).
@total fn t0_loc_load32(d: u64) -> u64 {
    let r = rc_use(d);
    if r == 0 {
        asm_b2(0x8b, 0x85);
        asm_u32(d);
        return 0;
    }
    r = r - 1;
    asm_rex(0, r, 0);
    asm_byte(0x89);
    asm_byte(0xc0 | ((r & 7) << 3));
    return 0;
}

// op rax, the local at d (op one of the REX.W r64, r/m64 opcodes).
@total fn t0_loc_op(op: u64, d: u64) -> u64 {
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
@total fn t0_loc_rcx(d: u64) -> u64 {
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

// A loop's fuel step on the counter at d: 0 traps (sub 1 borrows: jb), else -1.
@total fn t0_loc_fuel(d: u64) -> u64 {
    let r = rc_use(d);
    if r == 0 {
        // sub qword [rbp + d], 1
        asm_b3(0x48, 0x83, 0xad);
        asm_u32(d);
        asm_byte(1);
    } else {
        // sub r, 1
        r = r - 1;
        asm_rex(1, 0, r);
        asm_byte(0x83);
        asm_byte(0xe8 | (r & 7));
        asm_byte(1);
    }
    asm_jcc(CC_B, t0_g_trap);
    return 0;
}

// mov [rbp + d], r (save 1) or mov r, [rbp + d] (save 0).
@total fn rc_frame_reg(save: u64, r: u64, d: u64) -> u64 {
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
// Register j of rbx, r12, r13, r14, r15, r8, r9, r10 (the depth), r11.
@total fn rc_vol_reg(j: u64) -> u64 {
    if j == 0 {
        return 3;
    }
    if j < 5 {
        return 11 + j;
    }
    return j + 3;
}
@total fn rc_save_vol(push: u64, full: u64) -> u64 {
    let first = 5;
    if full {
        first = 0;
    }
    let i = 0;
    let n = 9 - first;
    while i < n && i < 9 fuel 9 {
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
@total fn rc_assign() -> u64 {
    rc_nused = 0;
    // A leaf with no intrinsic that clobbers registers (t0_vol) keeps its
    // two hottest in rsi and rdi: no caller keeps a local there across a
    // call, so they are not saved (exit's mov rdi does not return).
    let nf = 2;
    if t0_leaf && t0_vol == 0 {
        nf = 0;
    }
    let it = 0;
    while rc_nused < RC_NREG && it < 10 fuel 10 {
        it = it + 1;
        let best = RC_N;
        let bc = 3;
        let i = 0;
        while i < rc_n && i < RC_N fuel RC_N {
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
        if nf < 2 {
            rc_reg[best] = 7 + nf;
            nf = nf + 1;
            continue;
        }
        // rbx, r12-r15, then r8, r9, and r11 unless it holds the carry.
        if rc_nused == 7 && cy_used {
            break;
        }
        let r = 3;
        if rc_nused > 0 && rc_nused < 5 {
            r = 11 + rc_nused;
        } else if rc_nused >= 5 {
            r = rc_nused + 3 + (rc_nused == 7);
        }
        rc_reg[best] = r + 1;
        rc_used[rc_nused] = r;
        rc_nused = rc_nused + 1;
    }
    return 0;
}

// The function calls an intrinsic that clobbers r8-r11 (and rsi, rdi).
var t0_vol: u64;

@total fn rc_clear() -> u64 {
    let i = 0;
    while i < rc_n && i < RC_N fuel RC_N {
        let k = rc_list[i];
        if k >= RC_N {
            fail_at(1, 0);
        }
        rc_cnt[k] = 0;
        rc_reg[k] = 0;
        i = i + 1;
    }
    rc_n = 0;
    rc_nused = 0;
    return 0;
}

// rax = the address of global s (Gen::place on a name); its type.
@total fn gen_place_global(s: u64) -> u64 {
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    if gv_def[s] == 0 {
        t0_fail(30);
    }
    if gv_addr[s] < 0x7fff0000 {
        // lea rax, [disp32]: folds into a load or store (t0_lea).
        t0_lea(16, 16, 0, gv_addr[s]);
    } else {
        if s >= SYM_CAP {
            fail_at(1, 0);
        }
        asm_mov_imm(RAX, gv_addr[s]);
    }
    return gv_ty[s];
}

@total fn gen_load(t: u64) -> u64 {
    if t >= MAX_TY {
        fail_at(1, 0);
    }
    let k = ty_kind[t];
    if t0_ea_end != 0 && t0_ea_end == asm_len && (k == TYK_U64 || k == TYK_U8) {
        // Fold the element address's lea into the load.
        asm_len = t0_ea_at;
        t0_ea_end = 0;
        if k == TYK_U64 {
            t0_ea_emit(1, 0x8b, 0, 0, t0_ea_b, t0_ea_i, t0_ea_s, t0_ea_d);
        } else {
            t0_ea_emit(0, 0x0f, 0xb6, 0, t0_ea_b, t0_ea_i, t0_ea_s, t0_ea_d);
            t0_ub_set(255);
        }
        return 0;
    }
    if k == TYK_U64 {
        asm_load_rax_mrax();
    } else if k == TYK_U8 {
        asm_movzx_eax_mrax();
        t0_ub_set(255);
    } else {
        t0_fail(35);
    }
    return 0;
}

// ---- global scalars ----
// A global u64 or u8 (not an array or struct) whose address fits a disp32 is
// read and written as [disp32] (mod 00, SIB 25) instead of movabs rax, its
// address, then [rax]: the same bytes moved, one instruction fewer.

// For a name that is not a local or const: 1 a global u64, 2 a global u8,
// at an address below 2^31; else 0.
@total fn t0_gscalar(s: u64) -> u64 {
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    if s <= S_CONTINUE || gv_def[s] == 0 || gv_addr[s] >= 0x7ffffff0 {
        return 0;
    }
    let gt = gv_ty[s];
    if gt >= MAX_TY {
        fail_at(1, 0);
    }
    let k = ty_kind[gt];
    if k == TYK_U64 {
        return 1;
    }
    if k == TYK_U8 {
        return 2;
    }
    return 0;
}

// rax (dst 0) or rcx (dst 1) = the global scalar of kind g at address a.
@total fn t0_gload(dst: u64, g: u64, a: u64) -> u64 {
    if g == 1 {
        asm_b3(0x48, 0x8b, 0x04 | (dst << 3));
    } else {
        asm_b3(0x0f, 0xb6, 0x04 | (dst << 3));
    }
    asm_byte(0x25);
    asm_u32(a);
    return 0;
}

// Finish a lazy result as a value in rax.
@total fn gen_value(k: u64) -> u64 {
    if k == T0_K_NAME {
        let s = r_sym;
        let d = gen_local(s);
        if d != 0 {
            t0_loc_load(d - 1);
            let u = t0_bm_get(d - 1);
            if u != T0_NOB {
                t0_ub_set(u);
            }
            return 0;
        }
        if s >= SYM_CAP {
            fail_at(1, 0);
        }
        if cn_def[s] {
            t0_imm(cn_val[s]);
            return 0;
        }
        let g = t0_gscalar(s);
        if g != 0 {
            t0_gload(0, g, gv_addr[s]);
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
@total fn gen_to_place(k: u64) -> u64 {
    if k == T0_K_NAME {
        return gen_place_global(r_sym);
    }
    if k != K_PLACE {
        t0_fail(34);
    }
    return r_ty;
}

// ---- array indexing ----
// a[i] checks i < N (N the array's static length) and forms the element's
// address, folded into the load when the place is read. The check is
// dropped only where i < N is proven at compile time:
//   - i is a number or const below N;
//   - i's value has a known upper bound below N (t0_ub: from literals,
//     consts, u8 loads, load8, & % / >> + - * | ^ of bounded operands,
//     and locals' bounds below);
//   - i is a local with a known bound (t0_bm: "let x = e" or "x = e" with e
//     bounded, a conjunct x < C / x <= C / x == C of an enclosing while or
//     if condition or of the left of &&, x < C after "if x >= C" whose
//     block always leaves by return, break or continue, and x * m + c < N
//     after a passed check of a[x * m + c]).
// A local's bound is a compile-time stack (bm_*) of (frame displacement,
// bound) pairs, newest first: an assignment without a bound pushes "none";
// a while first drops the bounds of every local named on the left of "="
// in its condition or body (their values change around the back edge),
// and its body's and an if branch's pushes are undone when they end, a
// local the branch marked keeping the larger of its two bounds. Code is
// compiled in source order, so a mark reaches only code its cause
// dominates. tl0 locals have no address and calls cannot reach the
// caller's frame, so nothing else changes them.
//
// The element address is a lea (t0_lea) that the load, the store or a
// field's offset folds into: a[i] is mov rax, [a + i * 8] with i in its
// register; a store of a lone value goes through rdx without push / pop.

const T0_NOB = 18446744073709551615;
const BM_N = 16384;
var t0_ub: u64;
var t0_ub_end: u64;
var bm_d: [u64; BM_N];
var bm_u: [u64; BM_N];
// trusted: marks are restored from saved copies of bm_n (t0_bm_join and
// the loop exits), which the prover does not follow.
@capacity(BM_N, trusted) var bm_n: u64;
var bm_off: u64;
// The last statement of the block just compiled always leaves it.
var t0_exit: u64;
// The last lea of an element address (asm_len after it, where it starts,
// and its base, index, scale and disp), for gen_load to fold.
var t0_ea_end: u64;
@capacity(ASM_CAP, drop) var t0_ea_at: u64;
var t0_ea_b: u64;
var t0_ea_i: u64;
var t0_ea_s: u64;
var t0_ea_d: u64;

// rax's value is at most v (until the next byte is emitted).
@total fn t0_ub_set(v: u64) -> u64 {
    t0_ub = v;
    t0_ub_end = asm_len;
    return 0;
}

// An upper bound of rax's value, or T0_NOB.
@total fn t0_ub_get() -> u64 {
    if t0_ub_end != 0 && t0_ub_end == asm_len {
        return t0_ub;
    }
    return T0_NOB;
}

@total fn t0_min(a: u64, b: u64) -> u64 {
    if a < b {
        return a;
    }
    return b;
}

// The bound of l op r for operand bounds lu and ru (ri: r is exactly ru).
@total fn t0_ub_op(op: u64, lu: u64, ru: u64, ri: u64) -> u64 {
    if op == P_AMP {
        return t0_min(lu, ru);
    }
    if op == P_PCT {
        if ru != T0_NOB && ru > 0 {
            return t0_min(lu, ru - 1);
        }
        return lu;
    }
    if op == P_SLASH && ri && ru > 0 {
        return lu / ru;
    }
    if op == P_SLASH || op == P_MINUS {
        return lu;
    }
    if op == P_SHR {
        if ri && ru < 64 {
            return lu >> ru;
        }
        return lu;
    }
    if lu == T0_NOB || ru == T0_NOB {
        return T0_NOB;
    }
    // The sum and product below fit: wadd and wmul do not wrap there.
    if op == P_PLUS {
        if lu <= T0_NOB - ru {
            return wadd(lu, ru);
        }
        return T0_NOB;
    }
    if op == P_STAR {
        if lu == 0 || ru <= T0_NOB / lu {
            return wmul(lu, ru);
        }
        return T0_NOB;
    }
    if op == P_PIPE || op == P_CARET {
        let m = lu | ru;
        m = m | (m >> 1);
        m = m | (m >> 2);
        m = m | (m >> 4);
        m = m | (m >> 8);
        m = m | (m >> 16);
        m = m | (m >> 32);
        return m;
    }
    return T0_NOB;
}

// After rax = l op r: record its bound when known.
@total fn t0_ub_fin(op: u64, lu: u64, ru: u64, ri: u64) -> u64 {
    let u = t0_ub_op(op, lu, ru, ri);
    if u != T0_NOB {
        t0_ub_set(u);
    }
    return 0;
}

// The bound of the local at d among the first top marks, or T0_NOB.
@total fn t0_bm_at(top: u64, d: u64) -> u64 {
    if bm_off {
        return T0_NOB;
    }
    let i = top;
    let k = 0;
    while k < BM_N && i > 0 && i <= BM_N fuel BM_N {
        k = k + 1;
        i = i - 1;
        if bm_d[i] == d {
            return bm_u[i];
        }
    }
    return T0_NOB;
}

@total fn t0_bm_get(d: u64) -> u64 {
    if bm_n == 0 {
        return T0_NOB;
    }
    return t0_bm_at(bm_n, d);
}

// The local at d now holds a value at most u (T0_NOB: unknown).
@total fn t0_bm_set(d: u64, u: u64) -> u64 {
    if u == T0_NOB && t0_bm_get(d) == T0_NOB {
        return 0;
    }
    if bm_n == BM_N {
        // Out of room: forget every bound for the rest of the function.
        bm_off = 1;
        return 0;
    }
    bm_d[bm_n] = d;
    bm_u[bm_n] = u;
    bm_n = bm_n + 1;
    return 0;
}

// After a branch that falls through to where its skipping path joins it:
// undo its marks (from s0; those from s1 on are its body's), a local the
// body marked keeping the larger of its bounds at s0 and at the body's end.
@total fn t0_bm_join(s0: u64, s1: u64) -> u64 {
    let e = bm_n;
    let m = e;
    let j = s1;
    while j < e && j < BM_N fuel BM_N {
        let d = bm_d[j];
        let u0 = t0_bm_at(s0, d);
        if u0 != T0_NOB {
            let ue = t0_bm_at(e, d);
            if ue > u0 {
                if m >= BM_N {
                    bm_off = 1;
                    return 0;
                }
                bm_d[m] = d;
                bm_u[m] = ue;
                m = m + 1;
            }
        }
        j = j + 1;
    }
    j = e;
    let n = s0;
    while j < m && j < BM_N && n < BM_N fuel BM_N {
        bm_d[n] = bm_d[j];
        bm_u[n] = bm_u[j];
        n = n + 1;
        j = j + 1;
    }
    bm_n = n;
    return 0;
}

// A while's condition and body, tokens [a, b): drop the bound of every
// local named before a "=".
@total fn t0_bm_loop(a: u64, b: u64) -> u64 {
    if bm_n == 0 {
        return 0;
    }
    let i = a;
    while i < b && i < T0_TOK1 fuel MAX_TOK {
        if tok_kind[i] == TK_IDENT && tok_kind[i + 1] == TK_P && tok_val[i + 1] == P_EQ {
            let d = gen_local(tok_val[i]);
            if d != 0 {
                t0_bm_set(d - 1, T0_NOB);
            }
        }
        i = i + 1;
    }
    return 0;
}

// The token after the block starting at token t ("{"). A "}" before any
// "{" is a malformed block (error 10), not a depth to go below zero.
@total fn t0_block_end(t: u64) -> u64 {
    let depth = 0;
    let i = t;
    while i < MAX_TOK && tok_kind[i] != TK_EOF fuel MAX_TOK {
        if depth >= MAX_TOK {
            fail_at(1, 0);
        }
        if tok_kind[i] == TK_P {
            if tok_val[i] == P_LB {
                depth = depth + 1;
            } else if tok_val[i] == P_RB {
                if depth == 0 {
                    t0_fail(10);
                }
                depth = depth - 1;
                if depth == 0 {
                    return i + 1;
                }
            }
        }
        i = i + 1;
    }
    if i >= MAX_TOK {
        fail_at(1, 0);
    }
    return i;
}

// The value of token t if it is a number or const, with t0_cv_ok set.
var t0_cv_ok: u64;
@total fn t0_cval(t: u64) -> u64 {
    t0_cv_ok = 0;
    if t >= MAX_TOK {
        fail_at(1, 0);
    }
    if tok_kind[t] == TK_NUM {
        t0_cv_ok = 1;
        return tok_val[t];
    }
    let s = tok_val[t];
    if tok_kind[t] == TK_IDENT && s > S_CONTINUE && gen_local(s) == 0 {
        if s >= SYM_CAP {
            fail_at(1, 0);
        }
        if cn_def[s] {
            t0_cv_ok = 1;
            return cn_val[s];
        }
    }
    return 0;
}

// Tokens [a, a + 3) as x op C or C op x with x a local: x's displacement
// + 1 (0 if not), with t0_cmp_c = C and t0_cmp_op = op as if x were left.
var t0_cmp_c: u64;
var t0_cmp_op: u64;
@total fn t0_cmp3(a: u64) -> u64 {
    if a >= MAX_TOK - 1 {
        fail_at(1, 0);
    }
    if tok_kind[a + 1] != TK_P {
        return 0;
    }
    let op = tok_val[a + 1];
    if t0_op_cc(op) == 99 {
        return 0;
    }
    let x = a;
    let c = a + 2;
    if a >= MAX_TOK {
        fail_at(1, 0);
    }
    if tok_kind[a] != TK_IDENT || tok_val[a] <= S_CONTINUE || gen_local(tok_val[a]) == 0 {
        x = a + 2;
        c = a;
        if op == P_LT {
            op = P_GT;
        } else if op == P_GT {
            op = P_LT;
        } else if op == P_LE {
            op = P_GE;
        } else if op == P_GE {
            op = P_LE;
        }
    }
    if x >= MAX_TOK {
        fail_at(1, 0);
    }
    if tok_kind[x] != TK_IDENT || tok_val[x] <= S_CONTINUE {
        return 0;
    }
    let d = gen_local(tok_val[x]);
    if d == 0 {
        return 0;
    }
    t0_cmp_c = t0_cval(c);
    if t0_cv_ok == 0 {
        return 0;
    }
    t0_cmp_op = op;
    return d;
}

// Mark the bounds a true x < C or x <= C gives (x the local d - 1).
fn t0_bm_lt(d: u64, op: u64, c: u64) -> u64 {
    let u = T0_NOB;
    if op == P_LT && c > 0 {
        u = c - 1;
    } else if op == P_LE || op == P_EQEQ {
        u = c;
    }
    if u != T0_NOB {
        t0_bm_set(d - 1, t0_min(u, t0_bm_get(d - 1)));
    }
    return 0;
}

// A true condition, tokens [a, b): mark the bounds of its top-level
// conjuncts of the form x < C or x <= C.
@total fn t0_cond_marks(a: u64, b: u64) -> u64 {
    let depth = 0;
    let i = a;
    if b >= MAX_TOK {
        fail_at(1, 0);
    }
    if a >= MAX_TOK {
        // a > b: both scans are empty.
        return 0;
    }
    while i < b fuel MAX_TOK {
        if depth >= MAX_TOK {
            fail_at(1, 0);
        }
        if tok_kind[i] == TK_P {
            let v = tok_val[i];
            if v == P_LP || v == P_LS {
                depth = depth + 1;
            } else if v == P_RP || v == P_RS {
                if depth == 0 {
                    fail_at(1, 0);
                }
                depth = depth - 1;
            } else if v == P_OROR && depth == 0 {
                return 0;
            }
        }
        i = i + 1;
    }
    let cs = a;
    i = a;
    depth = 0;
    while i <= b fuel MAX_TOK {
        let end = i == b;
        if depth >= MAX_TOK {
            fail_at(1, 0);
        }
        if end == 0 && tok_kind[i] == TK_P {
            let v = tok_val[i];
            if v == P_LP || v == P_LS {
                depth = depth + 1;
            } else if v == P_RP || v == P_RS {
                if depth == 0 {
                    fail_at(1, 0);
                }
                depth = depth - 1;
            } else if v == P_ANDAND && depth == 0 {
                end = 1;
            }
        }
        if end {
            // cs <= i + 1 <= b + 1 always; the first test lets the checker
            // see cs + 3 fit.
            if cs < MAX_TOK && i == cs + 3 {
                let d = t0_cmp3(cs);
                if d != 0 {
                    t0_bm_lt(d, t0_cmp_op, t0_cmp_c);
                }
            }
            cs = i + 1;
        }
        i = i + 1;
    }
    return 0;
}

// The first "{" at or after token t (none occurs inside an expression).
@total fn t0_find_lb(t: u64) -> u64 {
    let i = t;
    while i < MAX_TOK && !(tok_kind[i] == TK_P && tok_val[i] == P_LB) fuel MAX_TOK {
        if tok_kind[i] == TK_EOF {
            return i;
        }
        i = i + 1;
    }
    if i >= MAX_TOK {
        fail_at(1, 0);
    }
    return i;
}

// op reg, [base + idx * 2^sc + disp32]: opcode o1 (o2 != 0: o1 o2), REX.W
// w; base and idx 16 for none (never rsp, rbp, r12 or r13 as base).
@total fn t0_ea_emit(w: u64, o1: u64, o2: u64, reg: u64, b: u64, ix: u64, sc: u64, disp: u64) -> u64 {
    let rex = 0x40 | (w << 3) | ((reg >> 3) << 2);
    if ix != 16 {
        rex = rex | ((ix >> 3) << 1);
    }
    if b != 16 {
        rex = rex | (b >> 3);
    }
    if rex != 0x40 {
        asm_byte(rex);
    }
    asm_byte(o1);
    if o2 != 0 {
        asm_byte(o2);
    }
    let r3 = (reg & 7) << 3;
    if ix == 16 && b != 16 {
        if disp == 0 {
            asm_byte(r3 | (b & 7));
        } else {
            asm_byte(0x80 | r3 | (b & 7));
            asm_u32(disp);
        }
        return 0;
    }
    let xi = 4;
    if ix != 16 {
        xi = ix & 7;
    }
    let bb = 5;
    let md = 0;
    if b != 16 {
        bb = b & 7;
        if disp != 0 {
            md = 0x80;
        }
    }
    asm_byte(md | r3 | 4);
    asm_byte((sc << 6) | (xi << 3) | bb);
    if b == 16 || disp != 0 {
        asm_u32(disp);
    }
    return 0;
}

// rax = base + idx * 2^sc + disp (base rax, rcx or 16 none), foldable.
@total fn t0_lea(b: u64, ix: u64, sc: u64, disp: u64) -> u64 {
    if b == 0 && ix == 16 && disp == 0 {
        return 0;
    }
    t0_ea_at = asm_len;
    t0_ea_emit(1, 0x8d, 0, 0, b, ix, sc, disp);
    t0_ea_end = asm_len;
    t0_ea_b = b;
    t0_ea_i = ix;
    t0_ea_s = sc;
    t0_ea_d = disp;
    return 0;
}

// The index at token t, through its "]", as x * m + c (x a local, m and c
// numbers or consts, "* m" optional, "+ c" repeated): x's displacement + 1
// (0 when not of this form), t0_af_m = m, t0_af_c = c.
var t0_af_m: u64;
var t0_af_c: u64;
@total fn t0_affine(t: u64) -> u64 {
    if t >= MAX_TOK {
        fail_at(1, 0);
    }
    if tok_kind[t] != TK_IDENT || tok_val[t] <= S_CONTINUE {
        return 0;
    }
    let d = gen_local(tok_val[t]);
    if d == 0 {
        return 0;
    }
    let m = 1;
    let c = 0;
    if t >= MAX_TOK - 2 {
        fail_at(1, 0);
    }
    let i = t + 1;
    if tok_kind[i] == TK_P && tok_val[i] == P_STAR {
        m = t0_cval(i + 1);
        if t0_cv_ok == 0 || m == 0 {
            return 0;
        }
        i = i + 2;
    }
    while i < T0_TOK2 && tok_kind[i] == TK_P && tok_val[i] == P_PLUS fuel MAX_TOK {
        let v = t0_cval(i + 1);
        if t0_cv_ok == 0 || v > T0_NOB - c {
            return 0;
        }
        // c + v fits: wadd does not wrap.
        c = wadd(c, v);
        i = i + 2;
    }
    if i >= MAX_TOK {
        fail_at(1, 0);
    }
    if tok_kind[i] != TK_P || tok_val[i] != P_RS {
        return 0;
    }
    t0_af_m = m;
    t0_af_c = c;
    return d;
}

// The bound of x * m + c from x's (the local d - 1) bound, or T0_NOB.
fn t0_ub_bound(d: u64, m: u64, c: u64) -> u64 {
    return t0_ub_op(P_PLUS, t0_ub_op(P_STAR, t0_bm_get(d - 1), m, 1), c, 1);
}

// After a passed check that x * m + c < n (x the local d - 1): x's bound.
@total fn t0_bm_learn(d: u64, m: u64, c: u64, n: u64) -> u64 {
    if d == 0 || n == 0 {
        return 0;
    }
    let n1 = n - 1;
    if c > n1 {
        return 0;
    }
    if m == 0 {
        fail_at(1, 0);
    }
    let u = (n1 - c) / m;
    let old = t0_bm_get(d - 1);
    if u < old {
        t0_bm_set(d - 1, u);
    }
    return 0;
}

// A store of the value at tp (through ";") to the place whose address is
// in rax or is the pending lea, of kind tk (u64 or u8), without push/pop
// when the value is a lone number, const or local (loaded into rdx), or
// when the lea uses no rax or rcx (the value is computed first: the lea's
// address is fixed and its index register is a local's, which the value
// cannot change). 0 when neither applies (nothing emitted).
@rec(T0_DEPTH256) fn t0_store(dep: u64, tk: u64) -> u64 {
    if dep == 0 {
        t0_fail(48);
    }
    let fold = t0_ea_end != 0 && t0_ea_end == asm_len;
    let b = 0;
    let ix = 16;
    let sc = 0;
    let disp = 0;
    if fold {
        b = t0_ea_b;
        ix = t0_ea_i;
        sc = t0_ea_s;
        disp = t0_ea_d;
    }
    let u = T0_NOB;
    let vr = 2;
    if t0_simple_at(tp, P_SEMI) {
        if sa_k == 1 {
            u = sa_v;
        } else {
            u = t0_bm_get(sa_v);
        }
        if fold {
            asm_len = t0_ea_at;
            t0_ea_end = 0;
        }
        t0_load_simple(tp, P_SEMI, 2);
        let t2 = tp;
        if t2 >= MAX_TOK - 1 {
            fail_at(1, 0);
        }
        tp = t2 + 2;
    } else if fold && b == 16 && ix != 0 && ix != 1 {
        asm_len = t0_ea_at;
        t0_ea_end = 0;
        gen_value(gen_expr(dep - 1, 1));
        u = t0_ub_get();
        want_p(P_SEMI);
        vr = 0;
    } else {
        return 0;
    }
    if tk == TYK_U64 {
        t0_ea_emit(1, 0x89, 0, vr, b, ix, sc, disp);
        return 1;
    }
    if u > 255 {
        if vr == 0 {
            asm_cmp_rax_255();
        } else {
            // cmp rdx, 255
            asm_b3(0x48, 0x81, 0xfa);
            asm_u32(255);
        }
        asm_jcc(ASM_CC_A, t0_g_trap);
    }
    t0_ea_emit(0, 0x88, 0, vr, b, ix, sc, disp);
    return 1;
}

// Hoisting: a check of a[x * m + c] that is needed checks instead the
// smallest bound on x that every a'[x * m' + c'] (a' a global array) in
// the straight-line code after it needs, and marks it: those checks are
// then elided. Moving a check earlier is unobservable in that code: it
// has no branch, loop, return, break, continue, && or ||, no call but to
// the pure intrinsics, no raw load or store and no assignment to x, so
// it either runs to its end or traps (every trap is the same ud2), and it
// makes no syscall in between; and every access it scans runs once the
// check does. The scan reads tokens from t; 1 when it emitted the check.
@total fn t0_ty_kind(t: u64) -> u64 {
    if t >= MAX_TY {
        fail_at(1, 0);
    }
    return ty_kind[t];
}

@total fn t0_pure_call(s: u64) -> u64 {
    return s == S_WADD || s == S_WSUB || s == S_WMUL || s == S_SAR || s == S_SLT || s == S_NEG || s == S_MULHI || s == S_ADC || s == S_SBB || s == S_CARRY || s == S_ROTL || s == S_ROTR || s == S_NOT || s == S_BSWAP;
}
@total fn t0_hoist(t: u64, xs: u64, d: u64, m: u64, c: u64, n: u64) -> u64 {
    if d == 0 || n == 0 {
        return 0;
    }
    let n1 = n - 1;
    if c > n1 {
        return 0;
    }
    if m == 0 {
        fail_at(1, 0);
    }
    let own = (n1 - c) / m;
    let u = own;
    t0_open_at = 0;
    // The statement's own return, assignment to x or let x ends the scan
    // at its ";".
    let semi = 0;
    let j = t0_stmt_tp;
    if j >= MAX_TOK || t >= MAX_TOK {
        fail_at(1, 0);
    }
    if tok_kind[j] == TK_IDENT && tok_val[j] == S_RETURN {
        semi = 1;
    }
    while j < t fuel MAX_TOK {
        if tok_kind[j] == TK_IDENT && tok_val[j] == xs && tok_kind[j + 1] == TK_P && tok_val[j + 1] == P_EQ {
            semi = 1;
        }
        if tok_kind[j] == TK_IDENT && tok_val[j] == S_LET && tok_kind[j + 1] == TK_IDENT && tok_val[j + 1] == xs {
            semi = 1;
        }
        j = j + 1;
    }
    let depth = 0;
    let i = t;
    let ni = 0;
    while ni < 20000 && i < T0_TOK1 fuel 20000 {
        ni = ni + 1;
        let k = tok_kind[i];
        let v = tok_val[i];
        if k == TK_EOF {
            break;
        }
        if k == TK_P {
            if v == P_LB || v == P_RB || v == P_ANDAND || v == P_OROR {
                break;
            }
            if v == P_SEMI && semi {
                break;
            }
            if v == P_LP {
                if depth >= MAX_TOK {
                    fail_at(1, 0);
                }
                depth = depth + 1;
            } else if v == P_RP {
                if depth == 0 {
                    // Closing a "(" opened before t: a call around the
                    // check runs after it, so only a group or a pure
                    // intrinsic is passed.
                    if t0_open_pure(t) == 0 {
                        break;
                    }
                } else {
                    depth = depth - 1;
                }
            }
        } else if k == TK_IDENT {
            if v >= SYM_CAP {
                fail_at(1, 0);
            }
            if v == S_IF || v == S_WHILE || v == S_RETURN || v == S_BREAK || v == S_CONTINUE || v == S_FUEL || v == S_ELSE {
                break;
            }
            let nk = tok_kind[i + 1];
            let nv = tok_val[i + 1];
            if v == S_LET && nk == TK_IDENT && nv == xs {
                break;
            }
            if v == xs && nk == TK_P && nv == P_EQ {
                break;
            }
            if nk == TK_P && nv == P_LP && t0_pure_call(v) == 0 {
                break;
            }
            if nk == TK_P && nv == P_LS && v > S_CONTINUE && gen_local(v) == 0 && gv_def[v] && t0_ty_kind(gv_ty[v]) == TYK_ARR {
                if t0_affine(i + 2) == d {
                    let gt = gv_ty[v];
                    if gt >= MAX_TY {
                        fail_at(1, 0);
                    }
                    let n2 = ty_b[gt];
                    if n2 == 0 {
                        break;
                    }
                    let n21 = n2 - 1;
                    let ac = t0_af_c;
                    if ac > n21 {
                        break;
                    }
                    let am = t0_af_m;
                    if am == 0 {
                        fail_at(1, 0);
                    }
                    let u2 = (n21 - ac) / am;
                    if u2 < u {
                        u = u2;
                    }
                }
            }
        }
        i = i + 1;
    }
    if u == own || u >= 0x7fffffff {
        return 0;
    }
    let r = rc_use(d - 1);
    let ir = 1;
    if r == 0 {
        // mov rcx, [rbp + disp32]
        asm_b3(0x48, 0x8b, 0x8d);
        asm_u32(d - 1);
    } else {
        ir = r - 1;
    }
    t0_bounds_reg(ir, u + 1);
    t0_bm_set(d - 1, u);
    return 1;
}

// The token where the statement being compiled starts.
var t0_stmt_tp: u64;

// The innermost "(" open before token t: whether it groups or opens a
// pure intrinsic's arguments (passing its ")" keeps the code straight).
var t0_open_at: u64;
@total fn t0_open_pure(t: u64) -> u64 {
    let depth = 0;
    let j = t;
    if t0_open_at != 0 && t0_open_at < t {
        j = t0_open_at;
    }
    let k = 0;
    while k < MAX_TOK && j > t0_stmt_tp && j <= MAX_TOK fuel MAX_TOK {
        k = k + 1;
        j = j - 1;
        if depth >= MAX_TOK {
            fail_at(1, 0);
        }
        if tok_kind[j] == TK_P {
            let v = tok_val[j];
            if v == P_RP {
                depth = depth + 1;
            } else if v == P_LP {
                if depth == 0 {
                    t0_open_at = j;
                    if j == 0 {
                        fail_at(1, 0);
                    }
                    let s = tok_val[j - 1];
                    if tok_kind[j - 1] != TK_IDENT || s <= S_CONTINUE {
                        return 1;
                    }
                    return t0_pure_call(s);
                }
                depth = depth - 1;
            }
        }
    }
    return 0;
}

// cmp r, n (n below 2^31); jae trap.
@total fn t0_bounds_reg(r: u64, n: u64) -> u64 {
    asm_byte(0x48 | (r >> 3));
    if r == 0 {
        asm_byte(0x3d);
    } else {
        asm_byte(0x81);
        asm_byte(0xf8 | (r & 7));
    }
    asm_u32(n);
    asm_jcc(CC_AE, t0_g_trap);
    return 0;
}

// After "[": the index through "]", its check and the element address, for
// an array of n elements of sz bytes whose address is in rax, or (gb != 0)
// is the global address gb - 1 not emitted yet.
@rec(T0_DEPTH256) fn t0_index(dep: u64, gb0: u64, n: u64, sz: u64) -> u64 {
    if dep == 0 {
        t0_fail(48);
    }
    let gb = gb0;
    let sc = 99;
    if sz == 1 {
        sc = 0;
    } else if sz == 2 {
        sc = 1;
    } else if sz == 4 {
        sc = 2;
    } else if sz == 8 {
        sc = 3;
    }
    if gb != 0 {
        // sz > 8 implies sc == 99, and gb > 2^31 makes the sum too large:
        // both only let the checker see the sum fit.
        if sc == 99 || sz > 8 || gb > 0x80000000 || n >= 0x80000000 || gb - 1 + n * sz >= 0x80000000 {
            asm_mov_imm(RAX, gb - 1);
            gb = 0;
        }
    }
    let b = 0;
    let disp = 0;
    if gb != 0 {
        b = 16;
        disp = gb - 1;
    }
    let p = tp;
    if p >= T0_TOK2 {
        fail_at(1, 0);
    }
    let tk = tok_kind[p];
    if (tk == TK_NUM || tk == TK_IDENT) && tok_kind[p + 1] == TK_P && tok_val[p + 1] == P_RS {
        let v = tok_val[p];
        let d = 0;
        if tk == TK_IDENT && v > S_CONTINUE {
            d = gen_local(v);
        }
        let c = 0;
        if d == 0 {
            c = t0_cval(p);
        }
        if d == 0 && t0_cv_ok && c < n && c < 0x80000000 && sz < 0x80000000 && c * sz < 0x80000000 {
            tp = p + 2;
            t0_lea(b, 16, 0, disp + c * sz);
            return 0;
        }
        if d != 0 && n < 0x80000000 && sz < 0x80000000 {
            tp = p + 2;
            let u = t0_bm_get(d - 1);
            let r = rc_use(d - 1);
            let ir = 1;
            if r == 0 {
                // mov rcx, [rbp + disp32]
                asm_b3(0x48, 0x8b, 0x8d);
                asm_u32(d - 1);
            } else {
                ir = r - 1;
            }
            if u >= n && t0_pv_ix(p) == 0 && t0_hoist(tp, v, d, 1, 0, n) == 0 {
                t0_bounds_reg(ir, n);
                t0_bm_learn(d, 1, 0, n);
            }
            if sc != 99 {
                t0_lea(b, ir, sc, disp);
            } else {
                // imul rcx, ir, sz; add rax, rcx
                asm_byte(0x48 | (ir >> 3));
                asm_byte(0x69);
                asm_byte(0xc8 | (ir & 7));
                asm_u32(sz);
                asm_add_rax_rcx();
            }
            return 0;
        }
    }
    if gb == 0 {
        asm_push_rax();
    }
    let ad = t0_affine(tp);
    let am = t0_af_m;
    let ac = t0_af_c;
    let pvx = t0_pv_ix(p);
    if ad != 0 && pvx == 0 && t0_ub_bound(ad, am, ac) >= n {
        let h = tp;
        if h >= MAX_TOK {
            fail_at(1, 0);
        }
        t0_hoist(h, tok_val[h], ad, am, ac, n);
    }
    gen_value(gen_expr(dep - 1, 1));
    want_p(P_RS);
    if t0_ub_get() >= n && pvx == 0 {
        // Past the check, x * m + c < n bounds x.
        t0_bm_learn(ad, am, ac, n);
        if n < 0x80000000 {
            t0_bounds_reg(0, n);
        } else {
            asm_mov_imm(RCX, n);
            asm_cmp_rax_rcx();
            asm_jcc(CC_AE, t0_g_trap);
        }
    }
    if sc == 99 {
        asm_imul_rax_imm32(sz & ASM_M32);
        asm_pop_rcx();
        asm_add_rax_rcx();
    } else if gb != 0 {
        t0_lea(16, 0, sc, disp);
    } else {
        asm_pop_rcx();
        t0_lea(1, 0, sc, 0);
    }
    return 0;
}

// ---- expressions ----

// The binary operator at tp: its precedence level + 1, or 0.
@total fn gen_binop() -> u64 {
    if tp >= MAX_TOK {
        fail_at(1, 0);
    }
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
// op itself when its operands commute (+ * & | ^ == !=), the comparison
// with its operands swapped (< > <= >=), else 0.
@total fn t0_op_comm(op: u64) -> u64 {
    if op == P_PLUS || op == P_STAR || op == P_AMP || op == P_PIPE || op == P_CARET || op == P_EQEQ || op == P_NE {
        return op;
    }
    if op == P_LT {
        return P_GT;
    }
    if op == P_GT {
        return P_LT;
    }
    if op == P_LE {
        return P_GE;
    }
    if op == P_GE {
        return P_LE;
    }
    return 0;
}

// The ops whose check the safety pass may prove away (sf_pvs at the op):
// + - * (no carry), / % (a divisor of at least 1), << >> (a count of at
// most 63).
@total fn t0_pvop(op: u64) -> u64 {
    return op == P_PLUS || op == P_MINUS || op == P_STAR || op == P_SLASH || op == P_PCT || op == P_SHL || op == P_SHR;
}

// Whether the intrinsic call whose "(" is just before token cs had its
// argument check proven (sf_pvs at the "(": store8's value at most 255,
// sar / rotl / rotr's count at most 63).
@total fn t0_pv_call(cs: u64) -> u64 {
    if cs < 1 || cs >= MAX_TOK {
        return 0;
    }
    return tok_kind[cs - 1] == TK_P && tok_val[cs - 1] == P_LP && t0_pv(cs - 1);
}

@total fn gen_op(op: u64) -> u64 {
    if (op == P_SLASH || op == P_PCT) && t0_nc {
        // proven divisor >= 1: xor edx, edx; div rcx (mov rax, rdx)
        asm_xor_edx_edx();
        asm_div_rcx();
        if op == P_PCT {
            asm_mov_rax_rdx();
        }
    } else if op == P_SHL && t0_nc {
        asm_shl_rax_cl();
    } else if op == P_SHR && t0_nc {
        asm_shr_rax_cl();
    } else if op == P_PLUS && t0_nc {
        asm_add_rax_rcx();
    } else if op == P_PLUS {
        asm_add_checked(t0_g_trap);
    } else if op == P_MINUS && t0_nc {
        asm_sub_rax_rcx();
    } else if op == P_MINUS {
        asm_sub_checked(t0_g_trap);
    } else if op == P_STAR && t0_nc {
        asm_mul_rcx();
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
// immediate (r_sym holds the value), 2 = a local (r_sym holds disp), 4 or 5
// a global scalar (below), 0 = none.
@total fn t0_simple_rhs(lv: u64) -> u64 {
    let save = tp;
    if save >= MAX_TOK - 1 {
        fail_at(1, 0);
    }
    let k = tok_kind[save];
    if k != TK_NUM && k != TK_IDENT {
        return 0;
    }
    tp = save + 1;
    let nlv = gen_binop();
    let p = tp;
    if p >= MAX_TOK {
        fail_at(1, 0);
    }
    let nk = tok_kind[p];
    let nv = tok_val[p];
    tp = save;
    if nlv > lv {
        return 0;
    }
    if nk == TK_P && (nv == P_LS || nv == P_DOT || nv == P_LP) {
        return 0;
    }
    if k == TK_NUM {
        r_sym = tok_val[save];
        return 1;
    }
    let s = tok_val[save];
    if s <= S_CONTINUE {
        return 0;
    }
    let d = gen_local(s);
    if d != 0 {
        r_sym = d - 1;
        return 2;
    }
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    if cn_def[s] {
        r_sym = cn_val[s];
        return 1;
    }
    // 4 a global u64, 5 a global u8 (r_sym holds its address).
    let g = t0_gscalar(s);
    if g != 0 {
        r_sym = gv_addr[s];
        return 3 + g;
    }
    return 0;
}

// The REX.W opcode of op rax, r/m64 (mem form) for op, or 0.
@total fn t0_op_rm(op: u64) -> u64 {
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
@total fn t0_op_cc(op: u64) -> u64 {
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

// Proven sums and differences (tl0c/safety.tl, sf_pv_final): 1 while the
// + or - being emitted is one the checker proved cannot carry or borrow,
// so its jb trap is left out.
var t0_nc: u64;

// Whether the + or - at token t was proven not to carry or borrow
// (sf_pvs 4).
@total fn t0_pv(t: u64) -> u64 {
    if t >= MAX_TOK {
        return 0;
    }
    return sf_pvs[t] == 4;
}

// Whether the index starting at token p (after its "[") was proven in
// bounds (sf_pvs 4 at the "[").
@total fn t0_pv_ix(p: u64) -> u64 {
    if p == 0 {
        return 0;
    }
    return t0_pv(p - 1);
}

// After rax op= operand: the trap check or the comparison's setcc.
// Right after an address "e + C" whose + the checks proved (add rax,
// imm32 with no trap after it, nothing bound or emitted since): drops the
// add and returns C + 1, for the load or store to take as a displacement
// ([rax + disp32] sign-extends it as the add did, so the address is the
// same); else 0. When e (or the whole address) is a local in register r,
// t0_loc_load's mov rax, r just before goes too and the base is r
// (t0_ad_r = r + 1).
@total fn t0_ad_take() -> u64 {
    let al = asm_len;
    t0_ad_r = 0;
    if asm_bound_at == al + 1 {
        return 0;
    }
    let r0 = t0_rl_r;
    if t0_rl_end != 0 && t0_rl_end == al && al >= 3 && r0 < 16 && asm_code[al - 3] == (0x48 | ((r0 >> 3) << 2)) && asm_code[al - 2] == 0x89 && asm_code[al - 1] == (0xc0 | ((r0 & 7) << 3)) {
        // rax = r (a local's register) just before: [r] itself
        asm_len = al - 3;
        t0_rl_end = 0;
        t0_ad_r = r0 + 1;
        return 1;
    }
    if t0_ad_end == 0 || t0_ad_end != al || al < 6 {
        return 0;
    }
    if asm_code[al - 6] != 0x48 || asm_code[al - 5] != 0x05 {
        return 0;
    }
    let v = asm_code[al - 4] | (asm_code[al - 3] << 8) | (asm_code[al - 2] << 16) | (asm_code[al - 1] << 24);
    if v >= 0x80000000 {
        return 0;
    }
    asm_len = al - 6;
    t0_ad_end = 0;
    let r = t0_rl_r;
    if t0_rl_end != 0 && t0_rl_end == al - 6 && al >= 9 && r < 16 && asm_bound_at != al - 5 && asm_code[al - 9] == (0x48 | ((r >> 3) << 2)) && asm_code[al - 8] == 0x89 && asm_code[al - 7] == (0xc0 | ((r & 7) << 3)) {
        // rax = r; rax += C: [r + C] itself
        asm_len = al - 9;
        t0_rl_end = 0;
        t0_ad_r = r + 1;
    }
    return v + 1;
}

// The ModRM (mod 10: disp32) of [base + disp32] with reg field g, the SIB
// rsp and r12 need, and the displacement.
@total fn t0_ad_mem(g: u64, b: u64, v: u64) -> u64 {
    asm_byte(0x80 | ((g & 7) << 3) | (b & 7));
    if (b & 7) == 4 {
        asm_byte(0x24);
    }
    asm_u32(v);
    return 0;
}

// load64 / load8 / store64 / store8 / load32 / store32 at [base + v]
// (t0_ad_take's base: rax or t0_ad_r - 1): kind 0 mov rax, [m]; 1 movzx
// eax, byte [m]; 2 mov [m], rcx; 3 mov [m], cl; 4 mov eax, [m]; 5 mov [m],
// ecx; 6 movnti [m], rcx.
@total fn t0_ad_emit(kind: u64, v: u64) -> u64 {
    let b = 0;
    if t0_ad_r != 0 {
        b = t0_ad_r - 1;
    }
    if b >= 16 {
        fail_at(1, 0);
    }
    if kind == 0 {
        asm_rex(1, 0, b);
        asm_byte(0x8b);
        t0_ad_mem(0, b, v);
    } else if kind == 1 {
        asm_rex(0, 0, b);
        asm_b2(0x0f, 0xb6);
        t0_ad_mem(0, b, v);
    } else if kind == 2 {
        asm_rex(1, 1, b);
        asm_byte(0x89);
        t0_ad_mem(1, b, v);
    } else if kind == 4 {
        asm_rex(0, 0, b);
        asm_byte(0x8b);
        t0_ad_mem(0, b, v);
    } else if kind == 5 {
        asm_rex(0, 1, b);
        asm_byte(0x89);
        t0_ad_mem(1, b, v);
    } else if kind == 6 {
        asm_rex(1, 1, b);
        asm_b2(0x0f, 0xc3);
        t0_ad_mem(1, b, v);
    } else {
        asm_rex(0, 1, b);
        asm_byte(0x88);
        t0_ad_mem(1, b, v);
    }
    t0_ad_r = 0;
    return 0;
}

@total fn t0_op_tail(op: u64) -> u64 {
    if op == P_PLUS || op == P_MINUS {
        if t0_nc == 0 {
            asm_jcc(CC_B, t0_g_trap);
        }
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
@total fn t0_jfalse(l: u64) -> u64 {
    if t0_cc_end != 0 && t0_cc_end == asm_len {
        let al = asm_len;
        if al < 6 {
            fail_at(1, 0);
        }
        asm_len = al - 6;
        t0_cc_end = 0;
        asm_jcc(t0_cc ^ 1, l);
        return 0;
    }
    asm_test_rax();
    asm_jcc(CC_E, l);
    return 0;
}

// rax = (the local at d cc the simple operand of kind sk, value v): cmp
// the local itself with it; setcc; movzx.
@total fn t0_cmp_loc(d: u64, sk: u64, v: u64, cc: u64) -> u64 {
    if sk == 1 && v < 0x80000000 {
        // cmp x, imm32
        t0_loc_rmi(0x81, 7, d);
        asm_u32(v);
    } else {
        let s = 1;
        if sk == 1 {
            asm_mov_imm(RCX, v);
        } else if sk >= 4 {
            t0_gload(1, sk - 3, v);
        } else {
            let r = rc_use(v);
            if r == 0 {
                t0_loc_rcx(v);
            } else {
                s = r - 1;
            }
        }
        // cmp x, s
        t0_loc_rmw(0x39, d, s);
    }
    asm_setcc(cc);
    asm_movzx_eax_al();
    t0_cc_end = asm_len;
    t0_cc = cc;
    return 0;
}

// Jump to l when rax is true (t0_jfalse's twin).
@total fn t0_jtrue(l: u64) -> u64 {
    if t0_cc_end != 0 && t0_cc_end == asm_len {
        let al = asm_len;
        if al < 6 {
            fail_at(1, 0);
        }
        asm_len = al - 6;
        t0_cc_end = 0;
        asm_jcc(t0_cc, l);
        return 0;
    }
    asm_test_rax();
    asm_jcc(CC_NE, l);
    return 0;
}

// Jump to f when the condition at tp (an if's or a while's, ending at its
// "{" or fuel) is false. A chain of && with no || (or of || with no &&)
// outside parentheses jumps on each operand as it goes, in the same order
// and with the same short circuit, instead of making its 0 or 1 first.
@rec(T0_DEPTH256) fn t0_cond(dep: u64, f: u64) -> u64 {
    if dep == 0 {
        t0_fail(48);
    }
    let t = tp;
    let depth = 0;
    let ands = 0;
    let ors = 0;
    while t < MAX_TOK && tok_kind[t] != TK_EOF fuel MAX_TOK {
        let kd = tok_kind[t];
        let v = tok_val[t];
        if depth >= MAX_TOK {
            fail_at(1, 0);
        }
        if kd == TK_P {
            if v == P_LP || v == P_LS {
                depth = depth + 1;
            } else if v == P_RP || v == P_RS {
                if depth == 0 {
                    break;
                }
                depth = depth - 1;
            } else if depth == 0 {
                if v == P_LB {
                    break;
                }
                if v == P_ANDAND {
                    ands = 1;
                } else if v == P_OROR {
                    ors = 1;
                }
            }
        } else if kd == TK_IDENT && v == S_FUEL && depth == 0 {
            break;
        }
        t = t + 1;
    }
    // Bounds as gen_expr keeps them: an operand after the first may not
    // run, so what it learns ends with the condition; the conjuncts before
    // an && operand bound it (t0_cond_marks).
    let bm0 = T0_NOB;
    if ands != 0 && ors == 0 {
        let cs = tp;
        let steps = 0;
        while steps < MAX_TOK fuel MAX_TOK {
            gen_value(gen_expr(dep - 1, 3));
            t0_jfalse(f);
            let e = tp;
            if eat_p(P_ANDAND) == 0 {
                break;
            }
            if bm0 == T0_NOB {
                bm0 = bm_n;
            }
            t0_cond_marks(cs, e);
            cs = tp;
            steps = steps + 1;
        }
        if bm0 != T0_NOB {
            bm_n = bm0;
        }
        return 0;
    }
    if ors != 0 && ands == 0 {
        let tl = asm_label();
        let steps2 = 0;
        while steps2 < MAX_TOK fuel MAX_TOK {
            gen_value(gen_expr(dep - 1, 2));
            if bm0 == T0_NOB {
                bm0 = bm_n;
            } else {
                bm_n = bm0;
            }
            if eat_p(P_OROR) {
                t0_jtrue(tl);
            } else {
                t0_jfalse(f);
                break;
            }
            steps2 = steps2 + 1;
        }
        bm_n = bm0;
        asm_bind(tl);
        return 0;
    }
    gen_value(gen_expr(dep - 1, 1));
    t0_jfalse(f);
    return 0;
}

// k when v == 2^k, else 64.
@total fn t0_log2(v: u64) -> u64 {
    if v == 0 || (v & wsub(v, 1)) != 0 {
        return 64;
    }
    let k = 0;
    while k < 63 && (v >> k) != 1 fuel 64 {
        k = k + 1;
    }
    return k;
}

// rax = rax * 2^k (k < 64) for rax at most u: shl rax, k, after a check
// that traps exactly when the product does not fit (rax >= 2^(64 - k)),
// none when u proves it fits.
@total fn t0_shl_mul(k: u64, u: u64) -> u64 {
    if k == 0 || k >= 64 {
        return 0;
    }
    let s = 64 - k;
    if (u >> s) != 0 && t0_nc == 0 {
        if k == 1 {
            // add rax, rax; jc trap
            asm_b3(0x48, 0x01, 0xc0);
            asm_jcc(CC_B, t0_g_trap);
            return 0;
        }
        if s < 31 {
            // cmp rax, 2^s; jae trap
            asm_b2(0x48, 0x3d);
            asm_u32(1 << s);
            asm_jcc(CC_AE, t0_g_trap);
        } else {
            // mov rcx, rax; shr rcx, s; jnz trap
            asm_b3(0x48, 0x89, 0xc1);
            asm_b3(0x48, 0xc1, 0xe9);
            asm_byte(s);
            asm_jcc(CC_NE, t0_g_trap);
        }
    }
    // shl rax, k
    asm_b3(0x48, 0xc1, 0xe0);
    asm_byte(k);
    return 0;
}

// rax = rax / 2^k or rax % 2^k (k < 64): shr or and, exact (no divisor
// to check).
@total fn t0_pow2_divmod(op: u64, k: u64) -> u64 {
    if k >= 64 {
        fail_at(1, 0);
    }
    if k == 0 {
        if op == P_PCT {
            // xor eax, eax
            asm_b2(0x31, 0xc0);
        }
        return 0;
    }
    if op == P_SLASH {
        // shr rax, k
        asm_b3(0x48, 0xc1, 0xe8);
        asm_byte(k);
        return 0;
    }
    let m = (1 << k) - 1;
    if k < 32 {
        // and rax, imm32
        asm_b2(0x48, 0x25);
        asm_u32(m);
    } else if k == 32 {
        // mov eax, eax
        asm_b2(0x89, 0xc0);
    } else {
        // shl rax, 64 - k; shr rax, 64 - k
        asm_b3(0x48, 0xc1, 0xe0);
        asm_byte(64 - k);
        asm_b3(0x48, 0xc1, 0xe8);
        asm_byte(64 - k);
    }
    return 0;
}

// rax = rax / d or rax % d for a constant d (2 < d < 2^63, not a power of
// two) without div: q = x / d by a multiply (Granlund and Montgomery, 1994).
// With l = ceil(log2 d) and p = 63 + l, m = floor(2^p / d) + 1 < 2^64 and
// e = m * d - 2^p; when e <= 2^(l - 1), q = mulhi(x, m) >> (l - 1) for every
// x < 2^64 (their theorem 4.2), else with m = floor(2^64 (2^l - d) / d) + 1
// (the low word of the 65-bit magic), t = mulhi(x, m),
// q = (t + ((x - t) >> 1)) >> (l - 1) (their figure 4.1). The remainder is
// x - q * d. rcx keeps x; rdx holds the high half (as div used it).
@total fn t0_magic_divmod(op: u64, d: u64) -> u64 {
    if d < 3 || d >= 0x8000000000000000 {
        fail_at(1, 0);
    }
    let l = 0;
    while l < 63 && (1 << l) < d fuel 64 {
        l = l + 1;
    }
    if l < 2 || l > 63 {
        fail_at(1, 0);
    }
    // floor(r * 2^64 / d) for r < d, bit by bit: m, and the remainder in r
    let r = 1 << (l - 1);
    let m = 0;
    let i = 0;
    while i < 64 && r < d fuel 64 {
        r = r * 2;
        m = wadd(m, m);
        if r >= d {
            r = r - d;
            m = m | 1;
        }
        i = i + 1;
    }
    // r > 0 (d is not a power of two): m + 1 = ceil(2^p / d), e = d - r
    let fast = wsub(d, r) <= (1 << (l - 1));
    if !fast {
        r = wsub(1 << l, d);
        m = 0;
        i = 0;
        while i < 64 && r < d fuel 64 {
            r = r * 2;
            m = wadd(m, m);
            if r >= d {
                r = r - d;
                m = m | 1;
            }
            i = i + 1;
        }
    }
    if m == T0_NOB {
        fail_at(1, 0);
    }
    m = m + 1;
    // mov rcx, rax; mov rax, m; mul rcx
    asm_b3(0x48, 0x89, 0xc1);
    asm_mov_imm(RAX, m);
    asm_b3(0x48, 0xf7, 0xe1);
    if fast {
        // mov rax, rdx
        asm_b3(0x48, 0x89, 0xd0);
    } else {
        // mov rax, rcx; sub rax, rdx; shr rax, 1; add rax, rdx
        asm_b3(0x48, 0x89, 0xc8);
        asm_b3(0x48, 0x29, 0xd0);
        asm_b3(0x48, 0xd1, 0xe8);
        asm_b3(0x48, 0x01, 0xd0);
    }
    // shr rax, l - 1
    asm_b3(0x48, 0xc1, 0xe8);
    asm_byte(l - 1);
    if op == P_PCT {
        if d < 0x80000000 {
            asm_imul_rax_imm32(d);
        } else {
            // mov rdx, d; imul rax, rdx
            asm_mov_imm(RDX, d);
            asm_b2(0x48, 0x0f);
            asm_b2(0xaf, 0xc2);
        }
        // sub rcx, rax; mov rax, rcx
        asm_b3(0x48, 0x29, 0xc1);
        asm_b3(0x48, 0x89, 0xc8);
    }
    return 0;
}

// x % d == 0 or x % d != 0 (x in rax) for a constant d (2 < d < 2^63, not
// a power of two) without the remainder: with d = d0 * 2^k, d0 odd and inv
// its inverse mod 2^64, d divides x exactly when ror(x * inv, k) <=
// (2^64 - 1) / d (Granlund and Montgomery, 1994, section 9). At tp is the
// divisor's token; 1 when == or != and a lone 0 (nothing tighter after it)
// follow at a level min admits: the compare is emitted (rax = 0 or 1, its
// flags kept as a comparison's) and tp is past the 0. Else 0, nothing done.
@total fn t0_div_test(d: u64, min: u64) -> u64 {
    if min > 3 || d < 3 || d >= 0x8000000000000000 || t0_log2(d) < 64 {
        return 0;
    }
    let t = tp;
    if t >= MAX_TOK - 3 {
        fail_at(1, 0);
    }
    let cop = tok_val[t + 1];
    if tok_kind[t + 1] != TK_P || (cop != P_EQEQ && cop != P_NE) {
        return 0;
    }
    tp = t + 2;
    let sk = t0_simple_rhs(3);
    let z = r_sym;
    tp = t;
    r_sym = d;
    if sk != 1 || z != 0 {
        return 0;
    }
    let k = 0;
    let d0 = d;
    while (d0 & 1) == 0 && k < 63 fuel 64 {
        d0 = d0 >> 1;
        k = k + 1;
    }
    // Newton: inv = d0 is right mod 2^3, and each step doubles the bits.
    let inv = d0;
    let i = 0;
    while i < 5 fuel 5 {
        inv = wmul(inv, wsub(2, wmul(d0, inv)));
        i = i + 1;
    }
    if wmul(inv, d0) != 1 {
        fail_at(1, 0);
    }
    let lim = T0_NOB / d;
    // mov rcx, inv; imul rax, rcx
    asm_mov_imm(RCX, inv);
    asm_b2(0x48, 0x0f);
    asm_b2(0xaf, 0xc1);
    if k > 0 {
        // ror rax, k
        asm_b3(0x48, 0xc1, 0xc8);
        asm_byte(k);
    }
    if lim < 0x80000000 {
        // cmp rax, imm32
        asm_b2(0x48, 0x3d);
        asm_u32(lim);
    } else {
        // mov rcx, lim; cmp rax, rcx
        asm_mov_imm(RCX, lim);
        asm_b3(0x48, 0x39, 0xc8);
    }
    let cc = ASM_CC_BE;
    if cop == P_NE {
        cc = ASM_CC_A;
    }
    asm_setcc(cc);
    asm_movzx_eax_al();
    t0_cc_end = asm_len;
    t0_cc = cc;
    tp = t + 3;
    return 1;
}

// rax = rax op (the simple operand of kind sk, value v), rax at most lu.
@total fn t0_gen_op_simple(op: u64, sk: u64, v: u64, lu: u64) -> u64 {
    let rm = t0_op_rm(op);
    if sk == 1 && (op == P_STAR || op == P_SLASH || op == P_PCT) {
        let pk = t0_log2(v);
        if pk < 64 {
            if op == P_STAR {
                t0_shl_mul(pk, lu);
            } else {
                t0_pow2_divmod(op, pk);
            }
            return 0;
        }
        // a multiply by the reciprocal when the machine's DIV is slower
        // (tl0c/target_zen4.tl tz_div_by_mul)
        if op != P_STAR && v > 2 && v < 0x8000000000000000 && tz_div_by_mul() {
            t0_magic_divmod(op, v);
            return 0;
        }
    }
    if sk >= 4 {
        if sk == 4 && op == P_STAR {
            // mul qword [disp32]; jc trap
            asm_b3(0x48, 0xf7, 0x24);
            asm_byte(0x25);
            asm_u32(v);
            if t0_nc == 0 {
                asm_jcc(CC_B, t0_g_trap);
            }
            return 0;
        }
        if sk == 4 && rm != 0 {
            // op rax, [disp32]
            asm_b3(0x48, rm, 0x04);
            asm_byte(0x25);
            asm_u32(v);
            t0_op_tail(op);
            return 0;
        }
        t0_gload(1, sk - 3, v);
        gen_op(op);
        return 0;
    }
    if sk == 2 {
        if op == P_STAR {
            t0_loc_mul(v);
            return 0;
        }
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
    if sk == 1 && v == 0 && (op == P_PLUS || op == P_MINUS || op == P_PIPE || op == P_CARET) {
        // x op 0 is x: no instruction (no carry, no borrow)
        return 0;
    }
    let al = asm_len;
    if op == P_PLUS && t0_nc && v < 0x80000000 && t0_ad_end != 0 && t0_ad_end == al && al >= 6 && asm_bound_at != al + 1 && asm_code[al - 6] == 0x48 && asm_code[al - 5] == 0x05 {
        // right after an add rax, imm32 with no trap (t0_ad_end): both sums
        // proven or wrapping, so one add of the two immediates gives the
        // same rax (u64 addition is associative)
        let w = asm_code[al - 4] | (asm_code[al - 3] << 8) | (asm_code[al - 2] << 16) | (asm_code[al - 1] << 24);
        if w < 0x80000000 && w + v < 0x80000000 {
            asm_len = al - 4;
            asm_u32(w + v);
            t0_ad_end = asm_len;
            return 0;
        }
    }
    if rm != 0 && v < 0x80000000 {
        // op rax, imm32: the rax-only opcode is rm + 2 (05 2d 25 0d 35 3d).
        asm_b2(0x48, rm + 2);
        asm_u32(v);
        let ae = asm_len;
        t0_op_tail(op);
        if op == P_PLUS && asm_len == ae {
            t0_ad_end = ae;
        }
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
        asm_mov_imm(RCX, v);
    }
    gen_op(op);
    return 0;
}

// ---- right operands computed in rcx ----
// A binary operator's right operand S1 op S2 or (S1 op S2), S1 and S2 each a
// lone number, const or local and op one of & | ^ + - or a shift by a number
// below 64, with nothing binding tighter after it, is computed straight into
// rcx while rax keeps the left operand, instead of push rax / eval / mov
// rcx, rax / pop rax. S1 and S2 have no effects and cannot trap, and + and -
// trap on their carry right where the pushed form would.

var r2_k1: u64;
var r2_v1: u64;
var r2_op: u64;
var r2_k2: u64;
var r2_v2: u64;
var r2_end: u64;
// The token of r2_op.
var r2_ot: u64;

// Whether token t is a lone number, const or local (sa_k, sa_v as
// t0_simple_at sets them), whatever follows it.
@total fn t0_simple_tok(t: u64) -> u64 {
    if t >= MAX_TOK {
        fail_at(1, 0);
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
    let v = tok_val[t];
    if v >= SYM_CAP {
        fail_at(1, 0);
    }
    if cn_def[v] {
        sa_k = 1;
        sa_v = cn_val[v];
        return 1;
    }
    return 0;
}

// The binary operator level at token t (gen_binop's), or 0.
@total fn t0_level_at(t: u64) -> u64 {
    let save = tp;
    tp = t;
    let l = gen_binop();
    tp = save;
    return l;
}

// Whether token t starts a postfix ([, . or a call's ().
@total fn t0_postfix_at(t: u64) -> u64 {
    if t >= MAX_TOK {
        fail_at(1, 0);
    }
    if tok_kind[t] != TK_P {
        return 0;
    }
    let v = tok_val[t];
    return v == P_LS || v == P_DOT || v == P_LP;
}

// Whether the tokens at tp are such a right operand of an operator of
// level lv: r2_* hold its parts, r2_end the token after it.
@total fn t0_rhs2(lv: u64) -> u64 {
    let t = tp;
    if t >= MAX_TOK - 5 {
        fail_at(1, 0);
    }
    let par = 0;
    if tok_kind[t] == TK_P && tok_val[t] == P_LP {
        par = 1;
        t = t + 1;
    }
    if t0_simple_tok(t) == 0 {
        return 0;
    }
    r2_k1 = sa_k;
    r2_v1 = sa_v;
    let ol = t0_level_at(t + 1);
    if ol == 0 || (par == 0 && ol <= lv) {
        return 0;
    }
    let op = tok_val[t + 1];
    if !(op == P_AMP || op == P_PIPE || op == P_CARET || op == P_PLUS || op == P_MINUS || op == P_SHL || op == P_SHR || op == P_STAR) {
        return 0;
    }
    if t0_simple_tok(t + 2) == 0 {
        return 0;
    }
    r2_k2 = sa_k;
    r2_v2 = sa_v;
    if (op == P_SHL || op == P_SHR) && (r2_k2 != 1 || r2_v2 > 63) {
        return 0;
    }
    if op == P_STAR && t0_r2_mul_ok(t + 1) == 0 {
        return 0;
    }
    let e = t + 3;
    if par {
        if tok_kind[e] != TK_P || tok_val[e] != P_RP {
            return 0;
        }
        e = e + 1;
    }
    if t0_postfix_at(e) || t0_level_at(e) > lv {
        return 0;
    }
    r2_op = op;
    r2_ot = t + 1;
    r2_end = e;
    return 1;
}

// rcx = the simple operand of kind k (1 immediate, 2 local), value v.
@total fn t0_rcx_simple(k: u64, v: u64) -> u64 {
    if k == 2 {
        t0_loc_rcx(v);
    } else if v < 0x80000000 {
        // mov ecx, imm32
        asm_byte(0xb9);
        asm_u32(v);
    } else {
        asm_mov_imm(RCX, v);
    }
    return 0;
}

// A right operand x * y (the * at token ot) that t0_rhs2 takes: two
// numbers or consts whose product fits (folded here: no multiply runs), or
// a local times a power of two 2^k where the checker proved the product
// does not overflow (tl0c/safety.tl sf_binop, sf_pvs 4 at the "*"), which
// is then shl rcx, k with no trap, as gen_op's proven multiply would be.
@total fn t0_r2_mul_ok(ot: u64) -> u64 {
    if r2_k1 == 1 && r2_k2 == 1 {
        return mulhi(r2_v1, r2_v2) == 0;
    }
    if t0_pv(ot) == 0 {
        return 0;
    }
    if r2_k1 == 1 && r2_k2 == 2 {
        return t0_log2(r2_v1) < 64;
    }
    if r2_k1 == 2 && r2_k2 == 1 {
        return t0_log2(r2_v2) < 64;
    }
    return 0;
}

// Whether t0_rhs2's two numbers or consts fold at compile time: * when
// the product fits, << and >> (t0_rhs2 took counts up to 63 only), & | ^.
@total fn t0_r2_fold_ok() -> u64 {
    let op = r2_op;
    if op == P_STAR {
        return mulhi(r2_v1, r2_v2) == 0;
    }
    return op == P_SHL || op == P_SHR || op == P_AMP || op == P_PIPE || op == P_CARET;
}

// Their value.
@total fn t0_r2_fold() -> u64 {
    let op = r2_op;
    let a = r2_v1;
    let b = r2_v2;
    if op == P_STAR {
        return wmul(a, b);
    }
    if b > 63 {
        b = 63;
    }
    if op == P_SHL {
        return a << b;
    }
    if op == P_SHR {
        return a >> b;
    }
    if op == P_AMP {
        return a & r2_v2;
    }
    if op == P_PIPE {
        return a | r2_v2;
    }
    return a ^ r2_v2;
}

// rcx = the x * y t0_r2_mul_ok took.
@total fn t0_gen_r2mul() -> u64 {
    if r2_k1 == 1 && r2_k2 == 1 {
        t0_rcx_simple(1, wmul(r2_v1, r2_v2));
        return 0;
    }
    let pk = t0_log2(r2_v2);
    let x = r2_v1;
    if r2_k1 == 1 {
        pk = t0_log2(r2_v1);
        x = r2_v2;
    }
    t0_rcx_simple(2, x);
    if pk != 0 && pk < 64 {
        // shl rcx, imm8
        asm_b3(0x48, 0xc1, 0xe1);
        asm_byte(pk);
    }
    return 0;
}

// A right operand load64(x) / load8(x), or of x + C whose + the checker
// proved (sf_pvs 4: no carry, so no jb), x a local: loaded straight into
// rcx ([r + C] for a local in register r) instead of push rax / eval /
// pop rcx. A load has no trap and the left operand is already in rax, so
// the order of evaluation is unchanged. rl_* hold its parts.
var rl_n: u64;
var rl_d: u64;
var rl_c: u64;
var rl_end: u64;
@total fn t0_rhs_ld(lv: u64) -> u64 {
    let t = tp;
    if t >= MAX_TOK - 8 {
        fail_at(1, 0);
    }
    if tok_kind[t] != TK_IDENT || !(tok_val[t] == S_LOAD64 || tok_val[t] == S_LOAD8) {
        return 0;
    }
    if tok_kind[t + 1] != TK_P || tok_val[t + 1] != P_LP {
        return 0;
    }
    if t0_simple_tok(t + 2) == 0 || sa_k != 2 {
        return 0;
    }
    let d = sa_v;
    let c = 0;
    let e = t + 3;
    if tok_kind[e] == TK_P && tok_val[e] == P_PLUS {
        if t0_pv(e) == 0 || t0_simple_tok(e + 1) == 0 || sa_k != 1 || sa_v >= 0x80000000 {
            return 0;
        }
        c = sa_v;
        e = e + 2;
    }
    if tok_kind[e] != TK_P || tok_val[e] != P_RP {
        return 0;
    }
    e = e + 1;
    if t0_postfix_at(e) || t0_level_at(e) > lv {
        return 0;
    }
    rl_n = tok_val[t];
    rl_d = d;
    rl_c = c;
    rl_end = e;
    return 1;
}

// store64 / store8's address, tokens [a, e): a local x, or x + C with
// C a number or const below 2^31 and the + one the checker proved
// (sf_pvs 4: no carry, no trap): st_d its displacement, st_c C.
var st_d: u64;
var st_c: u64;
var st_n: u64;
@total fn t0_st_loc(a: u64, e: u64) -> u64 {
    if a >= MAX_TOK - 4 || e >= MAX_TOK {
        fail_at(1, 0);
    }
    if a < 2 {
        return 0;
    }
    if t0_simple_tok(a) == 0 || sa_k != 2 {
        return 0;
    }
    st_d = sa_v;
    st_c = 0;
    st_n = tok_val[a - 2];
    if tok_kind[a - 2] != TK_IDENT || !(st_n == S_STORE64 || st_n == S_STORE8) {
        return 0;
    }
    if e == a + 1 {
        return 1;
    }
    if e != a + 3 || tok_kind[a + 1] != TK_P || tok_val[a + 1] != P_PLUS || t0_pv(a + 1) == 0 {
        return 0;
    }
    if t0_simple_tok(a + 2) == 0 || sa_k != 1 || sa_v >= 0x80000000 {
        return 0;
    }
    st_c = sa_v;
    return 1;
}

// The store t0_st_loc found, of rax (ck: store8's value check first):
// mov [r + C], rax or mov [r + C], al, r the local's register (or rcx
// loaded from its frame slot); rax keeps the value, the store's result.
@total fn t0_st_emit(ck: u64) -> u64 {
    if ck {
        asm_cmp_rax_255();
        asm_jcc(ASM_CC_A, t0_g_trap);
    }
    let r = rc_use(st_d);
    let b = 1;
    if r == 0 {
        t0_loc_rcx(st_d);
    } else {
        b = r - 1;
    }
    if st_n == S_STORE8 {
        asm_rex(0, 0, b);
        asm_byte(0x88);
    } else {
        asm_rex(1, 0, b);
        asm_byte(0x89);
    }
    t0_ad_mem(0, b, st_c);
    return 0;
}

// rcx = the load t0_rhs_ld found; tp moves past it.
@total fn t0_gen_rhs_ld() -> u64 {
    let r = rc_use(rl_d);
    let b = 1;
    if r == 0 {
        t0_loc_rcx(rl_d);
    } else {
        b = r - 1;
    }
    // mov rcx, [b + C] or movzx rcx, byte [b + C]
    asm_rex(1, 1, b);
    if rl_n == S_LOAD8 {
        asm_b2(0x0f, 0xb6);
    } else {
        asm_byte(0x8b);
    }
    t0_ad_mem(1, b, rl_c);
    tp = rl_end;
    return 0;
}

// rcx = the right operand t0_rhs2 found; tp moves past it. Two numbers or
// consts fold to one (t0_cfold_at's ops but the comparisons, which t0_rhs2
// never takes, and with << left to run).
@total fn t0_gen_rhs2() -> u64 {
    if r2_op == P_STAR {
        t0_gen_r2mul();
        tp = r2_end;
        return 0;
    }
    if r2_k1 == 1 && r2_k2 == 1 {
        let a = r2_v1;
        let b = r2_v2;
        let op0 = r2_op;
        let ok = 1;
        let v = 0;
        if op0 == P_PLUS && b <= T0_U64_MAX - a {
            v = a + b;
        } else if op0 == P_MINUS && b <= a {
            v = a - b;
        } else if op0 == P_AMP {
            v = a & b;
        } else if op0 == P_PIPE {
            v = a | b;
        } else if op0 == P_CARET {
            v = a ^ b;
        } else if op0 == P_SHR && b <= 63 {
            v = a >> b;
        } else {
            ok = 0;
        }
        if ok {
            t0_rcx_simple(1, v);
            tp = r2_end;
            return 0;
        }
    }
    t0_rcx_simple(r2_k1, r2_v1);
    let op = r2_op;
    let v = r2_v2;
    if op == P_SHL || op == P_SHR {
        // shl / shr rcx, imm8
        if op == P_SHL {
            asm_b3(0x48, 0xc1, 0xe1);
        } else {
            asm_b3(0x48, 0xc1, 0xe9);
        }
        asm_byte(v);
    } else if r2_k2 == 2 {
        // op rcx, the local
        let rm = t0_op_rm(op);
        let r = rc_use(v);
        if r == 0 {
            asm_b3(0x48, rm, 0x8d);
            asm_u32(v);
        } else {
            r = r - 1;
            asm_rex(1, 1, r);
            asm_byte(rm);
            asm_byte(0xc8 | (r & 7));
        }
    } else if op == P_AMP && v == 0xffffffff {
        // mov ecx, ecx
        asm_b2(0x89, 0xc9);
    } else if v < 0x80000000 {
        // op rcx, imm32 (81 /ext: add 0, or 1, and 4, sub 5, xor 6)
        let ext = 0;
        if op == P_PIPE {
            ext = 1;
        } else if op == P_AMP {
            ext = 4;
        } else if op == P_MINUS {
            ext = 5;
        } else if op == P_CARET {
            ext = 6;
        }
        asm_b3(0x48, 0x81, 0xc1 | (ext << 3));
        asm_u32(v);
    } else {
        // mov rdx, v; op rcx, rdx
        asm_mov_imm(RDX, v);
        asm_b3(0x48, t0_op_rm(op), 0xca);
    }
    if (op == P_PLUS || op == P_MINUS) && t0_pv(r2_ot) == 0 {
        asm_jcc(CC_B, t0_g_trap);
    }
    tp = r2_end;
    return 0;
}

// ---- global elements as right operands ----
// A binary operator's right operand g[i], g a global array of u64 or u8
// below 2^31 and i a lone number, const or local (no postfix after the
// "]", nothing binding tighter after it), is loaded straight into rcx while
// rax keeps the left operand, instead of push rax / eval / mov rcx, rax /
// pop rax: rcx = i; cmp rcx, n; jae trap (left out when i is known or
// proven below n, as t0_index decides); mov rcx, [rcx * sz + g] (movzx for
// u8). A constant index below n is [g + i * sz] with no check. Nothing
// runs between the left operand and the element, so the check traps where
// the pushed form's did (every trap is the same ud2) and the load is the
// same one load.
var el_k: u64;
var el_v: u64;
var el_g: u64;
var el_n: u64;
var el_sz: u64;
var el_p: u64;
var el_end: u64;
var el_ka: u64;     // a constant index's address

// Whether the tokens at tp are such an operand of an operator of level
// lv: el_* hold its parts.
@total fn t0_rhs_el(lv: u64) -> u64 {
    let t = tp;
    if t >= MAX_TOK - 5 {
        fail_at(1, 0);
    }
    if tok_kind[t] != TK_IDENT || tok_val[t] <= S_CONTINUE {
        return 0;
    }
    if tok_kind[t + 1] != TK_P || tok_val[t + 1] != P_LS || tok_kind[t + 3] != TK_P || tok_val[t + 3] != P_RS {
        return 0;
    }
    let s = tok_val[t];
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    if gen_local(s) != 0 || cn_def[s] || gv_def[s] == 0 {
        return 0;
    }
    let gt = gv_ty[s];
    if gt >= MAX_TY {
        fail_at(1, 0);
    }
    if ty_kind[gt] != TYK_ARR {
        return 0;
    }
    let a = ty_a[gt];
    if a >= MAX_TY {
        fail_at(1, 0);
    }
    let sz = 0;
    if ty_kind[a] == TYK_U64 {
        sz = 8;
    } else if ty_kind[a] == TYK_U8 {
        sz = 1;
    } else {
        return 0;
    }
    let n = ty_b[gt];
    let g = gv_addr[s];
    if n == 0 || n >= 0x80000000 || g >= 0x80000000 || g + n * sz >= 0x80000000 {
        return 0;
    }
    if t0_simple_tok(t + 2) == 0 {
        return 0;
    }
    let ik = sa_k;
    let iv = sa_v;
    if ik == 1 && (iv >= n || iv >= 0x80000000) {
        return 0;
    }
    let e = t + 4;
    if t0_postfix_at(e) || t0_level_at(e) > lv {
        return 0;
    }
    el_k = ik;
    el_v = iv;
    el_g = g;
    el_ka = 0;
    if ik == 1 && iv < 0x80000000 && sz <= 8 {
        // below g + n * sz < 2^31
        el_ka = g + iv * sz;
    }
    el_n = n;
    el_sz = sz;
    el_p = t + 2;
    el_end = e;
    return 1;
}

// rcx = the element t0_rhs_el found; tp moves past it. Its bound (255 for
// u8, else none).
@total fn t0_gen_rhs_el() -> u64 {
    let ru = T0_NOB;
    if el_sz == 1 {
        ru = 255;
    }
    if el_k == 1 {
        // mov rcx, [g + i * sz] / movzx ecx, byte [g + i]
        if el_sz == 8 {
            asm_b3(0x48, 0x8b, 0x0c);
        } else {
            asm_b3(0x0f, 0xb6, 0x0c);
        }
        asm_byte(0x25);
        asm_u32(el_ka);
        tp = el_end;
        return ru;
    }
    let v = el_v;
    // the index's register: its own when the local lives in one, else rcx
    let r = rc_use(v);
    let ir = 1;
    if r == 0 {
        t0_loc_rcx(v);
    } else {
        ir = r - 1;
    }
    if ir >= 16 || ir == 4 {
        fail_at(1, 0);
    }
    if t0_bm_get(v) >= el_n && t0_pv_ix(el_p) == 0 {
        t0_bounds_reg(ir, el_n);
        t0_bm_learn(wadd(v, 1), 1, 0, el_n);
    }
    // mov rcx, [ir * 8 + g] / movzx ecx, byte [ir + g] (SIB, no base)
    let x = (ir >> 3) << 1;
    if el_sz == 8 {
        asm_b3(0x48 | x, 0x8b, 0x0c);
        asm_byte(0xc5 | ((ir & 7) << 3));
    } else {
        if x != 0 {
            asm_byte(0x40 | x);
        }
        asm_b3(0x0f, 0xb6, 0x0c);
        asm_byte(0x05 | ((ir & 7) << 3));
    }
    asm_u32(el_g);
    tp = el_end;
    return ru;
}

// ---- constant operands folded ----
// K1 op K2, both numbers or consts below 2^31 for the left (the imm32 just
// loaded) and any number or const for the right, op one of + - & | ^ >>
// and the comparisons, compiles to the one imm32 of its value when that
// is what the runtime op would give without trapping (no carry, no
// borrow, a shift count below 64); otherwise the op runs as before and
// traps where it did.
@total fn t0_cfold_at(lv: u64, op: u64, al: u64) -> u64 {
    if t0_im_end == 0 || t0_im_end != al || asm_bound_at == al + 1 || al < 5 || asm_code[al - 5] != 0xb8 {
        return 0;
    }
    let a = t0_im_v;
    let save = r_sym;
    if t0_simple_rhs(lv) != 1 {
        r_sym = save;
        return 0;
    }
    let b = r_sym;
    r_sym = save;
    let v = 0;
    if op == P_PLUS {
        if b > T0_U64_MAX - a {
            return 0;
        }
        v = a + b;
    } else if op == P_MINUS {
        if b > a {
            return 0;
        }
        v = a - b;
    } else if op == P_AMP {
        v = a & b;
    } else if op == P_PIPE {
        v = a | b;
    } else if op == P_CARET {
        v = a ^ b;
    } else if op == P_SHR {
        if b > 63 {
            return 0;
        }
        v = a >> b;
    } else if op == P_EQEQ {
        v = a == b;
    } else if op == P_NE {
        v = a != b;
    } else if op == P_LT {
        v = a < b;
    } else if op == P_LE {
        v = a <= b;
    } else if op == P_GT {
        v = a > b;
    } else if op == P_GE {
        v = a >= b;
    } else {
        return 0;
    }
    asm_len = al - 5;
    t0_im_end = 0;
    t0_ub_end = 0;
    t0_imm(v);
    return 1;
}

// The condition code cc with its operands swapped (a cc b == b cc' a).
@total fn t0_cc_swap(cc: u64) -> u64 {
    if cc == CC_B {
        return ASM_CC_A;
    }
    if cc == ASM_CC_A {
        return CC_B;
    }
    if cc == CC_AE {
        return ASM_CC_BE;
    }
    if cc == ASM_CC_BE {
        return CC_AE;
    }
    return cc;
}

// ---- rotations ----
// (x << k) op (x >> m) or (x >> m) op (x << k), x a local, k + m = 64 with
// 0 < k < 64, op one of | ^ + (the halves share no bit, so + cannot carry),
// at the start of an expression that takes op and with nothing after it
// that binds tighter than op, is rol x, k.

// Whether the tokens at tp are such a rotation for gen_expr(min): its
// left-rotate count, or 0; sa_v holds x's displacement.
@total fn t0_rot_at(min: u64) -> u64 {
    let t = tp;
    let i = 0;
    if t >= MAX_TOK - 12 {
        fail_at(1, 0);
    }
    while i < 12 fuel 12 {
        if tok_kind[t + i] == TK_EOF {
            return 0;
        }
        i = i + 1;
    }
    if t >= MAX_TOK {
        fail_at(1, 0);
    }
    if !(tok_kind[t] == TK_P && tok_val[t] == P_LP && tok_kind[t + 4] == TK_P && tok_val[t + 4] == P_RP) {
        return 0;
    }
    if t >= MAX_TOK - 6 {
        fail_at(1, 0);
    }
    if !(tok_kind[t + 6] == TK_P && tok_val[t + 6] == P_LP && tok_kind[t + 10] == TK_P && tok_val[t + 10] == P_RP) {
        return 0;
    }
    if t >= MAX_TOK - 1 {
        fail_at(1, 0);
    }
    if tok_kind[t + 1] != TK_IDENT || tok_kind[t + 7] != TK_IDENT || tok_val[t + 1] != tok_val[t + 7] {
        return 0;
    }
    if t >= MAX_TOK - 3 {
        fail_at(1, 0);
    }
    if tok_kind[t + 3] != TK_NUM || tok_kind[t + 9] != TK_NUM || tok_kind[t + 2] != TK_P || tok_kind[t + 8] != TK_P {
        return 0;
    }
    if t >= MAX_TOK - 2 {
        fail_at(1, 0);
    }
    let s1 = tok_val[t + 2];
    if t >= MAX_TOK - 8 {
        fail_at(1, 0);
    }
    let s2 = tok_val[t + 8];
    let n1 = tok_val[t + 3];
    if t >= MAX_TOK - 9 {
        fail_at(1, 0);
    }
    let n2 = tok_val[t + 9];
    let k = 0;
    if s1 == P_SHL && s2 == P_SHR {
        k = n1;
    } else if s1 == P_SHR && s2 == P_SHL {
        k = n2;
    } else {
        return 0;
    }
    if n1 == 0 || n1 > 63 || n2 == 0 || n2 > 63 || n1 + n2 != 64 {
        return 0;
    }
    if t >= MAX_TOK - 5 {
        fail_at(1, 0);
    }
    let op = tok_val[t + 5];
    if tok_kind[t + 5] != TK_P || !(op == P_PIPE || op == P_CARET || op == P_PLUS) {
        return 0;
    }
    let lv = t0_level_at(t + 5);
    if lv < min || t0_postfix_at(t + 11) || t0_level_at(t + 11) > lv {
        return 0;
    }
    if t0_simple_tok(t + 1) == 0 || sa_k != 2 {
        return 0;
    }
    return k;
}

// Steps tp past one token.
@total fn t0_adv() -> u64 {
    let t = tp;
    if t >= MAX_TOK {
        fail_at(1, 0);
    }
    tp = t + 1;
    return 0;
}

// Precedence climbing (levels shifted by one: gen_expr(1) is stage0's
// expr(0)); a lazy result.
@rec(T0_DEPTH256) fn gen_expr(dep: u64, min: u64) -> u64 {
    if dep == 0 {
        t0_fail(48);
    }
    t0_deep();
    // The left of && holds while its right runs: the bounds its conjuncts
    // give (t0_cond_marks) last until a || or the end, and so do bounds
    // learned in a right operand (it may not run).
    let bm0 = T0_NOB;
    let cs = tp;
    let k = K_VAL;
    let rot = t0_rot_at(min);
    if rot != 0 {
        // rax = x; rol rax, k
        t0_loc_load(sa_v);
        asm_b3(0x48, 0xc1, 0xc0);
        asm_byte(rot);
        let rt = tp;
        if rt >= MAX_TOK - 11 {
            fail_at(1, 0);
        }
        tp = rt + 11;
    } else {
        k = gen_unary(dep - 1);
    }
    let steps = 0;
    while steps < MAX_TOK fuel MAX_TOK {
        let lv = gen_binop();
        if lv == 0 || lv < min {
            break;
        }
        let ot = tp;
        if ot >= MAX_TOK {
            fail_at(1, 0);
        }
        let op = tok_val[ot];
        tp = ot + 1;
        if op == P_ANDAND || op == P_OROR {
            if bm0 == T0_NOB {
                bm0 = bm_n;
            }
            if op == P_ANDAND {
                t0_cond_marks(cs, tp - 1);
            } else {
                bm_n = bm0;
            }
            cs = tp;
            let short = asm_label();
            let end = asm_label();
            gen_value(k);
            if t0_cc_end != 0 && t0_cc_end == asm_len {
                // Right after a comparison's setcc; movzx: jump on its
                // flags (as t0_jfalse).
                let al = asm_len;
                if al < 6 {
                    fail_at(1, 0);
                }
                asm_len = al - 6;
                t0_cc_end = 0;
                if op == P_ANDAND {
                    asm_jcc(t0_cc ^ 1, short);
                } else {
                    asm_jcc(t0_cc, short);
                }
            } else {
                asm_test_rax();
                if op == P_ANDAND {
                    asm_jcc(CC_E, short);
                } else {
                    asm_jcc(CC_NE, short);
                }
            }
            gen_value(gen_expr(dep - 1, lv + 1));
            // A comparison's result is already 0 or 1.
            if !(t0_cc_end != 0 && t0_cc_end == asm_len) {
                asm_truthy();
            }
            asm_jmp(end);
            asm_bind(short);
            if op == P_ANDAND {
                asm_mov_imm(RAX, 0);
            } else {
                asm_mov_imm(RAX, 1);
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
            let comm = op == P_PLUS || op == P_AMP || op == P_PIPE || op == P_CARET || op == P_STAR;
            let lu = T0_NOB;
            // 2^pk * r: the immediate just loaded is dropped, r computed in
            // rax and shifted (t0_shl_mul).
            let pk = 64;
            if ld == 0 {
                gen_value(k);
                lu = t0_ub_get();
                let al = asm_len;
                if t0_cfold_at(lv, op, al) {
                    // folded to one imm: only the operand's token is left
                    sk = 3;
                    pk = 64;
                } else if op == P_STAR && t0_im_end != 0 && t0_im_end == al && asm_bound_at != al + 1 && al >= 5 && asm_code[al - 5] == 0xb8 {
                    pk = t0_log2(t0_im_v);
                    if pk < 64 {
                        asm_len = al - 5;
                        t0_im_end = 0;
                        t0_ub_end = 0;
                    }
                }
                if pk == 64 && sk != 3 {
                    sk = t0_simple_rhs(lv);
                }
            } else {
                lu = t0_bm_get(ld - 1);
                sk = t0_simple_rhs(lv);
                if sk != 0 {
                    if op == P_AMP && sk == 1 && r_sym == 0xffffffff {
                        // mov eax, the local's low half
                        t0_loc_load32(ld - 1);
                        sk = 3;
                    } else if t0_op_cc(op) != 99 {
                        // cmp the local, the operand (rax is the setcc's)
                        t0_cmp_loc(ld - 1, sk, r_sym, t0_op_cc(op));
                        sk = 3;
                    } else {
                        t0_loc_load(ld - 1);
                    }
                    ld = 0;
                } else if comm == 0 && t0_rhs2(lv) {
                    t0_loc_load(ld - 1);
                    ld = 0;
                }
            }
            if pk < 64 {
                gen_value(gen_expr(dep - 1, lv + 1));
                let ru = t0_ub_get();
                t0_nc = t0_pv(ot);
                t0_shl_mul(pk, ru);
                t0_nc = 0;
                t0_ub_fin(op, lu, ru, 0);
            } else if sk == 3 {
                t0_adv();
            } else if ld != 0 {
                gen_value(gen_expr(dep - 1, lv + 1));
                let ru = t0_ub_get();
                let rm = t0_op_rm(op);
                let cc = t0_op_cc(op);
                if op == P_STAR {
                    t0_nc = t0_pv(ot);
                    t0_loc_mul(ld - 1);
                    t0_nc = 0;
                } else if comm {
                    t0_loc_op(rm, ld - 1);
                    t0_nc = t0_pvop(op) && t0_pv(ot);
                    t0_op_tail(op);
                    t0_nc = 0;
                } else if cc != 99 {
                    // cmp rax, the local: the operands swapped.
                    t0_loc_op(rm, ld - 1);
                    cc = t0_cc_swap(cc);
                    asm_setcc(cc);
                    asm_movzx_eax_al();
                    t0_cc_end = asm_len;
                    t0_cc = cc;
                } else {
                    asm_mov_rcx_rax();
                    t0_loc_load(ld - 1);
                    gen_op(op);
                }
                t0_ub_fin(op, lu, ru, 0);
            } else if sk == 0 && t0_rhs2(lv) && r2_k1 == 1 && r2_k2 == 1 && t0_r2_fold_ok() {
                // C1 op C2 folded (t0_r2_fold): an immediate
                let v = t0_r2_fold();
                t0_nc = t0_pvop(op) && t0_pv(ot);
                t0_gen_op_simple(op, 1, v, lu);
                t0_nc = 0;
                tp = r2_end;
                t0_ub_fin(op, lu, v, 1);
            } else if sk == 0 && t0_rhs2(lv) {
                t0_gen_rhs2();
                t0_nc = t0_pvop(op) && t0_pv(ot);
                gen_op(op);
                t0_nc = 0;
            } else if sk == 0 && t0_rhs_ld(lv) {
                t0_gen_rhs_ld();
                t0_nc = t0_pvop(op) && t0_pv(ot);
                gen_op(op);
                t0_nc = 0;
            } else if sk == 0 && t0_rhs_el(lv) {
                let ru = t0_gen_rhs_el();
                t0_nc = t0_pvop(op) && t0_pv(ot);
                gen_op(op);
                t0_nc = 0;
                t0_ub_fin(op, lu, ru, 0);
            } else if sk == 1 && op == P_PCT && t0_div_test(r_sym, min) {
                // x % d == 0 or != 0: tp is past the 0
            } else if sk != 0 {
                let v = r_sym;
                t0_nc = t0_pvop(op) && t0_pv(ot);
                t0_gen_op_simple(op, sk, v, lu);
                t0_nc = 0;
                t0_adv();
                if sk == 1 {
                    t0_ub_fin(op, lu, v, 1);
                } else {
                    t0_ub_fin(op, lu, t0_bm_get(v), 0);
                }
            } else {
                // A left operand that is an imm32 just loaded (a number or
                // const, no effects) is dropped and comes back after the
                // right operand: no push and pop.
                let al = asm_len;
                let kl = 0;
                if t0_im_end != 0 && t0_im_end == al && asm_bound_at != al + 1 && al >= 5 && asm_code[al - 5] == 0xb8 && t0_im_v < 0x80000000 {
                    kl = t0_im_v + 1;
                    asm_len = al - 5;
                    t0_im_end = 0;
                    t0_ub_end = 0;
                } else {
                    asm_push_rax();
                }
                gen_value(gen_expr(dep - 1, lv + 1));
                let ru = t0_ub_get();
                // rax = left, rcx = right; an op whose operands commute
                // (a comparison swapped) takes them the other way round:
                // pop rcx, one instruction for mov rcx, rax; pop rax
                let op2 = t0_op_comm(op);
                t0_nc = t0_pvop(op) && t0_pv(ot);
                if kl != 0 && op2 != 0 {
                    // rax = right op2 K (op K, imm32 or rcx)
                    t0_gen_op_simple(op2, 1, kl - 1, ru);
                } else if kl != 0 {
                    // mov rcx, rax; mov eax, K
                    asm_mov_rcx_rax();
                    asm_byte(0xb8);
                    asm_u32(kl - 1);
                    gen_op(op);
                } else {
                    if op2 != 0 {
                        asm_pop_rcx();
                    } else {
                        asm_bin_operands();
                        op2 = op;
                    }
                    gen_op(op2);
                }
                t0_nc = 0;
                t0_ub_fin(op, lu, ru, 0);
            }
        }
        k = K_VAL;
        steps = steps + 1;
    }
    if bm0 != T0_NOB {
        bm_n = bm0;
    }
    return k;
}

// "!" unary, a number, ( expr ), a call or a name, then postfix [i] and .f.
@rec(T0_DEPTH256) fn gen_unary(dep: u64) -> u64 {
    if dep == 0 {
        t0_fail(48);
    }
    t0_deep();
    if eat_p(P_BANG) {
        gen_value(gen_unary(dep - 1));
        asm_not();
        return K_VAL;
    }
    let k = K_VAL;
    let p = tp;
    if p >= MAX_TOK {
        fail_at(1, 0);
    }
    if tok_kind[p] == TK_NUM {
        t0_imm(tok_val[p]);
        tp = p + 1;
    } else if eat_p(P_LP) {
        k = gen_expr(dep - 1, 1);
        want_p(P_RP);
    } else {
        let n = p_ident();
        if eat_p(P_LP) {
            gen_call(dep - 1, n);
            if n == S_LOAD8 {
                t0_ub_set(255);
            } else if n == S_LOAD32 {
                t0_ub_set(4294967295);
            }
        } else {
            k = T0_K_NAME;
            r_sym = n;
        }
    }
    let steps = 0;
    while steps < MAX_TOK fuel MAX_TOK {
        if eat_p(P_LS) {
            // A global's address is left to t0_index.
            let gb = 0;
            let t = 0;
            if k == T0_K_NAME {
                let s = r_sym;
                if s >= SYM_CAP {
                    fail_at(1, 0);
                }
                if gv_def[s] == 0 {
                    t0_fail(30);
                }
                t = gv_ty[s];
                let ga = gv_addr[s];
                if ga >= T0_NOB {
                    fail_at(1, 0);
                }
                gb = ga + 1;
            } else {
                t = gen_to_place(k);
            }
            if t >= MAX_TY {
                fail_at(1, 0);
            }
            if ty_kind[t] != TYK_ARR {
                t0_fail(31);
            }
            let e = ty_a[t];
            t0_index(dep - 1, gb, ty_b[t], ty_size(e));
            k = K_PLACE;
            r_ty = e;
        } else if eat_p(P_DOT) {
            let t = gen_to_place(k);
            let f = p_ident();
            if t >= MAX_TY {
                fail_at(1, 0);
            }
            if ty_kind[t] != TYK_STRUCT {
                t0_fail(32);
            }
            let a = ty_a[t];
            if a >= SYM_CAP {
                fail_at(1, 0);
            }
            let r = st_of[a];
            if r == 0 {
                t0_fail(24);
            }
            if r > MAX_ST {
                fail_at(1, 0);
            }
            let i = st_first[r - 1];
            let nf = st_nf[r - 1];
            if i > MAX_FD || nf > MAX_FD {
                fail_at(1, 0);
            }
            let e = i + nf;
            if e > MAX_FD {
                fail_at(1, 0);
            }
            // i < MAX_FD follows from i < e <= MAX_FD.
            while i < e && i < MAX_FD && fd_sym[i] != f fuel MAX_FD {
                i = i + 1;
            }
            if i == e {
                t0_fail(33);
            }
            if i >= MAX_FD {
                fail_at(1, 0);
            }
            let off = fd_off[i];
            if t0_ea_end != 0 && t0_ea_end == asm_len && off < 0x10000 && t0_ea_d < 0x7fff0000 {
                // Fold the field offset into the pending lea.
                asm_len = t0_ea_at;
                t0_lea(t0_ea_b, t0_ea_i, t0_ea_s, t0_ea_d + off);
            } else if off < 0x10000 {
                t0_lea(0, 16, 0, off);
            } else {
                asm_field(off);
            }
            k = K_PLACE;
            r_ty = fd_ty[i];
        } else {
            return k;
        }
        steps = steps + 1;
    }
    return k;
}

// A global [u8; N] named by a buffer argument (Gen::byte_buf): its type.
@total fn gen_byte_buf(buf: u64) -> u64 {
    if buf >= SYM_CAP {
        fail_at(1, 0);
    }
    if gv_def[buf] == 0 {
        t0_fail(41);
    }
    let t = gv_ty[buf];
    if t >= MAX_TY {
        fail_at(1, 0);
    }
    if ty_kind[t] != TYK_ARR {
        t0_fail(42);
    }
    let a = ty_a[t];
    if a >= MAX_TY {
        fail_at(1, 0);
    }
    if ty_kind[a] != TYK_U8 {
        t0_fail(42);
    }
    return t;
}

// A function's argument: a global array or struct (a bare name that is not
// a local or const) or an aggregate place (g.arr, a[i] of struct type)
// passes its address; anything else is a value as gen_value makes it.
@total fn gen_arg(k: u64) -> u64 {
    if k == T0_K_NAME {
        let s = r_sym;
        if s >= SYM_CAP {
            fail_at(1, 0);
        }
        if gen_local(s) == 0 && cn_def[s] == 0 && gv_def[s] != 0 {
            if ty_aggregate(gv_ty[s]) {
                asm_mov_imm(RAX, gv_addr[s]);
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

@total fn ty_aggregate(t: u64) -> u64 {
    if t >= MAX_TY {
        fail_at(1, 0);
    }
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
@total fn t0_arg_end(t: u64) -> u64 {
    let depth = 0;
    while t < MAX_TOK && tok_kind[t] != TK_EOF fuel MAX_TOK {
        if depth >= MAX_TOK {
            fail_at(1, 0);
        }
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
    if t >= MAX_TOK {
        fail_at(1, 0);
    }
    return t;
}

// Whether token t is a simple argument followed by end (P_COMMA or P_RP):
// sa_k 1 an immediate sa_v, 2 a local at displacement sa_v.
@total fn t0_simple_at(t: u64, end: u64) -> u64 {
    if t >= MAX_TOK - 1 {
        fail_at(1, 0);
    }
    if tok_kind[t + 1] != TK_P || tok_val[t + 1] != end {
        return 0;
    }
    if t >= MAX_TOK {
        fail_at(1, 0);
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
    let v = tok_val[t];
    if v >= SYM_CAP {
        fail_at(1, 0);
    }
    if cn_def[v] {
        sa_k = 1;
        sa_v = cn_val[v];
        return 1;
    }
    return 0;
}

// Whether tokens t.. are carry() then ")" (carry the intrinsic).
@total fn t0_carry_at(t: u64) -> u64 {
    if t >= MAX_TOK {
        fail_at(1, 0);
    }
    if tok_kind[t] != TK_IDENT || tok_val[t] != S_CARRY || fn_def[S_CARRY] != 0 {
        return 0;
    }
    if t >= MAX_TOK - 3 {
        fail_at(1, 0);
    }
    return tok_kind[t + 1] == TK_P && tok_val[t + 1] == P_LP && tok_kind[t + 2] == TK_P && tok_val[t + 2] == P_RP && tok_kind[t + 3] == TK_P && tok_val[t + 3] == P_RP;
}

// Register dst (1 rcx, 2 rdx) = the simple argument at token t (re-read).
@total fn t0_load_simple(t: u64, end: u64, dst: u64) -> u64 {
    t0_simple_at(t, end);
    if sa_k == 1 {
        asm_mov_imm(dst, sa_v);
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

// When the argument at tp is a lone number (below 2^31), const or local
// followed by "," or ")": push it and move past it; else 0.
@total fn t0_push_simple() -> u64 {
    let p = tp;
    if p >= MAX_TOK - 1 {
        fail_at(1, 0);
    }
    let e = tok_val[p + 1];
    if tok_kind[p + 1] != TK_P || !(e == P_COMMA || e == P_RP) {
        return 0;
    }
    if t0_simple_at(tp, e) == 0 {
        return 0;
    }
    if sa_k == 1 {
        if sa_v >= 0x80000000 {
            return 0;
        }
        // push imm32
        asm_byte(0x68);
        asm_u32(sa_v);
    } else {
        let r = rc_use(sa_v);
        if r == 0 {
            // push qword [rbp + disp32]
            asm_b2(0xff, 0xb5);
            asm_u32(sa_v);
        } else {
            r = r - 1;
            asm_rex(0, 0, r);
            asm_byte(0x50 | (r & 7));
        }
    }
    t0_adv();
    return 1;
}

// ---- inlining ----
// A call to a small function is compiled in place: its body's tokens are
// compiled again where the call is, as a block whose returns jump to its
// end. A function is inlined (il_scan) when its body has at most IL_MAX
// tokens, counting those of the calls inlined in it, and no typed let; at
// a call site it is inlined only when it comes before the function being
// compiled in the source (il_cur), so the inlined code was already
// compiled once on its own (any compile error is still reported where it
// was) and inlining cannot recurse. The arguments are evaluated in order,
// each exactly once, into fresh frame slots that bind the parameters (an
// argument that is a lone local of the caller, for a parameter the body
// never assigns, binds the parameter to that local itself: nothing in the
// arguments or the body can change it). The body sees only its own locals
// (il_lb hides the caller's), the bounds it learns are dropped after it,
// and every trap is the same ud2. The call's depth guard is kept: before
// the body (after the last argument's value), depth + level > MAX_DEPTH
// traps, and a real call inside an inlined body raises the counter by the
// inline level around it, so every depth trap fires where it did.

const IL_MAX = 256;
const IL_SMALL = 128;
const IL_STK = 4096;
// Per function symbol: its expanded body tokens (0: not inlined), its
// index in fl_* + 1, the parameters its body assigns (bit k).
var il_cost: [u64; SYM_CAP];
var il_fi: [u64; SYM_CAP];
var il_asg: [u64; SYM_CAP];
// Too long to inline, but might be once its constant arguments fold its ifs.
var il_big: [u8; SYM_CAP];
var il_on: u64;
// The first local of the body being compiled, the index of the function
// whose body it is, and the inline nesting level.
var il_lb: u64;
var il_cur: u64;
var il_lvl: u64;
// The bound arguments of the calls being inlined: displacement, bound
// (T0_NOB for an alias of a caller's local), alias.
var il_sd: [u64; IL_STK];
var il_su: [u64; IL_STK];
var il_sa: [u64; IL_STK];
var il_sn: u64;
// Returns compiled as a jump (gen_stmt's and il_call's).
var t0_nret: u64;

// ---- constant arguments of inlined calls ----
// An inlined call's argument that is a lone number or const (t0_cval), for
// a u64 parameter the callee never assigns, binds the parameter as a const
// while its body compiles (cn_def / cn_val, which every name lookup reads
// right after the body's locals): its uses compile as immediates, and an
// if on it folds (t0_kfold). Only the bindings of the body being compiled
// are in force: il_call takes the caller's out around a nested body.
var il_ks: [u64; IL_STK];   // the parameter
var il_kv: [u64; IL_STK];   // its value
var il_kd: [u8; IL_STK];    // cn_def before
var il_ko: [u64; IL_STK];   // cn_val before
var il_kn: u64;
var il_kb: u64;             // the first binding of the body being compiled

// Takes bindings [a, b) out of force, the latest first.
@total fn il_kundo(a: u64, b: u64) -> u64 {
    if b > IL_STK {
        fail_at(1, 0);
    }
    let i = b;
    while i > a && i <= IL_STK fuel IL_STK {
        i = i - 1;
        let s = il_ks[i];
        if s >= SYM_CAP {
            fail_at(1, 0);
        }
        cn_def[s] = il_kd[i];
        cn_val[s] = il_ko[i];
    }
    return 0;
}

// Puts bindings [a, b) in force.
@total fn il_kdo(a: u64, b: u64) -> u64 {
    if b > IL_STK {
        fail_at(1, 0);
    }
    let i = a;
    while i < b fuel IL_STK {
        let s = il_ks[i];
        if s >= SYM_CAP {
            fail_at(1, 0);
        }
        cn_def[s] = 1;
        cn_val[s] = il_kv[i];
        i = i + 1;
    }
    return 0;
}

// Whether s is a parameter bound in the body being compiled.
@total fn il_kbound(s: u64) -> u64 {
    let i = il_kb;
    while i < il_kn && i < IL_STK fuel IL_STK {
        if il_ks[i] == s {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// Whether parameter k of function i (fl index) is declared u64.
@total fn il_pu64(i: u64, k: u64) -> u64 {
    let t = il_ptok(i, k);
    if t >= MAX_TOK - 3 {
        return 0;
    }
    return tok_kind[t] == TK_IDENT && tok_kind[t + 1] == TK_P && tok_val[t + 1] == P_COLON && tok_kind[t + 2] == TK_IDENT && tok_val[t + 2] == S_U64 && tok_kind[t + 3] == TK_P;
}

// The token of parameter k of function i (fl index).
@total fn il_ptok(i: u64, k: u64) -> u64 {
    if i >= MAX_FN {
        fail_at(1, 0);
    }
    let t0 = fl_tok[i];
    if t0 >= MAX_TOK {
        fail_at(1, 0);
    }
    let t = t0 + 1;
    let j = 0;
    let depth = 0;
    while j < k && t < MAX_TOK fuel MAX_TOK {
        if depth >= MAX_TOK {
            fail_at(1, 0);
        }
        if tok_kind[t] == TK_P {
            let v = tok_val[t];
            if v == P_LS {
                depth = depth + 1;
            } else if v == P_RS {
                if depth == 0 {
                    fail_at(1, 0);
                }
                depth = depth - 1;
            } else if v == P_COMMA && depth == 0 {
                j = j + 1;
            } else if v == P_RP && depth == 0 {
                return t;
            }
        }
        t = t + 1;
    }
    return t;
}

// The parameters of function i (fl index) named v, as bits.
@total fn il_pmask(i: u64, v: u64) -> u64 {
    let m = 0;
    let k = 0;
    if i >= MAX_FN {
        fail_at(1, 0);
    }
    let s = fl_sym[i];
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    let np = fn_np[s];
    while k < np && k < 64 fuel 64 {
        let t = il_ptok(i, k);
        if t >= MAX_TOK {
            fail_at(1, 0);
        }
        if tok_kind[t] == TK_IDENT && tok_val[t] == v {
            m = m | (1 << k);
        }
        k = k + 1;
    }
    return m;
}

// Which functions are inlined (before pass 2 compiles any).
@total fn il_scan() -> u64 {
    il_on = ASM_DEPTH_ADDR < 0x80000000 && ASM_MAX_DEPTH < 0x80000000 && ASM_MAX_DEPTH > 1024;
    let i = 0;
    while i < n_fl fuel MAX_FN {
        let s = fl_sym[i];
        if s >= SYM_CAP {
            fail_at(1, 0);
        }
        il_fi[s] = i + 1;
        il_cost[s] = 0;
        il_asg[s] = 0;
        il_big[s] = 0;
        let b = t0_find_lb(fl_tok[i]);
        let e = t0_block_end(b);
        if e > MAX_TOK || b >= MAX_TOK {
            fail_at(1, 0);
        }
        // e > b + 1, and the body's e - b - 2 tokens at most IL_MAX.
        let b2 = b + 2;
        let ok = 0;
        let cost = 0;
        if il_on && e >= b2 {
            let w = e - b2;
            ok = w <= IL_MAX && fn_np[s] <= 64;
            if ok {
                cost = w;
            }
        }
        let t = b + 1;
        // big: only the length stopped it (the assignments are still read)
        let big = il_on && e >= b2 && fn_np[s] <= 64 && !ok;
        while (ok || big) && t + 1 < e && t < T0_TOK2 fuel MAX_TOK {
            if tok_kind[t] == TK_IDENT && tok_val[t] > S_CONTINUE && tok_kind[t + 1] == TK_P {
                let v = tok_val[t];
                if v >= SYM_CAP {
                    fail_at(1, 0);
                }
                let nv = tok_val[t + 1];
                if nv == P_LP && ok && fn_def[v] && il_cost[v] != 0 && il_fi[v] <= i {
                    let ic = il_cost[v];
                    // cost > IL_MAX clears ok and ends the scan.
                    if ic > IL_MAX || cost > IL_MAX {
                        fail_at(1, 0);
                    }
                    cost = cost + ic;
                    if cost > IL_MAX {
                        ok = 0;
                        big = 1;
                    }
                } else if nv == P_EQ {
                    if s >= SYM_CAP {
                        fail_at(1, 0);
                    }
                    il_asg[s] = il_asg[s] | il_pmask(i, v);
                }
            }
            if tok_kind[t] == TK_IDENT && tok_val[t] == S_LET && tok_kind[t + 2] == TK_P && tok_val[t + 2] == P_COLON {
                ok = 0;
                big = 0;
            }
            t = t + 1;
        }
        if ok {
            il_cost[s] = cost;
        } else if big {
            il_big[s] = 1;
        }
        i = i + 1;
    }
    return 0;
}

// Whether the call of n (after its "(") is compiled in place.
// ---- inlining loop-bearing @total callees ----
// A @total callee whose body has a loop, up to IL_MAX expanded tokens and
// called from at most IL_HOT_ALL places in the program, is also inlined
// outside loops where the function being compiled calls it at most twice
// itself (not inside an inlined body): the call's frame and its
// callee-saved saves and restores go, for at most IL_HOT_ALL copies of
// the body. il_cc counts the calls of each function in the body being
// compiled (il_hcount), il_lp caches whether a body has a loop (0 not
// known, 1 no, 2 yes).
const IL_HOT_ALL = 8;
var il_cc: [u8; SYM_CAP];
var il_lp: [u8; SYM_CAP];
// the calls of each function in the whole program, up to 255 (il_hall)
var il_ca: [u8; SYM_CAP];

// il_ca from every token but definitions (once, before the functions
// compile).
fn il_hall() -> u64 {
    let t = 1;
    while t < t0_n_tok && t < MAX_TOK - 1 fuel MAX_TOK {
        if tok_kind[t] == TK_IDENT && tok_kind[t + 1] == TK_P && tok_val[t + 1] == P_LP && !(tok_kind[t - 1] == TK_IDENT && tok_val[t - 1] == S_FN) {
            let s = tok_val[t];
            if s < SYM_CAP {
                let v = il_ca[s];
                if v < 255 {
                    il_ca[s] = v + 1;
                }
            }
        }
        t = t + 1;
    }
    return 0;
}

// The calls in function i's body counted into il_cc (on 1) or cleared.
fn il_hcount(i: u64, on: u64) -> u64 {
    if i >= SF_FN || i >= n_fl {
        return 0;
    }
    let t = sf_bs[i];
    let e = sf_be[i];
    while t < e && t + 1 < MAX_TOK fuel MAX_TOK {
        if tok_kind[t] == TK_IDENT && tok_kind[t + 1] == TK_P && tok_val[t + 1] == P_LP {
            let s = tok_val[t];
            if s < SYM_CAP {
                if on == 0 {
                    il_cc[s] = 0;
                } else {
                    let v = il_cc[s];
                    if v < 255 {
                        il_cc[s] = v + 1;
                    }
                }
            }
        }
        t = t + 1;
    }
    return 0;
}

@total fn il_hot(n: u64) -> u64 {
    if n >= SYM_CAP || il_lvl != 0 || il_cc[n] > 2 || il_ca[n] > IL_HOT_ALL || il_cost[n] > IL_MAX {
        return 0;
    }
    if (sf_attr[n] & SF_A_TOTAL) == 0 {
        return 0;
    }
    if il_lp[n] == 0 {
        il_lp[n] = 1;
        let fi1 = il_fi[n];
        if fi1 != 0 && fi1 <= SF_FN {
            let t = sf_bs[fi1 - 1];
            let e = sf_be[fi1 - 1];
            while t < e && t < MAX_TOK fuel MAX_TOK {
                if tok_kind[t] == TK_IDENT && tok_val[t] == S_WHILE {
                    il_lp[n] = 2;
                    break;
                }
                t = t + 1;
            }
        }
    }
    return il_lp[n] == 2;
}

@total fn il_can(n: u64) -> u64 {
    let sn = il_sn;
    if n >= SYM_CAP || sn > IL_STK {
        fail_at(1, 0);
    }
    let np = fn_np[n];
    if np > IL_STK {
        return 0;
    }
    // a memoised function or a generation's ender (tl0c/gens.tl) is called
    return il_on && fn_def[n] && il_cost[n] != 0 && (il_cost[n] <= IL_SMALL || n_loops != 0 || il_hot(n)) && il_fi[n] <= il_cur && sn + np <= IL_STK && gn_noinline(n) == 0;
}

// The inlined call's depth guard at level lv: depth + lv > MAX_DEPTH traps
// (cmp qword [addr], MAX_DEPTH - lv + 1; jae trap).
@total fn il_guard(lv: u64) -> u64 {
    if t0_df {
        return 0;
    }
    if lv > ASM_MAX_DEPTH {
        fail_at(1, 0);
    }
    if lv > t0_ilx {
        t0_ilx = lv;
    }
    if t0_ilh {
        return 0;
    }
    asm_b3(0x49, 0x81, 0xfa);   // cmp r10, MAX - lv + 1
    asm_u32(ASM_MAX_DEPTH - lv + 1);
    asm_jcc(CC_AE, t0_g_trap);
    return 0;
}

// add (ext 0) or sub (ext 5) qword [depth], lv.
@total fn il_bump(ext: u64, lv: u64) -> u64 {
    if t0_df {
        return 0;
    }
    asm_b3(0x49, 0x83, 0xc2 | (ext << 3));   // add / sub r10, lv
    asm_byte(lv);
    return 0;
}

// The call of function n after its "(", compiled in place; rax = its result.
// An inlined body that starts with an accessor guard ("if A > B ||
// B - A < K { .. }" or "if A > B || K > B - A { .. }", tl0c/safety.tl
// sf_gd_fn) the checker proved false at this call on every real walk
// (sf_gd_call: A + K <= B from the
// arguments' intervals or a relation, sf_pvs 4 at the call's name token
// nt): the body is compiled from after the guard's "}", without its test
// or its block. tp is just after the body's "{".
fn t0_gd_skip(nt: u64, n: u64, fi: u64) -> u64 {
    if nt >= MAX_TOK || fi >= SF_FN || tok_kind[nt] != TK_IDENT || tok_val[nt] != n || sf_pvs[nt] != 4 {
        return 0;
    }
    let bs = sf_bs[fi];
    if bs >= MAX_TOK || sf_gd_fn(fi) == 0 || tp != bs + 1 || sf_gdz <= tp {
        return 0;
    }
    tp = sf_gdz;
    return 1;
}

@rec(T0_DEPTH256) fn il_call(dep: u64, n: u64) -> u64 {
    if dep == 0 {
        t0_fail(48);
    }
    if n >= SYM_CAP {
        fail_at(1, 0);
    }
    // il_can saw il_cost[n] != 0, which il_scan sets only with il_fi[n].
    let fi1 = il_fi[n];
    if fi1 == 0 {
        fail_at(1, 0);
    }
    let fi = fi1 - 1;
    let np = fn_np[n];
    // the call (the token after its "("), whose proofs safety.tl recorded
    let at = tp;
    // il_scan inlines only functions of at most 64 parameters.
    if np > 64 {
        fail_at(1, 0);
    }
    let s0 = n_slots;
    let st = il_sn;
    if st > IL_STK {
        fail_at(1, 0);
    }
    // the call's name, before its "(" (sf_gd_call's token)
    let nt = SF_NONE;
    if tp >= 2 {
        nt = tp - 2;
    }
    let na = 0;
    let guarded = 0;
    let steps = 0;
    while steps < MAX_TOK && eat_p(P_RP) == 0 fuel MAX_TOK {
        let alias = 0;
        let p = tp;
        // na counts the iterations; il_can left room for np slots.
        if p >= T0_TOK1 || na >= MAX_TOK {
            fail_at(1, 0);
        }
        let e = tok_val[p + 1];
        if na < np && tok_kind[p + 1] == TK_P && (e == P_COMMA || e == P_RP) && ((il_asg[n] >> na) & 1) == 0 && il_pu64(fi, na) {
            // a lone number or const: the parameter is bound to it
            let v = t0_cval(p);
            if t0_cv_ok {
                let sn = il_sn;
                if sn >= IL_STK {
                    fail_at(1, 0);
                }
                il_sd[sn] = v;
                il_su[sn] = T0_NOB;
                il_sa[sn] = 2;
                il_sn = sn + 1;
                t0_adv();
                alias = 1;
            }
        }
        if alias == 0 && na < np && tok_kind[p] == TK_IDENT && tok_val[p] > S_CONTINUE && tok_kind[p + 1] == TK_P && (e == P_COMMA || e == P_RP) && ((il_asg[n] >> na) & 1) == 0 {
            let d = gen_local(tok_val[p]);
            if d != 0 {
                let sn = il_sn;
                if sn >= IL_STK {
                    fail_at(1, 0);
                }
                il_sd[sn] = d - 1;
                il_su[sn] = T0_NOB;
                il_sa[sn] = 1;
                il_sn = sn + 1;
                t0_adv();
                alias = 1;
            }
        }
        if alias == 0 {
            gen_arg(gen_expr(dep - 1, 1));
            let u = t0_ub_get();
            if na + 1 == np && tk_is_p(P_RP) {
                // The guard after the last argument's value, before its
                // store (unobservable), so the body's first load of it can
                // be dropped.
                let lv = il_lvl;
                if lv >= ASM_MAX_DEPTH {
                    fail_at(1, 0);
                }
                il_guard(lv + 1);
                guarded = 1;
            }
            let d = gen_slot();
            t0_loc_store(d);
            if na < np {
                let sn = il_sn;
                if sn >= IL_STK {
                    fail_at(1, 0);
                }
                il_sd[sn] = d;
                il_su[sn] = u;
                il_sa[sn] = 0;
                il_sn = sn + 1;
            }
        }
        na = na + 1;
        if eat_p(P_COMMA) == 0 {
            want_p(P_RP);
            break;
        }
        steps = steps + 1;
    }
    if na != np {
        t0_fail(44);
    }
    let lv = il_lvl;
    if lv >= ASM_MAX_DEPTH {
        fail_at(1, 0);
    }
    if guarded == 0 {
        il_guard(lv + 1);
    }
    let tp0 = tp;
    let nl = n_loc;
    let lb = il_lb;
    let ret = g_ret;
    let stp = t0_stmt_tp;
    let bm = bm_n;
    let cur = il_cur;
    let ex = t0_exit;
    let r0 = t0_nret;
    il_lvl = lv + 1;
    il_lb = n_loc;
    // the caller's bindings out of force, this body's in
    let kb0 = il_kb;
    let kn0 = il_kn;
    il_kundo(kb0, kn0);
    il_kb = kn0;
    let k = 0;
    if np > 64 {
        fail_at(1, 0);
    }
    while k < np fuel 64 {
        let j = st + k;
        if j >= IL_STK {
            fail_at(1, 0);
        }
        let pt = il_ptok(fi, k);
        if pt >= MAX_TOK {
            fail_at(1, 0);
        }
        if il_sa[j] == 2 {
            let kn = il_kn;
            let ps = tok_val[pt];
            if kn >= IL_STK || ps >= SYM_CAP {
                fail_at(1, 0);
            }
            il_ks[kn] = ps;
            il_kv[kn] = il_sd[j];
            il_kd[kn] = cn_def[ps];
            il_ko[kn] = cn_val[ps];
            il_kn = kn + 1;
        } else {
            gen_push_local(tok_val[pt], il_sd[j]);
            if il_sa[j] == 0 {
                t0_bm_set(il_sd[j], il_su[j]);
            }
        }
        k = k + 1;
    }
    il_kdo(kn0, il_kn);
    il_sn = st;
    il_cur = fi;
    ic_ev(IC_INL, n);
    t0_pre_entry(dep - 1, fi, at);
    tp = t0_find_lb(fl_tok[fi]);
    want_p(P_LB);
    g_ret = asm_label();
    t0_gd_skip(nt, n, fi);
    // A return that ends the body falls through to its end.
    let fell = 1;
    let steps = 0;
    while steps < MAX_TOK && eat_p(P_RB) == 0 fuel MAX_TOK {
        fell = 1;
        if tk_is_kw(S_RETURN) {
            t0_stmt_tp = tp;
            t0_adv();
            if eat_p(P_SEMI) {
                asm_mov_imm(RAX, 0);
            } else {
                gen_value(gen_expr(dep - 1, 1));
                want_p(P_SEMI);
            }
            fell = 0;
            if tk_is_p(P_RB) == 0 {
                asm_jmp(g_ret);
                let ic1 = t0_nret;
                if ic1 >= T0_U64_MAX {
                    fail_at(1, 0);
                }
                t0_nret = ic1 + 1;
            }
        } else {
            gen_stmt(dep - 1);
            if t0_dead {
                // a folded if left by return: the rest never runs
                t0_dead = 0;
                tp = t0_skip_rest(tp);
                fell = 0;
            }
        }
        steps = steps + 1;
    }
    if fell {
        asm_mov_imm(RAX, 0);
    }
    if t0_nret != r0 {
        // a jmp to the end right before it goes
        let al = asm_len;
        let nf = asm_n_fixups;
        if fell == 0 && al >= 5 && nf > 0 && asm_bound_at != al + 1 && asm_code[al - 5] == 0xe9 && asm_fix_at[nf - 1] == al - 4 && asm_fix_label[nf - 1] == g_ret {
            asm_len = al - 5;
            asm_n_fixups = nf - 1;
        }
        // Other paths join here: what rax was known to be no longer holds.
        asm_bind(g_ret);
        t0_cc_end = 0;
        t0_ub_end = 0;
        t0_ea_end = 0;
    }
    ic_ev(IC_LNI, n);
    t0_nret = r0;
    il_kundo(kn0, il_kn);
    il_kn = kn0;
    il_kb = kb0;
    il_kdo(kb0, kn0);
    tp = tp0;
    n_loc = nl;
    il_lb = lb;
    g_ret = ret;
    t0_stmt_tp = stp;
    bm_n = bm;
    il_cur = cur;
    t0_exit = ex;
    n_slots = s0;
    il_lvl = lv;
    return 0;
}

// A call after "(": an intrinsic or a function; rax = its result.
// ---- register arguments ----
// A function of 1 to T0_RA_MAX parameters takes its arguments in
// registers: the last in rax, the one before it in rcx, then rdx
// (t0_ra_reg). The caller evaluates them in order as before, pushing each
// but the last (a later one may be a call), then pops them into their
// registers and loads the simple ones (a lone number, const or local: no
// effects, no trap, and calls cannot change a caller's local) straight
// into theirs; nothing is left to pop after the call. The callee moves each
// into the register the allocator gave the parameter, or else into a frame
// slot after the saved registers; pass 1 counts a parameter's uses under
// its stack displacement as before. No local lives in rax, rcx or rdx, and
// the prologue (depth guard, saves) touches none of them.
const T0_RA_MAX = 3;
@total fn t0_ra(np: u64) -> u64 {
    return np >= 1 && np <= T0_RA_MAX;
}

// mov r, a (r64, r64).
@total fn t0_mov_rr(r: u64, a: u64) -> u64 {
    asm_rex(1, a, r);
    asm_byte(0x89);
    asm_byte(0xc0 | ((a & 7) << 3) | (r & 7));
    return 0;
}

// Register r = the simple argument whose end token is e.
@total fn t0_ra_simple(e: u64, r: u64) -> u64 {
    if e == 0 || e >= MAX_TOK {
        fail_at(1, 0);
    }
    t0_load_simple(e - 1, tok_val[e], r);
    return 0;
}

// A call of function n (1 to T0_RA_MAX parameters) after its "(": the
// argument k of np goes in register np - 1 - k (0 rax, 1 rcx, 2 rdx).
@rec(T0_DEPTH256) fn t0_call_ra(dep: u64, n: u64) -> u64 {
    if dep == 0 {
        t0_fail(48);
    }
    if n >= SYM_CAP {
        fail_at(1, 0);
    }
    let np = fn_np[n];
    if np == 0 || np > T0_RA_MAX {
        fail_at(1, 0);
    }
    // A simple argument k's token + 1 (loaded after the others), else 0.
    let s0 = 0;
    let s1 = 0;
    let s2 = 0;
    let na = 0;
    while na < MAX_TOK && eat_p(P_RP) == 0 fuel MAX_TOK {
        let p = tp;
        if p >= MAX_TOK - 1 {
            fail_at(1, 0);
        }
        let e = tok_val[p + 1];
        let simple = 0;
        if na < np && tok_kind[p + 1] == TK_P && (e == P_COMMA || e == P_RP) {
            simple = t0_simple_at(p, e);
        }
        if simple {
            if na == 0 {
                s0 = p + 1;
            } else if na == 1 {
                s1 = p + 1;
            } else {
                s2 = p + 1;
            }
            t0_adv();
        } else {
            gen_arg(gen_expr(dep - 1, 1));
            if na + 1 < np {
                asm_push_rax();
            }
        }
        na = na + 1;
        if eat_p(P_COMMA) == 0 {
            want_p(P_RP);
            break;
        }
    }
    if na != np {
        t0_fail(44);
    }
    // Pop the pushed arguments, the latest first (argument np - 2 into
    // rcx, np - 3 into rdx), then load the simple ones.
    if np == 3 {
        if s1 == 0 {
            asm_byte(0x59);
        }
        if s0 == 0 {
            asm_byte(0x5a);
        }
    } else if np == 2 && s0 == 0 {
        asm_byte(0x59);
    }
    if s0 != 0 {
        t0_ra_simple(s0, np - 1);
    }
    if s1 != 0 && np >= 2 {
        t0_ra_simple(s1, np - 2);
    }
    if s2 != 0 && np >= 3 {
        t0_ra_simple(s2, np - 3);
    }
    if il_lvl != 0 {
        il_bump(0, il_lvl);
    }
    t0_ncall = 1;
    asm_call(fn_label[n]);
    ic_ev(IC_CALL, n);
    if il_lvl != 0 {
        il_bump(5, il_lvl);
    }
    return 0;
}

// ---- inlining a long function whose constant arguments fold it ----
// A call of an il_big function with constant arguments is inlined when
// what its body compiles to with them bound (t0_kfold on its top-level
// ifs; nothing after an if whose taken block ends in return) is no longer
// than an inlined function may be.
const IL_KLVL = 4;

// The tokens of [a, b) plus the inlined lengths of the calls among them.
@total fn il_krange(a: u64, b: u64, fi: u64) -> u64 {
    let c = 0;
    let t = a;
    if b >= MAX_TOK {
        fail_at(1, 0);
    }
    while t < b fuel MAX_TOK {
        if c > IL_MAX * 4 {
            return c;
        }
        c = c + 1;
        if tok_kind[t] == TK_IDENT && tok_val[t] > S_CONTINUE && tok_kind[t + 1] == TK_P && tok_val[t + 1] == P_LP {
            let v = tok_val[t];
            if v >= SYM_CAP {
                fail_at(1, 0);
            }
            if fn_def[v] && il_fi[v] <= fi {
                let ic = il_cost[v];
                if ic > IL_MAX {
                    fail_at(1, 0);
                }
                c = c + ic;
            }
        }
        t = t + 1;
    }
    return c;
}

// The end of the statement at t (one past its ; or its last block, after
// any else chain).
@total fn il_kstmt(t: u64) -> u64 {
    let i = t;
    let depth = 0;
    while i < MAX_TOK && tok_kind[i] != TK_EOF fuel MAX_TOK {
        if tok_kind[i] == TK_P && i + 1 < MAX_TOK {
            let v = tok_val[i];
            if v == P_LP || v == P_LS || v == P_LB {
                if depth >= MAX_TOK {
                    fail_at(1, 0);
                }
                depth = depth + 1;
            } else if (v == P_RP || v == P_RS) && depth > 0 {
                depth = depth - 1;
            } else if v == P_RB && depth > 0 {
                depth = depth - 1;
                if depth == 0 && !(tok_kind[i + 1] == TK_IDENT && tok_val[i + 1] == S_ELSE) {
                    return i + 1;
                }
            } else if depth == 0 && v == P_SEMI {
                return i + 1;
            }
        }
        i = i + 1;
    }
    return i;
}

// cost + r, or IL_MAX + 1 past IL_MAX.
@total fn il_kadd(cost: u64, r: u64) -> u64 {
    if cost > IL_MAX || r > IL_MAX {
        return IL_MAX + 1;
    }
    return cost + r;
}

// The folded length of the body block at b of function fi (with its
// constant parameters bound), or IL_MAX + 1 when longer than IL_MAX.
@total fn il_kbody(b: u64, fi: u64) -> u64 {
    let e = t0_block_end(b);
    if e == 0 || e >= MAX_TOK {
        fail_at(1, 0);
    }
    let end = e - 1;
    let cost = 0;
    let t = b + 1;
    let ns = 0;
    while t < end && cost <= IL_MAX && ns < 4096 fuel 4096 {
        ns = ns + 1;
        if tok_kind[t] == TK_IDENT && tok_val[t] == S_IF {
            let c = t + 1;
            let done = 0;
            let steps = 0;
            // an if and its else ifs, as far as they fold
            while done == 0 && steps < 64 fuel 64 {
                steps = steps + 1;
                let kf = t0_kfold(c);
                if kf == 0 || kf == 3 {
                    let se = il_kstmt(t);
                    cost = il_kadd(cost, il_krange(t, se, fi));
                    t = se;
                    done = 1;
                } else {
                    let lb = t0_kf_lb;
                    let be = t0_kf_skip(lb);
                    if kf == 2 {
                        cost = il_kadd(cost, il_krange(lb, be, fi));
                        // its block ends in return: nothing after it runs
                        if be >= 3 && tok_kind[be - 2] == TK_P && tok_val[be - 2] == P_SEMI && il_kret(lb, be) {
                            return cost;
                        }
                        let se = il_kstmt(t);
                        t = se;
                        done = 1;
                    } else if be < MAX_TOK - 1 && tok_kind[be] == TK_IDENT && tok_val[be] == S_ELSE {
                        if tok_kind[be + 1] == TK_IDENT && tok_val[be + 1] == S_IF {
                            c = be + 2;
                        } else {
                            let ee = t0_kf_skip(be + 1);
                            cost = il_kadd(cost, il_krange(be + 1, ee, fi));
                            t = ee;
                            done = 1;
                        }
                    } else {
                        t = be;
                        done = 1;
                    }
                }
            }
        } else {
            let se = il_kstmt(t);
            if se <= t {
                fail_at(1, 0);
            }
            cost = il_kadd(cost, il_krange(t, se, fi));
            t = se;
        }
    }
    if cost > IL_MAX || t < end {
        return IL_MAX + 1;
    }
    return cost;
}

// Whether the last statement of the block [lb, be) is a return.
@total fn il_kret(lb: u64, be: u64) -> u64 {
    if be < 2 || be >= MAX_TOK {
        return 0;
    }
    let i = lb + 1;
    let last = 0;
    let ns = 0;
    while i < be - 1 && ns < 4096 fuel 4096 {
        ns = ns + 1;
        last = i;
        let se = il_kstmt(i);
        if se <= i {
            return 0;
        }
        i = se;
    }
    if last == 0 || i < be - 1 {
        return 0;
    }
    return tok_kind[last] == TK_IDENT && tok_val[last] == S_RETURN;
}

// Whether the call of n after its "(" (at tp) is inlined because its
// constant arguments fold it short enough.
@total fn il_kcan(n: u64) -> u64 {
    if n >= SYM_CAP || il_sn > IL_STK {
        fail_at(1, 0);
    }
    // too long to inline as it is: past IL_MAX (il_big), or past IL_SMALL
    // outside a loop (il_can)
    if (il_big[n] == 0 && il_cost[n] <= IL_SMALL) || il_on == 0 || fn_def[n] == 0 || il_lvl >= IL_KLVL || il_fi[n] > il_cur || il_fi[n] == 0 {
        return 0;
    }
    let np = fn_np[n];
    if np > 64 || il_sn + np > IL_STK || np == 0 {
        return 0;
    }
    let f1 = il_fi[n];
    if f1 == 0 {
        return 0;
    }
    let fi = f1 - 1;
    // the constant arguments, bound as il_call would bind them (the
    // caller's locals and bindings out of sight)
    let kn0 = il_kn;
    let k = 0;
    let t = tp;
    let depth = 0;
    let start = t;
    let any = 0;
    while t < MAX_TOK && tok_kind[t] != TK_EOF && k < np fuel MAX_TOK {
        if tok_kind[t] == TK_P {
            let v = tok_val[t];
            if v == P_LP || v == P_LS {
                if depth >= MAX_TOK {
                    fail_at(1, 0);
                }
                depth = depth + 1;
            } else if (v == P_RP || v == P_RS) && depth > 0 {
                depth = depth - 1;
            } else if depth == 0 && (v == P_COMMA || v == P_RP) {
                if t > start && t - start == 1 && ((il_asg[n] >> k) & 1) == 0 && il_pu64(fi, k) {
                    let cv = t0_cval(start);
                    if t0_cv_ok {
                        let kn = il_kn;
                        let pt = il_ptok(fi, k);
                        if kn >= IL_STK || pt >= MAX_TOK {
                            fail_at(1, 0);
                        }
                        let ps = tok_val[pt];
                        if ps >= SYM_CAP {
                            fail_at(1, 0);
                        }
                        il_ks[kn] = ps;
                        il_kv[kn] = cv;
                        il_kn = kn + 1;
                        any = 1;
                    }
                }
                k = k + 1;
                start = t + 1;
                if v == P_RP {
                    break;
                }
            }
        }
        t = t + 1;
    }
    if any == 0 {
        il_kn = kn0;
        return 0;
    }
    let lb = il_lb;
    il_lb = n_loc;
    let kb0 = il_kb;
    il_kundo(kb0, kn0);
    // il_kd / il_ko of the tentative bindings, then in force
    let j = kn0;
    while j < il_kn && j < IL_STK fuel IL_STK {
        let s = il_ks[j];
        if s >= SYM_CAP {
            fail_at(1, 0);
        }
        il_kd[j] = cn_def[s];
        il_ko[j] = cn_val[s];
        j = j + 1;
    }
    il_kdo(kn0, il_kn);
    let cost = il_kbody(t0_find_lb(fl_tok[fi]), fi);
    il_kundo(kn0, il_kn);
    il_kn = kn0;
    il_kdo(kb0, kn0);
    il_lb = lb;
    return cost <= IL_SMALL || (n_loops != 0 && cost <= IL_MAX);
}

// ---- the wide memory forms (lex.tl S_VCOPY..S_VEQ) ----
//
// vcopy(d, s, n), vzero(d, n), viszero(a, n) and veq(a, b, n), n a number
// or const in 16..256, touch the n bytes at each address in VEX chunks:
// T0_VW-byte ymm chunks at 0, W, 2W, ... and, when W does not divide n,
// one more ending at n (overlapping the one before it); below T0_VW bytes,
// 16-byte xmm chunks the same way. The checks prove the n bytes at every
// address (safety.tl sf_vop: rg_raw(arg, n), as load64's 8 bytes), so the
// chunks read and write only those bytes. vcopy reads every chunk (at most
// 8, ymm0..ymm7) before it writes any, so it is a memmove and the
// overlapping chunk writes back the bytes it read; viszero and veq OR the
// chunks (or their XOR) together and vptest the result once, a
// comparison's flags a branch takes directly (t0_vtest). An address that
// is a local's register, or a proven + C on one (t0_ad_take), is the
// chunks' base and displacement itself.
// The chunk width: moves to target_zen4.tl's TZ_WIDE_BYTES.
const T0_VW = 32;

// VEX (map 0F) of vector register r (0-7), first source v (0-7), length
// l (0 xmm, 1 ymm), pp (1: 66, 2: F3) and opcode op on [b + d] (b any
// general register; d below 2^31): the two-byte prefix c5 R~ vvvv~ L pp,
// or the three-byte one (c4, B~ clear) for b in r8-r15; ModRM, rsp's and
// r12's SIB, then no displacement, disp8 or disp32 (rbp and r13 take
// disp8 0).
@total fn t0_vxm(v: u64, l: u64, pp: u64, op: u64, r: u64, b: u64, d: u64) -> u64 {
    let p = ((15 - (v & 15)) << 3) | ((l & 1) << 2) | (pp & 3);
    if b >= 8 {
        asm_b3(0xc4, 0xc1, p);
    } else {
        asm_b2(0xc5, 0x80 | p);
    }
    asm_byte(op & 255);
    let g = ((r & 7) << 3) | (b & 7);
    if d == 0 && (b & 7) != 5 {
        asm_byte(g);
    } else if d < 128 {
        asm_byte(0x40 | g);
    } else {
        asm_byte(0x80 | g);
    }
    if (b & 7) == 4 {
        asm_byte(0x24);
    }
    if d < 128 {
        if d != 0 || (b & 7) == 5 {
            asm_byte(d);
        }
    } else {
        asm_u32(d & 0x7fffffff);
    }
    return 0;
}

// The offset of chunk i of n bytes in c-byte chunks (n >= c).
@total fn t0_vo(i: u64, c: u64, n: u64) -> u64 {
    if c == 0 || c > 32 || n < c || n > 256 || i >= 8 {
        fail_at(1, 0);
    }
    if (i + 1) * c <= n {
        return i * c;
    }
    return n - c;
}

// vptest v0, v0; sete al; movzx eax, al: rax = 1 when v0 is all zero, as
// a comparison's setcc; movzx (t0_cc_end), so a branch on it right after
// jumps on ZF itself (t0_jfalse).
@total fn t0_vtest(l: u64) -> u64 {
    asm_b3(0xc4, 0xe2, 0x79 | ((l & 1) << 2));
    asm_b2(0x17, 0xc0);
    asm_setcc(CC_E);
    asm_movzx_eax_al();
    t0_cc_end = asm_len;
    t0_cc = CC_E;
    return 0;
}

// asm_len after vcopy's or vzero's xor eax, eax (its value 0): an
// expression statement drops it (gen_stmt).
var t0_vz_end: u64;

// A wide form's call, tp after its "(" (see above).
@rec(T0_DEPTH256) fn t0_vop(dep: u64, n: u64) -> u64 {
    if dep == 0 {
        t0_fail(48);
    }
    let two = n == S_VCOPY || n == S_VEQ;
    // the second address: simple (a number, const or local) or not
    let a1 = MAX_TOK;
    let s1 = 0;
    if two {
        let e0 = t0_arg_end(tp);
        if e0 >= MAX_TOK - 1 {
            fail_at(1, 0);
        }
        a1 = e0 + 1;
        s1 = t0_simple_at(a1, P_COMMA);
    }
    gen_value(gen_expr(dep - 1, 1));
    // the first address: base b0 (rax unless a local's register), disp o0
    let b0 = 0;
    let o0 = 0;
    if two == 0 || s1 {
        // nothing runs between here and the chunks but a load into rcx
        let dv = t0_ad_take();
        if dv != 0 {
            o0 = dv - 1;
            if t0_ad_r != 0 {
                b0 = t0_ad_r - 1;
            }
        }
    }
    want_p(P_COMMA);
    let b1 = 1;
    if two {
        if s1 {
            t0_simple_at(a1, P_COMMA);
            if sa_k == 1 {
                asm_mov_imm(RCX, sa_v);
            } else {
                let r = rc_use(sa_v);
                if r != 0 {
                    // a local's register itself
                    b1 = r - 1;
                } else {
                    // mov rcx, [rbp + disp32] (t0_load_simple)
                    asm_b3(0x48, 0x8b, 0x8d);
                    asm_u32(sa_v);
                }
            }
            tp = a1 + 1;
        } else {
            asm_push_rax();
            gen_value(gen_expr(dep - 1, 1));
            asm_bin_operands();
        }
        want_p(P_COMMA);
    }
    // n: a number or const in 16..256 (error 39 otherwise)
    if t0_simple_at(tp, P_RP) == 0 || sa_k != 1 || sa_v < 16 || sa_v > 256 {
        t0_fail(39);
    }
    let w = sa_v;
    let t2 = tp;
    if t2 >= MAX_TOK {
        fail_at(1, 0);
    }
    tp = t2 + 2;
    if o0 > 0x7fffff00 {
        fail_at(1, 0);
    }
    let c = T0_VW;
    let l = 1;
    if w < T0_VW {
        c = 16;
        l = 0;
    }
    let cnt = (w + c - 1) / c;
    if cnt > 8 || cnt == 0 {
        fail_at(1, 0);
    }
    let i = 0;
    if n == S_VCOPY {
        // vmovdqu vI, [s + oI] for every chunk, then vmovdqu [d + oI], vI
        while i < cnt fuel 8 {
            t0_vxm(0, l, 2, 0x6f, i, b1, t0_vo(i, c, w));
            i = i + 1;
        }
        i = 0;
        while i < cnt fuel 8 {
            t0_vxm(0, l, 2, 0x7f, i, b0, o0 + t0_vo(i, c, w));
            i = i + 1;
        }
        asm_b2(0x31, 0xc0);
        t0_vz_end = asm_len;
    } else if n == S_VZERO {
        // vpxor xmm0, xmm0, xmm0 (ymm0's upper half too); vmovdqu [d + oI], v0
        asm_b2(0xc5, 0xf9);
        asm_b2(0xef, 0xc0);
        while i < cnt fuel 8 {
            t0_vxm(0, l, 2, 0x7f, 0, b0, o0 + t0_vo(i, c, w));
            i = i + 1;
        }
        asm_b2(0x31, 0xc0);
        t0_vz_end = asm_len;
    } else if n == S_VISZERO {
        // vmovdqu v0, [a]; vpor v0, v0, [a + oI] for the rest; vptest
        t0_vxm(0, l, 2, 0x6f, 0, b0, o0);
        i = 1;
        while i < cnt fuel 8 {
            t0_vxm(0, l, 1, 0xeb, 0, b0, o0 + t0_vo(i, c, w));
            i = i + 1;
        }
        t0_vtest(l);
    } else {
        // vmovdqu v0, [a]; vpxor v0, v0, [b]; for the rest vmovdqu v1,
        // [a + oI]; vpxor v1, v1, [b + oI]; vpor v0, v0, v1; vptest
        t0_vxm(0, l, 2, 0x6f, 0, b0, o0);
        t0_vxm(0, l, 1, 0xef, 0, b1, 0);
        i = 1;
        while i < cnt fuel 8 {
            let o = t0_vo(i, c, w);
            t0_vxm(0, l, 2, 0x6f, 1, b0, o0 + o);
            t0_vxm(1, l, 1, 0xef, 1, b1, o);
            // vpor v0, v0, v1
            asm_b2(0xc5, 0xfd ^ ((1 - l) << 2));
            asm_b2(0xeb, 0xc1);
            i = i + 1;
        }
        t0_vtest(l);
    }
    return 0;
}

@rec(T0_DEPTH256) fn gen_call(dep: u64, n: u64) -> u64 {
    if dep == 0 {
        t0_fail(48);
    }
    if n >= SYM_CAP {
        fail_at(1, 0);
    }
    if il_can(n) || il_kcan(n) {
        return il_call(dep - 1, n);
    }
    if n == S_VCOPY || n == S_VZERO || n == S_VISZERO || n == S_VEQ {
        return t0_vop(dep - 1, n);
    }
    // the token after the call's "(" (t0_pv_call)
    let cs0 = tp;
    // 0 a function, 1 one argument, 2 two (rax, rcx), 3 (x, buf, y, z), 4 argc,
    // 5 three pushed (mprotect, call2), 6 seven pushed (syscall6), 7 a buffer
    // (bufaddr).
    let kind = 0;
    if n == S_NOT || n == S_ARENA_RESERVE || n == S_BSWAP || n == S_PREFETCH {
        kind = 1;
    } else if n == S_MULHI || n == S_ROTL || n == S_ROTR {
        kind = 2;
    } else if n == S_ADC || n == S_SBB {
        kind = 5;
    } else if n == S_CARRY || n == S_CALLDEPTH || n == S_MFENCE || n == S_PAUSE || n == S_RDTSC || n == S_SFENCE {
        kind = 4;
    } else if n == S_EXIT || n == S_NEG || n == S_ARENA || n == S_MMAP || n == S_LOAD64 || n == S_LOAD8 || n == S_LOAD32 {
        kind = 1;
    } else if n == S_WADD || n == S_WSUB || n == S_WMUL || n == S_SAR || n == S_SLT || n == S_STORE64 || n == S_STORE8 || n == S_STORE32 || n == S_STORE64_NT {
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
        t0_vol = 1;
        if n == S_CALL2 {
            vol = 2;
        }
        rc_save_vol(1, vol == 2);
    }
    // 1: rax, rcx loaded directly; 2: rax, rcx, rdx; 3: and rdx = carry();
    // 4, 5: rax, rcx and a carry-in that is the number 0, 1 (no rdx).
    let fast = 0;
    // A bound of a two-argument intrinsic's second argument (store8's
    // value: at most 255 needs no check).
    let u1 = T0_NOB;
    // store64 / store8's displacement + 1 (t0_ad_take), 0 for none
    let sdisp = 0;
    // wadd / wsub / wmul's immediate + 1, 0 for none (rcx)
    let wimm = 0;
    // store64 / store8 at a local address (t0_st_loc): the address's end
    let ste = 0;
    if kind == 2 || (kind == 5 && (n == S_ADC || n == S_SBB)) {
        let e0 = t0_arg_end(tp);
        if e0 >= MAX_TOK {
            fail_at(1, 0);
        }
        if tok_kind[e0] == TK_P && tok_val[e0] == P_COMMA && e0 > tp {
            let a1 = e0 + 1;
            if kind == 2 && (n == S_STORE64 || n == S_STORE8) && t0_simple_at(a1, P_RP) == 0 && t0_st_loc(tp, e0) {
                // store64 / store8 at a local x or x + C (its + proven): the
                // value first, in rax, then the store through x's register
                // (t0_st_emit). Reading x cannot trap and the value cannot
                // change a local, so this is the same store of the same
                // value as address first, value second.
                tp = a1;
                gen_value(gen_expr(dep - 1, 1));
                u1 = t0_ub_get();
                want_p(P_RP);
                na = 2;
                fast = 9;
                ste = e0;
            } else if kind == 2 && t0_simple_at(a1, P_RP) {
                gen_value(gen_expr(dep - 1, 1));
                if n == S_STORE64 || n == S_STORE8 || n == S_STORE32 || n == S_STORE64_NT {
                    sdisp = t0_ad_take();
                }
                want_p(P_COMMA);
                // wadd / wsub / wmul by a number or const below 2^31: the
                // immediate form, no rcx
                t0_simple_at(a1, P_RP);
                if sa_k == 1 && sa_v < 0x80000000 && (n == S_WADD || n == S_WSUB || n == S_WMUL) {
                    wimm = sa_v + 1;
                } else {
                    t0_load_simple(a1, P_RP, 1);
                }
                if sa_k == 1 {
                    u1 = sa_v;
                } else {
                    u1 = t0_bm_get(sa_v);
                }
                tp = a1 + 2;
                na = 2;
                fast = 1;
            } else if kind == 5 && t0_simple_at(a1, P_COMMA) {
                let a2 = a1 + 2;
                if a2 >= MAX_TOK {
                    fail_at(1, 0);
                }
                if t0_simple_at(a2, P_RP) {
                    fast = 2;
                    if sa_k == 1 && sa_v <= 1 && tok_kind[a2] == TK_NUM {
                        fast = 4 + sa_v;
                    }
                } else if t0_carry_at(a2) {
                    fast = 3;
                }
                if fast != 0 {
                    gen_value(gen_expr(dep - 1, 1));
                    want_p(P_COMMA);
                    t0_load_simple(a1, P_COMMA, 1);
                    if fast == 2 {
                        t0_load_simple(a2, P_RP, 2);
                        tp = a2 + 2;
                    } else if fast >= 4 {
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
    if kind == 0 && t0_ra(fn_np[n]) {
        return t0_call_ra(dep - 1, n);
    }
    let args = 0;
    while args < MAX_TOK && fast == 0 && eat_p(P_RP) == 0 fuel MAX_TOK {
        // na counts the iterations here.
        if na >= MAX_TOK {
            fail_at(1, 0);
        }
        // A function's argument that is a lone number, const or local is
        // pushed as it is: push imm32 / push r64 / push [rbp + disp32].
        if kind == 0 && t0_push_simple() {
            na = na + 1;
            if eat_p(P_COMMA) == 0 {
                want_p(P_RP);
                break;
            }
        } else {
            let k = gen_expr(dep - 1, 1);
            if (kind == 3 && na == 1) || (kind == 7 && na == 0) {
                if k != T0_K_NAME {
                    t0_fail(40);
                }
                let bs = r_sym;
                if bs >= SYM_CAP {
                    fail_at(1, 0);
                }
                buf = bs;
            } else {
                if kind == 0 {
                    gen_arg(k);
                } else {
                    gen_value(k);
                    if kind == 2 && na == 1 {
                        u1 = t0_ub_get();
                    }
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
        args = args + 1;
    }
    if buf >= SYM_CAP {
        fail_at(1, 0);
    }
    if kind == 1 {
        if na != 1 {
            t0_fail(39);
        }
        if n == S_EXIT {
            // mov rdi, rax; mov eax, 60; syscall
            asm_mov_rdi_rax();
            asm_mov_imm(RAX, ASM_SYS_EXIT);
            asm_syscall();
        } else if n == S_NEG {
            asm_b3(0x48, 0xf7, 0xd8);
        } else if n == S_ARENA {
            asm_call(l_arena);
        } else if n == S_MMAP {
            asm_call(l_mmap);
        } else if n == S_LOAD64 {
            let dv = t0_ad_take();
            if dv != 0 {
                t0_ad_emit(0, dv - 1);
            } else {
                asm_load_rax_mrax();
            }
        } else if n == S_LOAD32 {
            // mov eax, [rax] (zero-extends)
            let dv = t0_ad_take();
            if dv != 0 {
                t0_ad_emit(4, dv - 1);
            } else {
                asm_b2(0x8b, 0x00);
            }
        } else if n == S_NOT {
            // not rax
            asm_b3(0x48, 0xf7, 0xd0);
        } else if n == S_BSWAP {
            // bswap rax
            asm_b3(0x48, 0x0f, 0xc8);
        } else if n == S_PREFETCH {
            // prefetcht0 [rax]; xor eax, eax (a hint: no fault, no result)
            asm_b3(0x0f, 0x18, 0x08);
            asm_b2(0x31, 0xc0);
        } else if n == S_ARENA_RESERVE {
            // Trap on 0 bytes or an arena already mapped; [rt_vars + 24] =
            // rax; rax = 0.
            asm_test_rax();
            asm_jcc(CC_E, t0_g_trap);
            asm_mov_imm(RCX, rt_vars);
            asm_b2(0x48, 0x83);
            asm_b2(0x39, 0x00);
            asm_jcc(CC_NE, t0_g_trap);
            asm_b2(0x48, 0x89);
            asm_b2(0x41, 0x18);
            asm_mov_imm(RAX, 0);
        } else {
            let dv = t0_ad_take();
            if dv != 0 {
                t0_ad_emit(1, dv - 1);
            } else {
                asm_movzx_eax_mrax();
            }
        }
    } else if kind == 2 {
        if na != 2 {
            t0_fail(39);
        }
        if fast == 0 {
            asm_bin_operands();
        }
        if wimm != 0 && n == S_WADD {
            // add rax, imm32 (wrapping, as the trapless proven + is: a
            // load or store right after takes it as its displacement)
            asm_b2(0x48, 0x05);
            asm_u32(wimm - 1);
            t0_ad_end = asm_len;
        } else if wimm != 0 && n == S_WSUB {
            // sub rax, imm32
            asm_b2(0x48, 0x2d);
            asm_u32(wimm - 1);
        } else if wimm != 0 {
            // imul rax, rax, imm32
            asm_b3(0x48, 0x69, 0xc0);
            asm_u32(wimm - 1);
        } else if n == S_WADD {
            asm_add_rax_rcx();
        } else if n == S_WSUB {
            asm_sub_rax_rcx();
        } else if n == S_WMUL {
            asm_b2(0x48, 0x0f);
            asm_b2(0xaf, 0xc1);
        } else if n == S_SAR {
            if t0_pv_call(cs0) == 0 {
                asm_cmp_rcx_63();
                asm_jcc(ASM_CC_A, t0_g_trap);
            }
            asm_b3(0x48, 0xd3, 0xf8);
        } else if n == S_SLT {
            asm_cmp_set(12);
        } else if n == S_MULHI {
            // mul rcx; mov rax, rdx
            asm_b3(0x48, 0xf7, 0xe1);
            asm_b3(0x48, 0x89, 0xd0);
        } else if n == S_ROTL || n == S_ROTR {
            if t0_pv_call(cs0) == 0 {
                asm_cmp_rcx_63();
                asm_jcc(ASM_CC_A, t0_g_trap);
            }
            if n == S_ROTL {
                asm_b3(0x48, 0xd3, 0xc0);
            } else {
                asm_b3(0x48, 0xd3, 0xc8);
            }
        } else if fast == 9 {
            // the value may have held other stores: the address again
            if t0_st_loc(cs0, ste) == 0 {
                fail_at(1, 0);
            }
            t0_st_emit(n == S_STORE8 && u1 > 255 && t0_pv_call(cs0) == 0);
        } else if n == S_STORE64_NT {
            // movnti [rax], rcx; mov rax, rcx
            if sdisp != 0 {
                t0_ad_emit(6, sdisp - 1);
            } else {
                asm_b2(0x48, 0x0f);
                asm_b2(0xc3, 0x08);
            }
            asm_b3(0x48, 0x89, 0xc8);
            t0_sv_end = asm_len;
        } else if n == S_STORE32 {
            // mov rdx, rcx; shr rdx, 32; jne trap (unless the value is
            // known to be below 2^32); mov [rax], ecx; mov rax, rcx
            if u1 > 4294967295 && t0_pv_call(cs0) == 0 {
                asm_b3(0x48, 0x89, 0xca);
                asm_b2(0x48, 0xc1);
                asm_b2(0xea, 0x20);
                asm_jcc(CC_NE, t0_g_trap);
            }
            if sdisp != 0 {
                t0_ad_emit(5, sdisp - 1);
            } else {
                asm_b2(0x89, 0x08);
            }
            asm_b3(0x48, 0x89, 0xc8);
            t0_sv_end = asm_len;
        } else if n == S_STORE64 {
            // mov [rax], rcx; mov rax, rcx (xchg rax, rcx is 3 uops)
            if sdisp != 0 {
                t0_ad_emit(2, sdisp - 1);
            } else {
                asm_b3(0x48, 0x89, 0x08);
            }
            asm_b3(0x48, 0x89, 0xc8);
            t0_sv_end = asm_len;
        } else {
            // cmp rcx, 255; ja trap (unless the value is known to be at
            // most 255); mov [rax], cl; mov rax, rcx
            if u1 > 255 && t0_pv_call(cs0) == 0 {
                asm_b3(0x48, 0x81, 0xf9);
                asm_u32(255);
                asm_jcc(ASM_CC_A, t0_g_trap);
            }
            if sdisp != 0 {
                t0_ad_emit(3, sdisp - 1);
            } else {
                asm_b2(0x88, 0x08);
            }
            asm_b3(0x48, 0x89, 0xc8);
            t0_sv_end = asm_len;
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
            if t >= MAX_TY {
                fail_at(1, 0);
            }
            asm_mov_imm(RCX, ty_b[t]);
            asm_cmp_rax_rcx();
            asm_jcc(ASM_CC_A, t0_g_trap);
            asm_mov_imm(RAX, gv_addr[buf]);
            asm_add_rsi_rax();
            asm_call(l_argv);
        } else if n == S_READ {
            if t >= MAX_TY {
                fail_at(1, 0);
            }
            asm_sys_rw(ASM_SYS_READ, ty_b[t], gv_addr[buf], t0_g_trap);
        } else {
            if t >= MAX_TY {
                fail_at(1, 0);
            }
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
            if fast < 3 {
                asm_b2(0x48, 0x83);
                asm_b2(0xfa, 0x01);
                asm_jcc(ASM_CC_A, t0_g_trap);
            }
            // CF = the carry-in: shr r11d, 1 (carry() itself, 0 or 1),
            // shr edx, 1, nothing for the number 0 (add/sub rax, rcx) or
            // stc for the number 1; adc/sbb rax, rcx; r11 = CF: setb r11b.
            // The carry lives in r11, which no local uses when the program
            // calls adc, sbb or carry; it starts at 0 and only ever holds 0
            // or 1 (syscalls and call2 save it), so its upper bits are 0 and
            // setb r11b alone sets all of it.
            if fast == 3 {
                asm_b3(0x41, 0xd1, 0xeb);
            } else if fast == 5 {
                asm_byte(0xf9);
            } else if fast != 4 {
                asm_b2(0xd1, 0xea);
            }
            if fast == 4 {
                if n == S_ADC {
                    asm_add_rax_rcx();
                } else {
                    asm_sub_rax_rcx();
                }
            } else if n == S_ADC {
                asm_b3(0x48, 0x11, 0xc8);
            } else {
                asm_b3(0x48, 0x19, 0xc8);
            }
            asm_b2(0x41, 0x0f);
            asm_b2(0x92, 0xc3);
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
        asm_mov_imm(RAX, gv_addr[buf]);
    } else if kind == 4 {
        if na != 0 {
            t0_fail(39);
        }
        if n == S_CARRY {
            // mov rax, r11
            asm_b3(0x4c, 0x89, 0xd8);
        } else if n == S_CALLDEPTH {
            t0_ncall = 1;
            // mov rax, r10
            asm_b3(0x4c, 0x89, 0xd0);
        } else if n == S_SFENCE {
            // sfence; xor eax, eax
            asm_b3(0x0f, 0xae, 0xf8);
            asm_b2(0x31, 0xc0);
        } else if n == S_MFENCE {
            // mfence; xor eax, eax
            asm_b3(0x0f, 0xae, 0xf0);
            asm_b2(0x31, 0xc0);
        } else if n == S_PAUSE {
            // pause; xor eax, eax
            asm_b2(0xf3, 0x90);
            asm_b2(0x31, 0xc0);
        } else if n == S_RDTSC {
            // lfence; rdtsc; shl rdx, 32; or rax, rdx (rdx is never a
            // local's register or a pending argument here: mulhi's rule)
            asm_b3(0x0f, 0xae, 0xe8);
            asm_b2(0x0f, 0x31);
            asm_b2(0x48, 0xc1);
            asm_b2(0xe2, 0x20);
            asm_b3(0x48, 0x09, 0xd0);
        } else {
            asm_mov_imm(RCX, t0_rt_at(16));
            asm_b3(0x48, 0x8b, 0x01);
            asm_load_rax_mrax();
        }
    } else {
        if n >= SYM_CAP {
            fail_at(1, 0);
        }
        if na != fn_np[n] {
            t0_fail(44);
        }
        // Inside an inlined body the counter is short by the inline level.
        if il_lvl != 0 {
            il_bump(0, il_lvl);
        }
        t0_ncall = 1;
        asm_call_args(fn_label[n], na);
        ic_ev(IC_CALL, n);
        if il_lvl != 0 {
            il_bump(5, il_lvl);
        }
    }
    if vol {
        rc_save_vol(0, vol == 2);
    }
    return 0;
}

// ---- statements ----

@rec(T0_DEPTH256) fn gen_block(dep: u64) -> u64 {
    if dep == 0 {
        t0_fail(48);
    }
    want_p(P_LB);
    let nl = n_loc;
    let ns = n_slots;
    t0_exit = 0;
    let steps = 0;
    while steps < MAX_TOK && eat_p(P_RB) == 0 fuel MAX_TOK {
        if tp >= MAX_TOK {
            fail_at(1, 0);
        }
        if tok_kind[tp] == TK_EOF {
            t0_fail(16);
        }
        let ex = tk_is_kw(S_RETURN) || tk_is_kw(S_BREAK) || tk_is_kw(S_CONTINUE);
        gen_stmt(dep - 1);
        t0_exit = ex;
        if t0_dead {
            // a folded if that always leaves: the rest never runs
            t0_dead = 0;
            t0_exit = 1;
            tp = t0_skip_rest(tp);
        }
        steps = steps + 1;
    }
    n_loc = nl;
    n_slots = ns;
    return 0;
}

// After "if": cond, block, then else block or else if.
// ---- ifs on constants ----
// An if whose condition is X op Y (a comparison of two numbers or consts,
// bound parameters included), or X op Y && ... with no || outside
// parentheses, folds: a false one compiles only its else, a true one only
// its block (with the rest of the condition, if any). When the block that
// runs always leaves, t0_dead tells the enclosing block that the rest of
// it never runs.
var t0_dead: u64;
var t0_kf_lb: u64;    // the folded if's block
var t0_kf_at: u64;    // the rest of its condition (after &&)

// 0: no fold; 1 false; 2 true; 3 true so far, the rest at t0_kf_at.
@total fn t0_kfold(c: u64) -> u64 {
    if c >= MAX_TOK - 4 {
        return 0;
    }
    if tok_kind[c + 1] != TK_P {
        return 0;
    }
    let op = tok_val[c + 1];
    if !(op == P_EQEQ || op == P_NE || op == P_LT || op == P_LE || op == P_GT || op == P_GE) {
        return 0;
    }
    let a = t0_cval(c);
    if t0_cv_ok == 0 {
        return 0;
    }
    let b = t0_cval(c + 2);
    if t0_cv_ok == 0 {
        return 0;
    }
    let r = 0;
    if op == P_EQEQ {
        r = a == b;
    } else if op == P_NE {
        r = a != b;
    } else if op == P_LT {
        r = a < b;
    } else if op == P_LE {
        r = a <= b;
    } else if op == P_GT {
        r = a > b;
    } else {
        r = a >= b;
    }
    if tok_kind[c + 3] != TK_P {
        return 0;
    }
    let nx = tok_val[c + 3];
    if nx == P_LB {
        t0_kf_lb = c + 3;
        return 1 + r;
    }
    if nx != P_ANDAND {
        return 0;
    }
    // the block: the first { outside parentheses; no || before it
    let t = c + 4;
    let depth = 0;
    while t < MAX_TOK && tok_kind[t] != TK_EOF fuel MAX_TOK {
        if tok_kind[t] == TK_P {
            let v = tok_val[t];
            if v == P_LP || v == P_LS {
                if depth >= MAX_TOK {
                    fail_at(1, 0);
                }
                depth = depth + 1;
            } else if v == P_RP || v == P_RS {
                if depth == 0 {
                    return 0;
                }
                depth = depth - 1;
            } else if depth == 0 && v == P_OROR {
                return 0;
            } else if depth == 0 && v == P_LB {
                t0_kf_lb = t;
                t0_kf_at = c + 4;
                if r {
                    return 3;
                }
                return 1;
            }
        }
        t = t + 1;
    }
    return 0;
}

// The token after the block at b.
@total fn t0_kf_skip(b: u64) -> u64 {
    if b >= MAX_TOK || tok_kind[b] != TK_P || tok_val[b] != P_LB {
        t0_fail(10);
    }
    return t0_block_end(b);
}

// The } that closes the block whose statements continue at t.
@total fn t0_skip_rest(t: u64) -> u64 {
    let i = t;
    let depth = 0;
    while i < MAX_TOK && tok_kind[i] != TK_EOF fuel MAX_TOK {
        if tok_kind[i] == TK_P {
            let v = tok_val[i];
            if v == P_LB {
                if depth >= MAX_TOK {
                    fail_at(1, 0);
                }
                depth = depth + 1;
            } else if v == P_RB {
                if depth == 0 {
                    return i;
                }
                depth = depth - 1;
            }
        }
        i = i + 1;
    }
    t0_fail(10);
    return t;
}

// A folded if (after its condition's fold, t0_kf_lb its block): only the
// branch that runs is compiled.
@rec(T0_DEPTH256) fn t0_kif(dep: u64, taken: u64) -> u64 {
    if dep == 0 {
        t0_fail(48);
    }
    let dead = 0;
    if taken {
        tp = t0_kf_lb;
        let s0 = bm_n;
        gen_block(dep - 1);
        dead = t0_exit;
        t0_bm_join(s0, s0);
        // the else chain never runs
        let steps = 0;
        while steps < MAX_TOK && eat_kw(S_ELSE) fuel MAX_TOK {
            if eat_kw(S_IF) {
                let t = tp;
                let depth = 0;
                while t < MAX_TOK && tok_kind[t] != TK_EOF && !(depth == 0 && tok_kind[t] == TK_P && tok_val[t] == P_LB) fuel MAX_TOK {
                    if tok_kind[t] == TK_P && (tok_val[t] == P_LP || tok_val[t] == P_LS) {
                        if depth >= MAX_TOK {
                            fail_at(1, 0);
                        }
                        depth = depth + 1;
                    } else if tok_kind[t] == TK_P && (tok_val[t] == P_RP || tok_val[t] == P_RS) && depth > 0 {
                        depth = depth - 1;
                    }
                    t = t + 1;
                }
                tp = t;
            }
            tp = t0_kf_skip(tp);
            steps = steps + 1;
        }
    } else {
        tp = t0_kf_skip(t0_kf_lb);
        if eat_kw(S_ELSE) {
            let s2 = bm_n;
            if eat_kw(S_IF) {
                let nl = n_loc;
                let ns = n_slots;
                gen_if(dep - 1);
                dead = t0_dead;
                n_loc = nl;
                n_slots = ns;
            } else {
                gen_block(dep - 1);
                dead = t0_exit;
            }
            t0_bm_join(s2, s2);
        }
    }
    t0_dead = dead;
    t0_cc_end = 0;
    t0_ub_end = 0;
    t0_ea_end = 0;
    return 0;
}

@rec(T0_DEPTH256) fn gen_if(dep: u64) -> u64 {
    if dep == 0 {
        t0_fail(48);
    }
    t0_deep();
    let kf = t0_kfold(tp);
    if kf == 1 || kf == 2 {
        return t0_kif(dep - 1, kf == 2);
    }
    if kf == 3 {
        // true && rest: the if on the rest
        tp = t0_kf_at;
    }
    let f = asm_label();
    let end = asm_label();
    let c0 = tp;
    if c0 >= MAX_TOK {
        fail_at(1, 0);
    }
    t0_stmt_tp = tp;
    t0_cond(dep - 1, f);
    ic_ev(IC_IF, 0);
    let c1 = tp;
    // The then block runs with the condition's bounds; what it changes
    // loses its bound after it.
    let s0 = bm_n;
    t0_cond_marks(c0, c1);
    let s1 = bm_n;
    gen_block(dep - 1);
    let ex = t0_exit;
    t0_bm_join(s0, s1);
    if ex == 0 && tk_is_kw(S_ELSE) {
        // past the else (with no else, or a then block that always
        // exits, nothing follows to jump over)
        asm_jmp(end);
    }
    asm_bind(f);
    ic_ev(IC_ARM, 0);
    // a join (with no jump before it, the then block's last code is right
    // before it): no peephole looks back past it
    t0_cc_end = 0;
    t0_ub_end = 0;
    t0_ea_end = 0;
    if eat_kw(S_ELSE) {
        let s2 = bm_n;
        if eat_kw(S_IF) {
            let nl = n_loc;
            let ns = n_slots;
            gen_if(dep - 1);
            // the then block may fall through
            t0_dead = 0;
            n_loc = nl;
            n_slots = ns;
        } else {
            gen_block(dep - 1);
        }
        t0_bm_join(s2, s2);
    } else if ex && c1 == c0 + 3 {
        // if x >= C { ... return; } leaves x < C after it.
        let d = t0_cmp3(c0);
        if d != 0 {
            let op = t0_cmp_op;
            if op == P_GE {
                t0_bm_lt(d, P_LT, t0_cmp_c);
            } else if op == P_GT {
                t0_bm_lt(d, P_LE, t0_cmp_c);
            }
        }
    }
    asm_bind(end);
    ic_ev(IC_FI, 0);
    t0_cc_end = 0;
    t0_ub_end = 0;
    t0_ea_end = 0;
    return 0;
}

// A counted loop needs no fuel counter: its condition is x < C or
// x < C && ..., with no || outside parentheses, x a local, C a number or
// const no larger than the fuel, the body's first statement is x = x + 1
// and nothing else in the body assigns x. x then goes up by one every
// iteration (the step runs before any continue) and the loop stops before
// x reaches C, so it runs at most C <= fuel times and its fuel never runs
// out. 1 for such a loop; j is its fuel token, tp its condition.
fn t0_counted(j: u64, fv: u64) -> u64 {
    let c = tp;
    // The EOF token ends every token list well before MAX_TOK.
    if c >= MAX_TOK - 4 || j >= MAX_TOK - 9 {
        fail_at(1, 0);
    }
    if !(tok_kind[c] == TK_IDENT && tok_kind[c + 1] == TK_P && tok_val[c + 1] == P_LT) {
        return 0;
    }
    let xs = tok_val[c];
    if xs >= SYM_CAP || gen_local(xs) == 0 {
        return 0;
    }
    let ck = tok_kind[c + 2];
    let cv = tok_val[c + 2];
    let bound = 0;
    if ck == TK_NUM {
        bound = cv;
    } else if ck == TK_IDENT && cv > S_CONTINUE && cv < SYM_CAP && cn_def[cv] != 0 {
        bound = cn_val[cv];
    } else {
        return 0;
    }
    if bound > fv {
        return 0;
    }
    if !(c + 3 == j || (tok_kind[c + 3] == TK_P && tok_val[c + 3] == P_ANDAND)) {
        return 0;
    }
    let d = 0;
    let i = c + 3;
    while i < j fuel MAX_TOK {
        if tok_kind[i] == TK_P {
            let v = tok_val[i];
            if v == P_LP || v == P_LS {
                if d >= MAX_TOK {
                    fail_at(1, 0);
                }
                d = d + 1;
            } else if (v == P_RP || v == P_RS) && d > 0 {
                d = d - 1;
            } else if v == P_OROR && d == 0 {
                return 0;
            }
        }
        i = i + 1;
    }
    let b = j + 2;
    if !(tok_kind[b] == TK_P && tok_val[b] == P_LB) {
        return 0;
    }
    let e = t0_block_end(b);
    if e >= MAX_TOK {
        fail_at(1, 0);
    }
    if e < b + 8 {
        return 0;
    }
    // x = x + 1; first in the body, or last in a body without continue
    // (every iteration that ends adds one to x either way)
    let q = b + 1;
    let top = t0_inc_at(b + 1, xs);
    if top == 0 {
        q = e - 7;
        if !(tok_kind[q - 1] == TK_P && (tok_val[q - 1] == P_SEMI || tok_val[q - 1] == P_LB || tok_val[q - 1] == P_RB)) {
            return 0;
        }
        if t0_inc_at(q, xs) == 0 || !(tok_kind[q + 6] == TK_P && tok_val[q + 6] == P_RB) {
            return 0;
        }
    }
    i = b + 1;
    while i < e fuel MAX_TOK {
        if i != q && tok_kind[i] == TK_IDENT && tok_val[i] == xs && tok_kind[i + 1] == TK_P && (tok_val[i + 1] == P_EQ || tok_val[i + 1] == P_COLON) {
            return 0;
        }
        if top == 0 && tok_kind[i] == TK_IDENT && tok_val[i] == S_CONTINUE {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// Tokens [t, t + 6) are "x = x + 1 ;".
@total fn t0_inc_at(t: u64, xs: u64) -> u64 {
    if t >= MAX_TOK - 7 {
        return 0;
    }
    if !(tok_kind[t] == TK_IDENT && tok_val[t] == xs && tok_kind[t + 1] == TK_P && tok_val[t + 1] == P_EQ) {
        return 0;
    }
    if !(tok_kind[t + 2] == TK_IDENT && tok_val[t + 2] == xs && tok_kind[t + 3] == TK_P && tok_val[t + 3] == P_PLUS) {
        return 0;
    }
    return tok_kind[t + 4] == TK_NUM && tok_val[t + 4] == 1 && tok_kind[t + 5] == TK_P && tok_val[t + 5] == P_SEMI;
}

// After "while": cond "fuel" (number | const) block.
// The function being compiled is named ct_*.
@total fn t0_ct_fn() -> u64 {
    if il_cur >= MAX_FN {
        return 0;
    }
    let s = fl_sym[il_cur];
    if s >= SYM_CAP {
        return 0;
    }
    let st = sym_start[s];
    if sym_len[s] < 3 || st >= POOL_CAP - 3 {
        return 0;
    }
    return sym_pool[st] == 'c' && sym_pool[st + 1] == 't' && sym_pool[st + 2] == '_';
}

@rec(T0_DEPTH256) fn gen_while(dep: u64) -> u64 {
    if dep == 0 {
        t0_fail(48);
    }
    t0_deep();
    let j = tp;
    while j < T0_TOK2 && !(tok_kind[j] == TK_IDENT && tok_val[j] == S_FUEL) fuel MAX_TOK {
        if tok_kind[j] == TK_EOF {
            t0_fail(11);
        }
        j = j + 1;
    }
    // The EOF token comes first.
    if j >= T0_TOK2 {
        fail_at(1, 0);
    }
    let fv = 0;
    let fk = tok_kind[j + 1];
    let fs = tok_val[j + 1];
    if fk == TK_NUM {
        fv = fs;
    } else if fk == TK_IDENT && fs > S_CONTINUE {
        if fs >= SYM_CAP {
            fail_at(1, 0);
        }
        if cn_def[fs] == 0 {
            t0_fail(38);
        }
        fv = cn_val[fs];
    } else {
        t0_fail(12);
    }
    let fd = gen_slot();
    let counted = t0_counted(j, fv);
    // The checker proved the fuel lasts on every real walk (tl0c/safety.tl
    // sf_while_d: sf_iters' trip bound at most fv, sf_pvs 4 at the "fuel"):
    // no counter either. Not in a ct_ function, whose loops keep the shape
    // crypto/ctx86.tl checks.
    if counted == 0 && t0_pv(j) && t0_ct_fn() == 0 {
        counted = 1;
    }
    if counted == 0 {
        t0_imm(fv);
        t0_loc_store(fd);
    }
    let head = asm_label();
    let end = asm_label();
    // What the loop assigns loses its bound for the whole loop; the
    // condition's bounds hold in the body; all undone after it.
    let c0 = tp;
    // The body is a block: t0_block_end scans from its "{" (from anything
    // else it would meet the function's "}" at depth 0).
    if !(tok_kind[j + 2] == TK_P && tok_val[j + 2] == P_LB) {
        t0_fail(10);
    }
    t0_bm_loop(c0, t0_block_end(j + 2));
    let s0 = bm_n;
    // tl0c/cost.tl: a ct_ loop's condition runs trip + 1 times at the top
    let ct = t0_ct_fn();
    if ct {
        ic_ev(IC_LOOPC, c0);
    }
    asm_bind(head);
    t0_stmt_tp = tp;
    // The condition and the fuel step run every iteration: their locals
    // are counted at the body's depth (registers, rc_use).
    if n_loops == MAX_LOOPS {
        t0_fail(45);
    }
    n_loops = n_loops + 1;
    t0_cond(dep - 1, end);
    want_kw(S_FUEL);
    t0_adv();
    let body = asm_label();
    asm_bind(body);
    if ct == 0 {
        ic_ev(IC_LOOP, c0);
    }
    if counted == 0 {
        t0_loc_fuel(fd);
    }
    let nl1 = n_loops;
    if nl1 == 0 {
        fail_at(1, 0);
    }
    n_loops = nl1 - 1;
    t0_cond_marks(c0, j);
    if n_loops == MAX_LOOPS {
        t0_lim(11);
    }
    loop_head[n_loops] = head;
    loop_end[n_loops] = end;
    n_loops = n_loops + 1;
    gen_block(dep - 1);
    let nl2 = n_loops;
    if nl2 == 0 {
        fail_at(1, 0);
    }
    // The condition again at the bottom (each iteration still evaluates it
    // once): its last jump to end, flipped, goes back to the fuel step. Not
    // in a ct_ function: crypto/ctx86.tl checks its loops in the shape with
    // the condition at the top only.
    if t0_ct_fn() {
        n_loops = nl2 - 1;
        asm_jmp(head);
    } else {
        let te = tp;
        tp = c0;
        t0_cond(dep - 1, end);
        tp = te;
        n_loops = nl2 - 1;
        let al = asm_len;
        let nf = asm_n_fixups;
        if nf > 0 && al >= 6 && asm_fix_at[nf - 1] == al - 4 && asm_fix_label[nf - 1] == end && asm_bound_at != al + 1 && asm_code[al - 6] == 0x0f && (asm_code[al - 5] & 0xf0) == 0x80 {
            asm_code[al - 5] = asm_code[al - 5] ^ 1;
            asm_fix_label[nf - 1] = body;
        } else {
            asm_jmp(body);
        }
    }
    ic_ev(IC_POOL, 0);
    asm_bind(end);
    bm_n = s0;
    t0_exit = 0;
    let ns = n_slots;
    if ns == 0 {
        fail_at(1, 0);
    }
    n_slots = ns - 1;
    return 0;
}

@rec(T0_DEPTH256) fn gen_stmt(dep: u64) -> u64 {
    if dep == 0 {
        t0_fail(48);
    }
    t0_stmt_tp = tp;
    if eat_kw(S_LET) {
        let n = p_ident();
        // 117: a let may not shadow a const (the checks read a const's
        // value wherever its name appears); a bound parameter is no const.
        if n < SYM_CAP && cn_def[n] != 0 && il_kbound(n) == 0 {
            t0_fail(117);
        }
        if eat_p(P_COLON) {
            p_ty();
        }
        want_p(P_EQ);
        gen_value(gen_expr(dep - 1, 1));
        let u = t0_ub_get();
        want_p(P_SEMI);
        let d = gen_slot();
        t0_loc_store(d);
        gen_push_local(n, d);
        t0_bm_set(d, u);
        return 0;
    }
    if eat_kw(S_IF) {
        gen_if(dep - 1);
        return 0;
    }
    if eat_kw(S_WHILE) {
        gen_while(dep - 1);
        return 0;
    }
    if eat_kw(S_RETURN) {
        if eat_p(P_SEMI) {
            asm_mov_imm(RAX, 0);
        } else {
            gen_value(gen_expr(dep - 1, 1));
            want_p(P_SEMI);
        }
        asm_jmp(g_ret);
        let ic2 = t0_nret;
        if ic2 >= T0_U64_MAX {
            fail_at(1, 0);
        }
        t0_nret = ic2 + 1;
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
    let s0 = tp;
    let k = gen_expr(dep - 1, 1);
    if eat_p(P_EQ) {
        // A target starts with its name: the checker finds assignments by
        // the tokens x = and g[k] =, so (x) = E or (g)[k] = E would change a
        // place where it does not look (a fuel or index proof would still
        // hold its old facts).
        if s0 >= MAX_TOK || tok_kind[s0] != TK_IDENT {
            t0_fail(36);
        }
        if k == T0_K_NAME {
            let d = gen_local(r_sym);
            if d != 0 {
                if t0_update(dep - 1, d - 1) {
                    // x = x op E in place: x's bound is gone.
                    t0_bm_set(d - 1, T0_NOB);
                    return 0;
                }
                gen_value(gen_expr(dep - 1, 1));
                let u = t0_ub_get();
                want_p(P_SEMI);
                t0_loc_store(d - 1);
                t0_bm_set(d - 1, u);
                return 0;
            }
        }
        if k == T0_K_NAME {
            let g = t0_gscalar(r_sym);
            if g != 0 {
                // [disp32] = rax (a u8 above 255 traps)
                let rs = r_sym;
                if rs >= SYM_CAP {
                    fail_at(1, 0);
                }
                let a = gv_addr[rs];
                gen_value(gen_expr(dep - 1, 1));
                want_p(P_SEMI);
                if g == 1 {
                    asm_b3(0x48, 0x89, 0x04);
                } else {
                    asm_cmp_rax_255();
                    asm_jcc(ASM_CC_A, t0_g_trap);
                    asm_b2(0x88, 0x04);
                }
                asm_byte(0x25);
                asm_u32(a);
                return 0;
            }
        }
        let t = gen_to_place(k);
        if t >= MAX_TY {
            fail_at(1, 0);
        }
        let tk = ty_kind[t];
        if (tk == TYK_U64 || tk == TYK_U8) && t0_store(dep - 1, tk) {
            return 0;
        }
        asm_push_rax();
        gen_value(gen_expr(dep - 1, 1));
        let u = t0_ub_get();
        want_p(P_SEMI);
        asm_pop_rcx();
        if tk == TYK_U64 {
            asm_store_mrcx_rax();
        } else if tk == TYK_U8 {
            if u <= 255 {
                asm_store_mrcx_al();
            } else {
                asm_store_u8(t0_g_trap);
            }
        } else {
            t0_fail(36);
        }
        return 0;
    }
    gen_value(k);
    want_p(P_SEMI);
    // An expression statement drops its value: a store's trailing mov rax,
    // rcx goes.
    let al = asm_len;
    if t0_sv_end != 0 && t0_sv_end == al && asm_bound_at != al + 1 && al >= 3 && asm_code[al - 3] == 0x48 && asm_code[al - 2] == 0x89 && asm_code[al - 1] == 0xc8 {
        asm_len = al - 3;
        t0_sv_end = 0;
        t0_st_end = 0;
        t0_ub_end = 0;
        t0_cc_end = 0;
        t0_ea_end = 0;
    } else if t0_vz_end != 0 && t0_vz_end == al && asm_bound_at != al + 1 && al >= 2 && asm_code[al - 2] == 0x31 && asm_code[al - 1] == 0xc0 {
        // vcopy's and vzero's xor eax, eax goes too.
        asm_len = al - 2;
        t0_vz_end = 0;
        t0_st_end = 0;
        t0_ub_end = 0;
        t0_cc_end = 0;
        t0_ea_end = 0;
    }
    return 0;
}

// ---- updates in place ----
// x = x op E; with x a local, op one of + - & | ^ (or a shift by a number
// below 64) and nothing in E outside parentheses that binds as loosely as
// op (so it is x op (E)) works on x itself: E's value (or E itself when it
// is a lone number, const or local) goes into rax or rcx and op x, it; + and
// - still trap on the carry (x's half-written value dies with the program).

// op the local at d with register s (op one of the REX.W r/m64, r64
// opcodes 01 09 21 29 31).
@total fn t0_loc_rmw(op: u64, d: u64, s: u64) -> u64 {
    let r = rc_use(d);
    if r == 0 {
        asm_rex(1, s, 0);
        asm_byte(op);
        asm_byte(0x85 | ((s & 7) << 3));
        asm_u32(d);
        return 0;
    }
    r = r - 1;
    asm_rex(1, s, r);
    asm_byte(op);
    asm_byte(0xc0 | ((s & 7) << 3) | (r & 7));
    return 0;
}

// The opcode byte b (81 or c1) and /ext on the local at d; the caller
// emits the immediate.
@total fn t0_loc_rmi(b: u64, ext: u64, d: u64) -> u64 {
    let r = rc_use(d);
    if r == 0 {
        asm_b3(0x48, b, 0x85 | (ext << 3));
        asm_u32(d);
        return 0;
    }
    r = r - 1;
    asm_rex(1, 0, r);
    asm_byte(b);
    asm_byte(0xc0 | (ext << 3) | (r & 7));
    return 0;
}

// At tp after "x =" for the local x at d: x op E; compiled in place, or 0
// (nothing consumed).
@rec(T0_DEPTH256) fn t0_update(dep: u64, d: u64) -> u64 {
    if dep == 0 {
        t0_fail(48);
    }
    let p = tp;
    if p >= MAX_TOK - 4 {
        fail_at(1, 0);
    }
    if tok_kind[p] != TK_IDENT || tok_val[p] <= S_CONTINUE {
        return 0;
    }
    let gl = gen_local(tok_val[p]);
    if gl == 0 || gl - 1 != d {
        return 0;
    }
    let lv = t0_level_at(p + 1);
    let op = tok_val[p + 1];
    if lv == 0 || !(op == P_PLUS || op == P_MINUS || op == P_AMP || op == P_PIPE || op == P_CARET || op == P_SHL || op == P_SHR) {
        return 0;
    }
    // E: up to the ";" with nothing as loose as op outside parentheses.
    let t = p + 2;
    let depth = 0;
    while t < MAX_TOK fuel MAX_TOK {
        if depth >= MAX_TOK {
            fail_at(1, 0);
        }
        let kd = tok_kind[t];
        if kd == TK_EOF {
            return 0;
        }
        if kd == TK_P {
            let v = tok_val[t];
            if v == P_LP || v == P_LS {
                depth = depth + 1;
            } else if v == P_RP || v == P_RS {
                if depth == 0 {
                    return 0;
                }
                depth = depth - 1;
            } else if depth == 0 {
                if v == P_SEMI {
                    break;
                }
                let l2 = t0_level_at(t);
                if l2 != 0 && l2 <= lv {
                    return 0;
                }
            }
        }
        t = t + 1;
    }
    // Past the EOF token: no ";".
    if t >= MAX_TOK {
        return 0;
    }
    let simple = t0_simple_at(p + 2, P_SEMI);
    if op == P_SHL || op == P_SHR {
        if simple == 0 || sa_k != 1 || sa_v > 63 {
            return 0;
        }
        // shl / shr x, imm8
        if op == P_SHL {
            t0_loc_rmi(0xc1, 4, d);
        } else {
            t0_loc_rmi(0xc1, 5, d);
        }
        asm_byte(sa_v);
        tp = p + 4;
        return 1;
    }
    let rm = t0_op_rm(op);
    if rm < 2 {
        fail_at(1, 0);
    }
    let rmw = rm - 2;
    if simple {
        tp = p + 4;
        if sa_k == 1 && sa_v < 0x80000000 {
            // op x, imm32 (81 /ext: add 0, or 1, and 4, sub 5, xor 6)
            let ext = 0;
            if op == P_PIPE {
                ext = 1;
            } else if op == P_AMP {
                ext = 4;
            } else if op == P_MINUS {
                ext = 5;
            } else if op == P_CARET {
                ext = 6;
            }
            t0_loc_rmi(0x81, ext, d);
            asm_u32(sa_v);
        } else if sa_k == 1 {
            asm_mov_imm(RCX, sa_v);
            t0_loc_rmw(rmw, d, 1);
        } else {
            let r = rc_use(sa_v);
            if r == 0 {
                t0_loc_rcx(sa_v);
                r = 2;
            }
            t0_loc_rmw(rmw, d, r - 1);
        }
    } else {
        tp = p + 2;
        gen_value(gen_expr(dep - 1, lv + 1));
        want_p(P_SEMI);
        t0_loc_rmw(rmw, d, 0);
    }
    if (op == P_PLUS || op == P_MINUS) && t0_pv(p + 1) == 0 {
        asm_jcc(CC_B, t0_g_trap);
    }
    return 1;
}

// ---- depth-free functions ----
// r10 counts the call depth so that a chain of calls deeper than
// ASM_MAX_DEPTH traps (t0_depth_guard, il_guard). A function on no cycle
// of the call graph (tl0c/safety.tl sf_graph, sf_cyc: every call is
// direct), with no cycle above it (t0_dfa, the longest chain of calls from
// a function nobody calls down to it) or below it (t0_dfh, the longest
// chain under it), and t0_dfa + t0_dfh + T0_DF_SLACK under ASM_MAX_DEPTH,
// is depth-free: every chain through it is shorter than ASM_MAX_DEPTH, so
// no depth trap can fire on one, and r10 (which then may count fewer
// frames than are live, never more) cannot make one fire either. It
// compiles with no depth guard, no inlined calls' guards, no decrement in
// its epilogue and no inline-level bumps around its calls: it neither
// reads nor writes r10.
const T0_DF_SLACK = 128;
var t0_dfa: [u64; SF_FN];
var t0_dfh: [u64; SF_FN];
var t0_dfree: [u8; SF_FN];
// the function being compiled is depth-free
var t0_df: u64;
var t0_ndf: u64;

@total fn t0_dsat(x: u64) -> u64 {
    if x >= ASM_MAX_DEPTH {
        return ASM_MAX_DEPTH;
    }
    return x + 1;
}

// After the checks, before the functions compile: t0_dfree per function.
fn t0_depth_free() -> u64 {
    let n = n_fl;
    if n > SF_FN {
        return 0;
    }
    // a program that reads calldepth() reads r10: none is depth-free
    let t = 0;
    while t < t0_n_tok && t < MAX_TOK - 1 fuel MAX_TOK {
        if tok_kind[t] == TK_IDENT && tok_val[t] == S_CALLDEPTH && tok_kind[t + 1] == TK_P && tok_val[t + 1] == P_LP {
            return 0;
        }
        t = t + 1;
    }
    let i = 0;
    while i < n fuel SF_FN {
        t0_dfree[i] = 0;
        if sf_cyc[i] != 0 {
            t0_dfa[i] = ASM_MAX_DEPTH;
            t0_dfh[i] = ASM_MAX_DEPTH;
        } else {
            t0_dfa[i] = 0;
            t0_dfh[i] = 0;
        }
        i = i + 1;
    }
    // relax both to their fixed point (monotone, capped at ASM_MAX_DEPTH)
    let more = 1;
    let r = 0;
    while more && r < 512 fuel 512 {
        more = 0;
        r = r + 1;
        i = 0;
        while i < n fuel SF_FN {
            let en = sf_en[i];
            let ef = sf_ef[i];
            if en > SF_MAXE || ef > SF_MAXE {
                fail_at(1, 0);
            }
            let e = 0;
            while e < en fuel SF_MAXE {
                let x = ef + e;
                if x >= SF_MAXE {
                    fail_at(1, 0);
                }
                let c = sf_edge[x];
                if c >= n {
                    fail_at(1, 0);
                }
                let na = t0_dsat(t0_dfa[i]);
                if na > t0_dfa[c] {
                    t0_dfa[c] = na;
                    more = 1;
                }
                let nh = t0_dsat(t0_dfh[c]);
                if nh > t0_dfh[i] {
                    t0_dfh[i] = nh;
                    more = 1;
                }
                e = e + 1;
            }
            i = i + 1;
        }
    }
    if more {
        // not settled: every function keeps its guard
        return 0;
    }
    i = 0;
    while i < n fuel SF_FN {
        let a = t0_dfa[i];
        let h = t0_dfh[i];
        let s = fl_sym[i];
        if s >= SYM_CAP {
            fail_at(1, 0);
        }
        if sf_cyc[i] == 0 && sf_fi[s] == i + 1 && a < ASM_MAX_DEPTH && h < ASM_MAX_DEPTH {
            if a + h + T0_DF_SLACK < ASM_MAX_DEPTH {
                t0_dfree[i] = 1;
                t0_ndf = wadd(t0_ndf, 1);
            }
        }
        i = i + 1;
    }
    return 0;
}

// tlc build0 sums: "depth-free D of N, r10 free R": the depth-free
// functions, and those whose every callee, to the leaves, is depth-free
// too (no code they run reads r10; register allocation may use r10 there,
// as a callee-saved register while a caller that counts keeps it).
var t0_rfree: [u8; SF_FN];
var t0_dftxt: [u8; 32] = "depth-free \0 of \0, r10 free \0";

@total fn t0_dfw(w: u64) -> u64 {
    let i = 0;
    let k = 0;
    while k < w && i < 32 fuel 32 {
        if t0_dftxt[i] == 0 {
            k = k + 1;
        }
        i = i + 1;
    }
    while i < 32 && t0_dftxt[i] != 0 fuel 32 {
        put(t0_dftxt[i]);
        i = i + 1;
    }
    return 0;
}

fn t0_df_report() -> u64 {
    t0_ndf = 0;
    t0_depth_free();
    let n = n_fl;
    if n > SF_FN {
        return 0;
    }
    let i = 0;
    while i < n fuel SF_FN {
        t0_rfree[i] = t0_dfree[i];
        i = i + 1;
    }
    let more = 1;
    let r = 0;
    while more && r < 512 fuel 512 {
        more = 0;
        r = r + 1;
        i = 0;
        while i < n fuel SF_FN {
            if t0_rfree[i] != 0 {
                let en = sf_en[i];
                let ef = sf_ef[i];
                if en > SF_MAXE || ef > SF_MAXE {
                    fail_at(1, 0);
                }
                let e = 0;
                while e < en fuel SF_MAXE {
                    let x = ef + e;
                    if x >= SF_MAXE {
                        fail_at(1, 0);
                    }
                    let c = sf_edge[x];
                    if c >= SF_FN {
                        fail_at(1, 0);
                    }
                    if t0_rfree[c] == 0 {
                        t0_rfree[i] = 0;
                        more = 1;
                    }
                    e = e + 1;
                }
            }
            i = i + 1;
        }
    }
    let nr = 0;
    i = 0;
    while i < n fuel SF_FN {
        if t0_rfree[i] != 0 && more == 0 {
            nr = wadd(nr, 1);
        }
        i = i + 1;
    }
    t0_dfw(0);
    put_num(t0_ndf);
    t0_dfw(1);
    put_num(n);
    t0_dfw(2);
    put_num(nr);
    put(10);
    return 0;
}

// ---- functions and the program ----

// Function i of the source: prologue, depth guard, parameters, body,
// rax = 0, the ret label, epilogue; the frame size patched last.
fn gen_func(i: u64) -> u64 {
    let s = fl_sym[i];
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    if gn_memo_on(s) {
        // its memo, then its body (tl0c/gens.tl)
        asm_bind(gn_emit_memo(s));
    } else {
        asm_bind(fn_label[s]);
    }
    il_cur = i;
    if i >= SF_FN {
        fail_at(1, 0);
    }
    t0_df = t0_dfree[i];
    il_hcount(i, 1);
    // Pass 1 counts local accesses; its code is rewound.
    let a_len = asm_len;
    let a_labels = asm_n_labels;
    let a_fix = asm_n_fixups;
    rc_mode = 1;
    t0_ncall = 0;
    t0_vol = 0;
    t0_leaf = 0;
    t0_ilx = 0;
    t0_ilh = 0;
    gen_func_body(i);
    let slots = max_slots;
    t0_leaf = t0_ncall == 0;
    t0_ilh = 1;
    asm_len = a_len;
    asm_n_labels = a_labels;
    asm_n_fixups = a_fix;
    t0_cc_end = 0;
    t0_st_end = 0;
    t0_im_end = 0;
    t0_sv_end = 0;
    t0_vz_end = 0;
    rc_mode = 0;
    rc_assign();
    rc_save_base = slots;
    ic_fn(i, 1);
    gen_func_body(i);
    ic_fn(i, 0);
    if max_slots != slots {
        t0_fail(45);
    }
    t0_leaf = 0;
    t0_ilh = 0;
    t0_ilx = 0;
    t0_df = 0;
    il_hcount(i, 0);
    rc_clear();
    return 0;
}

// Function i's @pre on entry, when some call did not prove it (an
// unchecked caller compiles so; tl0c/safety.tl sf_pv_ck): its condition,
// compiled as an if's, jumps to the trap when false, so every fact the
// checker drew from the @pre holds in the body and past it (the sums it
// proves compile without their trap); first its span lengths
// (t0_span_entry), except in a copy inlined at a call (cs: the token after
// its "("; MAX_TOK for the function itself) every real walk proved them
// at (sf_pv_cs). Leaves tp anywhere.
@rec(T0_DEPTH256) fn t0_pre_entry(dep: u64, i: u64, cs: u64) -> u64 {
    if dep == 0 {
        t0_fail(48);
    }
    if i >= MAX_FN {
        fail_at(1, 0);
    }
    if sf_pv_sck(i) && sf_pv_cs(cs) == 0 {
        t0_span_entry(i);
    }
    if sf_pv_ck(i) == 0 {
        return 0;
    }
    let s = fl_sym[i];
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    let ps = sf_pret[s];
    if ps == 0 || ps >= MAX_TOK {
        fail_at(1, 0);
    }
    tp = ps;
    t0_stmt_tp = ps;
    t0_cond(dep - 1, t0_g_trap);
    return 0;
}

// Function i's @span lengths on entry, when some call did not prove a
// @span or an unwalked caller may call it (tl0c/safety.tl sf_pv_sck): each
// @span(p, n * K) (K 1 unscaled) is n <= 2^47 / K, else the trap. That is
// the interval the checker gave n on entry (region.tl rg_spans: K * n
// mapped bytes lie below 2^47), so it, and every fact drawn from it, holds
// in the body. A constant length gives no interval and is not checked;
// the region facts a span gives keep their traps where sf_pv_taint says.
// In an inlined copy (bound parameters in force) a parameter bound to a
// constant loads as one; the spans are read with those bindings out of
// force, as the checker read them. Leaves tp anywhere.
@total fn t0_span_entry(i: u64) -> u64 {
    if i >= MAX_FN {
        fail_at(1, 0);
    }
    let y = fl_sym[i];
    if y >= SYM_CAP {
        fail_at(1, 0);
    }
    let np = fn_np[y];
    let t = rg_spn[y];
    if t == 0 {
        return 0;
    }
    let e = sf_match(t - 1);
    let g = 0;
    while g < MAX_TOK && t < MAX_TOK && t + 2 < e fuel MAX_TOK {
        g = g + 1;
        il_kundo(il_kb, il_kn);
        let pk = SF_NONE;
        if sf_iskw(t, S_RETURN) == 0 {
            pk = rg_pof(i, tok_val[t]);
        }
        let lk = rg_slen(i, t + 2);
        let nk = rg_sc;
        let ss = rg_ss;
        let sw = rg_sw;
        il_kdo(il_kb, il_kn);
        if pk != SF_NONE && lk == 2 && nk < np && ss >= 1 && ss <= RG_SMAX {
            // rax = n; n >= 2^47 / K + 1 traps
            let pt = il_ptok(i, nk);
            if pt >= MAX_TOK - 1 || t0_simple_at(pt, P_COLON) == 0 {
                fail_at(1, 0);
            }
            t0_load_simple(pt, P_COLON, RAX);
            asm_mov_imm(RCX, SF_ADDR_TOP / ss + 1);
            asm_b3(0x48, 0x39, 0xc8);       // cmp rax, rcx
            asm_jcc(CC_AE, t0_g_trap);
        }
        let st = 4;
        if sw == 3 {
            st = 6;
        }
        t = t + st;
    }
    return 0;
}

// The depth guard and the epilogue's decrement on r10, which holds the
// call depth for the whole program (_start zeroes it; the allocator never
// hands it out; syscalls and call2 keep it): the same count and the same
// trap as a counter in memory, without its store-to-load chain per call.
@total fn t0_depth_guard() -> u64 {
    if t0_df {
        return 0;
    }
    // pass 2: the inlined calls' guards too (t0_ilx: depth + x > MAX traps,
    // r10 + x > MAX at the call, as il_guard's compare did)
    let x = 0;
    if t0_ilh && t0_ilx <= 64 {
        x = t0_ilx;
    }
    if t0_ilh && t0_ilx > 64 {
        fail_at(1, 0);
    }
    if t0_leaf {
        // a leaf: cmp r10, MAX - (x - 1); jae trap (depth + 1 > MAX, r10 + x > MAX)
        asm_b3(0x49, 0x81, 0xfa);
        if x > 1 {
            asm_u32(ASM_MAX_DEPTH - x + 1);
        } else {
            asm_u32(ASM_MAX_DEPTH);
        }
        asm_jcc(CC_AE, t0_g_trap);
        return 0;
    }
    // inc r10; cmp r10, MAX - x; ja trap
    asm_b3(0x49, 0xff, 0xc2);
    asm_b3(0x49, 0x81, 0xfa);
    asm_u32(ASM_MAX_DEPTH - x);
    asm_jcc(ASM_CC_A, t0_g_trap);
    return 0;
}

// --depth; mov rsp, rbp; pop rbp; ret.
@total fn t0_epilogue() -> u64 {
    if t0_leaf == 0 && t0_df == 0 {
        // dec r10
        asm_b3(0x49, 0xff, 0xca);
    }
    asm_mov_rsp_rbp();
    asm_pop_rbp();
    asm_ret();
    return 0;
}

fn gen_func_body(i: u64) -> u64 {
    let s = fl_sym[i];
    tp = fl_tok[i];
    g_ret = asm_label();
    let frame_at = asm_prologue();
    t0_depth_guard();
    n_loc = 0;
    il_lb = 0;
    il_lvl = 0;
    bm_n = 0;
    bm_off = 0;
    t0_ub_end = 0;
    t0_ea_end = 0;
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    let np = fn_np[s];
    let k = 0;
    want_p(P_LP);
    let steps = 0;
    while steps < MAX_TOK && eat_p(P_RP) == 0 fuel MAX_TOK {
        let p = p_ident();
        // 117: nor may a parameter.
        if p < SYM_CAP && cn_def[p] != 0 {
            t0_fail(117);
        }
        want_p(P_COLON);
        p_ty();
        // decl_fn counted these parameters: k < np.
        if k >= MAX_TOK || np > MAX_TOK {
            fail_at(1, 0);
        }
        let k1 = k + 1;
        if k1 > np {
            fail_at(1, 0);
        }
        let pd = 16 + 8 * (np - k1);
        let sb = rc_save_base;
        let nu = rc_nused;
        if rc_mode == 0 && np >= 1 && np <= T0_RA_MAX && sb < 0x10000000 && nu <= 16 {
            // a register argument the allocator left in memory: its slot
            // after the saved registers
            let rk = rc_key(pd);
            if rk >= RC_N {
                fail_at(1, 0);
            }
            if rc_reg[rk] == 0 {
                pd = asm_neg32(8 * (sb + nu + k1));
            }
        }
        gen_push_local(p, pd);
        k = k1;
        if eat_p(P_COMMA) == 0 {
            want_p(P_RP);
            break;
        }
        steps = steps + 1;
    }
    if eat_p(P_ARROW) {
        p_ty();
    }
    // The registers in use: saved after the frame's slots, then the
    // parameters that live in one loaded.
    let base = rc_save_base;
    // A max_slots: the frame's 8 * slots bytes fit an i32 displacement.
    if base >= 0x10000000 {
        fail_at(1, 0);
    }
    let j = 0;
    while j < rc_nused fuel 16 {
        rc_frame_reg(1, rc_used[j], asm_neg32(8 * (base + 1 + j)));
        j = j + 1;
    }
    k = 0;
    if np > MAX_TOK {
        fail_at(1, 0);
    }
    while k < np && rc_mode == 0 fuel MAX_TOK {
        let d = 16 + 8 * k;
        let rk = rc_key(d);
        if rk >= RC_N {
            fail_at(1, 0);
        }
        let r = rc_reg[rk];
        let nu = rc_nused;
        if np >= 1 && np <= T0_RA_MAX && nu <= 16 && k < np {
            // the argument in register k: into its register or its slot
            if r != 0 {
                t0_mov_rr(r - 1, k);
            } else {
                let t = np - k;
                rc_frame_reg(1, k, asm_neg32(8 * (base + nu + t)));
            }
        } else if r != 0 {
            rc_frame_reg(0, r - 1, d);
        }
        k = k + 1;
    }
    n_slots = 0;
    max_slots = 0;
    let bt = tp;
    t0_pre_entry(T0_DEPTH256, i, MAX_TOK);
    tp = bt;
    gen_block(T0_DEPTH256);
    asm_mov_imm(RAX, 0);
    asm_bind(g_ret);
    // a generation's ender empties its memos and caches (tl0c/gens.tl)
    gn_emit_clear(s);
    j = 0;
    while j < rc_nused fuel 16 {
        rc_frame_reg(0, rc_used[j], asm_neg32(8 * (base + 1 + j)));
        j = j + 1;
    }
    t0_epilogue();
    if rc_mode == 1 {
        asm_patch_i32(frame_at, asm_frame_size(max_slots));
    } else {
        let ns = base + rc_nused;
        if t0_ra(np) {
            ns = ns + np;
        }
        asm_patch_i32(frame_at, asm_frame_size(ns));
    }
    return 0;
}

// The shared routines the intrinsics call (Gen::runtime): mmap,
// arena_alloc and argv.
@total fn gen_runtime() -> u64 {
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
    // The mapping asks for transparent huge pages (madvise(base, len,
    // MADV_HUGEPAGE), its answer ignored; rsi still holds len): push rax;
    // mov rdi, rax; mov edx, 14; mov eax, 28; syscall; pop rax.
    asm_byte(0x50);
    asm_b3(0x48, 0x89, 0xc7);
    asm_byte(0xba);
    asm_u32(14);
    asm_byte(0xb8);
    asm_u32(28);
    asm_syscall();
    asm_byte(0x58);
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
    asm_mov_imm(RCX, rt_vars);
    asm_b3(0x48, 0x8b, 0x01);
    asm_test_rax();
    asm_jcc(CC_NE, have);
    asm_byte(0x52);
    if rs_used {
        // The size: [rt_vars + 24] (arena_reserve's), 1 GiB when 0, kept
        // there: movabs rcx, rt_vars; mov rax, [rcx + 24]; test rax, rax;
        // jne sized; movabs rax, size; mov [rcx + 24], rax; sized:
        let sized = asm_label();
        asm_mov_imm(RCX, rt_vars);
        asm_b2(0x48, 0x8b);
        asm_b2(0x41, 0x18);
        asm_test_rax();
        asm_jcc(CC_NE, sized);
        asm_mov_imm(RAX, T0_ARENA_SIZE);
        asm_b2(0x48, 0x89);
        asm_b2(0x41, 0x18);
        asm_bind(sized);
    } else {
        asm_mov_imm(RAX, T0_ARENA_SIZE);
    }
    asm_call(l_mmap);
    asm_pop_rdx();
    asm_mov_imm(RCX, rt_vars);
    asm_b3(0x48, 0x89, 0x01);
    if rs_used {
        // mov rcx, [rcx + 24]
        asm_b2(0x48, 0x8b);
        asm_b2(0x49, 0x18);
    } else {
        asm_mov_imm(RCX, T0_ARENA_SIZE);
    }
    asm_b2(0x48, 0x8d);
    asm_b2(0x34, 0x08);
    asm_mov_imm(RCX, rt_vars);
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
    asm_mov_imm(RCX, t0_rt_at(16));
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
        asm_mov_imm(RCX, t0_rt_at(16));
        asm_b3(0x48, 0x89, 0x21);
        // The RW segment (vaddr 0x10000000, data_size bytes, mostly zero
        // pages) asks for transparent huge pages, the answer ignored:
        // mov edi, 0x10000000; movabs rsi, data_size; mov edx, 14;
        // mov eax, 28; syscall (before the carry register is set: it
        // clobbers rcx and r11).
        asm_byte(0xbf);
        asm_u32(0x10000000);
        asm_b2(0x48, 0xbe);
        asm_u64(data_size);
        asm_byte(0xba);
        asm_u32(14);
        asm_byte(0xb8);
        asm_u32(28);
        asm_syscall();
    }
    if cy_used {
        // The carry register starts at 0: xor r11d, r11d.
        asm_b3(0x45, 0x31, 0xdb);
    }
    asm_b3(0x45, 0x31, 0xd2);   // the depth starts at 0: xor r10d, r10d
    asm_start(fn_label[S_MAIN], t0_g_trap);
    if rt_used {
        gen_runtime();
    }
    il_scan();
    il_hall();
    t0_depth_free();
    let i = 0;
    while i < n_fl fuel MAX_FN {
        gen_func(i);
        i = i + 1;
    }
    asm_finish();
    return 0;
}

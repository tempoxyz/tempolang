// The oracle's native side: tl's own x86-64 code for the program, from
// src-tl/gen.tl (the tl0 port of src/x86.rs), compiled in the driver's own
// process, mapped executable and called through call2, as src/exec.rs's
// Native and src-tl/dst/native.tl do. With interp.tl (in process) and the
// reference (tl-ref, or a recorded trace of it) it is the oracle's third
// side: a divergence only here is a backend bug.
//
// Build after rt.tl u256.tl lex.tl parse.tl num.tl prover.tl check.tl
// interp.tl sys.tl x86.tl errs.tl gen.tl.
//
// State. The native side keeps its own cells in interp.tl's hash table code
// with its own table (nat_tab, swapped into tab/tab_cap/tab_used around
// every access), so keys are any 256-bit words, as the reference's are. An
// op's slots resolve to entry pointers (value at entry + 80) before the
// call, after the table has room for all of them, so no growth moves a
// pointer already taken. Equal keys give the same pointer,
// which is how aliasing (from == to) reaches the code.
//
// API (limb slots as interp.tl's):
//   nat_init()             after interp_init()
//   nat_compile()          after the program's constants are final (the
//                          replay sets TOKEN from NEW first); 0, 1 when
//                          gen.tl refuses the program, 2 when a mutant
//                          names a jcc the op lacks
//   nat_put(s, k0, k1, v)  / nat_get(d, s, k0, k1): st_put / st_get on the
//                          native cells
//   nat_call(op)           run op with arguments IS_ARG.. : STOP_NONE,
//                          STOP_REVERT (the error's name at
//                          nat_stop_s..nat_stop_e) or NAT_FAULT (the code
//                          trapped: ud2 on an overflow, or a SIGSEGV/SIGILL
//                          inside it; caught and returned, not fatal),
//                          or NAT_SKIP for an op gen.tl leaves to gen0
//                          (g_op_skip), which the caller mirrors
//   nat_mutate(op, n)      flip the condition of the n-th jcc in op's code
//                          (a native-only mutant), applied by nat_compile

const NAT_FAULT = 4;
// nat_call's answer for an op gen.tl skipped (g_op_skip: gen0's alone)
const NAT_SKIP = 5;
const NAT_FAULT_RAX = 4294967295;
const NAT_MAX_SLOTS = 64;
const NAT_STUB = 512;

@range(140737488355328) var nat_tab: u64;
@range(134217728) var nat_cap: u64;
@range(134217728) var nat_used: u64;
// The native cells' first table (NAT_TAB0 entries; interp.tl's st_grow moves
// them to a bigger one), the cell pointers, the arguments, the entry stub's
// rsp and op slots, and the fault stub as nat_handler writes it.
const NAT_TAB0 = 64;
const NAT_TAB0W = 896;
var nat_tab_b: [u8; 7168];
var nat_cellp_b: [u8; 512];
var nat_args_b: [u8; 384];
var nat_slot_b: [u8; 16];
var nat_stub_b: [u8; NAT_STUB];
var nat_ready: u64;
var nat_code: u64;
var nat_len: u64;
var nat_cellp: u64;
var nat_args: u64;
var nat_stop_s: u64;
var nat_stop_e: u64;
var nat_calls: u64;
var nat_faults: u64;
var nat_entry: u64;
var nat_slot: u64;

// Swap the native table with interp.tl's (call twice to swap back).
@total fn nat_swap() -> u64 {
    let t = tab;
    tab = nat_tab;
    nat_tab = t;
    let c = tab_cap;
    tab_cap = nat_cap;
    nat_cap = c;
    let u = tab_used;
    tab_used = nat_used;
    nat_used = u;
    return 0;
}

@total fn nat_init() -> u64 {
    nat_reset();
    nat_cellp = bufaddr(nat_cellp_b);
    nat_args = bufaddr(nat_args_b);
    return 0;
}

// Empty the native cells (a new session's genesis follows).
// Empty the native cells (a new session's genesis follows): a zeroed first
// table again.
@total fn nat_reset() -> u64 {
    let b = bufaddr(nat_tab_b);
    let i = 0;
    while i < NAT_TAB0W fuel NAT_TAB0W {
        store64(b + i * 8, 0);
        i = i + 1;
    }
    if b >= 140737488355328 {
        exit(77);
        return 0;
    }
    nat_tab = b;
    nat_cap = NAT_TAB0;
    nat_used = 0;
    return 0;
}

@total fn nat_put(s: u64, k0: u64, k1: u64, v: u64) -> u64 {
    nat_swap();
    side_st_put(s, k0, k1, v);
    nat_swap();
    return 0;
}

@total fn nat_get(d: u64, s: u64, k0: u64, k1: u64) -> u64 {
    nat_swap();
    side_get(d, s, k0, k1);
    nat_swap();
    return 0;
}

// Little-endian byte writers into the stub area.
@capacity(NAT_STUB, fatal) var nat_at: u64;
@total fn nat_b(v: u64) -> u64 {
    if nat_at >= NAT_STUB {
        exit(77);
        return 0;
    }
    store8(bufaddr(nat_stub_b) + nat_at, v & 255);
    nat_at = nat_at + 1;
    return 0;
}

@total fn nat_q(v: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        nat_b(v >> (8 * i));
        i = i + 1;
    }
    return 0;
}

@total fn nat_d(v: u64) -> u64 {
    let i = 0;
    while i < 4 fuel 4 {
        nat_b(v >> (8 * i));
        i = i + 1;
    }
    return 0;
}

// The fault handler, emitted after the code: for a signal whose faulting
// rip (ucontext gregs[REG_RIP], at uc + 40 + 16 * 8) is inside the code, set
// the saved rax (gregs[REG_RAX], uc + 40 + 13 * 8) to NAT_FAULT_RAX and rip
// to the fault exit, which unwinds to the entry stub (below) and returns to
// call2 with a fault code. Any other fault restores the
// default action and returns, so it re-faults and kills the driver as
// before. Its restorer is rt_sigreturn.
//
// Layout at h = code + nat_len rounded up to 16: handler, then (at h + 112)
// leave; ret, (h + 128) the restorer, (h + 144) a zeroed sigaction (SIG_DFL)
// (h + 192) the installed one, (h + 256) the entry stub and (h + 320) its
// fault exit. nat_handler(h) writes these NAT_STUB bytes into nat_stub_b
// (nat_at is the offset from h); nat_compile copies them to h.
@total fn nat_handler(h: u64) -> u64 {
    let leave = 112;
    let rest = 128;
    let dfl = 144;
    let act = 192;
    let i = 0;
    while i < NAT_STUB fuel NAT_STUB {
        store8(bufaddr(nat_stub_b) + i, 0);
        i = i + 1;
    }
    nat_at = 0;
    // mov rax, [rdx + 0xa8]
    nat_b(0x48); nat_b(0x8b); nat_b(0x82); nat_d(0xa8);
    // mov rcx, code; cmp rax, rcx; jb out
    nat_b(0x48); nat_b(0xb9); nat_q(nat_code);
    nat_b(0x48); nat_b(0x39); nat_b(0xc8);
    nat_b(0x72); nat_b(45);
    // mov rcx, code + len; cmp rax, rcx; jae out
    nat_b(0x48); nat_b(0xb9); nat_q(wadd(nat_code, nat_len));
    nat_b(0x48); nat_b(0x39); nat_b(0xc8);
    nat_b(0x73); nat_b(30);
    // mov rax, recover; mov [rdx + 0xa8], rax
    nat_b(0x48); nat_b(0xb8); nat_q(wadd(h, 320));
    nat_b(0x48); nat_b(0x89); nat_b(0x82); nat_d(0xa8);
    // mov eax, NAT_FAULT_RAX (zero-extended); mov [rdx + 0x90], rax; ret
    nat_b(0xb8); nat_d(NAT_FAULT_RAX);
    nat_b(0x48); nat_b(0x89); nat_b(0x82); nat_d(0x90);
    nat_b(0xc3);
    // out: rt_sigaction(rdi = sig, rsi = dfl, rdx = 0, r10 = 8); ret
    nat_b(0x48); nat_b(0xbe); nat_q(wadd(h, dfl));
    nat_b(0x31); nat_b(0xd2);
    nat_b(0x41); nat_b(0xba); nat_d(8);
    nat_b(0xb8); nat_d(13);
    nat_b(0x0f); nat_b(0x05);
    nat_b(0xc3);
    if nat_at > leave {
        exit(77);
    }
    nat_at = leave;
    nat_b(0xc9); nat_b(0xc3);
    nat_at = rest;
    // mov eax, 15; syscall
    nat_b(0xb8); nat_d(15);
    nat_b(0x0f); nat_b(0x05);
    nat_at = dfl;
    i = 0;
    while i < 32 fuel 32 {
        nat_b(0);
        i = i + 1;
    }
    // struct sigaction: handler, flags SA_SIGINFO | SA_RESTORER, restorer,
    // mask 0.
    nat_at = act;
    nat_q(h);
    nat_q(0x04000004);
    nat_q(wadd(h, rest));
    nat_q(0);
    // The entry (h + 256), which call2 calls with the op's arguments: save
    // rbp, rbx and r12-r15 (the backend's code may keep values in them, and a
    // fault leaves the op without restoring them), keep rsp at nat_slot,
    // call the op at [nat_slot + 8], then restore them and return its rax.
    nat_slot = bufaddr(nat_slot_b);
    nat_entry = wadd(h, 256);
    nat_at = 256;
    nat_b(0x55); nat_b(0x53);
    nat_b(0x41); nat_b(0x54); nat_b(0x41); nat_b(0x55); nat_b(0x41); nat_b(0x56); nat_b(0x41); nat_b(0x57);
    nat_b(0x48); nat_b(0x83); nat_b(0xec); nat_b(8);
    nat_b(0x48); nat_b(0xb8); nat_q(nat_slot);
    nat_b(0x48); nat_b(0x89); nat_b(0x20);
    nat_b(0xff); nat_b(0x50); nat_b(8);
    let resume = wadd(h, nat_at);
    nat_b(0x48); nat_b(0x83); nat_b(0xc4); nat_b(8);
    nat_b(0x41); nat_b(0x5f); nat_b(0x41); nat_b(0x5e); nat_b(0x41); nat_b(0x5d); nat_b(0x41); nat_b(0x5c);
    nat_b(0x5b); nat_b(0x5d);
    nat_b(0xc3);
    if nat_at > 320 {
        exit(77);
    }
    // The fault exit (h + 320), where the handler sends a faulting op: rsp
    // back from nat_slot, rax = NAT_FAULT_RAX, then the entry's epilogue.
    nat_at = 320;
    nat_b(0x48); nat_b(0xb8); nat_q(nat_slot);
    nat_b(0x48); nat_b(0x8b); nat_b(0x20);
    nat_b(0xb8); nat_d(NAT_FAULT_RAX);
    nat_b(0x48); nat_b(0xb9); nat_q(resume);
    nat_b(0xff); nat_b(0xe1);
    return wadd(h, act);
}

// Compile the program with gen.tl and map it: code, then the fault stub.
@total fn nat_compile() -> u64 {
    g_skip_ok = 1;
    if nat_gen_compile() != 0 {
        return 1;
    }
    if nat_mutate_code() != 0 {
        return 2;
    }
    nat_len = asm_len;
    nat_map(((nat_len + NAT_STUB) / 4096 + 1) * 4096);
    nat_ready = 1;
    return 0;
}

@trusted("calls gen.tl's compile() until gen.tl is checked by the compiler swarm") fn nat_gen_compile() -> u64 { return compile(); }

// Map n bytes: the code, nat_handler's stub after it, executable; the stub
// handles SIGSEGV, SIGILL and SIGBUS.
@trusted("mmap of n bytes, gen.tl's nat_len code bytes and nat_handler's NAT_STUB-byte stub copied below n (n leaves NAT_STUB past the code rounded to 16), mprotect, rt_sigaction") fn nat_map(n: u64) -> u64 {
    nat_code = mmap(n);
    let i = 0;
    while i < nat_len fuel ASM_CAP { store8(nat_code + i, asm_code[i]); i = i + 1; }
    let h = nat_code + ((nat_len + 15) / 16) * 16;
    let act = nat_handler(h);
    i = 0;
    while i < NAT_STUB fuel NAT_STUB { store8(h + i, load8(bufaddr(nat_stub_b) + i)); i = i + 1; }
    mprotect(nat_code, n, 5);
    syscall6(13, 4, act, 0, 8, 0, 0); syscall6(13, 11, act, 0, 8, 0, 0); syscall6(13, 7, act, 0, 8, 0, 0);
    return 0;
}

// Flip the condition of the n-th (0-based) jcc rel32 (0f 80..8f) in op's
// code; must run before nat_compile maps it, so it patches asm_code.
var nat_mut_op: u64;
var nat_mut_n: u64;
var nat_mut_on: u64;
var nat_mut_at: u64;
@total fn nat_mutate_code() -> u64 {
    if !nat_mut_on {
        return 0;
    }
    if nat_mut_op >= MAX_OPS {
        return 1;
    }
    let o = g_op_off[nat_mut_op];
    let e = wadd(o, g_op_len[nat_mut_op]);
    if e > ASM_CAP {
        exit(77);
        return 1;
    }
    let k = 0;
    let i = o;
    let it = 0;
    while it < ASM_CAP fuel ASM_CAP {
        it = it + 1;
        if i >= ASM_CAP || i + 1 >= e {
            break;
        }
        if asm_code[i] == 0x0f && asm_code[i + 1] >= 0x80 && asm_code[i + 1] <= 0x8f {
            if k == nat_mut_n {
                asm_code[i + 1] = asm_code[i + 1] ^ 1;
                nat_mut_at = i;
                return 0;
            }
            k = wadd(k, 1);
            i = i + 6;
        } else {
            i = i + 1;
        }
    }
    return 1;
}

// Ask for a mutant; nat_compile applies it.
@total fn nat_mutate(op: u64, n: u64) -> u64 {
    nat_mut_op = op;
    nat_mut_n = n;
    nat_mut_on = 1;
    return 0;
}

// Run op natively with arguments IS_ARG.. on the native cells.
@total fn nat_call(op: u64) -> u64 {
    if op >= MAX_OPS {
        exit(77);
        return 0;
    }
    if g_op_skip[op] {
        return NAT_SKIP;
    }
    nat_calls = wadd(nat_calls, 1);
    let n = op_np[op] * 4;
    let j = 0;
    while j < n fuel 48 {
        store64(bufaddr(nat_args_b) + j * 8, limb[IS_ARG * 4 + j]);
        j = j + 1;
    }
    nat_swap();
    let r = nat_exec(op);
    nat_swap();
    if r == 0 {
        return STOP_NONE;
    }
    if r == NAT_FAULT_RAX || r > g_n_errs {
        nat_faults = wadd(nat_faults, 1);
        return NAT_FAULT;
    }
    nat_stop_s = g_err_s[r - 1];
    nat_stop_e = g_err_e[r - 1];
    return STOP_REVERT;
}

// Op's cell pointers (value at entry + 80) into nat_cellp, after room for
// every slot (st_find grows the table on an insert and st_grow keeps only
// nonzero entries, either of which would lose a pointer already taken), then
// the op's code through the entry stub.
@trusted("interp.tl's st_grow, key_val and st_find (until interp.tl is checked by the compiler swarm) for op's g_op_ns[op] <= NAT_MAX_SLOTS slots into nat_cellp's NAT_MAX_SLOTS words, then generated code: the entry stub nat_compile mapped, op's code at nat_code + g_op_off[op]") fn nat_exec(op: u64) -> u64 {
    let s0 = g_op_s0[op];
    let ns = g_op_ns[op];
    while (tab_used + ns + 1) * 2 > tab_cap fuel 64 { st_grow(); }
    let i = 0;
    while i < ns fuel NAT_MAX_SLOTS {
        let sl = g_all_slot[s0 + i];
        key_val(IS_K0, g_sl_k0(sl));
        key_val(IS_K1, g_sl_k1(sl));
        store64(nat_cellp + i * 8, st_find(g_sl_st(sl), IS_K0, IS_K1, 1) + 80);
        i = i + 1;
    }
    store64(nat_slot + 8, nat_code + g_op_off[op]);
    return call2(nat_entry, nat_cellp, nat_args);
}


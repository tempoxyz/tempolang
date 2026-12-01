// Sanitizer and coverage instrumentation for fuzzing (tlc build0 with
// TL_COV=1 and / or TL_ASAN=1 in its environment, tlc.tl tlc_san_entry;
// fuzz/README.md). Unset, nothing here emits a byte: every ELF, the seed
// included, is the same as without this file.
//
// Coverage (TL_COV=1), AFL++ PCGUARD style but on tl0's own code
// generator: every function entry, if arm (then and else, an else made
// for an if without one, so the if's critical edge gets its own counter),
// loop body and loop exit gets a counter of its own, numbered 1, 2, ... in
// code order (collision-free edge IDs, no hashing of block pairs: the
// counters sit on the edges of a CFG with its critical edges split, as
// LLVM's SplitAllCriticalEdges gives pcguard). Each counter is the two
// instructions
//     add byte [map + id], 1 ; adc byte [map + id], 0
// (8-bit hit counts that never wrap back to 0, AFL++'s NeverZero), 16
// bytes, no register: map is TS_MAP_ADDR, which _start maps and, under a
// fuzzer (__AFL_SHM_ID), replaces with the fuzzer's shared memory (shmat
// SHM_REMAP, ts_start_attach), so the counters write straight into the
// fuzzer's map. The counters clobber only the flags, and
// sit only at statement starts and right after a branch, where the code
// generator keeps no flags live. ct_ functions (constant time, checked by
// crypto/ctx86.tl) get none.
//
// ASan (TL_ASAN=1): shadow memory, one byte per 8-byte granule at
// TS_SHADOW + addr / 8 (0 addressable, k in 1..7 the first k bytes,
// negative poisoned: TS_HEAP_RZ arena redzone, TS_GLOBAL_RZ global
// redzone, other values the fuzz/zalloc.tl debug allocator's), reserved at
// _start (MAP_NORESERVE: only touched pages cost memory). Every raw access
// (load8 / load32 / load64, store8 / store32 / store64 / store64_nt, and
// the wide forms vcopy, vzero, viszero, veq) calls ts_check with its
// address and size first; a poisoned byte prints
//     ==TLSAN== invalid R|W of size 0x.. at 0x... (shadow 0x..)
// and aborts (SIGABRT). arena_alloc(n) poisons the bytes past n (the
// granule's tail, a 32-byte redzone, and TS_FRONT bytes of the
// not-yet-allocated arena beyond it), each global is followed by a 32-byte
// poisoned redzone, and the address-mode fusions that fold a raw access
// into [base + index * scale + disp] are off, so each access has its
// address in one register to check. Arena memory is never reused, so a
// use after free has no meaning for it; fuzz/zalloc.tl is the
// Zig-DebugAllocator-style allocator (double free, use after free, leaks)
// for code that frees.

const TS_MAP = 262144;
// the coverage map: _start maps it (TL_COV) and attaches the fuzzer's map
// over it (ts_start_attach)
const TS_MAP_ADDR = 251658240;
const TS_SHADOW = 17592186044416;
const TS_SHADOW_LEN = 17592186044416;
const TS_GRZ = 32;
const TS_FRONT = 256;
const TS_HEAP_RZ = 250;
const TS_GLOBAL_RZ = 249;
const TS_ADDR_TOP = 140737488355328;

var t0_cov: u64;
var t0_asan: u64;
// the map's address, the next counter's id (1 ..), the most ids taken
var ts_map: u64;
var ts_next: u64;
var ts_top: u64;
var ts_l_chk: u64;
var ts_l_fast: u64;
var ts_l_arena: u64;
var ts_l_hex: u64;

// Whether the counters and checks are on (tlc.tl sets them from the
// environment, before tl0c_main).
@total fn ts_set(cov: u64, asan: u64) -> u64 {
    if cov != 0 {
        t0_cov = 1;
    }
    if asan != 0 {
        t0_asan = 1;
    }
    if asan == 2 {
        // TL_ASAN=2: also the globals' map on stderr, "addr size name"
        ts_gmap = 1;
    }
    return 0;
}

var ts_gmap: u64;

// One line of TL_ASAN=2's map.
// One line of TL_ASAN=2's map.
@total fn ts_gline(s: u64, a: u64, sz: u64) -> u64 {
    err_hex(a);
    err_put(32);
    err_num(sz);
    err_put(32);
    if s < SYM_CAP {
        let b = sym_start[s];
        let n = sym_len[s];
        let k = 0;
        while k < n && k < 100 fuel 100 {
            let q = b + k;
            if q >= POOL_CAP {
                break;
            }
            err_put(sym_pool[q]);
            k = k + 1;
        }
    }
    err_put(10);
    err_flush();
    n_err = 0;
    return 0;
}

@total fn err_hex(v: u64) -> u64 {
    let i = 0;
    while i < 16 fuel 16 {
        let d = (v >> (60 - 4 * i)) & 15;
        if d < 10 {
            err_put(48 + d);
        } else {
            err_put(87 + d);
        }
        i = i + 1;
    }
    return 0;
}

// After the globals' layout (parse.tl): the map's address (TL_COV), the
// fixed TS_MAP_ADDR between the code (at most ELF_CODE_CAP bytes from
// ELF_TEXT_BASE) and the RW segment, so a counter's disp32 reaches it
// whatever the size of the program's globals.
@total fn ts_cov_layout() -> u64 {
    if t0_cov == 0 {
        return 0;
    }
    ts_map = TS_MAP_ADDR;
    return 0;
}

// Before the first function: the counters start at 1.
@total fn ts_cov_init() -> u64 {
    ts_next = 1;
    ts_top = 1;
    return 0;
}

// Whether the function being compiled is the fuzzing runtime's (fz_,
// src-tl/tests/fuzz/fz_rt.tl): its forkserver loop runs in the parent while the
// child runs, and its input copy only measures the length, so counters
// there would be noise the fuzzer reads as coverage.
@total fn ts_fz_fn() -> u64 {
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
    if sym_pool[st] != 'f' || sym_pool[st + 1] != 'z' || sym_pool[st + 2] != '_' {
        return 0;
    }
    // fz_one, the harness's entry, is the code under test's
    if sym_len[s] == 6 && st < POOL_CAP - 6 {
        if sym_pool[st + 3] == 'o' && sym_pool[st + 4] == 'n' && sym_pool[st + 5] == 'e' {
            return 0;
        }
    }
    return 1;
}

// A counter here (TL_COV), with the next id; none in a ct_ function or
// the fuzzing runtime's fz_ functions.
@total fn ts_site() -> u64 {
    if t0_cov == 0 || t0_ct_fn() || ts_fz_fn() {
        return 0;
    }
    let id = ts_next;
    if id == 0 || id >= TS_MAP {
        id = 1;
    }
    ts_next = id + 1;
    if ts_next > ts_top {
        ts_top = ts_next;
    }
    let m = ts_map;
    if m > 2147483648 {
        fail_at(1, 0);
    }
    // add byte [m + id], 1
    asm_b3(0x80, 0x04, 0x25);
    asm_u32(m + id);
    asm_byte(0x01);
    // adc byte [m + id], 0
    asm_b3(0x80, 0x14, 0x25);
    asm_u32(m + id);
    asm_byte(0x00);
    return 0;
}

// The next id, to restart a function's ids when its code is compiled
// again (gen_func's passes).
@total fn ts_mark() -> u64 {
    return ts_next;
}

@total fn ts_reset(m: u64) -> u64 {
    ts_next = m;
    return 0;
}

// ---- ASan ----

// Functions whose raw accesses ASan leaves alone (ASan's
// no_sanitize_address): they read across global boundaries on purpose. The
// secp256k1 JIT finds a u64 table through the 8-byte anchor tl0c lays out
// just before it (crypto/secp256k1_jit.tl kj_word, inlined into kj_find
// and kj_find_naf), and checks the patterns it wrote before trusting it;
// under ASan the redzone between them makes it fall back, as it should.
var ts_ns_s: [u8; 16] = "kj_find_naf";

// Whether symbol s is spelled as the first n bytes of ts_ns_s (n <= 11):
// kj_word is kj_ + "word", checked apart.
@total fn ts_named(s: u64, n: u64, word: u64) -> u64 {
    if s >= SYM_CAP || n > 11 || sym_len[s] != n {
        return 0;
    }
    let b = sym_start[s];
    let k = 0;
    while k < n && k < 11 fuel 11 {
        let q = b + k;
        if q >= POOL_CAP {
            return 0;
        }
        let c = ts_ns_s[k];
        if word && k == 3 {
            c = 'w';
        } else if word && k == 4 {
            c = 'o';
        } else if word && k == 5 {
            c = 'r';
        } else if word && k == 6 {
            c = 'd';
        }
        if sym_pool[q] != c {
            return 0;
        }
        k = k + 1;
    }
    return 1;
}

// Whether the function being compiled is kj_word, kj_find or kj_find_naf.
@total fn ts_nosan() -> u64 {
    if il_cur >= MAX_FN {
        return 0;
    }
    let s = fl_sym[il_cur];
    return ts_named(s, 7, 1) || ts_named(s, 7, 0) || ts_named(s, 11, 0);
}

// ts_check's call on the address in register r: push size (bit 31: a
// write); call; lea rsp, [rsp + 8] (no flags touched). r is rax or
// another register (rax kept around it).
@total fn ts_chk(r: u64, size: u64, wr: u64) -> u64 {
    if t0_asan == 0 || ts_nosan() {
        return 0;
    }
    if r >= 16 || size == 0 || size > 4096 {
        fail_at(1, 0);
    }
    if r != 0 {
        asm_push_rax();
        // mov rax, r
        t0_mov_rr(0, r);
    }
    let v = size;
    if wr {
        v = size | 2147483648;
    }
    // push imm32 (sign-extended: the high bits are ignored)
    asm_byte(0x68);
    asm_u32(v);
    if size <= 8 {
        // at most two granules: the fast path first
        asm_call(ts_l_fast);
    } else {
        asm_call(ts_l_chk);
    }
    // lea rsp, [rsp + 8]
    asm_b3(0x48, 0x8d, 0x64);
    asm_b2(0x24, 0x08);
    if r != 0 {
        asm_pop_rax();
    }
    return 0;
}

// _start's part under TL_COV, right after the map's mmap (rsp is still the
// kernel's initial stack: argc, argv, NULL, envp, NULL): when the
// environment holds __AFL_SHM_ID=<decimal> (a fuzzer's SysV coverage
// segment, AFL++'s name), attach that segment over the map,
// shmat(id, TS_MAP_ADDR, SHM_REMAP), so the counters write straight into the
// fuzzer's map; a failed attach traps. Run without a fuzzer it does nothing
// (the anonymous map stays). The instrumentation's own memory is set up
// here, where it is mapped, so the fuzzing runtime (src-tl/tests/fuzz/fz_rt.tl)
// makes no raw syscall on it.
//     mov rax, [rsp]; lea rsi, [rsp + rax*8 + 16]
// e:  mov rdi, [rsi]; test rdi, rdi; jz done; add rsi, 8
//     movabs rax, "__AFL_SH"; cmp [rdi], rax; jne e
//     cmp dword [rdi + 8], "M_ID"; jne e; cmp byte [rdi + 12], '='; jne e
//     add rdi, 13; xor eax, eax
// d:  movzx ecx, byte [rdi]; sub ecx, '0'; cmp ecx, 9; ja p
//     imul rax, rax, 10; add rax, rcx; inc rdi; jmp d
// p:  mov rdi, rax; mov esi, TS_MAP_ADDR; mov edx, SHM_REMAP; mov eax, 30
//     syscall; cmp rax, TS_MAP_ADDR; jne trap
// done:
@total fn ts_start_attach() -> u64 {
    let e = asm_label();
    let d = asm_label();
    let p = asm_label();
    let done = asm_label();
    asm_b2(0x48, 0x8b);
    asm_b2(0x04, 0x24);
    asm_b3(0x48, 0x8d, 0x74);
    asm_b2(0xc4, 0x10);
    asm_bind(e);
    asm_b3(0x48, 0x8b, 0x3e);
    asm_b3(0x48, 0x85, 0xff);
    asm_jcc(CC_E, done);
    asm_b2(0x48, 0x83);
    asm_b2(0xc6, 0x08);
    asm_b2(0x48, 0xb8);
    asm_u64(0x48535f4c46415f5f);
    asm_b3(0x48, 0x39, 0x07);
    asm_jcc(CC_NE, e);
    asm_b3(0x81, 0x7f, 0x08);
    asm_u32(0x44495f4d);
    asm_jcc(CC_NE, e);
    asm_b2(0x80, 0x7f);
    asm_b2(0x0c, 0x3d);
    asm_jcc(CC_NE, e);
    asm_b2(0x48, 0x83);
    asm_b2(0xc7, 0x0d);
    asm_b2(0x31, 0xc0);
    asm_bind(d);
    asm_b3(0x0f, 0xb6, 0x0f);
    asm_b3(0x83, 0xe9, 0x30);
    asm_b3(0x83, 0xf9, 0x09);
    asm_jcc(7, p);
    asm_b2(0x48, 0x6b);
    asm_b2(0xc0, 0x0a);
    asm_b3(0x48, 0x01, 0xc8);
    asm_b3(0x48, 0xff, 0xc7);
    asm_jmp(d);
    asm_bind(p);
    asm_b3(0x48, 0x89, 0xc7);
    asm_byte(0xbe);
    asm_u32(TS_MAP_ADDR);
    asm_byte(0xba);
    asm_u32(16384);
    asm_byte(0xb8);
    asm_u32(30);
    asm_syscall();
    asm_mov_imm(RCX, TS_MAP_ADDR);
    asm_cmp_rax_rcx();
    asm_jcc(CC_NE, t0_g_trap);
    asm_bind(done);
    return 0;
}

// _start's part (before main): map the coverage map (TL_COV); reserve the
// shadow and poison the globals' redzones (TL_ASAN).
@total fn ts_start() -> u64 {
    if t0_cov != 0 {
        // mmap(TS_MAP_ADDR, TS_MAP, PROT_READ | PROT_WRITE,
        // MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED_NOREPLACE, -1, 0)
        asm_byte(0xbf);
        asm_u32(TS_MAP_ADDR);
        asm_byte(0xbe);
        asm_u32(TS_MAP);
        asm_byte(0xba);
        asm_u32(3);
        asm_b2(0x41, 0xba);
        asm_u32(1048610);
        asm_b3(0x49, 0xc7, 0xc0);
        asm_u32(4294967295);
        asm_b3(0x45, 0x31, 0xc9);
        asm_byte(0xb8);
        asm_u32(9);
        asm_syscall();
        asm_mov_imm(RCX, TS_MAP_ADDR);
        asm_cmp_rax_rcx();
        asm_jcc(CC_NE, t0_g_trap);
        ts_start_attach();
    }
    if t0_asan == 0 {
        return 0;
    }
    // mmap(TS_SHADOW, TS_SHADOW_LEN, PROT_READ | PROT_WRITE,
    // MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE | MAP_FIXED_NOREPLACE, -1, 0)
    asm_b2(0x48, 0xbf);
    asm_u64(TS_SHADOW);
    asm_b2(0x48, 0xbe);
    asm_u64(TS_SHADOW_LEN);
    asm_byte(0xba);
    asm_u32(3);
    asm_b2(0x49, 0xba);
    asm_u64(1065010);
    asm_b3(0x49, 0xc7, 0xc0);
    asm_u32(4294967295);
    asm_b3(0x45, 0x31, 0xc9);
    asm_byte(0xb8);
    asm_u32(9);
    asm_syscall();
    asm_mov_imm(RCX, TS_SHADOW);
    asm_cmp_rax_rcx();
    asm_jcc(CC_NE, t0_g_trap);
    let i = 0;
    let n = n_vr;
    while i < n && i < MAX_VR fuel MAX_VR {
        let s = vr_sym[i];
        let t = vr_ty[i];
        if s < SYM_CAP && t < MAX_TY && gv_def[s] != 0 {
            let a = gv_addr[s];
            let sz = ty_size(t);
            if ts_gmap {
                ts_gline(s, a, sz);
            }
            if a < TS_ADDR_TOP && sz < TS_ADDR_TOP {
                let e = a + sz;
                if (e & 7) != 0 {
                    // the last granule's first e & 7 bytes
                    asm_mov_imm(RAX, TS_SHADOW + (e >> 3));
                    asm_b3(0xc6, 0x00, e & 7);
                }
                let g = (e + 7) >> 3;
                asm_mov_imm(RAX, TS_SHADOW + g);
                // mov dword [rax], 0xf9f9f9f9: 32 bytes of redzone
                asm_b2(0xc7, 0x00);
                asm_u32(4193908985);
            }
        }
        i = i + 1;
    }
    return 0;
}

// The extra bytes layout_var leaves after each global (parse.tl).
@total fn ts_grz() -> u64 {
    if t0_asan == 0 {
        return 0;
    }
    return TS_GRZ;
}

// The runtime routines: ts_check, the hex writer, and arena_alloc's
// wrapper (raw: the real arena_alloc, now at its own label).
@total fn ts_runtime(raw: u64) -> u64 {
    if t0_asan == 0 {
        return 0;
    }
    ts_emit_check();
    ts_emit_fast();
    if raw != 0 {
        ts_emit_arena(raw);
    }
    return 0;
}

// ts_check: rax = address, [rsp + 8] = size | write << 31. Keeps every
// register and the flags. Walks the granules of [rax, rax + size); a
// poisoned one, or a partial one (k) that the access passes, reports.
@total fn ts_emit_check() -> u64 {
    let lp = asm_label();
    let next = asm_label();
    let bad = asm_label();
    let same = asm_label();
    asm_bind(ts_l_chk);
    asm_byte(0x9c);                 // pushfq
    asm_byte(0x51);                 // push rcx
    asm_byte(0x52);                 // push rdx
    asm_byte(0x56);                 // push rsi
    asm_byte(0x57);                 // push rdi
    asm_b2(0x8b, 0x74);             // mov esi, [rsp + 48]
    asm_b2(0x24, 0x30);
    asm_b2(0x81, 0xe6);             // and esi, 0x7fffffff
    asm_u32(2147483647);
    asm_b3(0x48, 0x8d, 0x54);       // lea rdx, [rax + rsi - 1]
    asm_b2(0x30, 0xff);
    asm_b3(0x48, 0x89, 0xc1);       // mov rcx, rax
    asm_b3(0x48, 0xc1, 0xe9);       // shr rcx, 3
    asm_byte(0x03);
    asm_b2(0x48, 0xbf);             // movabs rdi, TS_SHADOW
    asm_u64(TS_SHADOW);
    asm_bind(lp);
    asm_b3(0x0f, 0xbe, 0x34);       // movsx esi, byte [rdi + rcx]
    asm_byte(0x0f);
    asm_b2(0x85, 0xf6);             // test esi, esi
    asm_jcc(CC_E, next);
    asm_jcc(8, bad);                // js bad
    // partial granule k = esi: bad unless the access ends in it, before k
    asm_byte(0x52);                 // push rdx
    asm_b3(0x48, 0xc1, 0xea);       // shr rdx, 3
    asm_byte(0x03);
    asm_b3(0x48, 0x39, 0xca);       // cmp rdx, rcx
    asm_byte(0x5a);                 // pop rdx
    asm_jcc(CC_E, same);
    asm_jmp(bad);
    asm_bind(same);
    asm_byte(0x52);                 // push rdx
    asm_b3(0x83, 0xe2, 0x07);       // and edx, 7
    asm_b2(0x39, 0xf2);             // cmp edx, esi
    asm_byte(0x5a);                 // pop rdx
    asm_jcc(CC_AE, bad);
    asm_bind(next);
    asm_b3(0x48, 0xff, 0xc1);       // inc rcx
    asm_byte(0x52);                 // push rdx
    asm_b3(0x48, 0xc1, 0xea);       // shr rdx, 3
    asm_byte(0x03);
    asm_b3(0x48, 0x39, 0xd1);       // cmp rcx, rdx
    asm_byte(0x5a);                 // pop rdx
    asm_jcc(ASM_CC_BE, lp);
    asm_byte(0x5f);                 // pop rdi
    asm_byte(0x5e);                 // pop rsi
    asm_byte(0x5a);                 // pop rdx
    asm_byte(0x59);                 // pop rcx
    asm_byte(0x9d);                 // popfq
    asm_ret();
    ts_emit_report(bad);
    return 0;
}

// ts_fast: ts_check's fast path for an access of at most 8 bytes (at
// most two granules), with no flags touched, so it needs no pushfq / popfq
// (ASan's inline check): the shadow bytes of the first and the last
// granule, each found with shrx (BMI2, as on every target tl0c builds
// for) and tested with jrcxz; both 0 returns, else the full ts_check.
//   push rcx; push rdx
//   mov edx, 3; shrx rcx, rax, rdx; movabs rdx, TS_SHADOW
//   movzx ecx, byte [rcx + rdx]; jrcxz +5; jmp slow
//   movzx ecx, word [rsp + 24]; lea rcx, [rax + rcx - 1]
//   mov edx, 3; shrx rcx, rcx, rdx; movabs rdx, TS_SHADOW
//   movzx ecx, byte [rcx + rdx]; jrcxz +5; jmp slow
//   pop rdx; pop rcx; ret
//   slow: pop rdx; pop rcx; jmp ts_check
@total fn ts_emit_fast() -> u64 {
    let slow = asm_label();
    asm_bind(ts_l_fast);
    asm_byte(0x51);
    asm_byte(0x52);
    ts_fast_granule(0xc8, slow);
    asm_b3(0x0f, 0xb7, 0x4c);       // movzx ecx, word [rsp + 24]
    asm_b2(0x24, 0x18);
    asm_b3(0x48, 0x8d, 0x4c);       // lea rcx, [rax + rcx - 1]
    asm_b2(0x08, 0xff);
    ts_fast_granule(0xc9, slow);
    asm_byte(0x5a);
    asm_byte(0x59);
    asm_ret();
    asm_bind(slow);
    asm_byte(0x5a);
    asm_byte(0x59);
    asm_jmp(ts_l_chk);
    return 0;
}

// One granule's test of ts_fast: rcx = (rax or rcx) >> 3 (m: shrx's
// ModRM, 0xc8 from rax, 0xc9 from rcx), its shadow byte, on to slow when
// it is not 0.
@total fn ts_fast_granule(m: u64, slow: u64) -> u64 {
    asm_byte(0xba);                 // mov edx, 3
    asm_u32(3);
    asm_b3(0xc4, 0xe2, 0xeb);       // shrx rcx, r/m, rdx
    asm_b2(0xf7, m);
    asm_b2(0x48, 0xba);             // movabs rdx, TS_SHADOW
    asm_u64(TS_SHADOW);
    asm_b2(0x0f, 0xb6);             // movzx ecx, byte [rcx + rdx]
    asm_b2(0x0c, 0x11);
    asm_b2(0xe3, 0x05);             // jrcxz +5
    asm_jmp(slow);
    return 0;
}

// The report at bad (rax = address, esi = the shadow byte, [rsp + 48] the
// size word): the message on stderr, then kill(getpid(), SIGABRT).
@total fn ts_emit_report(bad: u64) -> u64 {
    let tpl = asm_label();
    let over = asm_label();
    let rd = asm_label();
    let hex = asm_label();
    let hl = asm_label();
    let dig = asm_label();
    asm_jmp(over);
    // the template, 70 bytes:
    // "==TLSAN== invalid R of size 0x000 at 0x0000000000000000 (shadow 0x00)\n"
    asm_bind(tpl);
    ts_tpl();
    // hex: rdi = the last digit's place, rax = value, ecx = digits
    asm_bind(hex);
    asm_bind(hl);
    asm_b2(0x89, 0xc2);             // mov edx, eax
    asm_b3(0x83, 0xe2, 0x0f);       // and edx, 15
    asm_b3(0x83, 0xc2, 0x30);       // add edx, '0'
    asm_b3(0x83, 0xfa, 0x39);       // cmp edx, '9'
    asm_jcc(ASM_CC_BE, dig);
    asm_b3(0x83, 0xc2, 0x27);       // add edx, 39
    asm_bind(dig);
    asm_b2(0x88, 0x17);             // mov [rdi], dl
    asm_b3(0x48, 0xff, 0xcf);       // dec rdi
    asm_b3(0x48, 0xc1, 0xe8);       // shr rax, 4
    asm_byte(0x04);
    asm_b2(0xff, 0xc9);             // dec ecx
    asm_jcc(CC_NE, hl);
    asm_ret();
    asm_bind(over);
    asm_bind(bad);
    // size word, address and shadow kept: r8 = [rsp + 48], r9 = rax, r10 = rsi
    asm_b3(0x4c, 0x8b, 0x44);       // mov r8, [rsp + 48]
    asm_b2(0x24, 0x30);
    asm_b3(0x49, 0x89, 0xc1);       // mov r9, rax
    asm_b3(0x49, 0x89, 0xf2);       // mov r10, rsi
    asm_b3(0x48, 0x83, 0xec);       // sub rsp, 80
    asm_byte(0x50);
    // copy the template: lea rsi, [rip + tpl]; mov rdi, rsp; mov ecx, 70; rep movsb
    asm_b3(0x48, 0x8d, 0x35);
    asm_rel32(tpl);
    asm_b3(0x48, 0x89, 0xe7);
    asm_byte(0xb9);
    asm_u32(70);
    asm_b2(0xf3, 0xa4);
    // R or W at 18
    asm_b3(0x41, 0xf7, 0xc0);       // test r8d, 0x80000000
    asm_u32(2147483648);
    asm_jcc(CC_E, rd);
    asm_b2(0xc6, 0x44);             // mov byte [rsp + 18], 'W'
    asm_b2(0x24, 18);
    asm_byte(0x57);
    asm_bind(rd);
    // size: 3 digits ending at 32
    asm_b3(0x4c, 0x89, 0xc0);       // mov rax, r8
    asm_b2(0x25, 0xff);             // and eax, 0x7fffffff
    asm_b3(0xff, 0xff, 0x7f);
    asm_b3(0x48, 0x8d, 0x7c);       // lea rdi, [rsp + 32]
    asm_b2(0x24, 32);
    asm_byte(0xb9);                 // mov ecx, 3
    asm_u32(3);
    asm_call(hex);
    // address: 16 digits ending at 54
    asm_b3(0x4c, 0x89, 0xc8);       // mov rax, r9
    asm_b3(0x48, 0x8d, 0x7c);       // lea rdi, [rsp + 54]
    asm_b2(0x24, 54);
    asm_byte(0xb9);
    asm_u32(16);
    asm_call(hex);
    // shadow: 2 digits ending at 67
    asm_b3(0x4c, 0x89, 0xd0);       // mov rax, r10
    asm_b3(0x48, 0x8d, 0x7c);       // lea rdi, [rsp + 67]
    asm_b2(0x24, 67);
    asm_byte(0xb9);
    asm_u32(2);
    asm_call(hex);
    // write(2, rsp, 70)
    asm_byte(0xbf);
    asm_u32(2);
    asm_b3(0x48, 0x89, 0xe6);       // mov rsi, rsp
    asm_byte(0xba);
    asm_u32(70);
    asm_byte(0xb8);
    asm_u32(1);
    asm_syscall();
    // kill(getpid(), SIGABRT)
    asm_byte(0xb8);
    asm_u32(39);
    asm_syscall();
    asm_b3(0x48, 0x89, 0xc7);       // mov rdi, rax
    asm_byte(0xbe);
    asm_u32(6);
    asm_byte(0xb8);
    asm_u32(62);
    asm_syscall();
    asm_ud2();
    return 0;
}

var ts_tpl_s: [u8; 72] = "==TLSAN== invalid R of size 0x000 at 0x0000000000000000 (shadow 0x00)\n";

@total fn ts_tpl() -> u64 {
    let i = 0;
    while i < 70 fuel 70 {
        asm_byte(ts_tpl_s[i]);
        i = i + 1;
    }
    return 0;
}

// arena_alloc under ASan: rax = n -> the real arena_alloc of n + 32 bytes;
// the shadow of [p, p + min(n, TS_FRONT)) cleared (an earlier
// allocation's frontier may have poisoned it), the last granule's tail,
// the 32-byte redzone and TS_FRONT bytes beyond poisoned. Keeps rdi.
@total fn ts_emit_arena(raw: u64) -> u64 {
    let ok = asm_label();
    let whole = asm_label();
    asm_bind(ts_l_arena);
    asm_byte(0x57);                 // push rdi
    asm_byte(0x50);                 // push rax
    asm_b3(0x48, 0x83, 0xc0);       // add rax, 32
    asm_byte(32);
    asm_jcc(CC_B, t0_g_trap);
    asm_call(raw);
    asm_byte(0x5a);                 // pop rdx (n)
    asm_byte(0x50);                 // push rax (p)
    asm_b3(0x48, 0x89, 0xc7);       // mov rdi, rax
    asm_b3(0x48, 0xc1, 0xef);       // shr rdi, 3
    asm_byte(0x03);
    asm_mov_imm(RCX, TS_SHADOW);
    asm_b3(0x48, 0x01, 0xcf);       // add rdi, rcx
    asm_byte(0x57);                 // push rdi
    asm_b3(0x48, 0x89, 0xd1);       // mov rcx, rdx
    asm_b3(0x48, 0xc1, 0xe9);       // shr rcx, 3
    asm_byte(0x03);
    asm_b3(0x48, 0x81, 0xf9);       // cmp rcx, TS_FRONT / 8
    asm_u32(TS_FRONT / 8);
    asm_jcc(ASM_CC_BE, ok);
    asm_byte(0xb9);                 // mov ecx, TS_FRONT / 8
    asm_u32(TS_FRONT / 8);
    asm_bind(ok);
    asm_b2(0x31, 0xc0);             // xor eax, eax
    asm_b2(0xf3, 0xaa);             // rep stosb
    asm_byte(0x5f);                 // pop rdi
    asm_b3(0x48, 0x89, 0xd1);       // mov rcx, rdx
    asm_b3(0x48, 0xc1, 0xe9);       // shr rcx, 3
    asm_byte(0x03);
    asm_b3(0x48, 0x01, 0xcf);       // add rdi, rcx
    asm_b2(0x89, 0xd1);             // mov ecx, edx
    asm_b3(0x83, 0xe1, 0x07);       // and ecx, 7
    asm_jcc(CC_E, whole);
    asm_b2(0x88, 0x0f);             // mov [rdi], cl
    asm_b3(0x48, 0xff, 0xc7);       // inc rdi
    asm_bind(whole);
    asm_b2(0xb0, TS_HEAP_RZ);       // mov al, 0xfa
    asm_byte(0xb9);                 // mov ecx, 4 + TS_FRONT / 8
    asm_u32(4 + TS_FRONT / 8);
    asm_b2(0xf3, 0xaa);             // rep stosb
    asm_byte(0x58);                 // pop rax
    asm_byte(0x5f);                 // pop rdi
    asm_ret();
    return 0;
}
@halts("the compiler: a bad program or a full table stops it with its error code");

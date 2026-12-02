// Checked call2 contracts: a @call2(...) global holding only 0 or a sealed
// RX JIT page (mprotect(..., 5)) may be called from a @jit function outside
// @trusted when the target is proven nonzero and every declared pointer span
// (arg1, arg2, at(OFF) * S, mode(MOFF, OFF, POFF, P1), and indirect
// control-block pointers) is proven.
// Expected: builds and checks clean. Runs: exit 42.

@call2(64, 0) var g_scalar: u64;
@call2(64, at(16) * 64) var g_scaled: u64;
@call2(64, mode(40, 0, 8, 200), 8, 32) var g_avx: u64;
@call2(16, 0, 0, arg2, 8, arg2) var g_copy: u64;
@call2(64, 0, 16, arg2 * 64) var g_ind_scaled: u64;
@call2(64, 32) var g_const2: u64;

var ctl64: [u8; 64];
var ctl16: [u8; 16];
var data256: [u8; 256];
var out32: [u8; 32];

// Emits: mov rax, [rdi]; add rax, rsi; ret (7 bytes)
@trusted("seals generated page read+exec") fn emit_add() -> u64 {
    let p = mmap(4096);
    store8(p, 0x48); store8(p + 1, 0x8b); store8(p + 2, 0x07);
    store8(p + 3, 0x48); store8(p + 4, 0x01); store8(p + 5, 0xf0);
    store8(p + 6, 0xc3);
    mprotect(p, 4096, 5);
    return p;
}

// Emits: xor eax, eax; ret (3 bytes)
@trusted("seals generated page read+exec") fn emit_zero() -> u64 {
    let p = mmap(4096);
    store8(p, 0x31); store8(p + 1, 0xc0); store8(p + 2, 0xc3);
    mprotect(p, 4096, 5);
    return p;
}

fn wrap_add() -> u64 {
    let f = emit_add();
    return f;
}

fn setup_pages() -> u64 {
    g_scalar = wrap_add();
    g_scaled = emit_zero();
    g_avx = emit_zero();
    g_copy = emit_zero();
    g_ind_scaled = emit_zero();
    g_const2 = emit_zero();
    return 0;
}

@jit(8, "scalar count page") @span(c, 64) fn call_scalar(c: u64, n: u64) -> u64 {
    if g_scalar == 0 { return 0; }
    return call2(g_scalar, c, n);
}

@jit(8 + 2 * n, "scaled block page") @span(p, n * 64) fn call_scaled(p: u64, n: u64) -> u64 {
    if g_scaled == 0 { return 0; }
    let c = bufaddr(ctl64);
    store64(c + 16, n);
    return call2(g_scaled, c, p);
}

@jit(8 + n, "quotient block page") @modifies_assumed("emitted page stores no tl0 global") @span(src, n) fn call_quot(src: u64, n: u64) -> u64 {
    if g_scaled == 0 { return 0; }
    let c = bufaddr(ctl64);
    let nb = n / 64;
    if nb != 0 {
        store64(c + 16, nb);
        call2(g_scaled, c, src);
    }
    store64(c + 16, 1);
    return call2(g_scaled, c, bufaddr(data256));
}

@jit(8, "avx mode 1 (200-byte state, mode restored)") @modifies_assumed("emitted page stores no tl0 global") fn call_avx_mode1() -> u64 {
    if g_avx == 0 { return 0; }
    let c = bufaddr(ctl64);
    store64(c + 8, bufaddr(data256));
    store64(c + 40, 1);
    call2(g_avx, c, 0);
    store64(c + 40, 0);
    return 0;
}

@jit(8 + n, "avx sponge with branch") @modifies_assumed("emitted page stores no tl0 global") @span(src, n, dst, 32) fn call_avx_sponge(src: u64, n: u64, dst: u64, flg: u64) -> u64 {
    if g_avx == 0 { return 0; }
    let c = bufaddr(ctl64);
    store64(c, n);
    store64(c + 8, dst);
    if flg != 0 {
        store8(c + 48, 6);
        call2(g_avx, c, src);
        store8(c + 48, 1);
        return 0;
    }
    return call2(g_avx, c, src);
}

@jit(8 + n, "copy page") @span(dst, n, src, n) fn call_copy(dst: u64, src: u64, n: u64) -> u64 {
    if g_copy == 0 { return 0; }
    store64(bufaddr(ctl16), dst);
    store64(bufaddr(ctl16) + 8, src);
    return call2(g_copy, bufaddr(ctl16), n);
}

@jit(8 + n, "indirect scaled pointer page") @span(c, 64, p, n * 64) fn call_ind_scaled(c: u64, p: u64, n: u64) -> u64 {
    if g_ind_scaled == 0 { return 0; }
    store64(c + 16, p);
    return call2(g_ind_scaled, c, n);
}

@jit(8, "two fixed spans") @span(a, 64, b, 32) fn call_const2(a: u64, b: u64) -> u64 {
    if g_const2 == 0 { return 0; }
    return call2(g_const2, a, b);
}

fn main() -> u64 {
    setup_pages();
    let c = bufaddr(ctl64);
    store64(c, 30);
    let r = call_scalar(c, 12);
    let z1 = call_scaled(bufaddr(data256), 4);
    let z2 = call_quot(bufaddr(data256), 200);
    let z3 = call_avx_mode1();
    let z4 = call_avx_sponge(bufaddr(data256), 200, bufaddr(out32), 1);
    let z5 = call_avx_sponge(bufaddr(data256), 200, bufaddr(out32), 0);
    let z6 = call_copy(bufaddr(out32), bufaddr(data256), 32);
    let z7 = call_ind_scaled(c, bufaddr(data256), 4);
    let z8 = call_const2(c, bufaddr(out32));
    return r | z1 | z2 | z3 | z4 | z5 | z6 | z7 | z8;
}

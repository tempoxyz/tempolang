// tests/intrin/sock.tl: the socket syscalls against their contracts
// (src-tl/tl0c/intrinsics.tl), on Unix sockets only (no network):
// socketpair (53) 8 bytes at sv; socket (41), listen (50), accept (43)
// and accept4 (288) with no address: no memory; bind (49) and connect
// (42) n bytes of address; setsockopt (54) n bytes of value; getsockopt
// SO_ERROR (55) 4 bytes at v and at lenp; getsockname (51), getpeername
// (52) and accept, accept4 with an address 128 bytes at it and 4 at lenp,
// whatever *lenp says; sendto (44) and recvfrom (45)
// as write and read. Buffers end at a guard page; the tight checks start
// one byte later.
@trusted("differential tests of the kernel's syscall contracts: raw sites on purpose");

fn main() -> ! {
    let sv = gbuf(8);
    eq_(53, 1, syscall6(53, 1, 1, 0, sv, 0, 0), 0);
    let a = load64(sv) & 4294967295;
    let b = load64(sv) >> 32;
    // (a faulting copy may still write the bytes before the page)
    tight(53, 2, syscall6(53, 1, 1, 0, sv + 1, 0, 0));
    let sb = gbuf(100);
    fill(sb, 100, 's');
    eq_(44, 1, syscall6(44, a, sb, 100, 0, 0, 0), 100);
    eq_(44, 2, syscall6(44, a, sb + 40, 60, 0, 0, 0), 60);
    let rb = gbuf(100);
    eq_(45, 1, syscall6(45, b, rb, 100, 0, 0, 0), 100);
    yes(45, 2, all(rb, 100, 's'), 0);
    eq_(45, 3, syscall6(45, b, rb + 40, 60, 0, 0, 0), 60);
    // an abstract Unix address of 16 bytes: AF_UNIX, NUL, "tlint", the pid
    let ad = gbuf(16);
    store8(ad, 1);
    store8(ad + 3, 't');
    store8(ad + 4, 'l');
    store8(ad + 5, 'i');
    store8(ad + 6, 'n');
    store8(ad + 7, 't');
    store64(ad + 8, syscall6(39, 0, 0, 0, 0, 0, 0));
    let l = ok_(41, 1, syscall6(41, 1, 524289, 0, 0, 0, 0));
    eq_(49, 1, syscall6(49, l, ad, 16, 0, 0, 0), 0);
    let l2 = ok_(41, 2, syscall6(41, 1, 524289, 0, 0, 0, 0));
    tight(49, 2, syscall6(49, l2, ad + 1, 16, 0, 0, 0));
    eq_(50, 1, syscall6(50, l, 8, 0, 0, 0, 0), 0);
    let c = ok_(41, 3, syscall6(41, 1, 524289, 0, 0, 0, 0));
    eq_(42, 1, syscall6(42, c, ad, 16, 0, 0, 0), 0);
    tight(42, 2, syscall6(42, l2, ad + 1, 16, 0, 0, 0));
    ok_(288, 1, syscall6(288, l, 0, 0, 524288, 0, 0));
    let c2 = ok_(41, 4, syscall6(41, 1, 524289, 0, 0, 0, 0));
    eq_(42, 3, syscall6(42, c2, ad, 16, 0, 0, 0), 0);
    ok_(43, 1, syscall6(43, l, 0, 0, 0, 0, 0));
    // with an address: 128 bytes at a and 4 at lenp, *lenp (4096) past the
    // buffer; the kernel writes the 16-byte address and sets *lenp to 16
    let pa = gbuf(128);
    let pl = gbuf(4);
    store32(pl, 4096);
    eq_(51, 1, syscall6(51, l, pa, pl, 0, 0, 0), 0);
    yes(51, 2, load32(pl) == 16 && load8(pa) == 1 && load8(pa + 3) == 't', load32(pl));
    store32(pl, 4096);
    eq_(52, 1, syscall6(52, c, pa, pl, 0, 0, 0), 0);
    yes(52, 2, load32(pl) == 16 && load8(pa + 7) == 't', load32(pl));
    let c3 = ok_(41, 5, syscall6(41, 1, 524289, 0, 0, 0, 0));
    eq_(42, 4, syscall6(42, c3, ad, 16, 0, 0, 0), 0);
    store32(pl, 4096);
    ok_(288, 2, syscall6(288, l, pa, pl, 524288, 0, 0));
    yes(288, 3, load32(pl) <= 128, load32(pl));
    let c4 = ok_(41, 6, syscall6(41, 1, 524289, 0, 0, 0, 0));
    eq_(42, 5, syscall6(42, c4, ad, 16, 0, 0, 0), 0);
    store32(pl, 4096);
    ok_(43, 2, syscall6(43, l, pa, pl, 0, 0, 0));
    yes(43, 3, load32(pl) <= 128, load32(pl));
    // setsockopt(c, SOL_SOCKET, SO_SNDBUF, v, 4)
    let v = gbuf(4);
    store8(v + 2, 1);
    eq_(54, 1, syscall6(54, c, 1, 7, v, 4, 0), 0);
    tight(54, 2, syscall6(54, c, 1, 7, v + 1, 4, 0));
    // getsockopt(c, SOL_SOCKET, SO_ERROR, v, lenp)
    let ov = gbuf(4);
    let lp = gbuf(4);
    store8(lp, 4);
    eq_(55, 1, syscall6(55, c, 1, 4, ov, lp, 0), 0);
    yes(55, 2, load8(lp) == 4, load8(lp));
    tight(55, 3, syscall6(55, c, 1, 4, ov + 1, lp, 0));
    store8(lp, 4);
    tight(55, 4, syscall6(55, c, 1, 4, ov, lp + 1, 0));
    return finish();
}

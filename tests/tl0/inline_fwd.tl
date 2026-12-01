// expect: exit 0
// expect: stdout "39\n57\n4\n50\n5\n35\n0\n6\n"
// A function whose body is one "return g(...);" and that has a ghost
// parameter (the wrapper a type-only conversion adds, tl0c/modes.tl),
// defined after its callers and kept out of line by il_can, compiles as
// the call it forwards to (src-tl/tl0c/gen.tl il_tcan): its arguments
// (the callers' locals, the ghost's erased), the constant it passes on,
// the result, a call in a loop, and g's own side effects run as before;
// a witness bound by a let and tested before it is passed (send) needs no
// slot (t0_lxif): the test reads the call's value where it is.

var obuf: [u8; 32];
var gs: u64;

fn main() -> u64 {
    let a = 3;
    let b = 4;
    print(fw(a, b, 9) % 100000);
    let i = 0;
    let s = 0;
    while i < 3 fuel 3 {
        s = wadd(s, fw(i, b, 0));
        i = i + 1;
    }
    print(s % 100000);
    print(gs % 100000);
    let c = 1;
    print(fw2(b, c, a) % 100000);
    print(gs % 100000);
    print(send(a, b) % 100000);
    print(send(200, b) % 100000);
    print(gs % 100000);
    return 0;
}

@pre(v < 100000) fn print(v: u64) -> u64 {
    let n = 1;
    if v >= 10 { n = 2; }
    if v >= 100 { n = 3; }
    if v >= 1000 { n = 4; }
    if v >= 10000 { n = 5; }
    let t = v;
    let i = n;
    while i > 0 fuel 5 {
        i = i - 1;
        obuf[i] = '0' + t % 10;
        t = t / 10;
    }
    obuf[n] = '\n';
    write(1, obuf, 0, n + 1);
    return 0;
}

// Long enough that il_can keeps its calls out of line outside a loop.
fn big(x: u64, y: u64, k: u64) -> u64 {
    gs = wadd(gs, 1);
    let t = 0;
    let j = 0;
    while j < 4 fuel 4 {
        t = wadd(t, j);
        j = j + 1;
    }
    if t != 6 {
        return 0;
    }
    let u = wmul(x, 10);
    u = wadd(u, y);
    u = wadd(u, k);
    let p = wadd(u, 1);
    p = wadd(p, 2);
    p = wadd(p, 3);
    p = wsub(p, 6);
    if p != u {
        return 1;
    }
    let q = wmul(u, 2);
    q = wsub(q, u);
    if q != u {
        return 2;
    }
    let r = wadd(q, 0);
    r = wadd(r, 0);
    return r;
}

@ghost(w) fn fw(x: u64, y: u64, w: u64) -> u64 {
    return big(x, y, 5);
}

@ghost(z) fn fw2(x: u64, z: u64, y: u64) -> u64 {
    return big(x, y, 7);
}

fn chk(x: u64) -> u64 {
    if x > 100 {
        return 0;
    }
    return 1;
}

fn send(x: u64, y: u64) -> u64 {
    let ok = chk(x);
    if ok == 0 {
        return 0;
    }
    return fw3(x, y, ok);
}

@ghost(w) fn fw3(x: u64, y: u64, w: u64) -> u64 {
    return big(x, y, 1);
}

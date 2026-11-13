//! src-tl/parse.tl, the tl-ledger parser
//! written in tl0, against src/parse.rs. Both print the canonical AST dump
//! (tempolang::ast::Program::dump) or "error <kind> <line>"; the outputs must
//! be equal on every example, tests/*.tl, every canary of tests/canaries.rs,
//! edge cases and token-level mutants. Also src-tl/u256.tl, the limb library
//! the checker port builds on, against tempolang::num::U256.
#![cfg(all(target_arch = "x86_64", target_os = "linux"))]

use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use tempolang::num::U256;

#[path = "common/canaries.rs"]
mod canaries;
#[path = "common/fees_canaries.rs"]
mod fees_canaries;

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

fn dir() -> PathBuf {
    let d = std::env::temp_dir().join(format!("tl0-parse-tests-{}", std::process::id()));
    std::fs::create_dir_all(&d).unwrap();
    d
}

/// tlc build0 with several source files, concatenated in order.
fn build(name: &str, files: &[&Path]) -> PathBuf {
    let exe = dir().join(name);
    let out = Command::new(env!("CARGO_BIN_EXE_tlc")).arg("build0").args(files).arg("-o").arg(&exe).output().unwrap();
    assert!(out.status.success(), "{name}: {}", String::from_utf8_lossy(&out.stderr));
    exe
}

fn run(exe: &Path, stdin: &[u8]) -> (i32, String) {
    // Retry while another thread's fork still holds a freshly written
    // executable open for writing (ETXTBSY).
    let mut tries = 0;
    let mut child = loop {
        match Command::new(exe).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn() {
            Err(e) if e.kind() == std::io::ErrorKind::ExecutableFileBusy && tries < 100 => {
                tries += 1;
                std::thread::sleep(std::time::Duration::from_millis(10));
            }
            r => break r.unwrap(),
        }
    };
    let mut pipe = child.stdin.take().unwrap();
    let input = stdin.to_vec();
    let feeder = std::thread::spawn(move || {
        let _ = pipe.write_all(&input);
    });
    let out = child.wait_with_output().unwrap();
    feeder.join().unwrap();
    (out.status.code().unwrap_or(-1), String::from_utf8(out.stdout).unwrap())
}

fn parser() -> PathBuf {
    let r = root().join("src-tl");
    build(
        "parse",
        &[&r.join("rt.tl"), &r.join("u256.tl"), &r.join("lex.tl"), &r.join("parse.tl"), &r.join("drivers/parse.tl")],
    )
}

fn tables_parser() -> PathBuf {
    let r = root().join("src-tl");
    build(
        "parse_tables",
        &[
            &r.join("rt.tl"),
            &r.join("u256.tl"),
            &r.join("lex.tl"),
            &r.join("parse.tl"),
            &r.join("drivers/parse_tables.tl"),
        ],
    )
}

/// What drivers/parse_tables.tl must print: the dump, then the tables the
/// dump leaves out (state flags, constants, guards, op terms and guards).
fn rust_tables(src: &str) -> (i32, String) {
    use tempolang::ast::{Atom, KeyRef, StateKind, Ty};
    let p = match tempolang::parse::parse(src) {
        Ok(p) => p,
        Err(d) => return (1, format!("error {} {}\n", d.kind.name(), d.line)),
    };
    let mut out = p.dump();
    let ty = |t: Ty| t as u8;
    for (i, s) in p.states.iter().enumerate() {
        let _ = s.kind == StateKind::Scalar;
        out += &format!(
            "st {i} {} {} {} {} {} {}\n",
            s.boolean as u8,
            s.ext as u8,
            s.bytes32 as u8,
            s.addr as u8,
            ty(s.keys[0]),
            ty(s.keys[1])
        );
    }
    for c in &p.consts {
        let v = c.value;
        out += &format!("const {} {} {} {} {} {} {}\n", c.name, ty(c.ty), c.line, v.0[3], v.0[2], v.0[1], v.0[0]);
    }
    for g in &p.guards {
        let mask: u64 = g.states.iter().fold(0, |m, s| m | (1u64 << s));
        out += &format!("guard {} {} {mask} | {}\n", g.name, g.line, g.text);
    }
    for (i, op) in p.ops.iter().enumerate() {
        out += &format!("opx {i} {}", op.terms.len());
        for t in &op.terms {
            let _: &KeyRef = t;
            out += &format!(" {t}");
        }
        out.push('\n');
        for og in &op.guards {
            out += &format!("  og {} {}\n", og.guard, og.cond.len());
            for a in &og.cond {
                match *a {
                    Atom::Cmp { op, l, r } => out += &format!("    cmp {} {l} {r}\n", op as u8),
                    Atom::Addr { eq, a, b } => out += &format!("    addr {} {a} {b}\n", eq as u8),
                }
            }
        }
    }
    (0, out)
}

/// What the tl0 parser must print for src.
fn rust_dump(src: &str) -> (i32, String) {
    match tempolang::parse::parse(src) {
        Ok(p) => (0, p.dump()),
        Err(d) => (1, format!("error {} {}\n", d.kind.name(), d.line)),
    }
}

/// Every canary program: tip20_core.tl with each find replaced.
fn canaries(base: &str) -> Vec<(String, String)> {
    canaries::CANARIES
        .iter()
        .map(|c| {
            assert_eq!(base.matches(c.find).count(), 1, "canary '{}'", c.name);
            (format!("canary: {}", c.name), base.replacen(c.find, c.replace, 1))
        })
        .collect()
}

fn xorshift(x: &mut u64) -> u64 {
    *x ^= *x << 13;
    *x ^= *x >> 7;
    *x ^= *x << 17;
    *x
}

#[test]
fn tl0_parser_matches_the_rust_parser() {
    let exe = parser();
    let base = std::fs::read_to_string(root().join("examples/tip20_core.tl")).unwrap();
    let mut inputs: Vec<(String, String)> = Vec::new();
    for d in ["examples", "tests"] {
        for e in std::fs::read_dir(root().join(d)).unwrap() {
            let p = e.unwrap().path();
            if p.extension().is_some_and(|x| x == "tl") {
                inputs.push((p.display().to_string(), std::fs::read_to_string(&p).unwrap()));
            }
        }
    }
    let canaries = canaries(&base);
    assert_eq!(canaries.len(), 12, "every canary of tests/canaries.rs");
    inputs.extend(canaries);
    // Every canary of tests/fees.rs on examples/fees.tl.
    let fees = std::fs::read_to_string(root().join("examples/fees.tl")).unwrap();
    for c in fees_canaries::CANARIES {
        assert_eq!(fees.matches(c.find).count(), 1, "fees canary '{}'", c.name);
        inputs.push((format!("fees canary: {}", c.name), fees.replacen(c.find, c.replace, 1)));
    }
    for &(name, find, replace, _) in fees_canaries::PARSE_CANARIES {
        assert_eq!(fees.matches(find).count(), 1, "fees parse canary '{name}'");
        inputs.push((format!("fees parse canary: {name}"), fees.replacen(find, replace, 1)));
    }
    let edge = [
        "",
        "ledger x;",
        "ledger x; state a: u256; invariant i: a <= 0x_FF + 0b101 - 0o17 + 1_000;",
        "ledger x; state a: u256; invariant i: a <= 115792089237316195423570985008687907853269984665640564039457584007913129639935;",
        "ledger x; state a: u256; invariant i: a <= 115792089237316195423570985008687907853269984665640564039457584007913129639936;",
        "ledger x; state a: u256; invariant i: a <= 0x;",
        "ledger x; state a: u256; invariant i: a <= 12ab;",
        "ledger x; state a: u256; invariant i: a != 1;",
        "ledger x; state m: map[address] u256; invariant i: m <= 1;",
        "ledger x; state m: map[address] u256; state s: u256; invariant c: s == sum(m) // tail\n ;",
        "ledger x; state m: map[address] u256; invariant c: sum(s) == m;",
        "ledger x; state s: u256; invariant c: sum(s) == s;",
        "ledger x; op f(f: u256) { }",
        "ledger x; op f(a: address, b: address, c: u256) { require a == b && c > 0 else E; }",
        "ledger x; state s: u256; op f(a: address, b: address) { require a < b else E; }",
        "ledger x; state s: u256; op f(a: address) { s = a; }",
        "ledger x; state s: u256; op f(a: u256) { a = 1; }",
        "ledger x; state s: u256; op f() { let t = 1; let t = 2; }",
        "ledger x; state s: u256; op f() { let t = t; }",
        "ledger x; state s: u256; op f() { s = ((1 + 2) - (3 - (4 + s))); }",
        "ledger x; state s: u256; op f() { if s > 1 { s = 1; } else if s < 1 { s = 2; } else { s = 3; } }",
        "ledger x; state s: u256; op f() { let a=1; let b=1; let c=1; let d=1; let e=1; let f=1; let g=1; let h=1; let i=1; }",
        "ledger x; state s: u256; op f(a: u256, b: u256, c: u256, d: u256, e: u256, f: u256, g: u256) { }",
        "ledger x; state a: u256; state b: u256; state c: u256; state d: u256; state e: u256; state f: u256; state g: u256; state h: u256; state i: u256; state j: u256; state k: u256; state l: u256; state m: u256; state n: u256; state o: u256; state p: u256; state q: u256;",
        "ledger x; state let: u256;",
        "ledger x; state s: u256; state s: u256;",
        "ledger x; state s: u256; op f() { t = 1; }",
        "ledger x; state m: map[address][address] u256; op f(a: address) { m[a][b] = 1; }",
        "ledger x; state s: u256; op f() { s *= 1; }",
        "ledger x; state s: u256; op f() { s = max_u256 - max_u128; }",
        "ledger x;\n\n state @",
        "ledger x; state s: u256 op",
        "state s: u256;",
        // bool, extern, address and bytes32 state, u64/bytes32 keys and params,
        // constants, cell keys and guards.
        "ledger x; state a: u256; state b: u256; state c: u256; state d: u256; state e: u256; state f: u256; state g: u256; state h: u256; state i: u256; state j: u256; state k: u256; state l: u256; state m: u256; state n: u256; state o: u256; state p: u256; state q: u256; state r: u256; state s: u256; state t: u256; state u: u256; state v: u256; state w: u256; state y: u256; state z: u256; state aa: u256; state ab: u256; state ac: u256; state ad: u256; state ae: u256; state af: u256; state ag: u256; state ah: u256;",
        "ledger x; state b: bool; state m: map[address] bool; op f(a: address) { require !b && m[a] else E; b = true; m[a] = false; }",
        "ledger x; state b: bool; op f() { b = 1; }",
        "ledger x; state b: bool; op f() { b += true; }",
        "ledger x; state b: bool; state s: u256; op f() { s = b + 1; }",
        "ledger x; state b: bool; invariant i: b;",
        "ledger x; state m: map[address] bool; invariant i: !m;",
        "ledger x; state s: u256; op f() { require !s else E; }",
        "ledger x; state s: u256; op f(p: u256) { require !p else E; }",
        "ledger x; state m: map[address] bool; state t: u256; invariant c: sum(m) == t;",
        "ledger x; state b: bool; state t: map[address] u256; invariant c: sum(t) == b;",
        "ledger x; extern e: map[address] bool; op f(a: address) { require e[a] else E; }",
        "ledger x; extern e: u256; op f() { e = 1; }",
        "ledger x; extern e: u256; guard g: e > 0 before e;",
        "ledger x; state q: address; state r: address; op f(a: address) { q = a; r = q; }",
        "ledger x; state q: address; op f(a: u256) { q = a; }",
        "ledger x; state q: address; op f() { q += q; }",
        "ledger x; state q: address; state s: u256; op f() { s = q; }",
        "ledger x; state q: map[address] address;",
        "ledger x; state r: bytes32; const R: bytes32 = 0x01; op f(k: bytes32) { r = k; r = R; }",
        "ledger x; state r: bytes32; const R: u64 = 1; op f() { r = R; }",
        "ledger x; state r: map[address] bytes32;",
        "ledger x; state r: map[u64][u64] bytes32;",
        "ledger x; state r: map[u64] bytes32; state m: map[bytes32] u256; op f(k: u64) { m[r[k]] += 1; }",
        "ledger x; state r: map[u64] bytes32; state m: map[bytes32] u256; op f(k: bytes32) { m[r[k]] += 1; }",
        "ledger x; state r: map[u64] bytes32; state m: map[bytes32] u256; op f(k: u64) { m[r[j]] += 1; }",
        "ledger x; state r: map[u64] u256; state m: map[bytes32] u256; op f(k: u64) { m[r[k]] += 1; }",
        "ledger x; state m: map[bytes32] u256; op f(k: u64) { m[z[k]] += 1; }",
        "ledger x; state m: map[u64][address] u256; op f(k: u64, a: address) { m[k][a] = k + 1; }",
        "ledger x; state m: map[u64] u256; op f(a: address) { m[a] = 1; }",
        "ledger x; state m: map[u256] u256;",
        "ledger x; op f(r: bytes32, s: u256) { require r > s else E; }",
        "ledger x; state s: u256; op f(r: bytes32) { s = r; }",
        "ledger x; op f(r: u128) { }",
        "ledger x; const A: u64 = 18446744073709551615; const B: u64 = 18446744073709551616;",
        "ledger x; const A: address = 0xffffffffffffffffffffffffffffffffffffffff; const B: address = 0x10000000000000000000000000000000000000000;",
        "ledger x; const A: u256 = 0xz;",
        "ledger x; const A: u128 = 1;",
        "ledger x; const A: u256 = B;",
        "ledger x; const A: u256 = 1; const A: u256 = 2;",
        "ledger x; const A: bytes32 = 1; state s: u256; op f() { s = A; }",
        "ledger x; const A: u256 = 7; const B: u64 = 9; state s: u256; op f() { s = A + B; }",
        "ledger x; const c0: u64 = 0; const c1: u64 = 1; const c2: u64 = 2; const c3: u64 = 3; const c4: u64 = 4; const c5: u64 = 5; const c6: u64 = 6; const c7: u64 = 7; const c8: u64 = 8; const c9: u64 = 9; const c10: u64 = 10; const c11: u64 = 11; const c12: u64 = 12; const c13: u64 = 13; const c14: u64 = 14; const c15: u64 = 15; const c16: u64 = 16;",
        "ledger x; const c0: u64 = 0; const c1: u64 = 1; const c2: u64 = 2; const c3: u64 = 3; const c4: u64 = 4; const c5: u64 = 5; const c6: u64 = 6; const c7: u64 = 7; const c8: u64 = 8; state m: map[u64] u256; op f() { m[c0] = 1; m[c1] = 1; m[c2] = 1; m[c0] = 2; m[c3] = 1; m[c4] = 1; m[c5] = 1; m[c6] = 1; m[c7] = 1; m[c8] = 1; }",
        "ledger x; const K: bytes32 = 5; state m: map[bytes32][address] u256; op f(a: address) { m[K][a] = 1; }",
        "ledger x; const K: u64 = 5; state m: map[bytes32] u256; op f() { m[K] = 1; }",
        "ledger x; state r: map[bytes32] bytes32; state m: map[bytes32][address] bool; guard g: m[r[role]][sender] before r, m; op f(sender: address, role: bytes32, a: address) { m[role][a] = true; } op h(role: bytes32) { r[role] = role; } op k(a: address) { }",
        "ledger x; state m: map[address] bool; state s: u256; guard g: m[sender] && s > 0 before s; op f(sender: address) { if s > 1 { s = 1; } else { s = 2; } } op h(other: address) { s = 3; }",
        "ledger x; state s: u256; guard g: s > 0 before t;",
        "ledger x; state s: u256; guard g: s > 0;",
        "ledger x; state s: u256; guard g: s > 0 before s, ;",
        "ledger x; state s: u256; guard g: s > 0 before s; guard g: s > 1 before s;",
        "ledger x; state s: u256; guard g: s > 0 before s; op g() { }",
        "ledger x; state s: u256; guard g: s >> 0 before s; op f() { s = 1; }",
        "ledger x; state s: u256; guard g: s > 0 before s; op f() { s = 1; } op h() { s = 2; } op k() { s = 3; }",
        "ledger x; state before: u256; op f() { before = 1; }",
        "ledger x; state guard: u256;",
        "ledger x; state bytes32: u256;",
        "ledger x; op f(const: u256) { }",
        "ledger x; state s: u256; op f() { require s ! 1 else E; }",
        "ledger x; state r: map[address] u256; op f(a: address) { r[a] = !a; }",
    ];
    for (k, e) in edge.iter().enumerate() {
        inputs.push((format!("edge#{k}: {e}"), e.to_string()));
    }
    // Token-level mutants of the base and of tests/cover.tl: delete, double
    // or swap tokens, which drives the parser through its error paths.
    let cover = std::fs::read_to_string(root().join("tests/cover.tl")).unwrap();
    let full = std::fs::read_to_string(root().join("examples/tip20.tl")).unwrap();
    let mut x = 0x2545_f491_4f6c_dd1du64;
    for (label, src) in [("tip20", &base), ("cover", &cover), ("tip20-full", &full)] {
        let toks = tempolang::parse::lex(src).unwrap();
        for k in 0..300 {
            let i = (xorshift(&mut x) % (toks.len() as u64 - 1)) as usize;
            let t = toks[i];
            let mutant = match k % 3 {
                0 => format!("{}{}", &src[..t.start], &src[t.end..]),
                1 => format!("{}{} {}", &src[..t.end], &src[t.start..t.end], &src[t.end..]),
                _ => {
                    let u = toks[(xorshift(&mut x) % (toks.len() as u64 - 1)) as usize];
                    format!("{} {} {}", &src[..t.start], &src[u.start..u.end], &src[t.end..])
                }
            };
            inputs.push((format!("{label} mutant #{k}"), mutant));
        }
    }
    let (mut ok, mut err) = (0, 0);
    let tables = tables_parser();
    for (name, src) in &inputs {
        let want = rust_dump(src);
        let got = run(&exe, src.as_bytes());
        assert_eq!(got, want, "{name}: the tl0 parser and src/parse.rs disagree");
        let want_t = rust_tables(src);
        let got_t = run(&tables, src.as_bytes());
        assert_eq!(got_t, want_t, "{name}: parse.tl's tables and src/parse.rs disagree");
        if want.0 == 0 { ok += 1 } else { err += 1 }
    }
    eprintln!("tl0 parser: {} inputs agree ({ok} parsed, {err} rejected)", inputs.len());
    assert!(ok >= 20 && err >= 50, "{ok} parsed, {err} rejected");
}

fn u256(x: &mut u64) -> U256 {
    let mut l = [0u64; 4];
    for v in &mut l {
        *v = match xorshift(x) % 4 {
            0 => 0,
            1 => u64::MAX,
            _ => xorshift(x),
        };
    }
    U256(l)
}

fn limbs(v: U256) -> String {
    format!("{} {} {} {}", v.0[3], v.0[2], v.0[1], v.0[0])
}

/// The driver prints, per pseudo-random pair (the same xorshift as u256()):
/// a, b, a + b with its carry, a - b with its borrow, cmp(a, b), and
/// a * 10 + 7 with its overflow flag.
const U256_DRIVER: &str = r#"
var x: u64;
fn next() -> u64 {
    x = x ^ (x << 13);
    x = x ^ (x >> 7);
    x = x ^ (x << 17);
    return x;
}
fn rand(d: u64) -> u64 {
    let i = 0;
    while i < 4 fuel 4 {
        let r = next() % 4;
        let v = 0;
        if r == 1 { v = U64_MAX; }
        if r >= 2 { v = next(); }
        limb[d * 4 + i] = v;
        i = i + 1;
    }
    return 0;
}
fn line(a: u64, f: u64) -> u64 {
    u_put(a);
    put(' ');
    put_num(f);
    put('\n');
    return 0;
}
fn main() -> u64 {
    x = 88172645463325252;
    let k = 0;
    while k < 2000 fuel 2000 {
        rand(0);
        rand(1);
        line(0, 0);
        line(1, 0);
        line(2, u_add(2, 0, 1));
        line(3, u_sub(3, 0, 1));
        put_num(u_cmp(0, 1));
        put('\n');
        u_copy(4, 0);
        line(4, u_mul_small_add(4, 10, 7));
        k = k + 1;
    }
    flush();
    return 0;
}
"#;

#[test]
fn tl0_u256_limbs_match_tempolang_num() {
    let r = root().join("src-tl");
    let driver = dir().join("u256_driver.tl");
    std::fs::write(&driver, U256_DRIVER).unwrap();
    let exe = build("u256", &[&r.join("rt.tl"), &r.join("u256.tl"), &driver]);
    let mut want = String::new();
    let mut x = 88172645463325252u64;
    for _ in 0..2000 {
        let (a, b) = (u256(&mut x), u256(&mut x));
        let (s, c) = a.overflowing_add(b);
        let (d, w) = a.overflowing_sub(b);
        let mul = U256::parse(&format!("{a}7"));
        want += &format!("{} 0\n{} 0\n{} {}\n{} {}\n", limbs(a), limbs(b), limbs(s), c as u8, limbs(d), w as u8);
        want += &format!("{}\n", a.cmp(&b) as i8 + 1);
        // a * 10 + 7 wraps mod 2^256 when it overflows.
        let wrapped = a.wrapping_add(a).wrapping_add(a).wrapping_add(a).wrapping_add(a);
        let wrapped = wrapped.wrapping_add(wrapped).wrapping_add(U256::from_u64(7));
        want += &format!("{} {}\n", limbs(wrapped), mul.is_none() as u8);
    }
    let (code, got) = run(&exe, b"");
    assert_eq!(code, 0);
    assert_eq!(got, want);
}

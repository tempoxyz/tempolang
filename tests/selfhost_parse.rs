//! Rung 5 of docs/SELFHOST.md: src-tl/parse.tl, the tl-ledger parser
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
    let mut child = busy(|| Command::new(exe).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn());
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
    build("parse", &[&r.join("rt.tl"), &r.join("u256.tl"), &r.join("lex.tl"), &r.join("parse.tl")])
}

/// What the tl0 parser must print for src.
fn rust_dump(src: &str) -> (i32, String) {
    match tempolang::parse::parse(src) {
        Ok(p) => (0, p.dump()),
        Err(d) => (1, format!("error {} {}\n", d.kind.name(), d.line)),
    }
}

/// Undo the escapes tests/canaries.rs uses in its string literals.
fn unescape(s: &str) -> String {
    s.replace("\\n", "\n").replace("\\\"", "\"").replace("\\\\", "\\")
}

/// The string literal after key in a line of tests/canaries.rs.
fn field(line: &str, key: &str) -> Option<String> {
    let rest = line.trim().strip_prefix(key)?.strip_prefix(": \"")?;
    Some(unescape(rest.strip_suffix("\",")?))
}

/// Every canary program: tip20_core.tl with each find replaced.
fn canaries(base: &str) -> Vec<(String, String)> {
    let text = std::fs::read_to_string(root().join("tests/canaries.rs")).unwrap();
    let (mut name, mut find) = (String::new(), None);
    let mut out = Vec::new();
    for line in text.lines() {
        if let Some(n) = field(line, "name") {
            name = n;
        } else if let Some(f) = field(line, "find") {
            find = Some(f);
        } else if let Some(r) = field(line, "replace") {
            let f = find.take().expect("find before replace");
            assert_eq!(base.matches(f.as_str()).count(), 1, "canary '{name}'");
            out.push((format!("canary: {name}"), base.replacen(f.as_str(), &r, 1)));
        }
    }
    out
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
    assert_eq!(canaries.len(), 11, "every canary of tests/canaries.rs");
    inputs.extend(canaries);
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
    ];
    for (k, e) in edge.iter().enumerate() {
        inputs.push((format!("edge#{k}: {e}"), e.to_string()));
    }
    // Token-level mutants of the base and of tests/cover.tl: delete, double
    // or swap tokens, which drives the parser through its error paths.
    let cover = std::fs::read_to_string(root().join("tests/cover.tl")).unwrap();
    let mut x = 0x2545_f491_4f6c_dd1du64;
    for (label, src) in [("tip20", &base), ("cover", &cover)] {
        let toks = tempolang::parse::lex(src).unwrap();
        for k in 0..150 {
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
    for (name, src) in &inputs {
        let want = rust_dump(src);
        let got = run(&exe, src.as_bytes());
        assert_eq!(got, want, "{name}: the tl0 parser and src/parse.rs disagree");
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

/// Runs `f` again while the executable is still open for writing in a
/// forked child of a parallel test (ETXTBSY), then unwraps.
fn busy<T>(mut f: impl FnMut() -> std::io::Result<T>) -> T {
    for _ in 0..400 {
        match f() {
            Err(e) if e.kind() == std::io::ErrorKind::ExecutableFileBusy => {
                std::thread::sleep(std::time::Duration::from_millis(5))
            }
            r => return r.unwrap(),
        }
    }
    panic!("executable stayed busy")
}

//! The self-hosting path (docs/ARCHITECTURE.md, Bootstrap): stage0 (tlc build0, in Rust)
//! compiles tl0 programs to static x86-64 ELF executables. These tests build
//! and run them: hello world, stdin, recursion, loops, arrays, structs, the
//! traps tl0's checks compile to, and src-tl/lexer.tl (tlc's tl-ledger lexer
//! written in tl0) against the Rust lexer.
#![cfg(all(target_arch = "x86_64", target_os = "linux"))]

use std::io::Write;
use std::os::unix::process::ExitStatusExt;
use std::path::PathBuf;
use std::process::{Command, Stdio};

const SIGILL: i32 = 4;

fn dir() -> PathBuf {
    let d = std::env::temp_dir().join(format!("tl0-tests-{}", std::process::id()));
    std::fs::create_dir_all(&d).unwrap();
    d
}

/// Compile tl0 source with stage0; Err holds tlc's message.
fn try_build(name: &str, src: &str) -> Result<PathBuf, String> {
    let d = dir();
    let (tl, exe) = (d.join(format!("{name}.tl")), d.join(name));
    std::fs::write(&tl, src).unwrap();
    let out = Command::new(env!("CARGO_BIN_EXE_tlc")).arg("build0").arg(&tl).arg("-o").arg(&exe).output().unwrap();
    if out.status.success() { Ok(exe) } else { Err(String::from_utf8_lossy(&out.stderr).into_owned()) }
}

fn build(name: &str, src: &str) -> PathBuf {
    try_build(name, src).unwrap_or_else(|e| panic!("{name}: {e}"))
}

/// Run an executable on stdin: (exit code, or -signal; stdout).
fn run(exe: &PathBuf, stdin: &[u8]) -> (i32, Vec<u8>) {
    run_args(exe, &[], stdin)
}

/// Spawn, retrying while another thread's fork still holds the freshly
/// written executable open for writing (ETXTBSY).
fn spawn(cmd: &mut Command) -> std::process::Child {
    let mut tries = 0;
    loop {
        match cmd.spawn() {
            Err(e) if e.kind() == std::io::ErrorKind::ExecutableFileBusy && tries < 100 => {
                tries += 1;
                std::thread::sleep(std::time::Duration::from_millis(10));
            }
            r => return r.unwrap(),
        }
    }
}

/// Run an executable with arguments on stdin: (exit code, or -signal; stdout).
fn run_args(exe: &PathBuf, args: &[&str], stdin: &[u8]) -> (i32, Vec<u8>) {
    let mut child = spawn(Command::new(exe).args(args).stdin(Stdio::piped()).stdout(Stdio::piped()));
    let mut pipe = child.stdin.take().unwrap();
    let input = stdin.to_vec();
    let feeder = std::thread::spawn(move || {
        let _ = pipe.write_all(&input);
    });
    let out = child.wait_with_output().unwrap();
    feeder.join().unwrap();
    let code = out.status.code().unwrap_or_else(|| -out.status.signal().unwrap());
    (code, out.stdout)
}

const PRINT: &str = r#"
var obuf: [u8; 32];
fn print(v: u64) -> u64 {
    let n = 0;
    let t = v;
    while 1 fuel 21 {
        n = n + 1;
        t = t / 10;
        if t == 0 { break; }
    }
    let i = n;
    while i > 0 fuel 21 {
        i = i - 1;
        obuf[i] = '0' + v % 10;
        v = v / 10;
    }
    obuf[n] = '\n';
    write(1, obuf, 0, n + 1);
    return 0;
}
"#;

#[test]
fn hello_world_via_the_write_syscall() {
    let exe = build(
        "hello",
        "var msg: [u8; 13] = \"hello, world\\n\";\nfn main() -> u64 { write(1, msg, 0, 13); return 0; }\n",
    );
    let bytes = std::fs::read(&exe).unwrap();
    assert_eq!(&bytes[..4], b"\x7fELF");
    assert_eq!(run(&exe, b""), (0, b"hello, world\n".to_vec()));
}

#[test]
fn exit_code_is_mains_result() {
    let exe = build("exit", "fn main() -> u64 { return 42; }");
    assert_eq!(run(&exe, b"").0, 42);
    let exe = build("exit2", "fn main() -> u64 { exit(7); return 1; }");
    assert_eq!(run(&exe, b"").0, 7);
}

#[test]
fn counts_bytes_and_lines_on_stdin() {
    let src = format!(
        "{PRINT}
var buf: [u8; 4096];
fn main() -> u64 {{
    let bytes = 0;
    let lines = 0;
    while 1 fuel 100000000 {{
        let r = read(0, buf, 0, 4096);
        if r == 0 {{ break; }}
        let i = 0;
        while i < r fuel 4097 {{
            if buf[i] == '\\n' {{ lines = lines + 1; }}
            i = i + 1;
        }}
        bytes = bytes + r;
    }}
    print(bytes);
    print(lines);
    return 0;
}}"
    );
    let exe = build("wc", &src);
    let input: Vec<u8> = (0..100_000u32).map(|i| if i % 37 == 0 { b'\n' } else { b'a' + (i % 26) as u8 }).collect();
    let lines = input.iter().filter(|&&c| c == b'\n').count();
    assert_eq!(run(&exe, &input), (0, format!("100000\n{lines}\n").into_bytes()));
    assert_eq!(run(&exe, b""), (0, b"0\n0\n".to_vec()));
}

#[test]
fn recursion_and_loops() {
    let src = format!(
        "{PRINT}
fn fib(n: u64) -> u64 {{
    if n < 2 {{ return n; }}
    return fib(n - 1) + fib(n - 2);
}}
fn gcd(a: u64, b: u64) -> u64 {{
    while b != 0 fuel 1000 {{
        let t = a % b;
        a = b;
        b = t;
    }}
    return a;
}}
fn main() -> u64 {{
    print(fib(25));
    print(gcd(1071, 462));
    let s = 0;
    let i = 1;
    while i <= 1000 fuel 1000 {{ s = s + i * i; i = i + 1; }}
    print(s);
    print((1 << 40) >> 38 | 3 ^ 1 & 7);
    print(!0 + !5 + (2 < 3) + (3 <= 3) + (4 > 5) + (5 >= 6) + (1 == 1) + (1 != 1));
    return 0;
}}"
    );
    let exe = build("rec", &src);
    let want = format!(
        "75025\n21\n{}\n{}\n4\n",
        (1..=1000u64).map(|i| i * i).sum::<u64>(),
        ((1u64 << 40) >> 38) | (3 ^ (1 & 7))
    );
    assert_eq!(run(&exe, b""), (0, want.into_bytes()));
}

#[test]
fn arrays_sieve() {
    let src = format!(
        "{PRINT}
const N = 100000;
var composite: [u8; N];
var primes: [u64; 10000];
fn main() -> u64 {{
    let count = 0;
    let i = 2;
    while i < N fuel N {{
        if composite[i] == 0 {{
            primes[count] = i;
            count = count + 1;
            let j = i * i;
            while j < N fuel N {{ composite[j] = 1; j = j + i; }}
        }}
        i = i + 1;
    }}
    print(count);
    print(primes[count - 1]);
    return 0;
}}"
    );
    let exe = build("sieve", &src);
    assert_eq!(run(&exe, b""), (0, b"9592\n99991\n".to_vec()));
}

#[test]
fn structs_and_arrays_of_structs() {
    let src = format!(
        "{PRINT}
struct Point {{ x: u64, y: u64, tag: u8, }}
struct Seg {{ a: Point, b: Point, }}
var pts: [Point; 100];
var seg: Seg;
var grid: [[u8; 10]; 10];
fn main() -> u64 {{
    let i = 0;
    while i < 100 fuel 100 {{
        pts[i].x = i;
        pts[i].y = i * 3;
        pts[i].tag = i % 256;
        i = i + 1;
    }}
    seg.a.x = 5;
    seg.b.y = 9;
    grid[3][4] = 200;
    let sx = 0;
    let sy = 0;
    let st = 0;
    i = 0;
    while i < 100 fuel 100 {{ sx = sx + pts[i].x; sy = sy + pts[i].y; st = st + pts[i].tag; i = i + 1; }}
    print(sx);
    print(sy);
    print(st);
    print(seg.a.x * 10 + seg.b.y + seg.a.y + grid[3][4] + grid[4][3]);
    return 0;
}}"
    );
    let exe = build("structs", &src);
    assert_eq!(run(&exe, b""), (0, b"4950\n14850\n4950\n259\n".to_vec()));
}

#[test]
fn checks_trap_at_run_time() {
    let cases = [
        ("add_overflow", "fn main() -> u64 { let x = 18446744073709551615; return x + 1; }"),
        ("sub_underflow", "fn main() -> u64 { let x = 1; return x - 2; }"),
        ("mul_overflow", "fn main() -> u64 { let x = 4294967296; return x * x; }"),
        ("div_zero", "fn main() -> u64 { let x = 0; return 5 / x; }"),
        ("bounds", "var a: [u64; 4]; fn main() -> u64 { let i = 4; return a[i]; }"),
        ("byte_range", "var a: [u8; 4]; fn main() -> u64 { a[0] = 256; return 0; }"),
        ("fuel", "fn main() -> u64 { let i = 0; while 1 fuel 1000 { i = i + 1; } return 0; }"),
        ("shift", "fn main() -> u64 { let s = 64; return 1 << s; }"),
        ("depth", "fn f(n: u64) -> u64 { return f(n + 1); } fn main() -> u64 { return f(0); }"),
        ("write_bounds", "var b: [u8; 4]; fn main() -> u64 { write(1, b, 2, 3); return 0; }"),
    ];
    for (name, src) in cases {
        let exe = build(name, src);
        assert_eq!(run(&exe, b"").0, -SIGILL, "{name} should trap");
    }
    // The same programs inside their bounds run.
    let exe = build(
        "in_bounds",
        "var a: [u64; 4]; fn main() -> u64 { let i = 3; a[i] = 9; return a[i] + 18446744073709551606 - 18446744073709551600; }",
    );
    assert_eq!(run(&exe, b"").0, 15);
}

#[test]
fn stage0_rejects_bad_programs() {
    for (src, msg) in [
        ("fn main() -> u64 { return y; }", "unknown variable y"),
        ("fn main() -> u64 { return f(1); }", "unknown function f"),
        ("fn f(a: u64) -> u64 { return a; } fn main() -> u64 { return f(); }", "takes 1 argument"),
        ("fn main() -> u64 { while 1 { } return 0; }", "expected 'fuel'"),
        ("fn g() -> u64 { return 0; }", "no fn main"),
        ("fn main() -> u64 { break; }", "break outside a loop"),
    ] {
        let err = try_build("bad", src).expect_err(src);
        assert!(err.contains(msg), "{src}: {err}");
    }
}

/// The Rust lexer's tokens in the tl0 lexer's output format.
fn rust_tokens(src: &str) -> Option<String> {
    let toks = tempolang::parse::lex(src).ok()?;
    Some(toks.iter().map(|t| format!("{} {} {} {}\n", t.tag as usize, t.start, t.end, t.line)).collect())
}

#[test]
fn tl0_lexer_matches_the_rust_lexer() {
    let root = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    // stage0 concatenates the files of one program (tlc build0 a.tl b.tl ...).
    let lexer: String = ["rt.tl", "lex.tl", "lexer.tl"]
        .iter()
        .map(|f| std::fs::read_to_string(root.join("src-tl").join(f)).unwrap() + "\n")
        .collect();
    let exe = build("lexer", &lexer);
    let mut inputs: Vec<(String, String)> = Vec::new();
    for d in ["examples", "tests"] {
        for e in std::fs::read_dir(root.join(d)).unwrap() {
            let p = e.unwrap().path();
            if p.extension().is_some_and(|x| x == "tl") {
                inputs.push((p.display().to_string(), std::fs::read_to_string(&p).unwrap()));
            }
        }
    }
    // Edge cases, the lexer's own source (which tl-ledger rejects: it has
    // character literals) and a file of random tl-ledger-ish bytes.
    inputs.push(("empty".into(), String::new()));
    inputs.push(("ops".into(), "a+=b-=c==d!=e<=f>=g&&h<i>j+k-l=m;n:o,p(q)[r]{s}// c\n9_0x".into()));
    inputs.push(("trailing".into(), "x <".into()));
    inputs.push(("bad".into(), "ledger x;\n\n state @".into()));
    inputs.push(("lexer.tl".into(), lexer.clone()));
    let alphabet = b"ab_Z09 \n\t+-=<>!&;:,()[]{}/";
    let mut x = 0x9e37_79b9_7f4a_7c15u64;
    for k in 0..20 {
        let s: String = (0..2000)
            .map(|_| {
                x ^= x << 13;
                x ^= x >> 7;
                x ^= x << 17;
                alphabet[(x % alphabet.len() as u64) as usize] as char
            })
            .collect();
        inputs.push((format!("random#{k}"), s));
    }
    let mut compared = 0;
    for (name, src) in &inputs {
        let (code, out) = run(&exe, src.as_bytes());
        match rust_tokens(src) {
            Some(want) => {
                assert_eq!(code, 0, "{name}: the tl0 lexer failed: {}", String::from_utf8_lossy(&out));
                assert_eq!(String::from_utf8(out).unwrap(), want, "{name}: token streams differ");
                compared += 1;
            }
            None => {
                assert_eq!(code, 1, "{name}: the Rust lexer rejects it, the tl0 lexer must too");
                let out = String::from_utf8(out).unwrap();
                assert!(out.lines().last().is_some_and(|l| l.starts_with("error ")), "{name}: {out}");
            }
        }
    }
    assert!(compared >= 5, "only {compared} inputs compared");
}

#[test]
fn wrapping_and_signed_intrinsics() {
    let src = format!(
        "{PRINT}
fn main() -> u64 {{
    let m = 18446744073709551615;
    print(wadd(m, 2));
    print(wsub(1, 3));
    print(wmul(4294967296, 4294967297));
    print(wmul(m, m));
    print(neg(5));
    print(wadd(neg(5), 7));
    print(sar(neg(16), 2));
    print(sar(16, 2));
    print(sar(neg(1), 63));
    print(slt(neg(1), 0));
    print(slt(0, neg(1)));
    print(slt(3, 4));
    print(slt(4, 4));
    print(neg(0));
    return 0;
}}"
    );
    let exe = build("wrapping", &src);
    let m = u64::MAX;
    let want: Vec<u64> = vec![1, m - 1, 4294967296, 1, 5u64.wrapping_neg(), 2, (-4i64) as u64, 4, m, 1, 0, 1, 0, 0];
    let want: String = want.iter().map(|v| format!("{v}\n")).collect();
    assert_eq!(run(&exe, b""), (0, want.into_bytes()));
    let exe = build("sar_shift", "fn main() -> u64 { let s = 64; return sar(1, s); }");
    assert_eq!(run(&exe, b"").0, -SIGILL);
    assert!(try_build("wadd_arity", "fn main() -> u64 { return wadd(1); }").unwrap_err().contains("wadd takes 2"));
}

#[test]
fn arena_and_raw_memory() {
    let src = format!(
        "{PRINT}
fn main() -> u64 {{
    let a = arena_alloc(3);
    let b = arena_alloc(16);
    print(b - a);
    print(a % 8);
    print(load64(b) + load64(b + 8) + load8(a));
    store64(b, 123456789);
    store8(a, 255);
    print(load64(b));
    print(load8(a));
    // a list of 1000 nodes (value, next), summed by walking it
    let head = 0;
    let i = 1;
    while i <= 1000 fuel 1000 {{
        let n = arena_alloc(16);
        store64(n, i);
        store64(n + 8, head);
        head = n;
        i = i + 1;
    }}
    let s = 0;
    while head != 0 fuel 1001 {{
        s = s + load64(head);
        head = load64(head + 8);
    }}
    print(s);
    let big = arena_alloc(500000000);
    store8(big + 499999999, 7);
    print(load8(big + 499999999));
    let m = mmap(8192);
    print(load64(m + 8184));
    store64(m + 8184, 9);
    print(load64(m + 8184));
    return 0;
}}"
    );
    let exe = build("arena", &src);
    assert_eq!(run(&exe, b""), (0, b"8\n0\n0\n123456789\n255\n500500\n7\n0\n9\n".to_vec()));
    let traps = [
        ("arena_exhausted", "fn main() -> u64 { arena_alloc(17179869184); arena_alloc(1); return 0; }"),
        ("arena_huge", "fn main() -> u64 { arena_alloc(18446744073709551615); return 0; }"),
        ("store8_range", "fn main() -> u64 { store8(arena_alloc(8), 256); return 0; }"),
    ];
    for (name, src) in traps {
        assert_eq!(run(&build(name, src), b"").0, -SIGILL, "{name}");
    }
    let exe = build(
        "arena_full",
        "fn main() -> u64 { let a = arena_alloc(17179869184); store8(a + 17179869183, 1); return load8(a + 17179869183); }",
    );
    assert_eq!(run(&exe, b"").0, 1);
}

#[test]
fn command_line_arguments() {
    let src = r#"
var buf: [u8; 64];
var nl: [u8; 1] = "\n";
fn main() -> u64 {
    let n = argc();
    let i = 1;
    while i < n fuel 100 {
        let len = argv(i, buf, 2, 60);
        write(1, buf, 2, len);
        write(1, nl, 0, 1);
        i = i + 1;
    }
    return n;
}
"#;
    let exe = build("args", src);
    assert_eq!(run_args(&exe, &[], b""), (1, Vec::new()));
    assert_eq!(run_args(&exe, &["a", "", "hello world"], b""), (4, b"a\n\nhello world\n".to_vec()));
    let long = "x".repeat(60);
    assert_eq!(run_args(&exe, &[&long], b""), (2, format!("{long}\n").into_bytes()));
    assert_eq!(run_args(&exe, &[&"x".repeat(61)], b"").0, -SIGILL);
    let argv0 = "var b: [u8; 4096]; fn main() -> u64 { return argv(0, b, 0, 4096); }";
    let exe = build("argv0", argv0);
    assert_eq!(run_args(&exe, &[], b"").0 as usize, exe.to_str().unwrap().len() % 256);
    let traps = [
        ("argv_index", "var b: [u8; 8]; fn main() -> u64 { return argv(argc(), b, 0, 8); }"),
        ("argv_bounds", "var b: [u8; 8]; fn main() -> u64 { return argv(0, b, 4, 5); }"),
    ];
    for (name, src) in traps {
        assert_eq!(run_args(&build(name, src), &["arg"], b"").0, -SIGILL, "{name}");
    }
}

#[test]
fn continue_skips_to_the_next_iteration() {
    // Sum of odd numbers below 10, skipping evens with continue: 25.
    let src = "fn main() -> u64 { let i = 0; let s = 0; while i < 10 fuel 10 { i = i + 1; if i % 2 == 0 { continue; } s = s + i; } return s; }";
    assert_eq!(run(&build("continue_odd", src), b"").0, 25);
    // Nested: continue applies to the innermost loop only.
    let nested = "fn main() -> u64 { let n = 0; let i = 0; while i < 3 fuel 3 { i = i + 1; let j = 0; while j < 4 fuel 4 { j = j + 1; if j > 1 { continue; } n = n + 1; } } return n; }";
    assert_eq!(run(&build("continue_nested", nested), b"").0, 3);
    // Each continued iteration still spends fuel: 5 iterations need fuel 5.
    let fuel = "fn main() -> u64 { let i = 0; while i < 5 fuel 4 { i = i + 1; continue; } return i; }";
    assert_eq!(run(&build("continue_fuel", fuel), b"").0, -SIGILL);
    let ok = "fn main() -> u64 { let i = 0; while i < 5 fuel 5 { i = i + 1; continue; } return i; }";
    assert_eq!(run(&build("continue_fuel_ok", ok), b"").0, 5);
    let e = try_build("continue_outside", "fn main() -> u64 { continue; return 0; }").unwrap_err();
    assert!(e.contains("continue outside a loop"), "{e}");
}

#[test]
fn constant_expressions_in_consts_and_array_lengths() {
    let src = r"
const W_SLOTS = 4;
const W_LIMBS = W_SLOTS * 8;
const MIX = ((W_LIMBS << 2) | 3) ^ 1 & 255;
const BIG = (1 << 63) - 1 + (1 << 63);
var buf: [u8; W_LIMBS + 2];
var words: [u64; (W_SLOTS - 1) * 2];
fn main() -> u64 {
    write(1, buf, 0, W_LIMBS + 2);
    words[5] = 7;
    if BIG != 18446744073709551615 { return 1; }
    if 100 % 7 != 2 { return 2; }
    return MIX + words[5] + LATER;
}
const LATER = 1;
var after: [u8; LATER];
";
    let (code, out) = run(&build("cexpr", src), b"");
    assert_eq!(out.len(), 34);
    // MIX = 131 ^ (1 & 255) = 130 (& binds tighter than ^).
    assert_eq!(code, 130 + 7 + 1);
    for (name, src, msg) in [
        ("cexpr_overflow", "const X = 18446744073709551615 + 1; fn main() -> u64 { return 0; }", "overflows"),
        ("cexpr_underflow", "const X = 1 - 2; fn main() -> u64 { return 0; }", "overflows"),
        ("cexpr_div0", "const X = 5 / (2 - 2); fn main() -> u64 { return 0; }", "divides by zero"),
        ("cexpr_mod0", "const X = 5 % 0; fn main() -> u64 { return 0; }", "divides by zero"),
        ("cexpr_shift", "const X = 1 << 64; fn main() -> u64 { return 0; }", "shifts past 63"),
        ("cexpr_later", "const X = Y + 1; const Y = 2; fn main() -> u64 { return 0; }", "Y is not an earlier const"),
        ("cexpr_cmp", "const X = 1 < 2; fn main() -> u64 { return 0; }", "operator <"),
        ("cexpr_call", "const X = f(); fn main() -> u64 { return 0; }", "constant expression"),
        ("cexpr_arr", "var a: [u8; 2 - 3]; fn main() -> u64 { return 0; }", "overflows"),
    ] {
        let e = try_build(name, src).unwrap_err();
        assert!(e.contains(msg), "{name}: {e}");
    }
}

#[test]
fn mprotect_and_call2_run_generated_code() {
    // lea rax, [rdi + rsi]; ret, written to a fresh page, made R+X, called.
    let src = r"
fn main() -> u64 {
    let p = mmap(4096);
    store8(p, 72); store8(p + 1, 141); store8(p + 2, 4); store8(p + 3, 55); store8(p + 4, 195);
    mprotect(p, 4096, 5);
    return call2(p, 2, 3);
}
";
    assert_eq!(run(&build("call2", src), b"").0, 5);
    // The call works at any stack depth (alignment) and keeps stage0's frame intact.
    let deep = r"
fn f(p: u64, n: u64, k: u64) -> u64 {
    let x = n * 10;
    let r = call2(p, x, k);
    return r + n;
}
fn main() -> u64 {
    let p = mmap(4096);
    store8(p, 72); store8(p + 1, 141); store8(p + 2, 4); store8(p + 3, 55); store8(p + 4, 195);
    mprotect(p, 4096, 5);
    return f(p, 1, 2) + f(p, 3, 4) + call2(p, 0, 1);
}
";
    assert_eq!(run(&build("call2_deep", deep), b"").0, 13 + 37 + 1);
    // A write after mprotect to R+X faults; a bad mprotect traps.
    let fault = "fn main() -> u64 { let p = mmap(4096); mprotect(p, 4096, 5); store8(p, 1); return 0; }";
    assert_eq!(run(&build("mprotect_fault", fault), b"").0, -11);
    let bad = "fn main() -> u64 { mprotect(1, 4096, 5); return 0; }";
    assert_eq!(run(&build("mprotect_bad", bad), b"").0, -SIGILL);
    let e = try_build("call2_arity", "fn main() -> u64 { return call2(1, 2); }").unwrap_err();
    assert!(e.contains("call2 takes"), "{e}");
}

#[test]
fn syscall6_opens_files_forks_pipes_and_execs() {
    // open/read/close a file named on the command line; a child writes into a
    // pipe and exits 7; another child execs /bin/sh -c "exit 5"; wait4 reaps both.
    let src = r#"
var buf: [u8; 4096];
var path: [u8; 256];
var sh: [u8; 8] = "/bin/sh";
var dash_c: [u8; 3] = "-c";
var cmd: [u8; 8] = "exit 5";
fn reap(pid: u64) -> u64 {
    let st = arena_alloc(8);
    syscall6(61, pid, st, 0, 0, 0, 0);
    return (load64(st) >> 8) & 255;
}
fn main() -> u64 {
    argv(1, path, 0, 255);
    let fd = syscall6(2, bufaddr(path), 0, 0, 0, 0, 0);
    if slt(fd, 0) == 1 { return 99; }
    let got = read(fd, buf, 0, 4096);
    syscall6(3, fd, 0, 0, 0, 0, 0);
    write(1, buf, 0, got);
    let fds = arena_alloc(8);
    syscall6(293, fds, 0, 0, 0, 0, 0);
    let rfd = load64(fds) & 0xffffffff;
    let wfd = load64(fds) >> 32;
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if pid == 0 { write(wfd, buf, 0, 2); exit(7); }
    syscall6(3, wfd, 0, 0, 0, 0, 0);
    let k = read(rfd, buf, 0, 16);
    write(1, buf, 0, k);
    let c1 = reap(pid);
    let av = arena_alloc(32);
    store64(av, bufaddr(sh));
    store64(av + 8, bufaddr(dash_c));
    store64(av + 16, bufaddr(cmd));
    let pid2 = syscall6(57, 0, 0, 0, 0, 0, 0);
    if pid2 == 0 { syscall6(59, bufaddr(sh), av, av + 24, 0, 0, 0); exit(98); }
    let c2 = reap(pid2);
    if k != 2 { return 1; }
    return c1 * 10 + c2;
}
"#;
    let exe = build("syscall6", src);
    let file = dir().join("syscall6_input.txt");
    std::fs::write(&file, b"hello file\n").unwrap();
    let (code, out) = run_args(&exe, &[file.to_str().unwrap()], b"");
    assert_eq!((code, out.as_slice()), (75, &b"hello file\nhe"[..]));
    let e = try_build("syscall6_arity", "fn main() -> u64 { return syscall6(1, 2); }").unwrap_err();
    assert!(e.contains("syscall6 takes"), "{e}");
}

#[test]
fn build0_reports_duplicate_globals_across_files_with_both_locations() {
    let d = dir();
    let (a, b) = (d.join("dup_a.tl"), d.join("dup_b.tl"));
    std::fs::write(&a, "var lbl: u64;\nfn f() -> u64 { return 1; }\n").unwrap();
    std::fs::write(&b, "fn main() -> u64 { return f(); }\n\nvar lbl: [u8; 4];\n").unwrap();
    let out = Command::new(env!("CARGO_BIN_EXE_tlc"))
        .arg("build0")
        .arg(&a)
        .arg(&b)
        .arg("-o")
        .arg(d.join("dup"))
        .output()
        .unwrap();
    assert!(!out.status.success());
    let e = String::from_utf8_lossy(&out.stderr);
    let want = format!("{}:3: duplicate global var lbl, first defined as var lbl at {}:1", b.display(), a.display());
    assert!(e.contains(&want), "{e}");
    // A const may not reuse a var's name either; fns and structs have their own namespaces.
    let e = try_build("dup_const", "var n: u64;\nconst n = 1;\nfn main() -> u64 { return 0; }").unwrap_err();
    assert!(e.contains("duplicate global const n, first defined as var n at"), "{e}");
    let e = try_build("dup_fn", "fn main() -> u64 { return 0; }\nfn main() -> u64 { return 1; }").unwrap_err();
    assert!(e.contains("duplicate global fn main"), "{e}");
}

//! The self-hosting path (docs/SELFHOST.md): stage0 (tlc build0, in Rust)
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
    let mut child = busy(|| Command::new(exe).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn());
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

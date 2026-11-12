//! src-tl/num.tl, the tl0 port of tempolang::num, against src/num.rs: the
//! driver src-tl/drivers/num.tl answers U256 parse/add/sub/cmp/Display and
//! I512 checked add/sub/neg/mul, cmp, div_floor_u64, to_i128, abs_u256, sign
//! tests and Display for random vectors biased towards limb edges (0, 1,
//! 2^63, 2^64 - 1, sign fill), and every answer must equal the Rust one.
#![cfg(all(target_arch = "x86_64", target_os = "linux"))]

use std::fmt::Write as _;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use tempolang::num::{I512, U256};

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

fn dir() -> PathBuf {
    let d = std::env::temp_dir().join(format!("tl0-num-tests-{}", std::process::id()));
    std::fs::create_dir_all(&d).unwrap();
    d
}

fn build() -> PathBuf {
    let r = root().join("src-tl");
    let exe = dir().join("num");
    let files = [r.join("rt.tl"), r.join("u256.tl"), r.join("num.tl"), r.join("drivers/num.tl")];
    let out = Command::new(env!("CARGO_BIN_EXE_tlc")).arg("build0").args(&files).arg("-o").arg(&exe).output().unwrap();
    assert!(out.status.success(), "build0: {}", String::from_utf8_lossy(&out.stderr));
    exe
}

/// Retry a spawn of a freshly written executable while a parallel test's
/// fork still holds it open for writing (ETXTBSY).
fn busy<T>(mut f: impl FnMut() -> std::io::Result<T>) -> T {
    for _ in 0..100 {
        match f() {
            Err(e) if e.kind() == std::io::ErrorKind::ExecutableFileBusy => {
                std::thread::sleep(std::time::Duration::from_millis(20));
            }
            r => return r.unwrap(),
        }
    }
    f().unwrap()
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

struct Rng(u64);

impl Rng {
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0
    }

    fn below(&mut self, n: u64) -> u64 {
        self.next() % n
    }

    fn limb(&mut self) -> u64 {
        match self.below(9) {
            0 => 0,
            1 => u64::MAX,
            2 => 1,
            3 => self.below(1000),
            4 => 1 << self.below(64),
            5 => 1 << 63,
            6 => u32::MAX as u64 + self.below(3),
            _ => self.next(),
        }
    }

    fn u256(&mut self) -> U256 {
        let n = self.below(5) as usize;
        let mut v = [0u64; 4];
        for l in v.iter_mut().take(n) {
            *l = self.limb();
        }
        U256(v)
    }

    /// n significant limbs, then the sign fill.
    fn i512(&mut self) -> I512 {
        if self.below(20) == 0 {
            return [I512::MIN, I512::from_i64(-1), I512::ZERO, I512::from_u256(U256::MAX)][self.below(4) as usize];
        }
        let n = self.below(9) as usize;
        let fill = if self.below(2) == 0 { 0 } else { u64::MAX };
        let mut v = [fill; 8];
        for l in v.iter_mut().take(n) {
            *l = self.limb();
        }
        I512(v)
    }

    fn divisor(&mut self) -> u64 {
        match self.below(8) {
            0 => 1,
            1 => 2 + self.below(9),
            2 => u32::MAX as u64 - 1 + self.below(3),
            3 => u64::MAX - self.below(2),
            4 => 1 + self.below(u32::MAX as u64),
            _ => self.next().max(1),
        }
    }
}

fn ulimbs(v: U256) -> String {
    format!("{} {} {} {}", v.0[0], v.0[1], v.0[2], v.0[3])
}

fn ilimbs(v: I512) -> String {
    v.0.iter().map(|l| l.to_string()).collect::<Vec<_>>().join(" ")
}

fn checked(v: Option<I512>) -> String {
    v.map_or("none".into(), ilimbs)
}

fn bits(v: U256) -> String {
    let mut s = String::new();
    for i in (0..256).rev() {
        s.push(if v.0[i / 64] >> (i % 64) & 1 == 1 { '1' } else { '0' });
    }
    let t = s.trim_start_matches('0');
    if t.is_empty() { "0".into() } else { t.into() }
}

/// v written in radix 2, 8, 10 or 16 with its prefix.
fn literal(r: &mut Rng, v: U256) -> String {
    let b = bits(v);
    let pad = |s: &str, g: usize| format!("{}{s}", "0".repeat((g - s.len() % g) % g));
    let group = |s: &str, g: usize| -> String {
        pad(s, g)
            .as_bytes()
            .chunks(g)
            .map(|c| char::from_digit(u32::from_str_radix(std::str::from_utf8(c).unwrap(), 2).unwrap(), 16).unwrap())
            .collect()
    };
    match r.below(5) {
        0 => format!("0b{b}"),
        1 => format!("0o{}", group(&b, 3)),
        2 => format!("0x{}", group(&b, 4)),
        3 => format!("0X{}", group(&b, 4).to_uppercase()),
        _ => v.to_string(),
    }
}

fn underscores(r: &mut Rng, s: &str) -> String {
    let mut out = String::new();
    for c in s.chars() {
        while r.below(6) == 0 {
            out.push('_');
        }
        out.push(c);
    }
    if r.below(4) == 0 {
        out.push('_');
    }
    out
}

fn literals(r: &mut Rng, n: usize) -> Vec<String> {
    let mut v: Vec<String> = [
        "0",
        "_",
        "0x",
        "0x_",
        "0_x1f",
        "_0x1f",
        "00x1",
        "0O7",
        "0B1",
        "0o8",
        "0b2",
        "0xg",
        "12ab",
        "115792089237316195423570985008687907853269984665640564039457584007913129639935",
        "115792089237316195423570985008687907853269984665640564039457584007913129639936",
        "999999999999999999999999999999999999999999999999999999999999999999999999999999",
        "0xffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff",
        "0x1_0000000000000000000000000000000000000000000000000000000000000000",
        "0x0000000000000000000000000000000000000000000000000000000000000000000000001",
    ]
    .iter()
    .map(|s| s.to_string())
    .collect();
    let alphabet = b"0123456789abcdefABCDEFxXobOgz_";
    while v.len() < n {
        let s = match r.below(4) {
            0 => {
                let len = 1 + r.below(12) as usize;
                (0..len).map(|_| alphabet[r.below(alphabet.len() as u64) as usize] as char).collect()
            }
            1 => {
                let x = U256::MAX.wrapping_sub(U256::from_u64(r.below(3)));
                let l = literal(r, x);
                underscores(r, &l)
            }
            _ => {
                let x = r.u256();
                let l = literal(r, x);
                underscores(r, &l)
            }
        };
        v.push(s);
    }
    v
}

fn want_parse(text: &str) -> String {
    match U256::parse(text) {
        Some(v) => format!("{} {v}\n", ulimbs(v)),
        None => "none\n".into(),
    }
}

fn want_u256(a: U256, b: U256) -> String {
    let (s, c) = a.overflowing_add(b);
    let (d, w) = a.overflowing_sub(b);
    format!("{} {} {} {} {} {a}\n", ulimbs(s), c as u8, ulimbs(d), w as u8, a.cmp(&b) as i8 + 1)
}

fn want_i512(a: I512, b: I512, k: u64) -> String {
    let t = a.to_i128().map_or("none".into(), |v| format!("{} {}", v as u64, ((v as u128) >> 64) as u64));
    let abs = a.abs_u256().map_or("none".into(), ulimbs);
    format!(
        "{} {} {} {} {} {} {t} {abs} {} {} {} {a}\n",
        checked(a.checked_add(b)),
        checked(a.checked_sub(b)),
        checked(a.checked_neg()),
        checked(a.checked_mul(b)),
        a.cmp(&b) as i8 + 1,
        ilimbs(a.div_floor_u64(k)),
        a.is_neg() as u8,
        a.is_zero() as u8,
        a.is_pos() as u8,
    )
}

/// Run queries in batches that fit the driver's 1 MiB stdin buffer; returns
/// how many matched (all of them, or the assertion fails).
fn check(exe: &Path, queries: &[(String, String)]) -> usize {
    for chunk in queries.chunks(1500) {
        let (mut input, mut want) = (String::new(), String::new());
        for (q, w) in chunk {
            input += q;
            want += w;
        }
        let (code, got) = run(exe, input.as_bytes());
        assert_eq!(code, 0, "driver exit code");
        for ((q, w), g) in chunk.iter().zip(got.split_inclusive('\n')) {
            assert_eq!(g, w, "query: {q}");
        }
        assert_eq!(got.lines().count(), chunk.len());
    }
    queries.len()
}

#[test]
fn tl0_num_matches_tempolang_num() {
    let exe = build();
    let mut r = Rng(0x9e37_79b9_7f4a_7c15);
    let mut q = Vec::new();
    for s in literals(&mut r, 6000) {
        q.push((format!("p {s}\n"), want_parse(&s)));
    }
    let (np, mut nu) = (q.len(), 0);
    for _ in 0..10000 {
        let (a, b) = (r.u256(), r.u256());
        let b = if r.below(8) == 0 { a } else { b };
        let mut line = String::from("u");
        for l in a.0.iter().chain(b.0.iter()) {
            write!(line, " {l}").unwrap();
        }
        q.push((line + "\n", want_u256(a, b)));
        nu += 1;
    }
    let mut ni = 0;
    for _ in 0..12000 {
        let (a, b, k) = (r.i512(), r.i512(), r.divisor());
        let b = if r.below(8) == 0 { a } else { b };
        let mut line = String::from("i");
        for l in a.0.iter().chain(b.0.iter()) {
            write!(line, " {l}").unwrap();
        }
        writeln!(line, " {k}").unwrap();
        q.push((line, want_i512(a, b, k)));
        ni += 1;
    }
    let n = check(&exe, &q);
    // Not vacuous: some of each answer kind.
    let some_none = q.iter().filter(|(_, w)| w.contains("none")).count();
    assert!(some_none > 100 && some_none < n);
    println!("selfhost num differential vectors matched: {n} (parse {np}, u256 {nu}, i512 {ni})");
}

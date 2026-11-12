//! src-tl/prover.tl, the tl0 port of tempolang::prover, against
//! src/prover.rs: the driver src-tl/drivers/prover.tl answers infeasible()
//! and prove_nonneg() for random systems (small dense ones, ones with
//! 2^64..2^256 constants and coefficients that take the tightening and
//! overflow paths, the checker's chained-bound shapes, and Fourier-Motzkin
//! blow-ups that hit MAX_ROWS), and every answer must equal the Rust one.
#![cfg(all(target_arch = "x86_64", target_os = "linux"))]

use std::fmt::Write as _;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use tempolang::num::{I512, U256};
use tempolang::prover::{Lin, MAX_VARS, infeasible, prove_nonneg};

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

fn dir() -> PathBuf {
    let d = std::env::temp_dir().join(format!("tl0-prover-tests-{}", std::process::id()));
    std::fs::create_dir_all(&d).unwrap();
    d
}

fn build() -> PathBuf {
    let r = root().join("src-tl");
    let exe = dir().join("prover");
    let files =
        [r.join("rt.tl"), r.join("u256.tl"), r.join("num.tl"), r.join("prover.tl"), r.join("drivers/prover.tl")];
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

    fn small(&mut self, m: i64) -> i64 {
        self.below(2 * m as u64 + 1) as i64 - m
    }

    /// Mostly small, sometimes 2^64..2^256 or near MIN, either sign.
    fn value(&mut self, m: i64, big: bool) -> I512 {
        if !big || self.below(6) != 0 {
            return I512::from_i64(self.small(m));
        }
        let v = match self.below(6) {
            0 => I512::from_u256(U256::MAX),
            1 => I512::from_u256(U256::MAX_U128),
            2 => I512::from_u256(U256([0, 1 << self.below(64), 0, 0])),
            3 => I512::from_u256(U256([self.next(), self.next(), self.next(), self.next() >> self.below(64)])),
            4 => I512::from_i64(3).checked_mul(I512::from_u256(U256([0, 0, 1, 0]))).unwrap(),
            _ => I512::MIN.checked_add(I512::from_i64(self.below(3) as i64)).unwrap(),
        };
        if self.below(2) == 0 { v.checked_neg().unwrap_or(v) } else { v }
    }

    fn vars(&mut self, n: usize) -> Vec<usize> {
        let mut v: Vec<usize> = Vec::new();
        while v.len() < n {
            let x = self.below(MAX_VARS as u64) as usize;
            if !v.contains(&x) {
                v.push(x);
            }
        }
        v
    }

    fn lin(&mut self, vars: &[usize], m: i64, density: u64, big: bool) -> Lin {
        let mut l = Lin::constant(self.value(10, big));
        for &x in vars {
            if self.below(10) < density {
                l.a[x] = self.value(m, big);
            }
        }
        l
    }
}

/// k limbs, sign-extended from limb k - 1.
fn value(out: &mut String, v: &I512) {
    let fill = if v.is_neg() { u64::MAX } else { 0 };
    let mut k = 8;
    while k > 1 && v.0[k - 1] == fill && v.0[k - 2] >> 63 == fill >> 63 {
        k -= 1;
    }
    if k == 1 && v.0[0] == 0 {
        k = 0;
    }
    write!(out, " {k}").unwrap();
    for l in &v.0[..k] {
        write!(out, " {l}").unwrap();
    }
}

fn row(out: &mut String, l: &Lin) {
    let nz: Vec<usize> = (0..MAX_VARS).filter(|i| !l.a[*i].is_zero()).collect();
    write!(out, " {}", nz.len()).unwrap();
    value(out, &l.c);
    for i in nz {
        write!(out, " {i}").unwrap();
        value(out, &l.a[i]);
    }
}

enum Query {
    Infeasible(Vec<Lin>),
    Prove(Vec<Lin>, Box<Lin>),
}

impl Query {
    fn text(&self) -> String {
        let mut s = String::new();
        match self {
            Query::Infeasible(rows) => {
                write!(s, "i {}", rows.len()).unwrap();
                rows.iter().for_each(|r| row(&mut s, r));
            }
            Query::Prove(facts, goal) => {
                write!(s, "g {}", facts.len()).unwrap();
                facts.iter().for_each(|r| row(&mut s, r));
                row(&mut s, goal);
            }
        }
        s + "\n"
    }

    fn want(&self) -> bool {
        match self {
            Query::Infeasible(rows) => infeasible(rows),
            Query::Prove(facts, goal) => prove_nonneg(facts, goal),
        }
    }
}

fn x(i: usize) -> Lin {
    Lin::variable(i)
}

fn k(v: U256) -> Lin {
    Lin::constant(I512::from_u256(v))
}

/// The unit tests' systems from src/prover.rs.
fn fixed() -> Vec<Query> {
    let facts = vec![
        x(1).sub(&x(0)).unwrap(),
        x(3).sub(&x(1)).unwrap().sub(&x(2)).unwrap(),
        x(4).sub(&x(3)).unwrap(),
        k(U256::MAX_U128).sub(&x(4)).unwrap(),
        x(0),
        x(2),
    ];
    let goal = k(U256::MAX).sub(&x(2).add(&x(0)).unwrap()).unwrap();
    let two = I512::from_i64(2);
    vec![
        Query::Prove(facts.clone(), Box::new(goal)),
        Query::Prove(facts[1..].to_vec(), Box::new(goal)),
        Query::Infeasible(vec![x(1).sub(&x(0)).unwrap().add_const(-1).unwrap(), x(0).sub(&x(1)).unwrap()]),
        Query::Infeasible(vec![
            x(0).scale(two).unwrap().add_const(-1).unwrap(),
            x(0).scale(I512::from_i64(-2)).unwrap().add_const(1).unwrap(),
        ]),
        Query::Prove(vec![x(0), x(1)], Box::new(x(0).sub(&x(1)).unwrap())),
        Query::Infeasible(vec![]),
        Query::Prove(vec![], Box::new(Lin::constant(I512::ZERO))),
        Query::Prove(vec![], Box::new(Lin::constant(I512::MIN))),
    ]
}

/// A chain x0 <= x1 <= ... <= xn <= cap with random slack, and a goal on
/// its ends: the checker's overflow-proof shape.
fn chain(r: &mut Rng) -> Query {
    let vars = {
        let nv = 2 + r.below(6) as usize;
        r.vars(nv)
    };
    let mut facts = Vec::new();
    for w in vars.windows(2) {
        facts.push(x(w[1]).sub(&x(w[0])).unwrap().add_const(r.small(2)).unwrap());
    }
    facts.push(x(vars[0]));
    let cap = k(U256::MAX_U128);
    facts.push(cap.sub(&x(*vars.last().unwrap())).unwrap());
    if r.below(3) == 0 {
        let i = r.below(facts.len() as u64) as usize;
        facts.remove(i);
    }
    let goal = k(U256::MAX).sub(&x(vars[0]).add(&x(*vars.last().unwrap())).unwrap()).unwrap();
    let goal = goal.add_const(r.small(3)).unwrap();
    Query::Prove(facts, Box::new(goal))
}

fn random(r: &mut Rng) -> Query {
    let vars = {
        let nv = 1 + r.below(5) as usize;
        r.vars(nv)
    };
    let big = r.below(4) == 0;
    let m = [1, 3, 9][r.below(3) as usize];
    let n = r.below(9) as usize;
    let rows: Vec<Lin> = (0..n).map(|_| r.lin(&vars, m, 6, big)).collect();
    if r.below(2) == 0 {
        Query::Infeasible(rows)
    } else {
        let goal = r.lin(&vars, m, 6, big);
        Query::Prove(rows, Box::new(goal))
    }
}

/// Dense systems over many variables: elimination grows past MAX_ROWS
/// unless a contradiction comes first.
/// With lo >= 0 the origin satisfies every row, so only the cut-off ends
/// it; with lo < 0 a contradiction may come before or after the cut-off.
fn blowup(r: &mut Rng, lo: i64) -> Query {
    let vars = {
        let nv = 6 + r.below(4) as usize;
        r.vars(nv)
    };
    let n = 14 + r.below(14) as usize;
    let rows: Vec<Lin> = (0..n)
        .map(|_| {
            let mut l = r.lin(&vars, 4, 9, false);
            l.c = I512::from_i64(lo + r.below(60) as i64);
            l
        })
        .collect();
    Query::Infeasible(rows)
}

#[test]
fn tl0_prover_matches_tempolang_prover() {
    let exe = build();
    let mut r = Rng(0x2545_f491_4f6c_dd1d);
    let mut qs = fixed();
    for _ in 0..400 {
        qs.push(chain(&mut r));
    }
    for _ in 0..6000 {
        qs.push(random(&mut r));
    }
    for i in 0..24 {
        qs.push(blowup(&mut r, if i % 2 == 0 { 50 } else { -12 }));
    }
    let want: Vec<bool> = qs.iter().map(Query::want).collect();
    let mut matched = 0;
    for (chunk, wants) in qs.chunks(500).zip(want.chunks(500)) {
        let input: String = chunk.iter().map(Query::text).collect();
        let (code, got) = run(&exe, input.as_bytes());
        assert_eq!(code, 0, "driver exit code");
        let got: Vec<&str> = got.lines().collect();
        assert_eq!(got.len(), chunk.len());
        for ((q, w), g) in chunk.iter().zip(wants).zip(got) {
            assert_eq!(g, if *w { "1" } else { "0" }, "query: {}", q.text());
            matched += 1;
        }
    }
    let proved = want.iter().filter(|w| **w).count();
    // Not vacuous: both answers occur often.
    assert!(proved > qs.len() / 10 && proved < qs.len() * 9 / 10, "proved {proved} of {}", qs.len());
    println!("selfhost prover differential vectors matched: {matched} ({proved} proved)");
}

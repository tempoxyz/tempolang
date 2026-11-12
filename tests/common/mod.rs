//! Shared by the differential tests: a seeded PRNG and a harness that runs
//! the interpreter and the native x86-64 code side by side.
#![allow(dead_code)]

pub mod progs;

use tempolang::ast::{Program, StateKind};
use tempolang::exec::{Native, PoolCells};
use tempolang::interp::{self, Interp, Key, Outcome};
use tempolang::num::U256;

/// SplitMix64: tiny, fast, and the seed alone replays a run.
pub struct Rng(pub u64);

impl Rng {
    pub fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9e37_79b9_7f4a_7c15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
        z ^ (z >> 31)
    }

    /// Uniform in 0..n.
    pub fn below(&mut self, n: usize) -> usize {
        ((self.next() as u128 * n as u128) >> 64) as usize
    }

    /// True with probability num/den.
    pub fn chance(&mut self, num: usize, den: usize) -> bool {
        self.below(den) < num
    }

    pub fn pick<'a>(&mut self, xs: &[&'a str]) -> &'a str {
        xs[self.below(xs.len())]
    }

    pub fn boolean(&mut self) -> bool {
        self.next() >> 63 == 1
    }

    pub fn u256(&mut self) -> U256 {
        U256([self.next(), self.next(), self.next(), self.next()])
    }

    pub fn u128(&mut self) -> U256 {
        U256([self.next(), self.next(), 0, 0])
    }
}

/// FNV-1a, for outcome traces.
pub struct Trace(pub u64);

impl Trace {
    pub fn new(seed: u64) -> Trace {
        let mut t = Trace(0xcbf2_9ce4_8422_2325);
        t.update(&seed.to_le_bytes());
        t
    }

    pub fn update(&mut self, bytes: &[u8]) {
        for b in bytes {
            self.0 ^= *b as u64;
            self.0 = self.0.wrapping_mul(0x0000_0100_0000_01b3);
        }
    }
}

pub fn env_u64(name: &str) -> Option<u64> {
    let v = std::env::var(name).ok()?;
    let v = v.trim();
    let parsed = match v.strip_prefix("0x").or_else(|| v.strip_prefix("0X")) {
        Some(h) => u64::from_str_radix(&h.replace('_', ""), 16),
        None => v.replace('_', "").parse(),
    };
    Some(parsed.unwrap_or_else(|_| panic!("{name}={v}: not a number")))
}

/// The interpreter and the native code on the same operations.
pub struct Pair<'p> {
    pub prog: &'p Program,
    pub interp: Interp<'p>,
    pub native: Native,
    pub store: PoolCells,
}

impl<'p> Pair<'p> {
    pub fn new(prog: &'p Program, pool: &[U256]) -> Pair<'p> {
        let res = tempolang::check::check(prog);
        assert!(res.ok(), "the native code needs a checked program: {:?}", res.diags);
        Pair {
            prog,
            interp: Interp::new(prog),
            native: Native::new(prog).expect("compile and map"),
            store: PoolCells::new(prog, pool),
        }
    }

    /// Run one operation on both sides; then outcomes, every cell and every
    /// invariant must agree.
    pub fn step(&mut self, op: usize, args: &[U256]) -> Result<Outcome<'p>, String> {
        let name = &self.prog.ops[op].name;
        let want = self.interp.call(op, args);
        let got = self.native.run(op, args, &mut self.store);
        let got_name = self.native.error_name(got);
        match want {
            Outcome::Fault(why) => {
                return Err(format!("interpreter fault '{why}' in op {name} (the checker should have rejected this)"));
            }
            Outcome::Ok if got != 0 => {
                return Err(format!("op {name} {args:?}: interpreter ok, native code returned {got} ({got_name:?})"));
            }
            Outcome::Revert(e) if got_name != Some(e) => {
                return Err(format!(
                    "op {name} {args:?}: interpreter reverted {e}, native code returned {got} ({got_name:?})"
                ));
            }
            _ => {}
        }
        let n = self.store.pool.len();
        for (v, st) in self.prog.states.iter().enumerate() {
            let (na, nb) = match st.kind {
                StateKind::Scalar => (1, 1),
                StateKind::Map1 => (n, 1),
                StateKind::Map2 => (n, n),
            };
            for a in 0..na {
                for b in 0..nb {
                    let k0 = if st.kind == StateKind::Scalar { U256::ZERO } else { self.store.pool[a] };
                    let k1 = if st.kind == StateKind::Map2 { self.store.pool[b] } else { U256::ZERO };
                    let x = self.interp.state.get(&Key { state: v as u8, k0, k1 });
                    let y = self.store.get(v as u8, a, b);
                    if x != y {
                        return Err(format!(
                            "after op {name} {args:?}: {}[{k0}][{k1}] is {x} in the interpreter, {y} in native code",
                            st.name
                        ));
                    }
                }
            }
        }
        if let Some(inv) = interp::check_invariants(self.prog, &self.interp.state) {
            return Err(format!("after op {name}: invariant {inv} fails in the interpreter"));
        }
        if let Some(inv) = interp::check_invariants(self.prog, &self.store) {
            return Err(format!("after op {name}: invariant {inv} fails in native code"));
        }
        Ok(want)
    }
}

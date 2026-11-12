//! Property tests for the prover against brute force.
//!
//! The prover may answer "not proved" whenever it likes, but it must never
//! claim something false: infeasible(rows) must be false whenever an integer
//! point satisfies every row, and prove_nonneg(facts, goal) must be false
//! whenever an integer point satisfies the facts with goal < 0.
//!
//! Every random system here is boxed (each variable gets -B <= x <= B rows),
//! so its integer solutions are finite and brute force enumerates them all.
//! The same systems are also checked after scaling rows by huge constants and
//! shifting variables by ~2^255, which exercises the I512 paths the checker
//! hits with u256 bounds. Answers that are true but not proved are counted as
//! incompleteness, not failures.

use tempolang::num::{I512, U256};
use tempolang::prover::{Lin, infeasible, prove_nonneg};

struct Rng(u64);

impl Rng {
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9e37_79b9_7f4a_7c15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
        z ^ (z >> 31)
    }
    fn range(&mut self, lo: i64, hi: i64) -> i64 {
        lo + (self.next() % ((hi - lo + 1) as u64)) as i64
    }
}

/// A small row: c + sum(a_i x_i) >= 0.
#[derive(Clone, Debug)]
struct Row {
    c: i64,
    a: Vec<i64>,
}

impl Row {
    fn holds(&self, x: &[i64]) -> bool {
        self.value(x) >= 0
    }
    fn value(&self, x: &[i64]) -> i64 {
        self.c + self.a.iter().zip(x).map(|(a, v)| a * v).sum::<i64>()
    }
    /// The row over shifted variables y_i = x_i + shift_i (so x_i = y_i -
    /// shift_i), scaled by k > 0. It has a solution iff the original does.
    fn lin(&self, k: I512, shift: &[I512]) -> Lin {
        let mut l = Lin::constant(I512::from_i64(self.c));
        for (i, a) in self.a.iter().enumerate() {
            let a = I512::from_i64(*a);
            l.a[i] = a;
            l.c = l.c.checked_sub(a.checked_mul(shift[i]).unwrap()).unwrap();
        }
        l.scale(k).unwrap()
    }
}

fn random_row(r: &mut Rng, n: usize, cmax: i64) -> Row {
    let mut a: Vec<i64> = (0..n).map(|_| if r.next().is_multiple_of(3) { 0 } else { r.range(-3, 3) }).collect();
    if a.iter().all(|v| *v == 0) {
        a[r.range(0, n as i64 - 1) as usize] = r.range(1, 3) * if r.next().is_multiple_of(2) { 1 } else { -1 };
    }
    Row { c: r.range(-cmax, cmax), a }
}

fn box_rows(n: usize, b: i64) -> Vec<Row> {
    let mut out = Vec::new();
    for i in 0..n {
        let mut lo = vec![0; n];
        lo[i] = 1;
        out.push(Row { c: b, a: lo.clone() });
        let mut hi = vec![0; n];
        hi[i] = -1;
        out.push(Row { c: b, a: hi });
    }
    out
}

/// Every point of [-b, b]^n.
fn points(n: usize, b: i64) -> Vec<Vec<i64>> {
    let mut out = vec![vec![]];
    for _ in 0..n {
        let mut next = Vec::new();
        for p in &out {
            for v in -b..=b {
                let mut q = p.clone();
                q.push(v);
                next.push(q);
            }
        }
        out = next;
    }
    out
}

fn big(r: &mut Rng) -> I512 {
    // Up to ~2^255, with an occasional exact power or max_u256 edge.
    match r.next() % 4 {
        0 => I512::from_u256(U256::MAX),
        1 => I512::from_u256(U256([0, 0, 0, 1 << 63])),
        2 => I512::from_u256(U256([r.next(), r.next(), r.next(), r.next() >> 1])),
        _ => I512::from_i64(r.range(-1000, 1000)),
    }
}

const B: i64 = 3;

struct Tally {
    systems: usize,
    feasible: usize,
    proved_infeasible: usize,
    true_infeasible: usize,
}

fn check_system(rows: &[Row], n: usize, pts: &[Vec<i64>], r: &mut Rng, t: &mut Tally) {
    let witness = pts.iter().find(|p| rows.iter().all(|row| row.holds(p)));
    let zero = vec![I512::ZERO; tempolang::prover::MAX_VARS];
    let plain: Vec<Lin> = rows.iter().map(|row| row.lin(I512::from_i64(1), &zero)).collect();
    let claim = infeasible(&plain);
    t.systems += 1;
    if let Some(w) = witness {
        t.feasible += 1;
        assert!(!claim, "WRONG: infeasible() on a system with solution {w:?}: {rows:?}");
    } else {
        t.true_infeasible += 1;
        if claim {
            t.proved_infeasible += 1;
        }
    }
    // Equivalent systems with huge scales and shifts: same soundness duty.
    for _ in 0..2 {
        let mut shift = vec![I512::ZERO; tempolang::prover::MAX_VARS];
        for s in shift.iter_mut().take(n) {
            *s = big(r);
        }
        let k = match r.next() % 3 {
            0 => I512::from_i64(1),
            1 => I512::from_i64(r.range(2, 7)),
            _ => I512::from_u256(U256([r.next(), r.next(), 0, 0])),
        };
        let lins: Vec<Lin> = rows.iter().map(|row| row.lin(k, &shift)).collect();
        if witness.is_some() {
            assert!(!infeasible(&lins), "WRONG: infeasible() after scale/shift on a feasible system: {rows:?}");
        }
    }
}

#[test]
fn infeasible_never_claims_a_feasible_system_is_infeasible() {
    let seeds = std::env::var("TL_PROVER_SEEDS").ok().and_then(|v| v.parse().ok()).unwrap_or(20000u64);
    let mut t = Tally { systems: 0, feasible: 0, proved_infeasible: 0, true_infeasible: 0 };
    let mut r = Rng(0x5eed_9a0f);
    let pts_by_n: Vec<Vec<Vec<i64>>> = (0..=4).map(|n| points(n, B)).collect();
    for _ in 0..seeds {
        let n = r.range(1, 4) as usize;
        let m = r.range(1, 6) as usize;
        let mut rows = box_rows(n, B);
        for _ in 0..m {
            rows.push(random_row(&mut r, n, 8));
        }
        check_system(&rows, n, &pts_by_n[n], &mut r, &mut t);
    }
    eprintln!(
        "prover: {} systems, {} feasible (never claimed infeasible), {} infeasible of which {} proved ({:.1}% complete)",
        t.systems,
        t.feasible,
        t.true_infeasible,
        t.proved_infeasible,
        100.0 * t.proved_infeasible as f64 / t.true_infeasible.max(1) as f64
    );
}

#[test]
fn prove_nonneg_never_proves_a_false_goal() {
    let seeds = std::env::var("TL_PROVER_SEEDS").ok().and_then(|v| v.parse().ok()).unwrap_or(20000u64);
    let mut r = Rng(0x5eed_9a10);
    let pts_by_n: Vec<Vec<Vec<i64>>> = (0..=4).map(|n| points(n, B)).collect();
    let zero = vec![I512::ZERO; tempolang::prover::MAX_VARS];
    let (mut proved, mut valid, mut total) = (0, 0, 0);
    for _ in 0..seeds {
        let n = r.range(1, 4) as usize;
        let mut facts = box_rows(n, B);
        for _ in 0..r.range(0, 4) {
            facts.push(random_row(&mut r, n, 6));
        }
        let goal = random_row(&mut r, n, 6);
        let counter = pts_by_n[n].iter().find(|p| facts.iter().all(|f| f.holds(p)) && !goal.holds(p));
        let fl: Vec<Lin> = facts.iter().map(|f| f.lin(I512::from_i64(1), &zero)).collect();
        let claim = prove_nonneg(&fl, &goal.lin(I512::from_i64(1), &zero));
        total += 1;
        match counter {
            Some(p) => assert!(!claim, "WRONG: proved {goal:?} >= 0 from {facts:?}, but {p:?} is a counterexample"),
            None => {
                valid += 1;
                if claim {
                    proved += 1;
                }
            }
        }
    }
    eprintln!("prover: {total} goals, {valid} valid, {proved} proved; no false goal proved");
}

/// u256-shaped obligations like the checker's, with exact answers known by
/// construction: x <= MAX and y <= MAX - x imply x + y <= MAX, but nothing
/// weaker does.
#[test]
fn u256_edges_are_neither_overclaimed_nor_off_by_one() {
    let max = Lin::constant(I512::from_u256(U256::MAX));
    let x = Lin::variable(0);
    let y = Lin::variable(1);
    let one = I512::from_i64(1);
    let facts = vec![x, y, max.sub(&x).unwrap(), max.sub(&x).unwrap().sub(&y).unwrap()];
    let goal = max.sub(&x.add(&y).unwrap()).unwrap();
    assert!(prove_nonneg(&facts, &goal));
    // Off by one: x + y <= MAX - 1 does not follow.
    assert!(!prove_nonneg(&facts, &goal.add_const(-1).unwrap()));
    // y <= MAX - x + 1 is not enough for x + y <= MAX.
    let weak = vec![x, y, max.sub(&x).unwrap(), max.sub(&x).unwrap().sub(&y).unwrap().add_const(1).unwrap()];
    assert!(!prove_nonneg(&weak, &goal));
    // 2x <= 2*MAX + 1 gives x <= MAX by tightening, never x <= MAX - 1.
    let two = I512::from_i64(2);
    let t = vec![max.scale(two).unwrap().add_const(1).unwrap().sub(&x.scale(two).unwrap()).unwrap()];
    assert!(prove_nonneg(&t, &max.sub(&x).unwrap()));
    assert!(!prove_nonneg(&t, &max.sub(&x).unwrap().add_const(-1).unwrap()));
    // Negative constants floor down, not toward zero: 2x >= -3 means x >= -1.
    let n = vec![x.scale(two).unwrap().add_const(3).unwrap()];
    assert!(prove_nonneg(&n, &x.add_const(1).unwrap()));
    assert!(!prove_nonneg(&n, &x));
    let _ = one;
}

/// Coefficients that overflow I512 mid-elimination must answer "not proved".
#[test]
fn overflow_during_elimination_never_proves() {
    let huge = I512([0, 0, 0, 0, 0, 0, 0, 1 << 61]);
    let x = Lin::variable(0);
    let y = Lin::variable(1);
    // Feasible: x = y = 0 satisfies both rows, and combining them overflows.
    let rows = vec![
        x.scale(huge).unwrap().sub(&y.scale(huge).unwrap()).unwrap(),
        y.scale(huge).unwrap().sub(&x.scale(huge).unwrap()).unwrap().add_const(5).unwrap(),
        x,
        y,
    ];
    assert!(!infeasible(&rows));
}

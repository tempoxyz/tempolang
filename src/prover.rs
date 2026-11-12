//! A small, sound linear-arithmetic prover for the checker.
//!
//! Facts are linear forms read as "form >= 0" over integer variables. To prove
//! goal >= 0, add its integer negation (-goal - 1 >= 0) and show the system has
//! no rational solution by Fourier-Motzkin elimination. No rational solution
//! means no integer solution, so a "proved" answer is sound. Each row is
//! tightened for integers (divide by the gcd of its coefficients, floor the
//! constant), which stays sound. Any arithmetic overflow, or more rows than
//! MAX_ROWS, answers "not proved": the checker then rejects, never accepts.

use std::collections::HashSet;

use crate::num::I512;

pub const MAX_VARS: usize = 24;
pub const MAX_ROWS: usize = 4096;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Overflow;

/// c + sum(a[i] * x_i).
#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug)]
pub struct Lin {
    pub c: I512,
    pub a: [I512; MAX_VARS],
}

impl Default for Lin {
    fn default() -> Self {
        Lin { c: I512::ZERO, a: [I512::ZERO; MAX_VARS] }
    }
}

impl Lin {
    pub fn constant(v: I512) -> Lin {
        Lin { c: v, ..Lin::default() }
    }

    pub fn variable(i: usize) -> Lin {
        let mut l = Lin::default();
        l.a[i] = I512::from_i64(1);
        l
    }

    pub fn add(&self, y: &Lin) -> Result<Lin, Overflow> {
        let mut r = Lin { c: self.c.checked_add(y.c).ok_or(Overflow)?, ..Lin::default() };
        for i in 0..MAX_VARS {
            r.a[i] = self.a[i].checked_add(y.a[i]).ok_or(Overflow)?;
        }
        Ok(r)
    }

    pub fn sub(&self, y: &Lin) -> Result<Lin, Overflow> {
        let mut r = Lin { c: self.c.checked_sub(y.c).ok_or(Overflow)?, ..Lin::default() };
        for i in 0..MAX_VARS {
            r.a[i] = self.a[i].checked_sub(y.a[i]).ok_or(Overflow)?;
        }
        Ok(r)
    }

    pub fn scale(&self, k: I512) -> Result<Lin, Overflow> {
        let mut r = Lin { c: self.c.checked_mul(k).ok_or(Overflow)?, ..Lin::default() };
        for i in 0..MAX_VARS {
            r.a[i] = self.a[i].checked_mul(k).ok_or(Overflow)?;
        }
        Ok(r)
    }

    pub fn add_const(&self, k: i64) -> Result<Lin, Overflow> {
        let mut r = *self;
        r.c = self.c.checked_add(I512::from_i64(k)).ok_or(Overflow)?;
        Ok(r)
    }

    pub fn is_constant(&self) -> bool {
        self.a.iter().all(|v| v.is_zero())
    }
}

fn gcd(mut a: u128, mut b: u128) -> u128 {
    while b != 0 {
        let t = a % b;
        a = b;
        b = t;
    }
    a
}

/// Divide by the gcd of the coefficients and floor the constant. Sound over
/// the integers: sum(a_i x_i) + c >= 0 with g | a_i implies
/// sum(a_i/g x_i) + floor(c/g) >= 0. Skipped (still sound) when a coefficient
/// or the gcd is too large for the fast path.
fn tighten(row: &mut Lin) {
    let mut g: u128 = 0;
    let mut small = [0i128; MAX_VARS];
    for (i, v) in row.a.iter().enumerate() {
        let Some(x) = v.to_i128() else { return };
        small[i] = x;
        if x != 0 {
            g = if g == 0 { x.unsigned_abs() } else { gcd(g, x.unsigned_abs()) };
        }
    }
    if g <= 1 || g > u64::MAX as u128 {
        return;
    }
    for (a, x) in row.a.iter_mut().zip(small) {
        *a = I512::from_i128(x / g as i128);
    }
    row.c = row.c.div_floor_u64(g as u64);
}

/// True only if the rows (each "row >= 0") have no integer solution.
pub fn infeasible(rows_in: &[Lin]) -> bool {
    infeasible_inner(rows_in).unwrap_or(false)
}

fn infeasible_inner(rows_in: &[Lin]) -> Result<bool, Overflow> {
    let mut rows: Vec<Lin> = Vec::new();
    for r in rows_in {
        let mut t = *r;
        tighten(&mut t);
        if t.is_constant() {
            if t.c.is_neg() {
                return Ok(true);
            }
            continue;
        }
        rows.push(t);
    }
    // Each round removes one variable, so this loop is bounded by MAX_VARS.
    for _ in 0..MAX_VARS {
        if rows.is_empty() {
            return Ok(false);
        }
        // Pick the variable whose elimination makes the fewest new rows.
        let mut best: Option<usize> = None;
        let mut best_cost = usize::MAX;
        for v in 0..MAX_VARS {
            let pos = rows.iter().filter(|r| r.a[v].is_pos()).count();
            let neg = rows.iter().filter(|r| r.a[v].is_neg()).count();
            if pos + neg == 0 {
                continue;
            }
            if pos * neg < best_cost {
                best_cost = pos * neg;
                best = Some(v);
            }
        }
        let Some(v) = best else { return Ok(false) };
        let mut next: Vec<Lin> = rows.iter().filter(|r| r.a[v].is_zero()).copied().collect();
        let mut seen: HashSet<Lin> = HashSet::new();
        // Rows where v appears with one sign only are dropped by
        // elimination: they can always be satisfied by moving v.
        for p in rows.iter().filter(|r| r.a[v].is_pos()) {
            for n in rows.iter().filter(|r| r.a[v].is_neg()) {
                let k = n.a[v].checked_neg().ok_or(Overflow)?;
                let mut r = p.scale(k)?.add(&n.scale(p.a[v])?)?;
                debug_assert!(r.a[v].is_zero());
                tighten(&mut r);
                if r.is_constant() {
                    if r.c.is_neg() {
                        return Ok(true);
                    }
                    continue;
                }
                if !seen.insert(r) {
                    continue; // Dropping a duplicate row is sound.
                }
                if next.len() >= MAX_ROWS {
                    return Ok(false);
                }
                next.push(r);
            }
        }
        rows = next;
    }
    Ok(false)
}

/// True only if the facts imply goal >= 0 over the integers.
pub fn prove_nonneg(facts: &[Lin], goal: &Lin) -> bool {
    let Ok(neg) = goal.scale(I512::from_i64(-1)).and_then(|g| g.add_const(-1)) else {
        return false;
    };
    let mut rows = facts.to_vec();
    rows.push(neg);
    infeasible(&rows)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::num::U256;

    fn x(i: usize) -> Lin {
        Lin::variable(i)
    }

    fn k(v: U256) -> Lin {
        Lin::constant(I512::from_u256(v))
    }

    #[test]
    fn chained_bounds_prove_no_overflow() {
        // Variables: 0 amount, 1 bal_from, 2 bal_to, 3 total, 4 cap.
        let facts = vec![
            x(1).sub(&x(0)).unwrap(),
            x(3).sub(&x(1)).unwrap().sub(&x(2)).unwrap(),
            x(4).sub(&x(3)).unwrap(),
            k(U256::MAX_U128).sub(&x(4)).unwrap(),
            x(0),
            x(2),
        ];
        let goal = k(U256::MAX).sub(&x(2).add(&x(0)).unwrap()).unwrap();
        assert!(prove_nonneg(&facts, &goal));
        assert!(!prove_nonneg(&facts[1..], &goal));
    }

    #[test]
    fn strict_inequalities_use_integer_tightening() {
        // x0 < x1 and x1 < x0 + 1 is infeasible over the integers only.
        let f = [x(1).sub(&x(0)).unwrap().add_const(-1).unwrap(), x(0).sub(&x(1)).unwrap()];
        assert!(infeasible(&f));
        // 2*x0 == 1 has no integer solution.
        let two = I512::from_i64(2);
        let g = [
            x(0).scale(two).unwrap().add_const(-1).unwrap(),
            x(0).scale(I512::from_i64(-2)).unwrap().add_const(1).unwrap(),
        ];
        assert!(infeasible(&g));
    }

    #[test]
    fn does_not_prove_false_goals() {
        let facts = [x(0), x(1)];
        assert!(!prove_nonneg(&facts, &x(0).sub(&x(1)).unwrap()));
    }
}

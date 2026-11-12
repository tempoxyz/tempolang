//! Fixed-width integers for tl: U256 for values, I512 for the prover's
//! linear forms and for invariants read as mathematical integers.

// Limb loops index several arrays at once; indices read clearest.
#![allow(clippy::needless_range_loop)]

use std::cmp::Ordering;
use std::fmt;

/// An unsigned 256-bit integer, little-endian 64-bit limbs.
#[derive(Clone, Copy, PartialEq, Eq, Hash, Default, Debug)]
#[repr(transparent)]
pub struct U256(pub [u64; 4]);

impl U256 {
    pub const ZERO: U256 = U256([0; 4]);
    pub const ONE: U256 = U256([1, 0, 0, 0]);
    pub const MAX: U256 = U256([u64::MAX; 4]);
    pub const MAX_U128: U256 = U256([u64::MAX, u64::MAX, 0, 0]);
    /// The largest address, 2^160 - 1.
    pub const MAX_ADDRESS: U256 = U256([u64::MAX, u64::MAX, u32::MAX as u64, 0]);

    pub const fn from_u64(v: u64) -> Self {
        U256([v, 0, 0, 0])
    }

    pub const fn from_u128(v: u128) -> Self {
        U256([v as u64, (v >> 64) as u64, 0, 0])
    }

    pub fn is_zero(&self) -> bool {
        self.0 == [0; 4]
    }

    pub fn overflowing_add(self, o: Self) -> (Self, bool) {
        let mut r = [0u64; 4];
        let mut carry = false;
        for i in 0..4 {
            let (s1, c1) = self.0[i].overflowing_add(o.0[i]);
            let (s2, c2) = s1.overflowing_add(carry as u64);
            r[i] = s2;
            carry = c1 || c2;
        }
        (U256(r), carry)
    }

    pub fn overflowing_sub(self, o: Self) -> (Self, bool) {
        let mut r = [0u64; 4];
        let mut borrow = false;
        for i in 0..4 {
            let (d1, b1) = self.0[i].overflowing_sub(o.0[i]);
            let (d2, b2) = d1.overflowing_sub(borrow as u64);
            r[i] = d2;
            borrow = b1 || b2;
        }
        (U256(r), borrow)
    }

    pub fn checked_add(self, o: Self) -> Option<Self> {
        match self.overflowing_add(o) {
            (r, false) => Some(r),
            _ => None,
        }
    }

    pub fn checked_sub(self, o: Self) -> Option<Self> {
        match self.overflowing_sub(o) {
            (r, false) => Some(r),
            _ => None,
        }
    }

    pub fn wrapping_add(self, o: Self) -> Self {
        self.overflowing_add(o).0
    }

    pub fn wrapping_sub(self, o: Self) -> Self {
        self.overflowing_sub(o).0
    }

    fn mul_small_add(self, m: u64, a: u64) -> Option<Self> {
        let mut carry = a as u128;
        let mut r = [0u64; 4];
        for i in 0..4 {
            let v = (self.0[i] as u128) * (m as u128) + carry;
            r[i] = v as u64;
            carry = v >> 64;
        }
        if carry != 0 { None } else { Some(U256(r)) }
    }

    fn divmod_small(self, d: u64) -> (Self, u64) {
        let mut r = [0u64; 4];
        let mut rem: u128 = 0;
        for i in (0..4).rev() {
            let cur = (rem << 64) | self.0[i] as u128;
            r[i] = (cur / d as u128) as u64;
            rem = cur % d as u128;
        }
        (U256(r), rem as u64)
    }

    /// Parse a literal: decimal, or 0x / 0o / 0b, with optional underscores.
    pub fn parse(text: &str) -> Option<Self> {
        let s: String = text.chars().filter(|c| *c != '_').collect();
        let (radix, digits) = if let Some(h) = s.strip_prefix("0x").or_else(|| s.strip_prefix("0X")) {
            (16, h)
        } else if let Some(o) = s.strip_prefix("0o") {
            (8, o)
        } else if let Some(b) = s.strip_prefix("0b") {
            (2, b)
        } else {
            (10, s.as_str())
        };
        if digits.is_empty() {
            return None;
        }
        let mut v = U256::ZERO;
        for c in digits.chars() {
            let d = c.to_digit(radix)? as u64;
            v = v.mul_small_add(radix as u64, d)?;
        }
        Some(v)
    }
}

impl Ord for U256 {
    fn cmp(&self, o: &Self) -> Ordering {
        for i in (0..4).rev() {
            match self.0[i].cmp(&o.0[i]) {
                Ordering::Equal => {}
                x => return x,
            }
        }
        Ordering::Equal
    }
}

impl PartialOrd for U256 {
    fn partial_cmp(&self, o: &Self) -> Option<Ordering> {
        Some(self.cmp(o))
    }
}

impl fmt::Display for U256 {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        if self.is_zero() {
            return f.write_str("0");
        }
        let mut parts = Vec::new();
        let mut v = *self;
        while !v.is_zero() {
            let (q, r) = v.divmod_small(10_000_000_000_000_000_000);
            parts.push(r);
            v = q;
        }
        write!(f, "{}", parts[parts.len() - 1])?;
        for p in parts.iter().rev().skip(1) {
            write!(f, "{p:019}")?;
        }
        Ok(())
    }
}

/// A signed 512-bit integer in two's complement, little-endian limbs.
/// Every operation the prover uses is checked: overflow is an error, which
/// the prover answers with "not proved".
#[derive(Clone, Copy, PartialEq, Eq, Hash, Default, Debug)]
pub struct I512(pub [u64; 8]);

const MIN_LIMBS: [u64; 8] = [0, 0, 0, 0, 0, 0, 0, 1 << 63];

impl I512 {
    pub const ZERO: I512 = I512([0; 8]);
    pub const MIN: I512 = I512(MIN_LIMBS);

    pub fn from_i64(v: i64) -> Self {
        let fill = if v < 0 { u64::MAX } else { 0 };
        let mut r = [fill; 8];
        r[0] = v as u64;
        I512(r)
    }

    pub fn from_u256(v: U256) -> Self {
        let mut r = [0u64; 8];
        r[..4].copy_from_slice(&v.0);
        I512(r)
    }

    pub fn is_neg(&self) -> bool {
        self.0[7] >> 63 == 1
    }

    pub fn is_zero(&self) -> bool {
        self.0 == [0; 8]
    }

    pub fn is_pos(&self) -> bool {
        !self.is_neg() && !self.is_zero()
    }

    fn wadd(self, o: Self) -> Self {
        let mut r = [0u64; 8];
        let mut carry = false;
        for i in 0..8 {
            let (s1, c1) = self.0[i].overflowing_add(o.0[i]);
            let (s2, c2) = s1.overflowing_add(carry as u64);
            r[i] = s2;
            carry = c1 || c2;
        }
        I512(r)
    }

    fn wsub(self, o: Self) -> Self {
        let mut r = [0u64; 8];
        let mut borrow = false;
        for i in 0..8 {
            let (d1, b1) = self.0[i].overflowing_sub(o.0[i]);
            let (d2, b2) = d1.overflowing_sub(borrow as u64);
            r[i] = d2;
            borrow = b1 || b2;
        }
        I512(r)
    }

    fn wneg(self) -> Self {
        I512::ZERO.wsub(self)
    }

    pub fn checked_add(self, o: Self) -> Option<Self> {
        let r = self.wadd(o);
        if self.is_neg() == o.is_neg() && r.is_neg() != self.is_neg() { None } else { Some(r) }
    }

    pub fn checked_sub(self, o: Self) -> Option<Self> {
        let r = self.wsub(o);
        if self.is_neg() != o.is_neg() && r.is_neg() != self.is_neg() { None } else { Some(r) }
    }

    pub fn checked_neg(self) -> Option<Self> {
        if self == I512::MIN { None } else { Some(self.wneg()) }
    }

    /// The absolute value as an unsigned 512-bit number (2^511 for MIN).
    fn magnitude(self) -> [u64; 8] {
        if self.is_neg() { self.wneg().0 } else { self.0 }
    }

    pub fn checked_mul(self, o: Self) -> Option<Self> {
        let neg = self.is_neg() != o.is_neg();
        let a = self.magnitude();
        let b = o.magnitude();
        let mut r = [0u64; 16];
        for i in 0..8 {
            if a[i] == 0 {
                continue;
            }
            let mut carry: u128 = 0;
            for j in 0..8 {
                let cur = r[i + j] as u128 + (a[i] as u128) * (b[j] as u128) + carry;
                r[i + j] = cur as u64;
                carry = cur >> 64;
            }
            let mut k = i + 8;
            while carry != 0 && k < 16 {
                let cur = r[k] as u128 + carry;
                r[k] = cur as u64;
                carry = cur >> 64;
                k += 1;
            }
        }
        if r[8..].iter().any(|x| *x != 0) {
            return None;
        }
        let mut m = [0u64; 8];
        m.copy_from_slice(&r[..8]);
        let m = I512(m);
        if neg {
            if m.is_neg() { if m == I512::MIN { Some(I512::MIN) } else { None } } else { Some(m.wneg()) }
        } else if m.is_neg() {
            None
        } else {
            Some(m)
        }
    }

    /// The value as an i128, when it fits.
    pub fn to_i128(self) -> Option<i128> {
        let lo = (self.0[0] as u128 | ((self.0[1] as u128) << 64)) as i128;
        let fill = if lo < 0 { u64::MAX } else { 0 };
        if self.0[2..].iter().all(|x| *x == fill) { Some(lo) } else { None }
    }

    pub fn from_i128(v: i128) -> Self {
        let fill = if v < 0 { u64::MAX } else { 0 };
        let mut r = [fill; 8];
        r[0] = v as u64;
        r[1] = ((v as u128) >> 64) as u64;
        I512(r)
    }

    fn divmod_mag(m: [u64; 8], d: u64) -> ([u64; 8], u64) {
        let mut q = [0u64; 8];
        let mut rem: u128 = 0;
        for i in (0..8).rev() {
            let cur = (rem << 64) | m[i] as u128;
            q[i] = (cur / d as u128) as u64;
            rem = cur % d as u128;
        }
        (q, rem as u64)
    }

    /// floor(self / d) for d > 0.
    pub fn div_floor_u64(self, d: u64) -> Self {
        let (q, rem) = I512::divmod_mag(self.magnitude(), d);
        let q = I512(q);
        if self.is_neg() {
            let q = if rem != 0 { q.wadd(I512::from_i64(1)) } else { q };
            q.wneg()
        } else {
            q
        }
    }

    pub fn abs_u256(self) -> Option<U256> {
        let m = self.magnitude();
        if m[4..].iter().any(|x| *x != 0) {
            return None;
        }
        Some(U256([m[0], m[1], m[2], m[3]]))
    }
}

impl Ord for I512 {
    fn cmp(&self, o: &Self) -> Ordering {
        match (self.is_neg(), o.is_neg()) {
            (true, false) => return Ordering::Less,
            (false, true) => return Ordering::Greater,
            _ => {}
        }
        for i in (0..8).rev() {
            match self.0[i].cmp(&o.0[i]) {
                Ordering::Equal => {}
                x => return x,
            }
        }
        Ordering::Equal
    }
}

impl PartialOrd for I512 {
    fn partial_cmp(&self, o: &Self) -> Option<Ordering> {
        Some(self.cmp(o))
    }
}

impl fmt::Display for I512 {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let mut m = self.magnitude();
        if self.is_neg() {
            f.write_str("-")?;
        }
        if m == [0; 8] {
            return f.write_str("0");
        }
        let mut parts = Vec::new();
        while m != [0; 8] {
            let (q, r) = I512::divmod_mag(m, 10_000_000_000_000_000_000);
            parts.push(r);
            m = q;
        }
        write!(f, "{}", parts[parts.len() - 1])?;
        for p in parts.iter().rev().skip(1) {
            write!(f, "{p:019}")?;
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn u256_parse_and_print() {
        assert_eq!(U256::parse("0").unwrap(), U256::ZERO);
        assert_eq!(U256::parse("1_000").unwrap(), U256::from_u64(1000));
        assert_eq!(U256::parse("0xff").unwrap(), U256::from_u64(255));
        let max = "115792089237316195423570985008687907853269984665640564039457584007913129639935";
        assert_eq!(U256::parse(max).unwrap(), U256::MAX);
        assert_eq!(U256::MAX.to_string(), max);
        assert!(
            U256::parse("115792089237316195423570985008687907853269984665640564039457584007913129639936").is_none()
        );
        assert_eq!(U256::MAX_U128.to_string(), u128::MAX.to_string());
    }

    #[test]
    fn u256_arith() {
        assert!(U256::MAX.checked_add(U256::ONE).is_none());
        assert!(U256::ZERO.checked_sub(U256::ONE).is_none());
        assert_eq!(U256::MAX.wrapping_add(U256::ONE), U256::ZERO);
        assert!(U256::from_u128(u128::MAX) < U256::from_u128(u128::MAX).wrapping_add(U256::ONE));
    }

    #[test]
    fn i512_arith() {
        let a = I512::from_u256(U256::MAX);
        let b = a.checked_mul(I512::from_i64(-3)).unwrap();
        assert!(b.is_neg());
        assert_eq!(
            b.checked_neg().unwrap().to_string(),
            "347376267711948586270712955026063723559809953996921692118372752023739388919805"
        );
        assert!(I512::MIN.checked_neg().is_none());
        // (2^256 - 1)^2 > 2^511 - 1: overflows i512.
        assert!(a.checked_mul(a).is_none());
        let h = I512::from_u256(U256::MAX_U128);
        assert_eq!(
            h.checked_mul(h).unwrap(),
            I512::from_u256(
                U256::parse("115792089237316195423570985008687907852589419931798687112530834793049593217025").unwrap()
            )
        );
        assert!(h.checked_mul(h).unwrap().checked_mul(a).is_none());
        assert_eq!(I512::from_i64(-7).div_floor_u64(2), I512::from_i64(-4));
        assert_eq!(I512::from_i64(7).div_floor_u64(2), I512::from_i64(3));
        assert_eq!(I512::from_i64(-7).to_i128(), Some(-7));
        assert!(I512::from_i64(-1) < I512::ZERO);
        assert_eq!(I512::from_i64(-12).to_string(), "-12");
    }
}

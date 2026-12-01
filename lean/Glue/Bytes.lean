/-
  Byte-level facts the allowance spend's proof needs: the number of n
  big-endian bytes in memory (beN), the little-endian load and store
  (Mem.read64, Mem.write64) and bswap64. Every proof goes through BitVec
  appends and extracts (bswap64 of a load is its bytes, highest first), so
  none asks omega to reason about a word's bytes by division.
-/
import Gen0.Word

namespace Glue
open Tl0 Gen0

/-- The number of the n big-endian bytes at p. -/
def beN (m : Mem) (p : Nat) : Nat → Nat
  | 0 => 0
  | n + 1 => beN m p n * 256 + (m (p + n)).toNat

theorem toNat_append' {a b : Nat} (x : BitVec a) (y : BitVec b) : (x ++ y).toNat = x.toNat * 2 ^ b + y.toNat := by
  rw [BitVec.toNat_append, ← Nat.shiftLeft_add_eq_or_of_lt y.isLt, Nat.shiftLeft_eq]

/-- n + k bytes are the first n, shifted, and the k after them. -/
theorem beN_add (m : Mem) (p a : Nat) : ∀ b, beN m p (a + b) = beN m p a * 256 ^ b + beN m (p + a) b
  | 0 => by simp [beN]
  | b + 1 => by
    rw [← Nat.add_assoc, beN, beN_add m p a b, beN, Nat.pow_succ, Nat.add_assoc p a b, Nat.add_mul, Nat.mul_assoc,
      Nat.add_assoc]

theorem beN_lt (m : Mem) (p : Nat) : ∀ n, beN m p n < 256 ^ n
  | 0 => by simp [beN]
  | n + 1 => by
    have h := beN_lt m p n
    have hb := (m (p + n)).isLt
    simp only [beN, Nat.pow_succ]
    simp only [Nat.reducePow] at hb
    omega

theorem ex_lo {w : Nat} (x : BitVec w) (y : BitVec 8) : (x ++ y).extractLsb' 0 8 = y :=
  BitVec.extractLsb'_append_eq_right

theorem ex_hi {w : Nat} (x : BitVec w) (y : BitVec 8) (s : Nat) : (x ++ y).extractLsb' (s + 8) 8 = x.extractLsb' s 8 := by
  rw [BitVec.extractLsb'_append_eq_of_le (by omega), Nat.add_sub_cancel]

/-- bswap64 of the little-endian load at a: the eight bytes at a, the first highest. -/
theorem bswap64_read64 (m : Mem) (a : Nat) : bswap64 (m.read64 a) =
    m a ++ m (a + 1) ++ m (a + 2) ++ m (a + 3) ++ m (a + 4) ++ m (a + 5) ++ m (a + 6) ++ m (a + 7) := by
  simp only [bswap64, Mem.read64, ex_lo, ex_hi, BitVec.extractLsb'_eq_self]

/-- The eight big-endian bytes at a are bswap64 of the load there. -/
theorem be8_eq (m : Mem) (a : Nat) : beN m a 8 = (bswap64 (m.read64 a)).toNat := by
  rw [bswap64_read64]
  simp only [toNat_append', beN, Nat.add_zero, Nat.reducePow, Nat.zero_mul, Nat.zero_add]

theorem bswap64_bswap64 (x : Word) : bswap64 (bswap64 x) = x := by
  conv => rhs; rw [← concat_extract x]
  simp only [bswap64, ex_lo, ex_hi, BitVec.extractLsb'_eq_self]

/-- The 32 big-endian bytes at p as four bswapped loads, the first highest. -/
theorem be32_eq (m : Mem) (p : Nat) : beN m p 32 =
    (bswap64 (m.read64 p)).toNat * 2 ^ 192 + (bswap64 (m.read64 (p + 8))).toNat * 2 ^ 128 +
      (bswap64 (m.read64 (p + 16))).toNat * 2 ^ 64 + (bswap64 (m.read64 (p + 24))).toNat := by
  have h1 := beN_add m p 8 24
  have h2 := beN_add m (p + 8) 8 16
  have h3 := beN_add m (p + 8 + 8) 8 8
  simp only [Nat.reduceAdd, Nat.add_assoc] at h1 h2 h3
  rw [h1, h2, h3, be8_eq, be8_eq, be8_eq, be8_eq]
  simp only [Nat.reducePow, Nat.add_assoc]

/-- n bytes are all 255 exactly when their number is 256 ^ n - 1. -/
theorem beN_max (m : Mem) (p : Nat) : ∀ n, beN m p n = 256 ^ n - 1 ↔ ∀ i, i < n → (m (p + i)).toNat = 255
  | 0 => by simp [beN]
  | n + 1 => by
    have ih := beN_max m p n
    have h := beN_lt m p n
    have hb := (m (p + n)).isLt
    have hp : 0 < 256 ^ n := Nat.pos_of_ne_zero (by simp)
    simp only [beN, Nat.pow_succ]
    simp only [Nat.reducePow] at hb
    constructor
    · intro e
      have e1 : beN m p n = 256 ^ n - 1 := by omega
      have e2 : (m (p + n)).toNat = 255 := by omega
      intro i hi
      rcases Nat.lt_succ_iff_lt_or_eq.1 hi with hi | rfl
      · exact ih.1 e1 i hi
      · exact e2
    · intro hall
      have e1 := ih.2 fun i hi => hall i (by omega)
      have e2 := hall n (by omega)
      omega

end Glue

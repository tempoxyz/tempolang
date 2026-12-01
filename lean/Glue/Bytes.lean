/-
  Byte-level facts the allowance spend's proof needs: a 32-byte big-endian
  value in memory (beN), the little-endian load and store (Mem.read64,
  Mem.write64) and bswap64, as numbers.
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

/-- A word's eight bytes, low first. -/
def byt (x : Nat) (k : Nat) : Nat := x / 2 ^ (8 * k) % 2 ^ 8

theorem bytes_sum (x : Nat) (hx : x < 2 ^ 64) : x = byt x 0 + 256 * byt x 1 + 256 ^ 2 * byt x 2 + 256 ^ 3 * byt x 3 +
    256 ^ 4 * byt x 4 + 256 ^ 5 * byt x 5 + 256 ^ 6 * byt x 6 + 256 ^ 7 * byt x 7 := by
  simp only [byt]
  omega

theorem byt_sum (b0 b1 b2 b3 b4 b5 b6 b7 : Nat) (h0 : b0 < 256) (h1 : b1 < 256) (h2 : b2 < 256) (h3 : b3 < 256)
    (h4 : b4 < 256) (h5 : b5 < 256) (h6 : b6 < 256) (h7 : b7 < 256) (x : Nat)
    (hx : x = b0 + 256 * b1 + 256 ^ 2 * b2 + 256 ^ 3 * b3 + 256 ^ 4 * b4 + 256 ^ 5 * b5 + 256 ^ 6 * b6 + 256 ^ 7 * b7) :
    byt x 0 = b0 ∧ byt x 1 = b1 ∧ byt x 2 = b2 ∧ byt x 3 = b3 ∧ byt x 4 = b4 ∧ byt x 5 = b5 ∧ byt x 6 = b6 ∧
      byt x 7 = b7 := by
  subst hx
  simp only [byt]
  refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩ <;> omega

theorem read64_toNat (m : Mem) (a : Nat) : (m.read64 a).toNat =
    (m a).toNat + 256 * (m (a + 1)).toNat + 256 ^ 2 * (m (a + 2)).toNat + 256 ^ 3 * (m (a + 3)).toNat +
    256 ^ 4 * (m (a + 4)).toNat + 256 ^ 5 * (m (a + 5)).toNat + 256 ^ 6 * (m (a + 6)).toNat +
    256 ^ 7 * (m (a + 7)).toNat := by
  simp only [Mem.read64, toNat_append']
  omega

theorem bswap64_toNat (x : Word) : (bswap64 x).toNat =
    byt x.toNat 0 * 256 ^ 7 + byt x.toNat 1 * 256 ^ 6 + byt x.toNat 2 * 256 ^ 5 + byt x.toNat 3 * 256 ^ 4 +
    byt x.toNat 4 * 256 ^ 3 + byt x.toNat 5 * 256 ^ 2 + byt x.toNat 6 * 256 + byt x.toNat 7 := by
  simp only [bswap64, toNat_append', BitVec.extractLsb'_toNat, Nat.shiftRight_eq_div_pow, byt]
  omega

theorem be8_eq (m : Mem) (a : Nat) : beN m a 8 = (bswap64 (m.read64 a)).toNat := by
  obtain ⟨e0, e1, e2, e3, e4, e5, e6, e7⟩ := byt_sum _ _ _ _ _ _ _ _ (m a).isLt (m (a + 1)).isLt (m (a + 2)).isLt
    (m (a + 3)).isLt (m (a + 4)).isLt (m (a + 5)).isLt (m (a + 6)).isLt (m (a + 7)).isLt _ (read64_toNat m a)
  rw [bswap64_toNat, e0, e1, e2, e3, e4, e5, e6, e7]
  simp only [beN, Nat.add_zero]
  omega

theorem bswap64_bswap64 (x : Word) : bswap64 (bswap64 x) = x := by
  apply BitVec.eq_of_toNat_eq
  have hx := x.isLt
  have hb := bytes_sum x.toNat hx
  have l0 : byt x.toNat 0 < 256 := Nat.mod_lt _ (by decide)
  have l1 : byt x.toNat 1 < 256 := Nat.mod_lt _ (by decide)
  have l2 : byt x.toNat 2 < 256 := Nat.mod_lt _ (by decide)
  have l3 : byt x.toNat 3 < 256 := Nat.mod_lt _ (by decide)
  have l4 : byt x.toNat 4 < 256 := Nat.mod_lt _ (by decide)
  have l5 : byt x.toNat 5 < 256 := Nat.mod_lt _ (by decide)
  have l6 : byt x.toNat 6 < 256 := Nat.mod_lt _ (by decide)
  have l7 : byt x.toNat 7 < 256 := Nat.mod_lt _ (by decide)
  obtain ⟨e0, e1, e2, e3, e4, e5, e6, e7⟩ := byt_sum _ _ _ _ _ _ _ _ l7 l6 l5 l4 l3 l2 l1 l0 _
    ((bswap64_toNat x).trans (by omega))
  rw [bswap64_toNat, e0, e1, e2, e3, e4, e5, e6, e7]
  omega

end Glue

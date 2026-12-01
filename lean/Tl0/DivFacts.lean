/-
  The division facts' arithmetic (src-tl/tl0c/divfact.tl: dvf_room and
  dvf_trips, which tl0c/safety.tl's sf_dv_room and sf_dc_shape call), as the
  parser reads lean/examples/div_facts.tl (a verbatim copy, which
  scripts/audit.sh checks against divfact.tl; the #guard checks divFacts is
  what the parser reads from it), proved against tl0's semantics: each call
  ends normally, leaves the state as it was, and its value is a sound bound.

  dvf_room: from q == n / k (a division fact) and b + d <= q with d1 = d + 1
  (sf_rel_max's form), a nonzero value v has bk * b + v <= n: an offset
  bk * b leaves v bytes of an n-byte span.

  dvf_trips: a down cursor X, stepping down by st from X <= R while
  X > k * (R / k), can start a trip after t others only when
  k * (R / k) + t * st < R; then t < the value, so the loop runs at most
  that many trips.
-/
import Tl0.Logic
import Tl0.Parse

namespace Tl0.DivFacts
open Tl0

def divFactsSrc : String := include_str "../examples/div_facts.tl"

def divFacts : Program :=
{ globals := [],
  fns := [{ name := "dvf_room",
            params := ["k", "bk", "d1"],
            body := [Tl0.Stmt.ite
                       (Tl0.Expr.bin
                         (Tl0.BinOp.lor)
                         (Tl0.Expr.bin
                           (Tl0.BinOp.lor)
                           (Tl0.Expr.bin
                             (Tl0.BinOp.lor)
                             (Tl0.Expr.bin (Tl0.BinOp.lt) (Tl0.Expr.var "k") (Tl0.Expr.var "bk"))
                             (Tl0.Expr.bin (Tl0.BinOp.gt) (Tl0.Expr.var "k") (Tl0.Expr.num 0x0000000000010000#64)))
                           (Tl0.Expr.bin (Tl0.BinOp.lt) (Tl0.Expr.var "d1") (Tl0.Expr.num 0x0000000000000002#64)))
                         (Tl0.Expr.bin (Tl0.BinOp.gt) (Tl0.Expr.var "d1") (Tl0.Expr.num 0x0000800000000001#64)))
                       [Tl0.Stmt.ret (some (Tl0.Expr.num 0x0000000000000000#64))]
                       [],
                     Tl0.Stmt.ret
                       (some (Tl0.Expr.bin
                          (Tl0.BinOp.mul)
                          (Tl0.Expr.var "k")
                          (Tl0.Expr.bin (Tl0.BinOp.sub) (Tl0.Expr.var "d1") (Tl0.Expr.num 0x0000000000000001#64))))] },
          { name := "dvf_trips",
            params := ["k", "st"],
            body := [Tl0.Stmt.ite
                       (Tl0.Expr.bin
                         (Tl0.BinOp.lor)
                         (Tl0.Expr.bin (Tl0.BinOp.eq) (Tl0.Expr.var "k") (Tl0.Expr.num 0x0000000000000000#64))
                         (Tl0.Expr.bin (Tl0.BinOp.eq) (Tl0.Expr.var "st") (Tl0.Expr.num 0x0000000000000000#64)))
                       [Tl0.Stmt.ret (some (Tl0.Expr.num 0x0000000000000000#64))]
                       [],
                     Tl0.Stmt.decl
                       "b"
                       (Tl0.Expr.bin
                         (Tl0.BinOp.div)
                         (Tl0.Expr.bin (Tl0.BinOp.sub) (Tl0.Expr.var "k") (Tl0.Expr.num 0x0000000000000001#64))
                         (Tl0.Expr.var "st")),
                     Tl0.Stmt.ite
                       (Tl0.Expr.bin
                         (Tl0.BinOp.ne)
                         (Tl0.Expr.bin
                           (Tl0.BinOp.mod)
                           (Tl0.Expr.bin (Tl0.BinOp.sub) (Tl0.Expr.var "k") (Tl0.Expr.num 0x0000000000000001#64))
                           (Tl0.Expr.var "st"))
                         (Tl0.Expr.num 0x0000000000000000#64))
                       [Tl0.Stmt.assign
                          "b"
                          (Tl0.Expr.bin (Tl0.BinOp.add) (Tl0.Expr.var "b") (Tl0.Expr.num 0x0000000000000001#64))]
                       [],
                     Tl0.Stmt.ret (some (Tl0.Expr.var "b"))] }],
  structs := [],
  enums := [] }

#guard (match Parse.program divFactsSrc with | .ok p => p == divFacts | .error _ => false)

/-- The program's environment (Env.ofProgram divFacts: no globals). -/
def DE : Env := { fns := divFacts.fns, globals := [], dataEnd := dataBase }

theorem DE_eq : DE = Env.ofProgram divFacts := rfl

/-- dvf_room's value, as a function of its arguments. -/
def roomW (k bk d1 : Word) : Word :=
  if k.toNat < bk.toNat ∨ k.toNat > 65536 ∨ d1.toNat < 2 ∨ d1.toNat > 140737488355329 then 0
  else k * (d1 - 1#64)

/-- dvf_trips's value, as a function of its arguments. -/
def tripsW (k st : Word) : Word :=
  if k = 0#64 ∨ st = 0#64 then 0
  else if (k - 1#64) % st ≠ 0#64 then (k - 1#64) / st + 1#64 else (k - 1#64) / st

set_option linter.unusedSimpArgs false in
theorem room_run (s : State) (k bk d1 : Word) (hd : s.depth + 1 ≤ maxDepth) :
    callFn DE 20 "dvf_room" [k, bk, d1] s = .ok (roomW k bk d1) s := by
  have hd' : ¬ maxDepth < s.depth + 1 := by omega
  have hk := k.isLt
  have hd1 := d1.isLt
  by_cases h1 : bk.toNat ≤ k.toNat <;> by_cases h2 : k.toNat ≤ 65536 <;> by_cases h3 : d1.toNat < 2 <;>
    by_cases h4 : 140737488355329 < d1.toNat <;>
    simp [callFn, Env.fn?, DE, divFacts, execStmts, execStmt, evalExpr, binop, bool, lookupLocal, R.scope, R.leave,
      roomW, hd', h1, h2, h3, h4, Flow.value]
  have hs : (d1 - 1#64).toNat = d1.toNat - 1 := by bv_omega
  have hm : k.toNat * (d1.toNat - 1) ≤ 65536 * 140737488355328 := Nat.mul_le_mul h2 (by omega)
  simp [show 1 ≤ d1.toNat by omega, hs, show k.toNat * (d1.toNat - 1) < 18446744073709551616 by omega, Flow.value]
  omega

set_option linter.unusedSimpArgs false in
theorem trips_run (s : State) (k st : Word) (hd : s.depth + 1 ≤ maxDepth) :
    callFn DE 20 "dvf_trips" [k, st] s = .ok (tripsW k st) s := by
  have hd' : ¬ maxDepth < s.depth + 1 := by omega
  by_cases h1 : k = 0#64
  · simp [callFn, Env.fn?, DE, divFacts, execStmts, execStmt, evalExpr, binop, bool, lookupLocal, R.scope,
      R.leave, tripsW, hd', h1, Flow.value]
  by_cases h2 : st = 0#64
  · simp [callFn, Env.fn?, DE, divFacts, execStmts, execStmt, evalExpr, binop, bool, lookupLocal, R.scope,
      R.leave, tripsW, hd', h1, h2, Flow.value]
  have hk1 : 1 ≤ k.toNat := by
    have : k.toNat ≠ 0 := fun h => h1 (BitVec.eq_of_toNat_eq (by simpa using h))
    omega
  have hq : ((k - 1#64) / st).toNat + 1 < 18446744073709551616 := by
    rw [BitVec.toNat_udiv]
    have := Nat.div_le_self (k - 1#64).toNat st.toNat
    have : (k - 1#64).toNat = k.toNat - 1 := by bv_omega
    have := k.isLt
    omega
  have hq' : (18446744073709551615 + k.toNat) % 18446744073709551616 / st.toNat + 1 < 18446744073709551616 := by
    simpa using hq
  by_cases h3 : (k - 1#64) % st = 0#64 <;>
    simp [callFn, Env.fn?, DE, divFacts, execStmts, execStmt, evalExpr, binop, bool, lookupLocal, setLocal, R.scope,
      R.leave, tripsW, hd', h1, h2, h3, hk1, hq', Flow.value]

/-- The arithmetic of dvf_room's bound: bk * b + k * d <= k * (b + d) <= k * (n / k) <= n. -/
theorem room_arith (k bk d1 : Word) (n b : Nat) (hq : b + (d1.toNat - 1) ≤ n / k.toNat)
    (hv : roomW k bk d1 ≠ 0) : bk.toNat * b + (roomW k bk d1).toNat ≤ n := by
  unfold roomW at hv ⊢
  split at hv
  · exact absurd rfl hv
  rename_i h
  simp only [not_or, Nat.not_lt] at h
  obtain ⟨h1, h2, h3, h4⟩ := h
  have hs : (d1 - 1#64).toNat = d1.toNat - 1 := by bv_omega
  have hm : k.toNat * (d1.toNat - 1) ≤ 65536 * 140737488355328 := Nat.mul_le_mul h2 (by omega)
  have hnot : ¬(k.toNat < bk.toNat ∨ k.toNat > 65536 ∨ d1.toNat < 2 ∨ d1.toNat > 140737488355329) := by omega
  simp only [hnot, ↓reduceIte, BitVec.toNat_mul, hs]
  rw [Nat.mod_eq_of_lt (by omega)]
  have e1 : bk.toNat * b ≤ k.toNat * b := Nat.mul_le_mul_right b h1
  have e2 : k.toNat * (b + (d1.toNat - 1)) ≤ k.toNat * (n / k.toNat) := Nat.mul_le_mul_left _ hq
  have e3 : k.toNat * (n / k.toNat) ≤ n := Nat.mul_div_le n k.toNat
  rw [Nat.mul_add] at e2
  omega

/-- The arithmetic of dvf_trips's bound: t * st < R - k * (R / k) = R % k <= k - 1, so
t < ceil((k - 1) / st). -/
theorem trips_arith (k st : Word) (hk : k ≠ 0) (hst : st ≠ 0) (R t : Nat)
    (h : k.toNat * (R / k.toNat) + t * st.toNat < R) : t < (tripsW k st).toNat := by
  have hk0 : k.toNat ≠ 0 := fun h0 => hk (BitVec.eq_of_toNat_eq (by simpa using h0))
  have hs0 : st.toNat ≠ 0 := fun h0 => hst (BitVec.eq_of_toNat_eq (by simpa using h0))
  have hkl := k.isLt
  -- t * st < R % k <= k - 1 =: m
  have hr : R % k.toNat < k.toNat := Nat.mod_lt R (by omega)
  have hdm := Nat.div_add_mod R k.toNat
  have hlt : t * st.toNat < k.toNat - 1 + 1 := by omega
  have hm1 : (k - 1#64).toNat = k.toNat - 1 := by bv_omega
  have hdiv : ((k - 1#64) / st).toNat = (k.toNat - 1) / st.toNat := by rw [BitVec.toNat_udiv, hm1]
  have hmod : ((k - 1#64) % st).toNat = (k.toNat - 1) % st.toNat := by rw [BitVec.toNat_umod, hm1]
  have hdm2 := Nat.div_add_mod (k.toNat - 1) st.toNat
  have hml : (k.toNat - 1) % st.toNat < st.toNat := Nat.mod_lt _ (by omega)
  have hle : (k.toNat - 1) / st.toNat ≤ k.toNat - 1 := Nat.div_le_self _ _
  unfold tripsW
  have hks : ¬(k = 0#64 ∨ st = 0#64) := by simp only [not_or]; exact ⟨hk, hst⟩
  simp only [hks, ↓reduceIte]
  by_cases h3 : (k - 1#64) % st = 0#64
  · simp only [h3, ne_eq, not_true_eq_false, ↓reduceIte, hdiv]
    have h3' : (k.toNat - 1) % st.toNat = 0 := by rw [← hmod, h3]; rfl
    -- t * st < m = st * (m / st), so t < m / st
    have : t * st.toNat < (k.toNat - 1) / st.toNat * st.toNat := by
      rw [Nat.mul_comm ((k.toNat - 1) / st.toNat)]; omega
    exact Nat.lt_of_mul_lt_mul_right this
  · simp only [h3, ne_eq, not_false_eq_true, ↓reduceIte, BitVec.toNat_add, hdiv]
    have h3' : (k.toNat - 1) % st.toNat ≠ 0 := by
      intro h0; apply h3; apply BitVec.eq_of_toNat_eq; rw [hmod, h0]; rfl
    have hsm : (k.toNat - 1) / st.toNat + 1 < 2 ^ 64 := by omega
    simp only [BitVec.toNat_ofNat, Nat.reducePow, Nat.reduceMod]
    rw [Nat.mod_eq_of_lt (by omega)]
    -- t * st < m <= st * (m / st) + st = (m / st + 1) * st
    have : t * st.toNat < ((k.toNat - 1) / st.toNat + 1) * st.toNat := by
      rw [Nat.add_mul, Nat.one_mul, Nat.mul_comm ((k.toNat - 1) / st.toNat)]; omega
    exact Nat.lt_of_mul_lt_mul_right this

/-- dvf_room ends normally with the state unchanged, and a nonzero value v is a
sound room: given q == n / k and b + d <= q (d1 = d + 1), bk * b + v <= n. -/
theorem dvf_room_sound (s : State) (k bk d1 : Word) (hd : s.depth + 1 ≤ maxDepth) :
    ∃ v, EvC DE "dvf_room" [k, bk, d1] s v s ∧
      ∀ n b : Nat, b + (d1.toNat - 1) ≤ n / k.toNat → v ≠ 0 → bk.toNat * b + v.toNat ≤ n :=
  ⟨roomW k bk d1, ⟨20, room_run s k bk d1 hd⟩, fun n b hq hv => room_arith k bk d1 n b hq hv⟩

/-- dvf_trips ends normally with the state unchanged, and for k, st >= 1 its value
bounds a down cursor's trips: a trip after t others, which needs
k * (R / k) + t * st < R, has t < the value. -/
theorem dvf_trips_sound (s : State) (k st : Word) (hd : s.depth + 1 ≤ maxDepth) (hk : k ≠ 0) (hst : st ≠ 0) :
    ∃ b, EvC DE "dvf_trips" [k, st] s b s ∧
      ∀ R t : Nat, k.toNat * (R / k.toNat) + t * st.toNat < R → t < b.toNat :=
  ⟨tripsW k st, ⟨20, trips_run s k st hd⟩, fun R t h => trips_arith k st hk hst R t h⟩

/-- Both: the theorem of docs/claims.list's row dv_facts. -/
theorem div_facts_correct (s : State) (k bk d1 st : Word) (hd : s.depth + 1 ≤ maxDepth)
    (hk : k ≠ 0) (hst : st ≠ 0) :
    (∃ v, EvC DE "dvf_room" [k, bk, d1] s v s ∧
      ∀ n b : Nat, b + (d1.toNat - 1) ≤ n / k.toNat → v ≠ 0 → bk.toNat * b + v.toNat ≤ n) ∧
    (∃ b, EvC DE "dvf_trips" [k, st] s b s ∧
      ∀ R t : Nat, k.toNat * (R / k.toNat) + t * st.toNat < R → t < b.toNat) :=
  ⟨dvf_room_sound s k bk d1 hd, dvf_trips_sound s k st hd hk hst⟩

end Tl0.DivFacts

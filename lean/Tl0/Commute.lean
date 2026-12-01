import Tl0.WP

namespace Tl0.Commute
open Tl0

/-- c -= a guarded by a <= c (the op reverts with exit(1) otherwise):
`if a <= c { c = c - a; } else { exit(1); }` -/
def debit : Stmt :=
  .ite (.bin .le (.var "a") (.var "c")) [.assign "c" (.bin .sub (.var "c") (.var "a"))] [.expr (.intr .exit [.num 1])]

/-- c += b: `c = c + b;` -/
def credit : Stmt := .assign "c" (.bin .add (.var "c") (.var "b"))

/-- The cell c is a u64 global at addr; a and b are locals, c is not one. -/
structure Setup (E : Env) (σ : State) (addr : Nat) (va vb : Word) : Prop where
  glob : E.glob? "c" = some ⟨addr, .scalar .u64⟩
  a : lookupLocal σ.locals "a" = some va
  b : lookupLocal σ.locals "b" = some vb
  c : lookupLocal σ.locals "c" = none

theorem setLocal_none {l : List (String × Word)} {x : String} {v : Word} (h : lookupLocal l x = none) :
    setLocal l x v = none := by
  induction l with
  | nil => rfl
  | cons p r ih =>
    obtain ⟨y, w⟩ := p
    simp only [lookupLocal] at h
    simp only [setLocal]
    split at h
    · cases h
    · rw [ite_eq_right ‹_›, ih h]; rfl

/-- A second store to the same word overwrites the first. -/
theorem Mem.write64_write64 (m : Mem) (a : Nat) (x y : Word) : (m.write64 a x).write64 a y = m.write64 a y := by
  funext b
  simp only [Mem.write64, Mem.set]
  by_cases h7 : b = a + 7
  · simp [h7]
  by_cases h6 : b = a + 6
  · simp [h6]
  by_cases h5 : b = a + 5
  · simp [h5]
  by_cases h4 : b = a + 4
  · simp [h4]
  by_cases h3 : b = a + 3
  · simp [h3]
  by_cases h2 : b = a + 2
  · simp [h2]
  by_cases h1 : b = a + 1
  · simp [h1]
  by_cases h0 : b = a
  · simp [h0]
  simp [h0, h1, h2, h3, h4, h5, h6, h7]

theorem run_debit_credit {E : Env} {σ : State} {addr : Nat} {va vb : Word} (hs : Setup E σ addr va vb)
    (h1 : va.toNat ≤ (σ.mem.read64 addr).toNat) (h2 : (σ.mem.read64 addr - va).toNat + vb.toNat < 2 ^ 64) :
    Code.run E 10 (.stmts [debit, credit]) σ =
      .ok .normal { σ with mem := σ.mem.write64 addr (σ.mem.read64 addr - va + vb) } := by
  simp [Code.run, debit, credit, execStmts, execStmt, evalExpr, binop, bool, hs.glob, hs.a, hs.b, hs.c,
    setLocal_none hs.c, h1, h2, R.scope, Mem.read64_write64_same, Mem.write64_write64, -BitVec.toNat_sub]

theorem run_credit_debit {E : Env} {σ : State} {addr : Nat} {va vb : Word} (hs : Setup E σ addr va vb)
    (h1 : (σ.mem.read64 addr).toNat + vb.toNat < 2 ^ 64) (h2 : va.toNat ≤ (σ.mem.read64 addr + vb).toNat) :
    Code.run E 10 (.stmts [credit, debit]) σ =
      .ok .normal { σ with mem := σ.mem.write64 addr (σ.mem.read64 addr + vb - va) } := by
  simp [Code.run, debit, credit, execStmts, execStmt, evalExpr, binop, bool, hs.glob, hs.a, hs.b, hs.c,
    setLocal_none hs.c, h1, h2, R.scope, Mem.read64_write64_same, Mem.write64_write64, -BitVec.toNat_add]

/-- The window: the debit's guard holds and the credit cannot overflow, in
either order (a <= c and c + b < 2^64; then a <= c + b and c - a + b < 2^64). -/
def Window (σ : State) (addr : Nat) (va vb : Word) : Prop :=
  va.toNat ≤ (σ.mem.read64 addr).toNat ∧ (σ.mem.read64 addr).toNat + vb.toNat < 2 ^ 64

/-- Both orders end normally with c - a + b in the cell. -/
theorem debit_credit_wp {E : Env} {σ : State} {addr : Nat} {va vb : Word} (hs : Setup E σ addr va vb)
    (hw : Window σ addr va vb) (Q : Post Flow) :
    Wp E (.stmts [debit, credit]) σ Q ↔
      Q (.ok .normal) { σ with mem := σ.mem.write64 addr (σ.mem.read64 addr - va + vb) } := by
  have h2 : (σ.mem.read64 addr - va).toNat + vb.toNat < 2 ^ 64 := by
    rw [BitVec.toNat_sub_of_le (by rw [BitVec.le_def]; exact hw.1)]; have := hw.2; omega
  have e := run_debit_credit hs hw.1 h2
  rw [wp_iff_lift E Q (g := 10) (by rw [e]; simp [R.out]), e]
  exact Iff.rfl

theorem credit_debit_wp {E : Env} {σ : State} {addr : Nat} {va vb : Word} (hs : Setup E σ addr va vb)
    (hw : Window σ addr va vb) (Q : Post Flow) :
    Wp E (.stmts [credit, debit]) σ Q ↔
      Q (.ok .normal) { σ with mem := σ.mem.write64 addr (σ.mem.read64 addr - va + vb) } := by
  have h2 : va.toNat ≤ (σ.mem.read64 addr + vb).toNat := by
    rw [BitVec.toNat_add_of_lt hw.2]; have := hw.1; omega
  have e := run_credit_debit hs hw.2 h2
  rw [wp_iff_lift E Q (g := 10) (by rw [e]; simp [R.out]), e]
  have : σ.mem.read64 addr + vb - va = σ.mem.read64 addr - va + vb := by bv_omega
  rw [this]
  exact Iff.rfl

/-- The cell algebra's claim: under the window the debit and the credit
commute, as an equality of weakest preconditions. -/
theorem commute {E : Env} {σ : State} {addr : Nat} {va vb : Word} (hs : Setup E σ addr va vb)
    (hw : Window σ addr va vb) (Q : Post Flow) :
    Wp E (.stmts [debit, credit]) σ Q ↔ Wp E (.stmts [credit, debit]) σ Q :=
  (debit_credit_wp hs hw Q).trans (credit_debit_wp hs hw Q).symm

/-! The window is needed: with c = 0 and a = b = 1 the debit's guard fails
first (the op reverts) but passes after the credit. -/

/-- One u64 global c at the start of the data segment. -/
def cellEnv : Env := ⟨[], [("c", ⟨dataBase, .scalar .u64⟩)], dataBase + 8, defaultArenaBase, []⟩

def cellState : State := { locals := [("a", 1), ("b", 1)] }

theorem cellSetup : Setup cellEnv cellState dataBase 1 1 := ⟨rfl, rfl, rfl, rfl⟩

theorem not_commute_outside_window :
    ¬ (Wp cellEnv (.stmts [debit, credit]) cellState (fun ℓ _ => ℓ = .ok .normal) ↔
       Wp cellEnv (.stmts [credit, debit]) cellState (fun ℓ _ => ℓ = .ok .normal)) := by
  have h0 : cellState.mem.read64 dataBase = 0 := rfl
  have e1 : Code.run cellEnv 10 (.stmts [debit, credit]) cellState = .halt (.exit 1) cellState := by
    simp [Code.run, debit, credit, execStmts, execStmt, evalExpr, binop, bool, cellSetup.glob, cellSetup.a,
      cellSetup.c, h0, intrinsic, evalArgs, R.scope]
  have e2 := run_credit_debit cellSetup (by rw [h0]; decide) (by rw [h0]; decide)
  rw [wp_iff_lift _ _ (g := 10) (by rw [e1]; simp [R.out]), e1,
    wp_iff_lift _ _ (g := 10) (by rw [e2]; simp [R.out]), e2]
  simp [Post.lift]

end Tl0.Commute

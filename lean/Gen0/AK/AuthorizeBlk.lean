/-
  The check blocks gen0 repeats in account_keychain's authorize ops, each proved once over its keys:
  a block sets c = 0, reads a cell (or compares two words), sets c = 1 when the check passes, and
  returns its error number when c is still 0. Each keeps the store in memory and the owned bytes
  outside the let-locals and scratch.
-/
import Gen0.AK.Admin

set_option linter.unusedSimpArgs false

namespace Gen0.AK
open Tl0

/-- w + k -/
def eW (k : Nat) : Expr := .bin .add (.var "w") (.num (BitVec.ofNat 64 k))

/-- c = 0; get(w + 1056, st, e0, e1); if lr_cmp(w + 1056, w) == 1 { c = 1 }; if c == 0 { return n } -/
def bGet0 (st : Nat) (e0 e1 : Expr) (n : Word) : List Stmt :=
  [.assign "c" (.num 0#64),
   .expr (.call "tlg_account_keychain_get" [eW 1056, .num (BitVec.ofNat 64 st), e0, e1]),
   .ite (.bin .eq (.call "lr_cmp" [eW 1056, .var "w"]) (.num 1#64)) [.assign "c" (.num 1#64)] [],
   .ite (.bin .eq (.var "c") (.num 0#64)) [.ret (some (.num n))] []]

/-- The same with pforget(st, e0, e1) before the read. -/
def bGet0p (st : Nat) (e0 e1 : Expr) (n : Word) : List Stmt :=
  [.assign "c" (.num 0#64),
   .expr (.call "tlg_account_keychain_pforget" [.num (BitVec.ofNat 64 st), e0, e1]),
   .expr (.call "tlg_account_keychain_get" [eW 1056, .num (BitVec.ofNat 64 st), e0, e1]),
   .ite (.bin .eq (.call "lr_cmp" [eW 1056, .var "w"]) (.num 1#64)) [.assign "c" (.num 1#64)] [],
   .ite (.bin .eq (.var "c") (.num 0#64)) [.ret (some (.num n))] []]

/-- A bool cell read through lr_bool, checked to be 0. -/
def bGetB0 (st : Nat) (e0 e1 : Expr) (n : Word) : List Stmt :=
  [.assign "c" (.num 0#64),
   .expr (.call "tlg_account_keychain_get" [eW 1056, .num (BitVec.ofNat 64 st), e0, e1]),
   .expr (.call "lr_bool" [eW 1056]),
   .ite (.bin .eq (.call "lr_cmp" [eW 1056, .var "w"]) (.num 1#64)) [.assign "c" (.num 1#64)] [],
   .ite (.bin .eq (.var "c") (.num 0#64)) [.ret (some (.num n))] []]

/-- A cell checked to be 1. -/
def bGet1 (st : Nat) (e0 e1 : Expr) (n : Word) : List Stmt :=
  [.assign "c" (.num 0#64),
   .expr (.call "tlg_account_keychain_get" [eW 1056, .num (BitVec.ofNat 64 st), e0, e1]),
   .expr (.call "lr_set" [eW 1088, .num 1#64, .num 0#64, .num 0#64, .num 0#64]),
   .ite (.bin .eq (.call "lr_cmp" [eW 1056, eW 1088]) (.num 1#64)) [.assign "c" (.num 1#64)] [],
   .ite (.bin .eq (.var "c") (.num 0#64)) [.ret (some (.num n))] []]

/-- Two words checked to differ. -/
def bNe (e0 e1 : Expr) (n : Word) : List Stmt :=
  [.assign "c" (.num 0#64),
   .ite (.bin .ne (.call "lr_cmp" [e0, e1]) (.num 1#64)) [.assign "c" (.num 1#64)] [],
   .ite (.bin .eq (.var "c") (.num 0#64)) [.ret (some (.num n))] []]

/-- A word e checked to exceed the cell. -/
def bGt (st : Nat) (e0 e1 e : Expr) (n : Word) : List Stmt :=
  [.assign "c" (.num 0#64),
   .expr (.call "tlg_account_keychain_get" [eW 1056, .num (BitVec.ofNat 64 st), e0, e1]),
   .ite (.bin .eq (.call "lr_cmp" [e, eW 1056]) (.num 2#64)) [.assign "c" (.num 1#64)] [],
   .ite (.bin .eq (.var "c") (.num 0#64)) [.ret (some (.num n))] []]

/-- A word e checked to be at most 3. -/
def bLe3 (e : Expr) (n : Word) : List Stmt :=
  [.assign "c" (.num 0#64),
   .expr (.call "lr_set" [eW 1056, .num 3#64, .num 0#64, .num 0#64, .num 0#64]),
   .ite (.bin .ne (.call "lr_cmp" [e, eW 1056]) (.num 2#64)) [.assign "c" (.num 1#64)] [],
   .ite (.bin .eq (.var "c") (.num 0#64)) [.ret (some (.num n))] []]

/-- A branch on a word e being 3. -/
def bSig (e : Expr) (t f : List Stmt) : List Stmt :=
  [.assign "c" (.num 0#64),
   .expr (.call "lr_set" [eW 1056, .num 3#64, .num 0#64, .num 0#64, .num 0#64]),
   .ite (.bin .eq (.call "lr_cmp" [e, eW 1056]) (.num 1#64)) [.assign "c" (.num 1#64)] [],
   .ite (.bin .eq (.var "c") (.num 1#64)) t f]

/-- A key expression: it reads k in every op-body state. -/
def KeyE (E : Env) (σ : State) (w a : Word) (e : Expr) (k : Word) : Prop :=
  ∀ cv m cr, pe E e (bst σ w a cv m cr) = some (k, bst σ w a cv m cr)

/-- A key word: owned, outside the let-locals and scratch, so every op-body memory reads K there. -/
def KeyW {E : Env} (M : Mod E) (a : Word) (m1 : Mem) (k : Word) (K : Nat) : Prop :=
  (∀ x, k.toNat ≤ x → x < k.toNat + 32 → Own M.wb M.fl a.toNat x ∧ ¬ Scr M.wb x) ∧ W m1 k.toNat = K ∧
    InData E k.toNat 32

theorem KeyW.get {E : Env} {M : Mod E} {a : Word} {m1 m : Mem} {k : Word} {K : Nat} (h : KeyW M a m1 k K)
    (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) : W m k.toNat = K := by
  rw [hG.W h.1, h.2.1]

theorem keyE_w (E : Env) (σ : State) (w a : Word) : KeyE E σ w a (.var "w") w := by
  intro cv m cr
  simp only [bst]
  sx_red

theorem keyE_a (E : Env) (σ : State) (w a : Word) : KeyE E σ w a (.var "a") a := by
  intro cv m cr
  simp only [bst]
  sx_red

theorem keyE_ao (E : Env) (σ : State) (w a : Word) (k : Nat) (hk : a.toNat + k < 2 ^ 64) (hk' : k < 2 ^ 64) :
    KeyE E σ w a (.bin .add (.var "a") (.num (BitVec.ofNat 64 k))) (a + BitVec.ofNat 64 k) := by
  intro cv m cr
  have h : a.toNat + (BitVec.ofNat 64 k).toNat < 2 ^ 64 := by
    rw [BitVec.toNat_ofNat, Nat.mod_eq_of_lt hk']; exact hk
  simp only [bst, pe, lookupLocal, beq_iff_eq, String.reduceEq, ite_true, ite_false, reduceCtorEq, or_self,
    binop_add_ok h]

theorem keyW_w {E : Env} (M : Mod E) (a : Word) (m1 : Mem) (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) :
    KeyW M a m1 M.w 0 := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1344 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  refine ⟨fun x h1 h2 => ?_, by rw [hw]; exact z1, ?_⟩
  · rw [hw] at h1 h2; simp only [Own, Scr]; omega
  · simp only [InData]; rw [hw]; omega

theorem keyW_a {E : Env} (M : Mod E) (a : Word) (m1 : Mem) (hA : Args M a.toNat) :
    KeyW M a m1 a (W m1 a.toNat) := by
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  refine ⟨fun x h1 h2 => ?_, rfl, ?_⟩
  · simp only [Own, Scr]; omega
  · simp only [InData]; omega

theorem keyW_ao {E : Env} (M : Mod E) (a : Word) (m1 : Mem) (hA : Args M a.toNat) (k : Nat) (hk : k + 32 ≤ 256) :
    KeyW M a m1 (a + BitVec.ofNat 64 k) (W m1 (a.toNat + k)) := by
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have ht : (a + BitVec.ofNat 64 k).toNat = a.toNat + k := toNat_add_lit _ _ (by omega)
  refine ⟨fun x h1 h2 => ?_, by rw [ht], ?_⟩
  · rw [ht] at h1 h2; simp only [Own, Scr]; omega
  · simp only [InData]; rw [ht]; omega

/-- The end of a branch's block: on to the statements after the branch. -/
theorem scope_nil {E : Env} {σ : State} {w a cv : Word} {m : Mem} {cr : Bool} {rest : List Stmt} {Q : Post Flow}
    (h : Wp E (.stmts rest) (bst σ w a cv m cr) Q) :
    Wp E (.stmts []) (bst σ w a cv m cr) (Post.scope 3 (Post.seq (fun s => Wp E (.stmts rest) s Q) Q)) :=
  sx_nil h

/-- A return inside a branch. -/
theorem scope_ret {σ : State} {w a cv : Word} {m : Mem} {cr : Bool} {K : State → Prop} {Q : Post Flow} {n : Word}
    (h : Q (.ok (.ret n)) (bst σ w a cv m cr)) :
    Post.scope 3 (Post.seq K Q) (.ok (.ret n)) (bst σ w a cv m cr) := h

theorem ak_cmp_one (x y : Nat) : cmpCode x y = 1#64 ↔ x = y := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]; omega
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]

theorem ak_cmp_two (x y : Nat) : cmpCode x y = 2#64 ↔ y < x := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]; omega
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]; omega

set_option maxHeartbeats 1000000 in
theorem blk_get0 {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State}
    {S : Ledger.Store} {m1 m : Mem} {cv : Word} {cr : Bool}
    (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth)
    (hR : H.Rel m S) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    (st : Nat) (hst : st < 2 ^ 64) {e0 e1 : Expr} {k0 k1 : Word} {K0 K1 : Nat} (n : Word)
    (he0 : KeyE E σ M.w a e0 k0) (he1 : KeyE E σ M.w a e1 k1)
    (hk0 : KeyW M a m1 k0 K0) (hk1 : KeyW M a m1 k1 K1)
    {rest : List Stmt} {Q : Post Flow}
    (hno : S.get (st, K0, K1) ≠ 0 → ∀ m' cr', H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Q (.ok (.ret n)) (bst σ M.w a 0 m' cr'))
    (hyes : S.get (st, K0, K1) = 0 → ∀ m' cr', H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts rest) (bst σ M.w a 1 m' cr') Q) :
    Wp E (.stmts (bGet0 st e0 e1 n ++ rest)) (bst σ M.w a cv m cr) Q := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1344 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1344 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  have g0 := hk0.get hG
  have g1 := hk1.get hG
  unfold KeyE at he0 he1
  simp only [bst] at he0 he1 hno hyes ⊢
  simp only [bGet0, eW, List.cons_append, List.nil_append]
  sx_step
  apply sx_expr_call'
  sx_red
  rw [he0 0#64 m cr]
  sx_red
  rw [he1 0#64 m cr]
  sx_red
  refine (H.get _ S _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, g0, g1, BitVec.toNat_ofNat, Nat.mod_eq_of_lt hst] at hW2
  rw [hw] at hF2
  have hG2 := Ag.word hG hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hG2.W (by ak_ag), z1]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW2, z2, cmpCode_zero]
  by_cases h : S.get (st, K0, K1) = 0
  · simp only [h, ite_true]
    repeat sx_step
    exact hyes h m2 c2 hR2 hG2
  · simp only [h, ite_false]
    repeat sx_step
    exact hno h m2 c2 hR2 hG2

set_option maxHeartbeats 1000000 in
theorem blk_get0p {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State}
    {S : Ledger.Store} {m1 m : Mem} {cv : Word} {cr : Bool}
    (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth)
    (hR : H.Rel m S) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    (st : Nat) (hst : st < 2 ^ 64) {e0 e1 : Expr} {k0 k1 : Word} {K0 K1 : Nat} (n : Word)
    (he0 : KeyE E σ M.w a e0 k0) (he1 : KeyE E σ M.w a e1 k1)
    (hk0 : KeyW M a m1 k0 K0) (hk1 : KeyW M a m1 k1 K1)
    {rest : List Stmt} {Q : Post Flow}
    (hno : S.get (st, K0, K1) ≠ 0 → ∀ m' cr', H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Q (.ok (.ret n)) (bst σ M.w a 0 m' cr'))
    (hyes : S.get (st, K0, K1) = 0 → ∀ m' cr', H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts rest) (bst σ M.w a 1 m' cr') Q) :
    Wp E (.stmts (bGet0p st e0 e1 n ++ rest)) (bst σ M.w a cv m cr) Q := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1344 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1344 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  unfold KeyE at he0 he1
  simp only [bst] at he0 he1 hno hyes ⊢
  simp only [bGet0p, eW, List.cons_append, List.nil_append]
  sx_step
  apply sx_expr_call'
  sx_red
  rw [he0 0#64 m cr]
  sx_red
  rw [he1 0#64 m cr]
  sx_red
  refine (H.pforget _ S _ _ _ hR ?_).mono ?_
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m0, c0, rfl, hR0, hF0⟩
  simp only [Post.bind_ok']
  have hG0 := Ag.keep hG hF0
  have g0 := hk0.get hG0
  have g1 := hk1.get hG0
  apply sx_expr_call'
  sx_red
  rw [he0 0#64 m0 c0]
  sx_red
  rw [he1 0#64 m0 c0]
  sx_red
  refine (H.get _ S _ _ _ _ hR0 ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, g0, g1, BitVec.toNat_ofNat, Nat.mod_eq_of_lt hst] at hW2
  rw [hw] at hF2
  have hG2 := Ag.word hG0 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hG2.W (by ak_ag), z1]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW2, z2, cmpCode_zero]
  by_cases h : S.get (st, K0, K1) = 0
  · simp only [h, ite_true]
    repeat sx_step
    exact hyes h m2 c2 hR2 hG2
  · simp only [h, ite_false]
    repeat sx_step
    exact hno h m2 c2 hR2 hG2

set_option maxHeartbeats 1000000 in
theorem blk_getB0 {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State}
    {S : Ledger.Store} {m1 m : Mem} {cv : Word} {cr : Bool}
    (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth)
    (hR : H.Rel m S) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    (st : Nat) (hst : st < 2 ^ 64) {e0 e1 : Expr} {k0 k1 : Word} {K0 K1 : Nat} (n : Word)
    (he0 : KeyE E σ M.w a e0 k0) (he1 : KeyE E σ M.w a e1 k1)
    (hk0 : KeyW M a m1 k0 K0) (hk1 : KeyW M a m1 k1 K1)
    {rest : List Stmt} {Q : Post Flow}
    (hno : S.get (st, K0, K1) ≠ 0 → ∀ m' cr', H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Q (.ok (.ret n)) (bst σ M.w a 0 m' cr'))
    (hyes : S.get (st, K0, K1) = 0 → ∀ m' cr', H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts rest) (bst σ M.w a 1 m' cr') Q) :
    Wp E (.stmts (bGetB0 st e0 e1 n ++ rest)) (bst σ M.w a cv m cr) Q := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1344 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1344 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  have g0 := hk0.get hG
  have g1 := hk1.get hG
  unfold KeyE at he0 he1
  simp only [bst] at he0 he1 hno hyes ⊢
  simp only [bGetB0, eW, List.cons_append, List.nil_append]
  sx_step
  apply sx_expr_call'
  sx_red
  rw [he0 0#64 m cr]
  sx_red
  rw [he1 0#64 m cr]
  sx_red
  refine (H.get _ S _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, g0, g1, BitVec.toNat_ofNat, Nat.mod_eq_of_lt hst] at hW2
  rw [hw] at hF2
  have hG2 := Ag.word hG hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hG2.W (by ak_ag), z1]
  repeat sx_step
  refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m3, c3, rfl, hW3, hF3⟩
  g0_norm hW3
  g0_norm hF3
  simp only [Post.bind_ok']
  rw [hw] at hW3 hF3
  rw [hW2] at hW3
  have hR3 : H.Rel m3 S := H.frame _ _ _ hR2 (fun x hx => hF3 x (by simp only [Own] at hx; omega))
  have hG3 := Ag.word hG2 (fun x _ hx => hF3 x hx) (by omega)
  have z3 : W m3 M.wb = 0 := by rw [hG3.W (by ak_ag), z1]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW3, z3, cmpCode_zero]
  by_cases h : S.get (st, K0, K1) = 0
  · simp only [h, ite_true]
    repeat sx_step
    exact hyes h m3 c3 hR3 hG3
  · simp only [h, ite_false, show ¬ ((1 : Nat) = 0) by decide]
    repeat sx_step
    exact hno h m3 c3 hR3 hG3

set_option maxHeartbeats 1000000 in
theorem blk_get1 {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State}
    {S : Ledger.Store} {m1 m : Mem} {cv : Word} {cr : Bool}
    (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth)
    (hR : H.Rel m S) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    (st : Nat) (hst : st < 2 ^ 64) {e0 e1 : Expr} {k0 k1 : Word} {K0 K1 : Nat} (n : Word)
    (he0 : KeyE E σ M.w a e0 k0) (he1 : KeyE E σ M.w a e1 k1)
    (hk0 : KeyW M a m1 k0 K0) (hk1 : KeyW M a m1 k1 K1)
    {rest : List Stmt} {Q : Post Flow}
    (hno : S.get (st, K0, K1) ≠ 1 → ∀ m' cr', H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Q (.ok (.ret n)) (bst σ M.w a 0 m' cr'))
    (hyes : S.get (st, K0, K1) = 1 → ∀ m' cr', H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts rest) (bst σ M.w a 1 m' cr') Q) :
    Wp E (.stmts (bGet1 st e0 e1 n ++ rest)) (bst σ M.w a cv m cr) Q := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1344 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1344 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  have g0 := hk0.get hG
  have g1 := hk1.get hG
  unfold KeyE at he0 he1
  simp only [bst] at he0 he1 hno hyes ⊢
  simp only [bGet1, eW, List.cons_append, List.nil_append]
  sx_step
  apply sx_expr_call'
  sx_red
  rw [he0 0#64 m cr]
  sx_red
  rw [he1 0#64 m cr]
  sx_red
  refine (H.get _ S _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, g0, g1, BitVec.toNat_ofNat, Nat.mod_eq_of_lt hst] at hW2
  rw [hw] at hF2
  have hG2 := Ag.word hG hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hG2.W (by ak_ag), z1]
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m3, c3, rfl, hW3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hW3
  g0_norm hF3
  rw [hw] at hW3 hF3
  have hR3 : H.Rel m3 S := H.frame _ _ _ hR2 (fun x hx => hF3 x (by simp only [Own] at hx; omega))
  have hG3 := Ag.word hG2 (fun x _ hx => hF3 x hx) (by omega)
  have v3 : W m3 (M.wb + 1056) = S.get (st, K0, K1) := by rw [W_congr fun x h1 h2 => hF3 x (by omega), hW2]
  replace hW3 : W m3 (M.wb + 1088) = 1 := by simpa using hW3
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, v3, hW3]
  by_cases h : S.get (st, K0, K1) = 1
  · simp only [ak_cmp_one, h, ite_true]
    repeat sx_step
    exact hyes h m3 c3 hR3 hG3
  · simp only [ak_cmp_one, h, ite_false]
    repeat sx_step
    exact hno h m3 c3 hR3 hG3

set_option maxHeartbeats 1000000 in
theorem blk_ne {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State}
    {S : Ledger.Store} {m1 m : Mem} {cv : Word} {cr : Bool}
    (hA : Args M a.toNat) (hdep : σ.depth + 6 ≤ maxDepth)
    (hR : H.Rel m S) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    {e0 e1 : Expr} {k0 k1 : Word} {K0 K1 : Nat} (n : Word)
    (he0 : KeyE E σ M.w a e0 k0) (he1 : KeyE E σ M.w a e1 k1)
    (hk0 : KeyW M a m1 k0 K0) (hk1 : KeyW M a m1 k1 K1)
    {rest : List Stmt} {Q : Post Flow}
    (hno : K0 = K1 → ∀ m' cr', H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Q (.ok (.ret n)) (bst σ M.w a 0 m' cr'))
    (hyes : K0 ≠ K1 → ∀ m' cr', H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts rest) (bst σ M.w a 1 m' cr') Q) :
    Wp E (.stmts (bNe e0 e1 n ++ rest)) (bst σ M.w a cv m cr) Q := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1344 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1344 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  have g0 := hk0.get hG
  have g1 := hk1.get hG
  unfold KeyE at he0 he1
  simp only [bst] at he0 he1 hno hyes ⊢
  simp only [bNe, List.cons_append, List.nil_append]
  sx_step
  apply sx_ite_call' (Or.inr rfl)
  sx_red
  rw [he0 0#64 m cr]
  sx_red
  rw [he1 0#64 m cr]
  sx_red
  refine (lr_cmp_spec M.cmp _ _ _ hk0.2.2 hk1.2.2 (by dsimp only; omega)).mono ?_
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  rw [g0, g1]
  by_cases h : K0 = K1
  · simp only [cmpCode_ne_one, h, ne_eq, not_true_eq_false, ite_false]
    repeat sx_step
    exact hno h m cr hR hG
  · simp only [cmpCode_ne_one, h, ne_eq, not_false_eq_true, ite_true]
    repeat sx_step
    exact hyes h m cr hR hG

set_option maxHeartbeats 1000000 in
theorem blk_gt {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State}
    {S : Ledger.Store} {m1 m : Mem} {cv : Word} {cr : Bool}
    (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth)
    (hR : H.Rel m S) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    (st : Nat) (hst : st < 2 ^ 64) {e0 e1 : Expr} {k0 k1 : Word} {K0 K1 : Nat} (n : Word)
    (he0 : KeyE E σ M.w a e0 k0) (he1 : KeyE E σ M.w a e1 k1)
    (hk0 : KeyW M a m1 k0 K0) (hk1 : KeyW M a m1 k1 K1)
    {e : Expr} {k : Word} {K : Nat} (he : KeyE E σ M.w a e k) (hk : KeyW M a m1 k K)
    {rest : List Stmt} {Q : Post Flow}
    (hno : ¬ S.get (st, K0, K1) < K → ∀ m' cr', H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Q (.ok (.ret n)) (bst σ M.w a 0 m' cr'))
    (hyes : S.get (st, K0, K1) < K → ∀ m' cr', H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts rest) (bst σ M.w a 1 m' cr') Q) :
    Wp E (.stmts (bGt st e0 e1 e n ++ rest)) (bst σ M.w a cv m cr) Q := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1344 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1344 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  have g0 := hk0.get hG
  have g1 := hk1.get hG
  unfold KeyE at he0 he1
  simp only [bst] at he0 he1 hno hyes ⊢
  unfold KeyE at he
  simp only [bst] at he
  simp only [bGt, eW, List.cons_append, List.nil_append]
  sx_step
  apply sx_expr_call'
  sx_red
  rw [he0 0#64 m cr]
  sx_red
  rw [he1 0#64 m cr]
  sx_red
  refine (H.get _ S _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, g0, g1, BitVec.toNat_ofNat, Nat.mod_eq_of_lt hst] at hW2
  rw [hw] at hF2
  have hG2 := Ag.word hG hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hG2.W (by ak_ag), z1]
  have gk : W m2 k.toNat = K := hk.get hG2
  apply sx_ite_call' (Or.inl rfl)
  sx_red
  rw [he 0#64 m2 c2]
  sx_red
  refine (lr_cmp_spec M.cmp _ _ _ hk.2.2 ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, gk, hW2]
  by_cases h : S.get (st, K0, K1) < K
  · simp only [ak_cmp_two, h, ite_true]
    repeat sx_step
    exact hyes h m2 c2 hR2 hG2
  · simp only [ak_cmp_two, h, ite_false]
    repeat sx_step
    exact hno h m2 c2 hR2 hG2

set_option maxHeartbeats 1000000 in
theorem blk_le3 {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State}
    {S : Ledger.Store} {m1 m : Mem} {cv : Word} {cr : Bool}
    (hA : Args M a.toNat) (hdep : σ.depth + 6 ≤ maxDepth)
    (hR : H.Rel m S) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    {e : Expr} {k : Word} {K : Nat} (n : Word) (he : KeyE E σ M.w a e k) (hk : KeyW M a m1 k K)
    {rest : List Stmt} {Q : Post Flow}
    (hno : ¬ K ≤ 3 → ∀ m' cr', H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Q (.ok (.ret n)) (bst σ M.w a 0 m' cr'))
    (hyes : K ≤ 3 → ∀ m' cr', H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts rest) (bst σ M.w a 1 m' cr') Q) :
    Wp E (.stmts (bLe3 e n ++ rest)) (bst σ M.w a cv m cr) Q := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1344 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1344 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  unfold KeyE at he
  simp only [bst] at he hno hyes ⊢
  simp only [bLe3, eW, List.cons_append, List.nil_append]
  sx_step
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m3, c3, rfl, hW3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hW3
  g0_norm hF3
  rw [hw] at hW3 hF3
  have hR3 : H.Rel m3 S := H.frame _ _ _ hR (fun x hx => hF3 x (by simp only [Own] at hx; omega))
  have hG3 := Ag.word hG (fun x _ hx => hF3 x hx) (by omega)
  replace hW3 : W m3 (M.wb + 1056) = 3 := by simpa using hW3
  have gk : W m3 k.toNat = K := hk.get hG3
  apply sx_ite_call' (Or.inr rfl)
  sx_red
  rw [he 0#64 m3 c3]
  sx_red
  refine (lr_cmp_spec M.cmp _ _ _ hk.2.2 ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, gk, hW3]
  by_cases h : K ≤ 3
  · simp only [cmpCode_ne_two, h, ne_eq, not_false_eq_true, ite_true]
    repeat sx_step
    exact hyes h m3 c3 hR3 hG3
  · simp only [cmpCode_ne_two, h, ne_eq, not_true_eq_false, ite_false]
    repeat sx_step
    exact hno h m3 c3 hR3 hG3

set_option maxHeartbeats 1000000 in
theorem blk_sig {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State}
    {S : Ledger.Store} {m1 m : Mem} {cv : Word} {cr : Bool}
    (hA : Args M a.toNat) (hdep : σ.depth + 6 ≤ maxDepth)
    (hR : H.Rel m S) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    {e : Expr} {k : Word} {K : Nat} (he : KeyE E σ M.w a e k) (hk : KeyW M a m1 k K)
    {t f rest : List Stmt} {Q : Post Flow}
    (ht : K = 3 → ∀ m' cr', H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts t) (bst σ M.w a 1 m' cr') (Post.scope 3 (Post.seq (fun s => Wp E (.stmts rest) s Q) Q)))
    (hf : K ≠ 3 → ∀ m' cr', H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts f) (bst σ M.w a 0 m' cr') (Post.scope 3 (Post.seq (fun s => Wp E (.stmts rest) s Q) Q))) :
    Wp E (.stmts (bSig e t f ++ rest)) (bst σ M.w a cv m cr) Q := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1344 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1344 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  unfold KeyE at he
  simp only [bst] at he ht hf ⊢
  simp only [bSig, eW, List.cons_append, List.nil_append]
  sx_step
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m3, c3, rfl, hW3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hW3
  g0_norm hF3
  rw [hw] at hW3 hF3
  have hR3 : H.Rel m3 S := H.frame _ _ _ hR (fun x hx => hF3 x (by simp only [Own] at hx; omega))
  have hG3 := Ag.word hG (fun x _ hx => hF3 x hx) (by omega)
  replace hW3 : W m3 (M.wb + 1056) = 3 := by simpa using hW3
  have gk : W m3 k.toNat = K := hk.get hG3
  apply sx_ite_call' (Or.inl rfl)
  sx_red
  rw [he 0#64 m3 c3]
  sx_red
  refine (lr_cmp_spec M.cmp _ _ _ hk.2.2 ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, gk, hW3]
  by_cases h : K = 3
  · simp only [ak_cmp_one, h, ite_true]
    repeat sx_step
    exact ht h m3 c3 hR3 hG3
  · simp only [ak_cmp_one, h, ite_false]
    repeat sx_step
    exact hf h m3 c3 hR3 hG3

end Gen0.AK

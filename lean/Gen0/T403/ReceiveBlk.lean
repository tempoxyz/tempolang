/-
  The blocks gen0 repeats in tip403_registry's check_receive_policy, each proved once over its
  keys: a test (a cell is 0, a cell is v, a policy_set membership) that sets c and branches on it,
  a check that returns an error number, and the tails (pass, fail with a reason, the recovery
  authority). Each keeps the store in memory and the owned bytes outside the let-locals and scratch.
-/
import Gen0.T403.Views

set_option linter.unusedSimpArgs false

namespace Gen0.T403
open Tl0

/-- w + k -/
def rcW (k : Nat) : Expr := .bin .add (.var "w") (.num (BitVec.ofNat 64 k))
/-- a + k -/
def rcA (k : Nat) : Expr := .bin .add (.var "a") (.num (BitVec.ofNat 64 k))

def rcGet (d : Expr) (st : Nat) (e0 e1 : Expr) : Stmt :=
  .expr (.call "tlg_tip403_registry_get" [d, .num (BitVec.ofNat 64 st), e0, e1])
def rcPut (st : Nat) (v : Expr) : Stmt :=
  .expr (.call "tlg_tip403_registry_put" [.num (BitVec.ofNat 64 st), .var "w", .var "w", v])
def rcSet (d : Expr) (v : Nat) : Stmt :=
  .expr (.call "lr_set" [d, .num (BitVec.ofNat 64 v), .num 0#64, .num 0#64, .num 0#64])

/-- c = 0; get(w + 1056, st, e0, e1); if lr_cmp(w + 1056, w) == 1 { c = 1 }; if c == 1 t f -/
def rcZ (st : Nat) (e0 e1 : Expr) (t f : List Stmt) : List Stmt :=
  [.assign "c" (.num 0#64), rcGet (rcW 1056) st e0 e1,
   .ite (.bin .eq (.call "lr_cmp" [rcW 1056, .var "w"]) (.num 1#64)) [.assign "c" (.num 1#64)] [],
   .ite (.bin .eq (.var "c") (.num 1#64)) t f]

/-- The same with lr_bool(w + 1056) after the read. -/
def rcZB (st : Nat) (e0 e1 : Expr) (t f : List Stmt) : List Stmt :=
  [.assign "c" (.num 0#64), rcGet (rcW 1056) st e0 e1, .expr (.call "lr_bool" [rcW 1056]),
   .ite (.bin .eq (.call "lr_cmp" [rcW 1056, .var "w"]) (.num 1#64)) [.assign "c" (.num 1#64)] [],
   .ite (.bin .eq (.var "c") (.num 1#64)) t f]

/-- c = 0; get(w + 1056, st, e0, e1); lr_set(w + 1088, v); if lr_cmp(w + 1056, w + 1088) == 1 { c = 1 };
if c == 1 t f -/
def rcE (st : Nat) (e0 e1 : Expr) (v : Nat) (t f : List Stmt) : List Stmt :=
  [.assign "c" (.num 0#64), rcGet (rcW 1056) st e0 e1, rcSet (rcW 1088) v,
   .ite (.bin .eq (.call "lr_cmp" [rcW 1056, rcW 1088]) (.num 1#64)) [.assign "c" (.num 1#64)] [],
   .ite (.bin .eq (.var "c") (.num 1#64)) t f]

/-- policy_set[cell][e]: c = 0; get(w + 1056, st, e0, e1); get(w + 1088, 3, w + 1056, e);
lr_bool(w + 1088); lr_set(w + 1120, 1); if lr_cmp(w + 1088, w + 1120) == 1 { c = 1 }; if c == 1 t f -/
def rcM (st : Nat) (e0 e1 e : Expr) (t f : List Stmt) : List Stmt :=
  [.assign "c" (.num 0#64), rcGet (rcW 1056) st e0 e1, rcGet (rcW 1088) 3 (rcW 1056) e,
   .expr (.call "lr_bool" [rcW 1088]), rcSet (rcW 1120) 1,
   .ite (.bin .eq (.call "lr_cmp" [rcW 1088, rcW 1120]) (.num 1#64)) [.assign "c" (.num 1#64)] [],
   .ite (.bin .eq (.var "c") (.num 1#64)) t f]

/-- A check: c = 0; get(w + 1056, st, e0, e1); lr_set(w + 1088, v);
if lr_cmp(w + 1056, w + 1088) != code { c = 1 }; if c == 0 { return n } -/
def rcC (st : Nat) (e0 e1 : Expr) (v code n : Nat) : List Stmt :=
  [.assign "c" (.num 0#64), rcGet (rcW 1056) st e0 e1, rcSet (rcW 1088) v,
   .ite (.bin .ne (.call "lr_cmp" [rcW 1056, rcW 1088]) (.num (BitVec.ofNat 64 code))) [.assign "c" (.num 1#64)] [],
   .ite (.bin .eq (.var "c") (.num 0#64)) [.ret (some (.num (BitVec.ofNat 64 n)))] []]

/-- Pass: auth_out = 1, view_out = 0, admin_out = 0. -/
def rcP : List Stmt := [rcSet (rcW 1056) 1, rcPut 17 (rcW 1056), rcPut 18 (.var "w"), rcPut 19 (.var "w")]

/-- admin_out = the recovery authority of the receiver (the argument at a + 64). -/
def rcR : List Stmt :=
  rcE 12 (rcA 64) (.var "w") 1 [rcPut 19 (rcA 64)]
    (rcE 12 (rcA 64) (.var "w") 2 [rcGet (rcW 1056) 13 (rcA 64) (.var "w"), rcPut 19 (rcW 1056)] [rcPut 19 (.var "w")])

/-- Fail with reason v: auth_out = 0, view_out = v, then the recovery authority. -/
def rcF (v : Nat) : List Stmt := rcPut 17 (.var "w") :: rcSet (rcW 1056) v :: rcPut 18 (rcW 1056) :: rcR

/-- The type check of the cached type st (pre_t2 at cell 25). -/
def rcTC (st : Nat) : List Stmt :=
  rcE 25 (.var "w") (.var "w") 1 (rcC st (rcA 64) (.var "w") 1 2 2)
    (rcC st (rcA 64) (.var "w") 2 1 1 ++ rcC st (rcA 64) (.var "w") 1 2 7)

/-- The sender policy (is_authorized_simple(sender_policy_id, sender)). -/
def rcSnd : List Stmt :=
  rcZ 8 (rcA 64) (.var "w") (rcF 2)
    (rcE 8 (rcA 64) (.var "w") 1 rcP
      (rcM 8 (rcA 64) (.var "w") (rcA 32)
        (rcZ 9 (rcA 64) (.var "w") rcP (rcTC 9 ++ rcF 2))
        (rcZ 9 (rcA 64) (.var "w") (rcF 2) (rcTC 9 ++ rcP))))

/-- The whole body after the decls, before the final return. -/
def rcTop : List Stmt :=
  rcZB 7 (rcA 64) (.var "w") rcP
    (rcZ 10 (rcA 64) (.var "w") (rcF 1)
      (rcE 10 (rcA 64) (.var "w") 1 rcSnd
        (rcM 10 (rcA 64) (.var "w") (.var "a")
          (rcZ 11 (rcA 64) (.var "w") rcSnd (rcTC 11 ++ rcF 1))
          (rcZ 11 (rcA 64) (.var "w") (rcF 1) (rcTC 11 ++ rcSnd)))))

theorem rc_body : g0_tlg_tip403_registry_check_receive_policy.body =
    .decl "w" (.call "tlg_tip403_registry_ws" []) :: .decl "c" (.num 0#64) :: (rcTop ++ [.ret (some (.num 0#64))]) := rfl


/-- A key expression: it reads k in every op-body state. -/
def RcKeyE (E : Env) (σ : State) (w a : Word) (e : Expr) (k : Word) : Prop :=
  ∀ cv m cr, pe E e (bst σ w a cv m cr) = some (k, bst σ w a cv m cr)

/-- A key word: owned, outside the let-locals and scratch, so every op-body memory reads K there. -/
def RcKeyW {E : Env} (M : Mod E) (a : Word) (m1 : Mem) (k : Word) (K : Nat) : Prop :=
  (∀ x, k.toNat ≤ x → x < k.toNat + 32 → Own M.wb M.fl a.toNat x ∧ ¬ Scr M.wb x) ∧ W m1 k.toNat = K ∧
    InData E k.toNat 32

theorem RcKeyW.get {E : Env} {M : Mod E} {a : Word} {m1 m : Mem} {k : Word} {K : Nat} (h : RcKeyW M a m1 k K)
    (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) : W m k.toNat = K := by
  rw [hG.W h.1, h.2.1]

theorem rcE_w (E : Env) (σ : State) (w a : Word) : RcKeyE E σ w a (.var "w") w := by
  intro cv m cr
  simp only [bst]
  sx_red

theorem rcE_a (E : Env) (σ : State) (w a : Word) : RcKeyE E σ w a (.var "a") a := by
  intro cv m cr
  simp only [bst]
  sx_red

theorem rcE_ao (E : Env) (σ : State) (w a : Word) (k : Nat) (hk : a.toNat + k < 2 ^ 64) (hk' : k < 2 ^ 64) :
    RcKeyE E σ w a (rcA k) (a + BitVec.ofNat 64 k) := by
  intro cv m cr
  have h : a.toNat + (BitVec.ofNat 64 k).toNat < 2 ^ 64 := by
    rw [BitVec.toNat_ofNat, Nat.mod_eq_of_lt hk']; exact hk
  simp only [rcA, bst, pe, lookupLocal, beq_iff_eq, String.reduceEq, ite_true, ite_false, reduceCtorEq, or_self,
    binop_add_ok h]

theorem rcW_w {E : Env} (M : Mod E) (a : Word) (m1 : Mem) (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) :
    RcKeyW M a m1 M.w 0 := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  refine ⟨fun x h1 h2 => ?_, by rw [hw]; exact z1, ?_⟩
  · rw [hw] at h1 h2; simp only [Own, Scr]; omega
  · simp only [InData]; rw [hw]; omega

theorem rcW_a {E : Env} (M : Mod E) (a : Word) (m1 : Mem) (hA : Args M a.toNat) :
    RcKeyW M a m1 a (W m1 a.toNat) := by
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  refine ⟨fun x h1 h2 => ?_, rfl, ?_⟩
  · simp only [Own, Scr]; omega
  · simp only [InData]; omega

theorem rcW_ao {E : Env} (M : Mod E) (a : Word) (m1 : Mem) (hA : Args M a.toNat) (k : Nat) (hk : k + 32 ≤ 256) :
    RcKeyW M a m1 (a + BitVec.ofNat 64 k) (W m1 (a.toNat + k)) := by
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have ht : (a + BitVec.ofNat 64 k).toNat = a.toNat + k := toNat_add_lit _ _ (by omega)
  refine ⟨fun x h1 h2 => ?_, by rw [ht], ?_⟩
  · rw [ht] at h1 h2; simp only [Own, Scr]; omega
  · simp only [InData]; rw [ht]; omega

/-- What a branch of a block goes on to: its statements, then rest. -/
abbrev RcB (E : Env) (rest : List Stmt) (Q : Post Flow) : Post Flow :=
  Post.scope 3 (Post.seq (fun s => Wp E (.stmts rest) s Q) Q)

set_option maxHeartbeats 1000000 in
theorem rc_Z {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State}
    {T : Ledger.Store} {m1 m : Mem} {cv : Word} {cr : Bool}
    (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth)
    (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    (st : Nat) (hst : st < 2 ^ 64) {e0 e1 : Expr} {k0 k1 : Word} {K0 K1 : Nat}
    (he0 : RcKeyE E σ M.w a e0 k0) (he1 : RcKeyE E σ M.w a e1 k1)
    (hk0 : RcKeyW M a m1 k0 K0) (hk1 : RcKeyW M a m1 k1 K1)
    {t f rest : List Stmt} {Q : Post Flow}
    (ht : T.get (st, K0, K1) = 0 → ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts t) (bst σ M.w a 1 m' cr') (RcB E rest Q))
    (hf : T.get (st, K0, K1) ≠ 0 → ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts f) (bst σ M.w a 0 m' cr') (RcB E rest Q)) :
    Wp E (.stmts (rcZ st e0 e1 t f ++ rest)) (bst σ M.w a cv m cr) Q := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  have g0 := hk0.get hG
  have g1 := hk1.get hG
  unfold RcKeyE at he0 he1
  simp only [bst, RcB] at he0 he1 ht hf ⊢
  simp only [rcZ, rcW, rcGet, List.cons_append, List.nil_append]
  sx_step
  apply sx_expr_call'
  sx_red
  rw [he0 0#64 m cr]
  sx_red
  rw [he1 0#64 m cr]
  sx_red
  refine (H.get _ T _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, g0, g1, BitVec.toNat_ofNat, Nat.mod_eq_of_lt hst] at hW2
  rw [hw] at hF2
  have hG2 := Ag.word hG hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hG2.W (by t4_ag), z1]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW2, z2, cmpCode_zero]
  by_cases h : T.get (st, K0, K1) = 0
  · simp only [h, ite_true]
    repeat sx_step
    exact ht h m2 c2 hR2 hG2
  · simp only [h, ite_false]
    repeat sx_step
    exact hf h m2 c2 hR2 hG2


set_option maxHeartbeats 1000000 in
theorem rc_ZB {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State}
    {T : Ledger.Store} {m1 m : Mem} {cv : Word} {cr : Bool}
    (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth)
    (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    (st : Nat) (hst : st < 2 ^ 64) {e0 e1 : Expr} {k0 k1 : Word} {K0 K1 : Nat}
    (he0 : RcKeyE E σ M.w a e0 k0) (he1 : RcKeyE E σ M.w a e1 k1)
    (hk0 : RcKeyW M a m1 k0 K0) (hk1 : RcKeyW M a m1 k1 K1)
    {t f rest : List Stmt} {Q : Post Flow}
    (ht : T.get (st, K0, K1) = 0 → ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts t) (bst σ M.w a 1 m' cr') (RcB E rest Q))
    (hf : T.get (st, K0, K1) ≠ 0 → ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts f) (bst σ M.w a 0 m' cr') (RcB E rest Q)) :
    Wp E (.stmts (rcZB st e0 e1 t f ++ rest)) (bst σ M.w a cv m cr) Q := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  have g0 := hk0.get hG
  have g1 := hk1.get hG
  unfold RcKeyE at he0 he1
  simp only [bst, RcB] at he0 he1 ht hf ⊢
  simp only [rcZB, rcW, rcGet, List.cons_append, List.nil_append]
  sx_step
  apply sx_expr_call'
  sx_red
  rw [he0 0#64 m cr]
  sx_red
  rw [he1 0#64 m cr]
  sx_red
  refine (H.get _ T _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, g0, g1, BitVec.toNat_ofNat, Nat.mod_eq_of_lt hst] at hW2
  rw [hw] at hF2
  have hG2 := Ag.word hG hF2 (by omega)
  repeat sx_step
  refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m3, c3, rfl, hW3, hF3⟩
  g0_norm hW3
  g0_norm hF3
  simp only [Post.bind_ok']
  rw [hw] at hW3 hF3
  rw [hW2] at hW3
  have hR3 : H.Rel m3 T := H.frame _ _ _ hR2 (fun x hx => hF3 x (by simp only [Own] at hx; omega))
  have hG3 := Ag.word hG2 (fun x _ hx => hF3 x hx) (by omega)
  have z3 : W m3 M.wb = 0 := by rw [hG3.W (by t4_ag), z1]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW3, z3, cmpCode_zero]
  by_cases h : T.get (st, K0, K1) = 0
  · simp only [h, ite_true]
    repeat sx_step
    exact ht h m3 c3 hR3 hG3
  · simp only [h, ite_false, show ¬ ((1 : Nat) = 0) by decide]
    repeat sx_step
    exact hf h m3 c3 hR3 hG3

set_option maxHeartbeats 1000000 in
theorem rc_E {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State}
    {T : Ledger.Store} {m1 m : Mem} {cv : Word} {cr : Bool}
    (hA : Args M a.toNat) (hdep : σ.depth + 6 ≤ maxDepth)
    (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    (st : Nat) (hst : st < 2 ^ 64) {e0 e1 : Expr} {k0 k1 : Word} {K0 K1 : Nat}
    (he0 : RcKeyE E σ M.w a e0 k0) (he1 : RcKeyE E σ M.w a e1 k1)
    (hk0 : RcKeyW M a m1 k0 K0) (hk1 : RcKeyW M a m1 k1 K1) (v : Nat) (hv : v < 2 ^ 64)
    {t f rest : List Stmt} {Q : Post Flow}
    (ht : T.get (st, K0, K1) = v → ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts t) (bst σ M.w a 1 m' cr') (RcB E rest Q))
    (hf : T.get (st, K0, K1) ≠ v → ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts f) (bst σ M.w a 0 m' cr') (RcB E rest Q)) :
    Wp E (.stmts (rcE st e0 e1 v t f ++ rest)) (bst σ M.w a cv m cr) Q := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  have g0 := hk0.get hG
  have g1 := hk1.get hG
  unfold RcKeyE at he0 he1
  simp only [bst, RcB] at he0 he1 ht hf ⊢
  simp only [rcE, rcW, rcGet, rcSet, List.cons_append, List.nil_append]
  sx_step
  apply sx_expr_call'
  sx_red
  rw [he0 0#64 m cr]
  sx_red
  rw [he1 0#64 m cr]
  sx_red
  refine (H.get _ T _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, g0, g1, BitVec.toNat_ofNat, Nat.mod_eq_of_lt hst] at hW2
  rw [hw] at hF2
  have hG2 := Ag.word hG hF2 (by omega)
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m3, c3, rfl, hW3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hW3
  g0_norm hF3
  rw [hw] at hW3 hF3
  have hR3 : H.Rel m3 T := H.frame _ _ _ hR2 (fun x hx => hF3 x (by simp only [Own] at hx; omega))
  have hG3 := Ag.word hG2 (fun x _ hx => hF3 x hx) (by omega)
  have v3 : W m3 (M.wb + 1056) = T.get (st, K0, K1) := by rw [W_congr fun x h1 h2 => hF3 x (by omega), hW2]
  replace hW3 : W m3 (M.wb + 1088) = v := by simpa [Nat.mod_eq_of_lt hv] using hW3
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, v3, hW3]
  by_cases h : T.get (st, K0, K1) = v
  · simp only [t4_cmp_eq_one, h, ite_true]
    repeat sx_step
    exact ht h m3 c3 hR3 hG3
  · simp only [t4_cmp_eq_one, h, ite_false]
    repeat sx_step
    exact hf h m3 c3 hR3 hG3



set_option maxHeartbeats 1000000 in
theorem rc_M {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State}
    {T : Ledger.Store} {m1 m : Mem} {cv : Word} {cr : Bool}
    (hA : Args M a.toNat) (hdep : σ.depth + 6 ≤ maxDepth)
    (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    (st : Nat) (hst : st < 2 ^ 64) {e0 e1 e : Expr} {k0 k1 k : Word} {K0 K1 K : Nat}
    (he0 : RcKeyE E σ M.w a e0 k0) (he1 : RcKeyE E σ M.w a e1 k1) (he : RcKeyE E σ M.w a e k)
    (hk0 : RcKeyW M a m1 k0 K0) (hk1 : RcKeyW M a m1 k1 K1) (hk : RcKeyW M a m1 k K)
    {t f rest : List Stmt} {Q : Post Flow}
    (ht : T.get (3, T.get (st, K0, K1), K) ≠ 0 → ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts t) (bst σ M.w a 1 m' cr') (RcB E rest Q))
    (hf : T.get (3, T.get (st, K0, K1), K) = 0 → ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts f) (bst σ M.w a 0 m' cr') (RcB E rest Q)) :
    Wp E (.stmts (rcM st e0 e1 e t f ++ rest)) (bst σ M.w a cv m cr) Q := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  have g0 := hk0.get hG
  have g1 := hk1.get hG
  unfold RcKeyE at he0 he1 he
  simp only [bst, RcB] at he0 he1 he ht hf ⊢
  simp only [rcM, rcW, rcGet, rcSet, List.cons_append, List.nil_append]
  sx_step
  apply sx_expr_call'
  sx_red
  rw [he0 0#64 m cr]
  sx_red
  rw [he1 0#64 m cr]
  sx_red
  refine (H.get _ T _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, g0, g1, BitVec.toNat_ofNat, Nat.mod_eq_of_lt hst] at hW2
  rw [hw] at hF2
  have hG2 := Ag.word hG hF2 (by omega)
  have gk := hk.get hG2
  apply sx_expr_call'
  sx_red
  rw [he 0#64 m2 c2]
  sx_red
  refine (H.get _ T _ _ _ _ hR2 ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hW3, hF3⟩
  g0_norm hW3
  g0_norm hF3
  simp only [Post.bind_ok']
  rw [hw, hW2, gk] at hW3
  rw [hw] at hF3
  have hG3 := Ag.word hG2 hF3 (by omega)
  repeat sx_step
  refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m4, c4, rfl, hW4, hF4⟩
  g0_norm hW4
  g0_norm hF4
  simp only [Post.bind_ok']
  rw [hw] at hW4 hF4
  rw [hW3] at hW4
  have hR4 : H.Rel m4 T := H.frame _ _ _ hR3 (fun x hx => hF4 x (by simp only [Own] at hx; omega))
  have hG4 := Ag.word hG3 (fun x _ hx => hF4 x hx) (by omega)
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m5, c5, rfl, hW5, hF5⟩
  simp only [Post.bind_ok']
  g0_norm hW5
  g0_norm hF5
  rw [hw] at hW5 hF5
  have hR5 : H.Rel m5 T := H.frame _ _ _ hR4 (fun x hx => hF5 x (by simp only [Own] at hx; omega))
  have hG5 := Ag.word hG4 (fun x _ hx => hF5 x hx) (by omega)
  have v5 : W m5 (M.wb + 1088) = if T.get (3, T.get (st, K0, K1), K) = 0 then 0 else 1 := by
    rw [W_congr fun x h1 h2 => hF5 x (by omega), hW4]
  replace hW5 : W m5 (M.wb + 1120) = 1 := by simpa using hW5
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, v5, hW5]
  by_cases h : T.get (3, T.get (st, K0, K1), K) = 0
  · simp only [t4_cmp_eq_one, h, ite_true, show ¬ ((0 : Nat) = 1) by decide, ite_false]
    repeat sx_step
    exact hf h m5 c5 hR5 hG5
  · simp only [t4_cmp_eq_one, h, ite_false, ite_true]
    repeat sx_step
    exact ht h m5 c5 hR5 hG5

set_option maxHeartbeats 1000000 in
theorem rc_C {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State}
    {T : Ledger.Store} {m1 m : Mem} {cv : Word} {cr : Bool}
    (hA : Args M a.toNat) (hdep : σ.depth + 6 ≤ maxDepth)
    (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    (st : Nat) (hst : st < 2 ^ 64) {e0 e1 : Expr} {k0 k1 : Word} {K0 K1 : Nat}
    (he0 : RcKeyE E σ M.w a e0 k0) (he1 : RcKeyE E σ M.w a e1 k1)
    (hk0 : RcKeyW M a m1 k0 K0) (hk1 : RcKeyW M a m1 k1 K1) (v code n : Nat) (hv : v < 2 ^ 64)
    (P : Prop) [Decidable P] (hc : cmpCode (T.get (st, K0, K1)) v ≠ BitVec.ofNat 64 code ↔ P)
    {rest : List Stmt} {Q : Post Flow}
    (hno : ¬ P → ∀ m' cr', H.Rel m' T → Q (.ok (.ret (BitVec.ofNat 64 n))) (bst σ M.w a 0 m' cr'))
    (hyes : P → ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts rest) (bst σ M.w a 1 m' cr') Q) :
    Wp E (.stmts (rcC st e0 e1 v code n ++ rest)) (bst σ M.w a cv m cr) Q := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  have g0 := hk0.get hG
  have g1 := hk1.get hG
  unfold RcKeyE at he0 he1
  simp only [bst] at he0 he1 hno hyes ⊢
  simp only [rcC, rcW, rcGet, rcSet, List.cons_append, List.nil_append]
  sx_step
  apply sx_expr_call'
  sx_red
  rw [he0 0#64 m cr]
  sx_red
  rw [he1 0#64 m cr]
  sx_red
  refine (H.get _ T _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, g0, g1, BitVec.toNat_ofNat, Nat.mod_eq_of_lt hst] at hW2
  rw [hw] at hF2
  have hG2 := Ag.word hG hF2 (by omega)
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m3, c3, rfl, hW3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hW3
  g0_norm hF3
  rw [hw] at hW3 hF3
  have hR3 : H.Rel m3 T := H.frame _ _ _ hR2 (fun x hx => hF3 x (by simp only [Own] at hx; omega))
  have hG3 := Ag.word hG2 (fun x _ hx => hF3 x hx) (by omega)
  have v3 : W m3 (M.wb + 1056) = T.get (st, K0, K1) := by rw [W_congr fun x h1 h2 => hF3 x (by omega), hW2]
  replace hW3 : W m3 (M.wb + 1088) = v := by simpa [Nat.mod_eq_of_lt hv] using hW3
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, v3, hW3]
  simp only [ne_eq] at hc
  by_cases h : P
  · simp only [hc.2 h, not_false_eq_true, ite_true]
    repeat sx_step
    exact hyes h m3 c3 hR3 hG3
  · have h' : cmpCode (T.get (st, K0, K1)) v = BitVec.ofNat 64 code := Classical.byContradiction fun h2 => h (hc.1 h2)
    simp only [h', not_true_eq_false, ite_false]
    repeat sx_step
    exact hno h m3 c3 hR3


/-- The three answers after a pass or a block. -/
def rcFin (T : Ledger.Store) (au vo ad : Nat) : Ledger.Store :=
  ((T.set (17, 0, 0) au).set (18, 0, 0) vo).set (19, 0, 0) ad

/-- The recovery authority of receiver A2: itself, the stored address, or zero. -/
def rcRec (T : Ledger.Store) (A2 : Nat) : Nat :=
  if T.get (12, A2, 0) = 1 then A2 else if T.get (12, A2, 0) = 2 then T.get (13, A2, 0) else 0

theorem rc_nil {E : Env} {l : List Stmt} {s : State} {Q : Post Flow} (h : Wp E (.stmts (l ++ [])) s Q) :
    Wp E (.stmts l) s Q := by simpa using h

set_option maxHeartbeats 1000000 in
theorem rc_P {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State}
    {T : Ledger.Store} {m1 m : Mem} {cv : Word} {cr : Bool}
    (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth)
    (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    {rest : List Stmt} {Q : Post Flow}
    (hK : ∀ m' cr', H.Rel m' (rcFin T 1 0 0) → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts rest) (bst σ M.w a cv m' cr') Q) :
    Wp E (.stmts (rcP ++ rest)) (bst σ M.w a cv m cr) Q := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  simp only [bst, rcFin] at hK ⊢
  simp only [rcP, rcW, rcPut, rcSet, List.cons_append, List.nil_append]
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m3, c3, rfl, hW3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hW3
  g0_norm hF3
  rw [hw] at hW3 hF3
  have hR3 : H.Rel m3 T := H.frame _ _ _ hR (fun x hx => hF3 x (by simp only [Own] at hx; omega))
  have hG3 := Ag.word hG (fun x _ hx => hF3 x hx) (by omega)
  replace hW3 : W m3 (M.wb + 1056) = 1 := by simpa using hW3
  have z3 : W m3 M.wb = 0 := by rw [hG3.W (by t4_ag), z1]
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR3 ?_ ?_).mono ?_
  · t4_side
  · intro _; g0_norm_goal; rw [hw, hW3]; decide
  rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hF4⟩
  g0_norm hR4
  simp only [Post.bind_ok']
  rw [hw, z3, hW3] at hR4
  have hG4 := hG3.keep hF4
  have z4 : W m4 M.wb = 0 := by rw [hG4.W (by t4_ag), z1]
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR4 ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, m5, c5, rfl, hR5, hF5⟩
  g0_norm hR5
  simp only [Post.bind_ok']
  rw [hw, z4] at hR5
  have hG5 := hG4.keep hF5
  have z5 : W m5 M.wb = 0 := by rw [hG5.W (by t4_ag), z1]
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR5 ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, m6, c6, rfl, hR6, hF6⟩
  g0_norm hR6
  simp only [Post.bind_ok']
  rw [hw, z5] at hR6
  have hG6 := hG5.keep hF6
  repeat sx_step
  exact hK m6 c6 hR6 hG6


set_option maxHeartbeats 1000000 in
/-- put(19, w, w, e) where e reads a word holding V, then on to rest. -/
theorem rc_put19 {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State}
    {T : Ledger.Store} {m1 m : Mem} {cv : Word} {cr : Bool}
    (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth)
    (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    {e : Expr} {k : Word} {V : Nat} (he : RcKeyE E σ M.w a e k) (hV : W m k.toNat = V)
    {rest : List Stmt} {Q : Post Flow}
    (hK : ∀ m' cr', H.Rel m' (T.set (19, 0, 0) V) → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts rest) (bst σ M.w a cv m' cr') Q) :
    Wp E (.stmts (rcPut 19 e :: rest)) (bst σ M.w a cv m cr) Q := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  have z := hG.W (p := M.wb) (by t4_ag)
  rw [z1] at z
  unfold RcKeyE at he
  simp only [bst] at he hK ⊢
  simp only [rcPut]
  apply sx_expr_call'
  sx_red
  rw [he cv m cr]
  sx_red
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, m6, c6, rfl, hR6, hF6⟩
  g0_norm hR6
  simp only [Post.bind_ok']
  rw [hw, z, hV] at hR6
  exact hK m6 c6 hR6 (hG.keep hF6)

set_option maxHeartbeats 1000000 in
theorem rc_R {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State}
    {T : Ledger.Store} {m1 m : Mem} {cv : Word} {cr : Bool}
    (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth)
    (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) {A2 : Nat} (hx2 : W m1 (a.toNat + 64) = A2)
    {rest : List Stmt} {Q : Post Flow}
    (hK : ∀ m' cr' cv', H.Rel m' (T.set (19, 0, 0) (rcRec T A2)) → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts rest) (bst σ M.w a cv' m' cr') Q) :
    Wp E (.stmts (rcR ++ rest)) (bst σ M.w a cv m cr) Q := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := id hA
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  have kw := rcW_w M a m1 hA z1
  have ew := rcE_w E σ M.w a
  have k64 : RcKeyW M a m1 (a + BitVec.ofNat 64 64) A2 := hx2 ▸ rcW_ao M a m1 hA 64 (by decide)
  have e64 := rcE_ao E σ M.w a 64 (by omega) (by decide)
  unfold rcR
  refine rc_E M H hA hdep hR hG 12 (by decide) e64 ew k64 kw 1 (by decide) ?_ ?_
  · intro h m' cr' hR' hG'
    refine rc_put19 M H hA z1 hdep hR' hG' e64 (k64.get hG') ?_
    intro m'' cr'' hR'' hG''
    have hr : rcRec T A2 = A2 := by simp only [rcRec, h, ite_true]
    exact sx_nil (hK m'' cr'' _ (by rw [hr]; exact hR'') hG'')
  · intro h m' cr' hR' hG'
    refine rc_nil (rc_E M H hA hdep hR' hG' 12 (by decide) e64 ew k64 kw 2 (by decide) ?_ ?_)
    · intro h2 m2 cr2 hR2 hG2
      have hwd : InData E M.wb 1216 := M.data
      have hfd : InData E M.fl 8 := M.dataF
      have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
      obtain ⟨hf1, hf2, hf3⟩ := hfd
      have g0 := k64.get hG2
      have g1 := kw.get hG2
      have he0 := e64
      have he1 := ew
      unfold RcKeyE at he0 he1
      simp only [bst] at he0 he1 ⊢
      simp only [rcGet, rcW]
      apply sx_expr_call'
      sx_red
      try rw [he0 _ m2 cr2]
      try sx_red
      try rw [he1 _ m2 cr2]
      try sx_red
      refine (H.get _ _ _ _ _ _ hR2 ?_ ?_ ?_).mono ?_
      · t4_side
      · t4_side
      · t4_side
      rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hW3, hF3⟩
      g0_norm hW3
      g0_norm hF3
      simp only [Post.bind_ok']
      try rw [hw] at hW3
      rw [t4_arg hG2 hj1 64 (by decide), hx2, t4_z hG2, z1] at hW3
      rw [hw] at hF3
      have hG3 := Ag.word hG2 hF3 (by omega)
      have hV : W m3 (M.w + BitVec.ofNat 64 1056).toNat = T.get (13, A2, 0) := by
        g0_norm_goal; rw [hw]; exact hW3
      have e1056 : RcKeyE E σ M.w a (rcW 1056) (M.w + BitVec.ofNat 64 1056) := by
        intro cv0 m0 cr0
        simp only [rcW, bst, pe, lookupLocal, beq_iff_eq, String.reduceEq, ite_true, ite_false, reduceCtorEq, or_self,
          binop_add_ok (show M.w.toNat + (BitVec.ofNat 64 1056).toNat < 2 ^ 64 by (try rw [hw]); (try rw [BitVec.toNat_ofNat]); omega)]
      refine rc_put19 M H hA z1 hdep hR3 hG3 e1056 hV ?_
      intro m'' cr'' hR'' hG''
      have hr : rcRec T A2 = T.get (13, A2, 0) := by simp [rcRec, h2]
      exact sx_nil (sx_nil (hK m'' cr'' _ (by rw [hr]; exact hR'') hG''))
    · intro h2 m2 cr2 hR2 hG2
      refine rc_put19 M H hA z1 hdep hR2 hG2 ew (kw.get hG2) ?_
      intro m'' cr'' hR'' hG''
      have hr : rcRec T A2 = 0 := by simp only [rcRec, h, h2, ite_false]
      exact sx_nil (sx_nil (hK m'' cr'' _ (by rw [hr]; exact hR'') hG''))


set_option maxHeartbeats 1000000 in
theorem rc_F {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State}
    {T : Ledger.Store} {m1 m : Mem} {cv : Word} {cr : Bool}
    (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth)
    (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) (v : Nat) (hv : v < 2 ^ 64)
    {A2 : Nat} (hx2 : W m1 (a.toNat + 64) = A2)
    {rest : List Stmt} {Q : Post Flow}
    (hK : ∀ m' cr' cv', H.Rel m' (rcFin T 0 v (rcRec T A2)) → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts rest) (bst σ M.w a cv' m' cr') Q) :
    Wp E (.stmts (rcF v ++ rest)) (bst σ M.w a cv m cr) Q := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := id hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  have z : W m M.wb = 0 := by rw [hG.W (by t4_ag), z1]
  simp only [rcF, rcW, rcPut, rcSet, List.cons_append]
  simp only [bst]
  apply sx_expr_call'
  sx_red
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro _; g0_norm_goal; rw [hw, z]; decide
  rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hF4⟩
  g0_norm hR4
  simp only [Post.bind_ok']
  rw [hw, z] at hR4
  have hG4 := hG.keep hF4
  apply sx_expr_call'
  sx_red
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m3, c3, rfl, hW3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hW3
  g0_norm hF3
  rw [hw] at hW3 hF3
  have hR3 := H.frame _ _ _ hR4 (fun x hx => hF3 x (by simp only [Own] at hx; omega))
  have hG3 := Ag.word hG4 (fun x _ hx => hF3 x hx) (by omega)
  replace hW3 : W m3 (M.wb + 1056) = v := by simpa [Nat.mod_eq_of_lt hv] using hW3
  have z3 : W m3 M.wb = 0 := by rw [hG3.W (by t4_ag), z1]
  apply sx_expr_call'
  sx_red
  refine (H.put _ _ _ _ _ _ hR3 ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨r, rfl⟩, m5, c5, rfl, hR5, hF5⟩
  g0_norm hR5
  simp only [Post.bind_ok']
  rw [hw, z3, hW3] at hR5
  have hG5 := hG3.keep hF5
  refine rc_R M H hA z1 hdep hR5 hG5 hx2 ?_
  intro m' cr' cv' hR' hG'
  have e : rcRec ((T.set (17, 0, 0) 0).set (18, 0, 0) v) A2 = rcRec T A2 := by
    simp [rcRec, Ledger.Store.get_set]
  rw [e] at hR'
  exact hK m' cr' cv' hR' hG'

end Gen0.T403

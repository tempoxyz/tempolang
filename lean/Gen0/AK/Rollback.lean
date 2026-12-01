/-
  gen0's account_keychain rollback ops (update_spending_limit and get_remaining_limit) refine their
  ledger ops in OpPostRB's sense (Gen0/AK/Journal.lean), as fee_manager_node's burn and mint do
  (Gen0/FMN/Rollback.lean, whose steps this file copies for this module's host).

  The ledger side of each op is a closed form (rk_grl_run, rk_usl_run), proved apart from the code
  by evaluating the ledger statement by statement (rk_run). Where the code's branches join,
  rk_join carries an invariant over the join, so the rest of the op is proved once.
-/
import Gen0.AK.Journal
import Gen0.AK.Admin

set_option linter.unusedSimpArgs false
set_option linter.unusedVariables false

namespace Gen0.AK
open Tl0
open Gen0.T20N (lr_copy_spec lr_iszero_spec)

local notation "rkM" => (115792089237316195423570985008687907853269984665640564039457584007913129639935 : Nat)
local notation "rkU" => (340282366920938463463374607431768211455 : Nat)

theorem rk_cmp_eq_one (x y : Nat) : cmpCode x y = 1#64 ↔ x = y := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]; omega
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]

theorem rk_cmp_ne_one (x y : Nat) : cmpCode x y ≠ 1#64 ↔ x ≠ y := by
  rw [ne_eq, rk_cmp_eq_one]

theorem rk_cmp_eq_zero (x y : Nat) : cmpCode x y = 0#64 ↔ x < y := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]
  · by_cases h2 : x = y
    · simp [h1, h2]
    · simp [h1, h2]

theorem rk_cmp_ne_two (x y : Nat) : cmpCode x y ≠ 2#64 ↔ x ≤ y := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]; omega
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]; omega

theorem rk_rev {E : Env} {O : Nat → Prop} {H : Host E O} {r : Ledger.Outcome × Ledger.Store} (n : String)
    {ret : Word} {m : Mem} {S' : Ledger.Store}
    (h : r.1 = .stop (.revert n)) (he : errCode n = some ret) (hR : H.Rel m S') : MatchesRB H r ret m := by
  obtain ⟨o, s⟩ := r
  simp only at h
  subst h
  exact ⟨he, S', hR⟩

theorem rk_ok {E : Env} {O : Nat → Prop} {H : Host E O} {r : Ledger.Outcome × Ledger.Store} {m : Mem}
    {S' : Ledger.Store} (h : r = (.ok, S')) (hR : H.Rel m S') : MatchesRB H r 0 m := by
  subst h
  exact ⟨rfl, hR⟩

/-- A join: run pre to an invariant, then the rest from any state in it. -/
theorem rk_join {E : Env} {pre rest : List Stmt} {σ : State} {Q : Post Flow} (I : State → Prop)
    (h1 : Wp E (.stmts pre) σ (fun fl s => (fl = .ok .normal ∧ I s) ∨ (fl ≠ .ok .normal ∧ Q fl s)))
    (h2 : ∀ s, I s → Wp E (.stmts rest) s Q) : Wp E (.stmts (pre ++ rest)) σ Q := by
  induction pre generalizing σ with
  | nil =>
    rw [wp_nil] at h1
    rcases h1 with ⟨-, h⟩ | ⟨h, -⟩
    · exact h2 _ h
    · exact absurd rfl h
  | cons st pre ih =>
    rw [List.cons_append, wp_seq]
    rw [wp_seq] at h1
    refine h1.mono fun o s ho => ?_
    rcases o with fl | x
    · cases fl with
      | normal => exact ih ho
      | _ =>
        simp only [Post.seq, Post.bind] at ho ⊢
        rcases ho with ⟨h, -⟩ | ⟨-, h⟩
        · exact absurd h (by simp)
        · exact h
    · simp only [Post.seq, Post.bind] at ho ⊢
      rcases ho with ⟨h, -⟩ | ⟨-, h⟩
      · exact absurd h (by simp)
      · exact h

/-- runOp's last step, kept out of simp's match reduction. -/
def rk_res (S : Ledger.Store) : Except Ledger.Stop Ledger.Ctx → Ledger.Outcome × Ledger.Store
  | .ok c => (.ok, c.store)
  | .error e => (.stop e, S)

theorem rk_res_ok (S : Ledger.Store) (c : Ledger.Ctx) : rk_res S (.ok c) = (.ok, c.store) := rfl
theorem rk_res_err (S : Ledger.Store) (e : Ledger.Stop) : rk_res S (.error e) = (.stop e, S) := rfl

/-! The ledger's statements as rewrite steps that never leave execB applied to a context. -/

theorem rk_runOp (sp : Ledger.Spec) (o : Ledger.Op) (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp sp o args arrs S =
      rk_res S (Except.bind (.ok { store := S, args, locs := fun _ => 0, arrs, writes := 0 }) (Ledger.execB sp.u128 o.body)) := by
  simp only [Ledger.runOp]
  split <;> simp_all [rk_res, Except.bind]

theorem rk_step (u : Nat → Bool) (s : Ledger.Stmt) (rest : List Ledger.Stmt) (c : Ledger.Ctx) :
    Except.bind (.ok c) (Ledger.execB u (s :: rest)) = Except.bind (Ledger.execS u s c) (Ledger.execB u rest) := by
  simp only [Except.bind, Ledger.execB]; rfl

theorem rk_stop (u : Nat → Bool) (c : Ledger.Ctx) : Except.bind (.ok c) (Ledger.execB u []) = .ok c := by
  simp only [Except.bind, Ledger.execB]

theorem rk_err (e : Ledger.Stop) (f : Ledger.Ctx → Except Ledger.Stop Ledger.Ctx) :
    Except.bind (.error e) f = .error e := rfl

theorem rk_req (u : Nat → Bool) (cs : List Ledger.Atom) (n : String) (c : Ledger.Ctx) :
    Ledger.execS u (.require cs n) c = (Ledger.evalCond c cs >>= fun ok => if ok then .ok c else .error (.revert n)) := by
  simp only [Ledger.execS]

theorem rk_letL (u : Nat → Bool) (i : Nat) (e : Ledger.Expr) (c : Ledger.Ctx) :
    Ledger.execS u (.letL i e) c = (c.eval e >>= fun v => .ok { c with locs := Ledger.upd c.locs i v }) := by
  simp only [Ledger.execS]

theorem rk_asg (u : Nat → Bool) (st : Nat) (k0 k1 : Ledger.Expr) (aop : Ledger.AOp) (e : Ledger.Expr) (c : Ledger.Ctx) :
    Ledger.execS u (.assign st k0 k1 aop e) c = Ledger.assignStep u st k0 k1 aop e c := by
  simp only [Ledger.execS]

theorem rk_ite (u : Nat → Bool) (cs : List Ledger.Atom) (t f : List Ledger.Stmt) (c : Ledger.Ctx) :
    Ledger.execS u (.ite cs t f) c = (Ledger.evalCond c cs >>= fun ok =>
      if ok then Except.bind (.ok c) (Ledger.execB u t) else Except.bind (.ok c) (Ledger.execB u f)) := by
  simp only [Ledger.execS, Except.bind]

theorem rk_bind_ok' {ε α β : Type} (a : α) (f : α → Except ε β) : (Except.ok a >>= f) = f a := rfl
theorem rk_bind_err' {ε α β : Type} (e : ε) (f : α → Except ε β) : (Except.error e >>= f) = .error e := rfl


/-! Word bookkeeping for one step, at workspace offsets given as numbers. -/

theorem rk_Wo {wb fl an k j : Nat} {m m' : Mem}
    (hF : ∀ x, Own wb fl an x → (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (h : j + 32 ≤ k ∨ k + 32 ≤ j) (hj : j + 32 ≤ 1344) : W m' (wb + j) = W m (wb + j) :=
  W_congr fun x h1 h2 => hF x (Or.inl ⟨by omega, by omega⟩) (by omega)

theorem rk_Wf {wb k j : Nat} {m m' : Mem} (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (h : j + 32 ≤ k ∨ k + 32 ≤ j) : W m' (wb + j) = W m (wb + j) :=
  W_congr fun x h1 h2 => hF x (by omega)

theorem rk_Wk {wb fl an j : Nat} {m m' : Mem} (hF : ∀ x, Own wb fl an x → m' x = m x) (hj : j + 32 ≤ 1344) :
    W m' (wb + j) = W m (wb + j) :=
  W_congr fun x h1 h2 => hF x (Or.inl ⟨by omega, by omega⟩)

theorem rk_rel {E : Env} {wb fl an k : Nat} (H : Host E (Own wb fl an)) {m m' : Mem} {S : Ledger.Store}
    (hR : H.Rel m S) (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x) (hk : k + 32 ≤ 1344) :
    H.Rel m' S :=
  H.frame _ _ _ hR fun x hx => hF x (by simp only [Own] at hx; omega)

theorem rk_ag {wb fl an k : Nat} {m0 m m' : Mem} (hA : Ag (Own wb fl an) wb m0 m)
    (hF : ∀ x, Own wb fl an x → (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (hk : (32 ≤ k ∧ k + 32 ≤ 544) ∨ (1056 ≤ k ∧ k + 32 ≤ 1344)) : Ag (Own wb fl an) wb m0 m' :=
  Ag.word hA hF (by omega)

theorem rk_agf {wb fl an k : Nat} {m0 m m' : Mem} (hA : Ag (Own wb fl an) wb m0 m)
    (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (hk : (32 ≤ k ∧ k + 32 ≤ 544) ∨ (1056 ≤ k ∧ k + 32 ≤ 1344)) : Ag (Own wb fl an) wb m0 m' :=
  Ag.word hA (fun x _ hx => hF x hx) (by omega)

/-- Close a join's fall-through with its invariant. -/
syntax "rk_inv " term : tactic
macro_rules
  | `(tactic| rk_inv $t) => `(tactic| first
    | exact Or.inl $t
    | exact Or.inl ⟨rfl, $t⟩
    | exact $t)

/-- The ledger's run, evaluated statement by statement. -/
syntax "rk_run" : tactic
macro_rules
  | `(tactic| rk_run) => `(tactic| simp [rk_runOp, rk_res_ok, rk_res_err, op_get_remaining_limit, op_update_spending_limit, List.drop_succ_cons, List.drop_zero, ↓rk_step, ↓rk_stop,
      rk_err, rk_req, rk_letL, rk_asg, rk_ite, rk_bind_ok', rk_bind_err',
      Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.assignStep, Ledger.AOp.apply, Ledger.Cmp.holds,
      Ledger.upd, u128_account_keychain, Ledger.W256, Ledger.Store.get_set, *])

/-- get_remaining_limit's tail from the store S2 after its max check: out_exp, and max past the
period's end. -/
def rk_grlT (S2 : Ledger.Store) (TS NE PEND MX : Nat) : Ledger.Outcome × Ledger.Store :=
  if TS < PEND then (.ok, S2.set (3, 0, 0) PEND) else (.ok, (S2.set (3, 0, 0) NE).set (2, 0, 0) MX)

/-- The ledger's get_remaining_limit: the store after its writes (it never reverts). -/
def rk_grl (S : Ledger.Store) (A1 T2 T3 T7 TS NE EXP RVK REM PER PEND MX : Nat) : Ledger.Outcome × Ledger.Store :=
  if T2 = 1 then (.ok, (((S.set (2, 0, 0) 0).set (3, 0, 0) 0).set (2, 0, 0) REM))
  else if T3 = 1 then
    (if RVK = 0 ∧ EXP ≠ 0 then (.ok, (((S.set (2, 0, 0) 0).set (3, 0, 0) 0).set (2, 0, 0) REM))
     else (.ok, ((S.set (2, 0, 0) 0).set (3, 0, 0) 0)))
  else if A1 ≠ 0 ∧ RVK = 0 ∧ EXP ≠ 0 ∧ TS < EXP then
    (if T3 = 0 ∧ PER ≠ 0 then
      rk_grlT (if T7 = 0 ∧ REM = rkM then
          ((((S.set (2, 0, 0) 0).set (3, 0, 0) 0).set (2, 0, 0) REM).set (2, 0, 0) 0)
        else (((S.set (2, 0, 0) 0).set (3, 0, 0) 0).set (2, 0, 0) REM)) TS NE PEND MX
     else (.ok, (((S.set (2, 0, 0) 0).set (3, 0, 0) 0).set (2, 0, 0) REM)))
  else (.ok, ((S.set (2, 0, 0) 0).set (3, 0, 0) 0))

theorem rk_grl_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store)
    (A0 A1 A2 A3 T2 T3 T7 TS NE EXP RVK REM PER PEND MX : Nat)
    (hx0 : args 0 = A0) (hx1 : args 1 = A1) (hx2 : args 2 = A2) (hx3 : args 3 = A3)
    (h28 : S.get (28, 0, 0) = T2) (h29 : S.get (29, 0, 0) = T3) (h31 : S.get (31, 0, 0) = T7)
    (h25 : S.get (25, 0, 0) = TS) (h27 : S.get (27, 0, 0) = NE) (h6 : S.get (6, A0, A1) = EXP)
    (h8 : S.get (8, A0, A1) = RVK) (h10 : S.get (10, A3, A2) = REM) (h12 : S.get (12, A3, A2) = PER)
    (h13 : S.get (13, A3, A2) = PEND) (h11 : S.get (11, A3, A2) = MX) :
    Ledger.runOp Ledger.Specs.account_keychain op_get_remaining_limit args arrs S =
      rk_grl S A1 T2 T3 T7 TS NE EXP RVK REM PER PEND MX := by
  unfold rk_grl rk_grlT
  by_cases k1 : T2 = 1
  · rk_run
  by_cases k2 : T3 = 1
  · by_cases k3 : RVK = 0 <;> by_cases k4 : EXP = 0 <;> rk_run
  by_cases k3 : A1 = 0
  · rk_run
  by_cases k4 : RVK = 0
  case neg => rk_run
  by_cases k5 : EXP = 0
  · rk_run
  by_cases k6 : TS < EXP
  case neg => rk_run
  by_cases k7 : T3 = 0
  case neg => rk_run
  by_cases k8 : PER = 0
  · rk_run
  by_cases k9 : T7 = 0 <;> by_cases k10 : REM = rkM <;> by_cases k11 : TS < PEND <;> rk_run


/-- Close a return inside a join's first part. -/
syntax "rk_ret " term : tactic
macro_rules
  | `(tactic| rk_ret $t) => `(tactic| first
    | exact $t
    | exact Or.inr ⟨by simp, $t⟩
    | exact Or.inr ⟨by simp, Or.inr ⟨by simp, $t⟩⟩)

/-- The failing admin check's return, as a rollback op's OpPostRB sees it. -/
theorem rk_admin_ret {E : Env} {O : Nat → Prop} {H : Host E O} {σ : State} {S : Ledger.Store} {o : Ledger.Op}
    {rest : List Ledger.Stmt} (hb : o.body = adminL ++ rest) {args : Nat → Nat} {arrs : Nat → List Nat}
    {w a cv : Word} {m : Mem} {cr : Bool} (hR : H.Rel m S) (hn : ¬ AdminOK S (args 0)) :
    Post.leave σ (OpPostRB H σ (Ledger.runOp Ledger.Specs.account_keychain o args arrs S)) (.ok (.ret 1))
      (bst σ w a cv m cr) := by
  rw [runOp_admin_rev hb args arrs S hn]
  exact ⟨1, m, cr, rfl, rfl, rfl, S, hR⟩

/-- update_spending_limit's store after its key write: enforce set (and admin cleared from T14)
when it was not set. -/
def rk_uslB (S : Ledger.Store) (A0 A1 T14 ENF : Nat) : Ledger.Store :=
  if ENF = 0 then (if T14 = 1 then S.set (7, A0, A1) 1 else (S.set (7, A0, A1) 1).set (9, A0, A1) 0) else S

/-- Its tail from the store Sb after the key write: the row's remaining (and from T3 its max). -/
def rk_uslR (S Sb : Ledger.Store) (A2 A3 A4 T3 : Nat) : Ledger.Outcome × Ledger.Store :=
  if T3 = 1 then (.ok, Sb.set (10, A2, A3) A4)
  else if A4 ≤ rkU then (.ok, (Sb.set (10, A2, A3) A4).set (11, A2, A3) A4)
  else (.stop (.revert "InvalidSpendingLimit"), S)

/-- The ledger's update_spending_limit after its admin check. -/
def rk_usl (S : Ledger.Store) (A0 A1 A2 A3 A4 EXP RVK TS T14 ADM ENF T3 : Nat) : Ledger.Outcome × Ledger.Store :=
  if RVK = 0 then
    if EXP = 0 then (.stop (.revert "KeyNotFound"), S)
    else if TS < EXP then
      if T14 = 1 → ADM = 0 then rk_uslR S (rk_uslB S A0 A1 T14 ENF) A2 A3 A4 T3
      else (.stop (.revert "InvalidKeyId"), S)
    else (.stop (.revert "KeyExpired"), S)
  else (.stop (.revert "KeyAlreadyRevoked"), S)

theorem rk_usl_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store)
    (A0 A1 A2 A3 A4 EXP RVK TS T14 ADM ENF T3 : Nat)
    (hx0 : args 0 = A0) (hx1 : args 1 = A1) (hx2 : args 2 = A2) (hx3 : args 3 = A3) (hx4 : args 4 = A4)
    (h6 : S.get (6, A0, A1) = EXP) (h8 : S.get (8, A0, A1) = RVK) (h25 : S.get (25, 0, 0) = TS)
    (h32 : S.get (32, 0, 0) = T14) (h9 : S.get (9, A0, A1) = ADM) (h7 : S.get (7, A0, A1) = ENF)
    (h29 : S.get (29, 0, 0) = T3) :
    Ledger.runOp Ledger.Specs.account_keychain
        { op_update_spending_limit with body := op_update_spending_limit.body.drop 2 } args arrs S =
      rk_usl S A0 A1 A2 A3 A4 EXP RVK TS T14 ADM ENF T3 := by
  unfold rk_usl rk_uslR rk_uslB
  by_cases k1 : RVK = 0
  case neg => rk_run
  by_cases k2 : EXP = 0
  · rk_run
  by_cases k3 : TS < EXP
  case neg => rk_run
  by_cases k4 : T14 = 1
  · by_cases k5 : ADM = 0
    case neg => rk_run
    by_cases k6 : ENF = 0 <;> by_cases k7 : T3 = 1 <;> by_cases k8 : A4 ≤ rkU <;> rk_run
  · by_cases k6 : ENF = 0 <;> by_cases k7 : T3 = 1 <;> by_cases k8 : A4 ≤ rkU <;> rk_run

set_option maxHeartbeats 8000000 in
theorem get_remaining_limit_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_account_keychain_get_remaining_limit" [a]) σ
      (OpPostRB H σ (Ledger.runOp Ledger.Specs.account_keychain op_get_remaining_limit (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1344 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1344 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA0 : W σ.mem a.toNat = A0
  generalize hA1 : W σ.mem (a.toNat + 32) = A1
  generalize hA2 : W σ.mem (a.toNat + 64) = A2
  generalize hA3 : W σ.mem (a.toNat + 96) = A3
  have hx0 : argv σ.mem a.toNat 0 = A0 := by simp only [argv, Nat.mul_zero, Nat.add_zero]; exact hA0
  have hx1 : argv σ.mem a.toNat 1 = A1 := by simp only [argv]; exact hA1
  have hx2 : argv σ.mem a.toNat 2 = A2 := by simp only [argv]; exact hA2
  have hx3 : argv σ.mem a.toNat 3 = A3 := by simp only [argv]; exact hA3
  obtain ⟨T2, hT2⟩ : ∃ x, S.get (28, 0, 0) = x := ⟨_, rfl⟩
  obtain ⟨T3, hT3⟩ : ∃ x, S.get (29, 0, 0) = x := ⟨_, rfl⟩
  obtain ⟨T7, hT7⟩ : ∃ x, S.get (31, 0, 0) = x := ⟨_, rfl⟩
  obtain ⟨TS, hTS⟩ : ∃ x, S.get (25, 0, 0) = x := ⟨_, rfl⟩
  obtain ⟨NE, hNE⟩ : ∃ x, S.get (27, 0, 0) = x := ⟨_, rfl⟩
  obtain ⟨EXP, hEXP⟩ : ∃ x, S.get (6, A0, A1) = x := ⟨_, rfl⟩
  obtain ⟨RVK, hRVK⟩ : ∃ x, S.get (8, A0, A1) = x := ⟨_, rfl⟩
  obtain ⟨REM, hREM⟩ : ∃ x, S.get (10, A3, A2) = x := ⟨_, rfl⟩
  obtain ⟨PER, hPER⟩ : ∃ x, S.get (12, A3, A2) = x := ⟨_, rfl⟩
  obtain ⟨PEND, hPEND⟩ : ∃ x, S.get (13, A3, A2) = x := ⟨_, rfl⟩
  obtain ⟨MX, hMX⟩ : ∃ x, S.get (11, A3, A2) = x := ⟨_, rfl⟩
  have hrun := rk_grl_run (argv σ.mem a.toNat) arrs S A0 A1 A2 A3 T2 T3 T7 TS NE EXP RVK REM PER PEND MX
    hx0 hx1 hx2 hx3 hT2 hT3 hT7 hTS hNE hEXP hRVK hREM hPER hPEND hMX
  apply sx_call F.get_remaining_limit rfl (by omega)
  simp only [g0_tlg_account_keychain_get_remaining_limit]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  replace hR : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have a01 : W m1 a.toNat = A0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA0]
  have a11 : W m1 (a.toNat + 32) = A1 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA1]
  have a21 : W m1 (a.toNat + 64) = A2 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA2]
  have a31 : W m1 (a.toNat + 96) = A3 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA3]
  clear hX1 hC1 hF1 hA0 hA1 hA2 hA3 hz hI
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · ak_side
  · intro hb; simp only [BitVec.reduceToNat, BoolSt] at hb; omega
  rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, ag_z hG, z1] at hR
  replace hG := Ag.keep hG hF
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · ak_side
  · intro hb; simp only [BitVec.reduceToNat, BoolSt] at hb; omega
  rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, ag_z hG, z1] at hR
  replace hG := Ag.keep hG hF
  clear hF
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_z hG, z1] at hW
  simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hT2] at hW
  replace hG := rk_ag hG hF (by decide)
  replace v1056 : W m4 (M.wb + 1056) = T2 := hW
  clear hF hW
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m5, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := rk_rel H hR hF (by decide)
  replace hG := rk_agf hG hF (by decide)
  replace v1056 : W m5 (M.wb + 1056) = T2 := (rk_Wf hF (by decide)).trans v1056
  replace v1088 : W m5 (M.wb + 1088) = 1 := by simpa using hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1056, v1088]
  by_cases k1 : T2 = 1
  · rw [if_pos ((rk_cmp_eq_one (T2) (1)).mpr k1)]
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨⟨r, rfl⟩, m6, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [ag_arg hG hj1 96 (by decide), a31, ag_arg hG hj1 64 (by decide), a21] at hW
    simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hREM] at hW
    replace hG := rk_ag hG hF (by decide)
    replace v1088 : W m6 (M.wb + 1088) = 1 := (rk_Wo hF (by decide) (by decide)).trans v1088
    replace v1056 : W m6 (M.wb + 1056) = REM := hW
    clear hF hW
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · ak_side
    · intro hb; simp only [BitVec.reduceToNat, BoolSt] at hb; omega
    rintro o τ ⟨⟨r, rfl⟩, m7, _, rfl, hR, hF⟩
    simp only [Post.bind_ok']
    g0_norm hR
    rw [hw, ag_z hG, z1, v1056] at hR
    replace hG := Ag.keep hG hF
    replace v1056 : W m7 (M.wb + 1056) = REM := (rk_Wk hF (by decide)).trans v1056
    replace v1088 : W m7 (M.wb + 1088) = 1 := (rk_Wk hF (by decide)).trans v1088
    clear hF
    repeat sx_step
    refine ⟨0, _, _, rfl, rfl, ?_⟩
    exact rk_ok (by rw [hrun]; simp [rk_grl, k1]) hR
  · rw [if_neg (fun e => k1 ((rk_cmp_eq_one (T2) (1)).mp e))]
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨⟨r, rfl⟩, m8, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [ag_z hG, z1] at hW
    simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hT3] at hW
    replace hG := rk_ag hG hF (by decide)
    replace v1088 : W m8 (M.wb + 1088) = 1 := (rk_Wo hF (by decide) (by decide)).trans v1088
    replace v1056 : W m8 (M.wb + 1056) = T3 := hW
    clear hF hW
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, m9, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := rk_rel H hR hF (by decide)
    replace hG := rk_agf hG hF (by decide)
    replace v1056 : W m9 (M.wb + 1056) = T3 := (rk_Wf hF (by decide)).trans v1056
    replace v1088 : W m9 (M.wb + 1088) = 1 := by simpa using hW
    clear hF hW
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [v1056, v1088]
    by_cases k2 : T3 = 1
    · rw [if_pos ((rk_cmp_eq_one (T3) (1)).mpr k2)]
      repeat sx_step
      refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
      · ak_side
      · ak_side
      · ak_side
      rintro o τ ⟨⟨r, rfl⟩, m10, _, rfl, hR, hW, hF⟩
      g0_norm hW
      g0_norm hF
      simp only [Post.bind_ok']
      rw [hw] at hW hF
      rw [ag_arg0 hG hj1, a01, ag_arg hG hj1 32 (by decide), a11] at hW
      simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hEXP] at hW
      replace hG := rk_ag hG hF (by decide)
      replace v1088 : W m10 (M.wb + 1088) = 1 := (rk_Wo hF (by decide) (by decide)).trans v1088
      replace v1056 : W m10 (M.wb + 1056) = EXP := hW
      clear hF hW
      repeat sx_step
      refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
      · ak_side
      · ak_side
      · ak_side
      rintro o τ ⟨rfl, m11, _, rfl, hW, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      rw [hw] at hW hF
      rw [v1056] at hW
      replace hR := rk_rel H hR hF (by decide)
      replace hG := rk_agf hG hF (by decide)
      replace v1056 : W m11 (M.wb + 1056) = EXP := (rk_Wf hF (by decide)).trans v1056
      replace v1088 : W m11 (M.wb + 1088) = 1 := (rk_Wf hF (by decide)).trans v1088
      replace v32 : W m11 (M.wb + 32) = EXP := by simpa using hW
      clear hF hW
      repeat sx_step
      refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
      · ak_side
      · ak_side
      · ak_side
      rintro o τ ⟨⟨r, rfl⟩, m12, _, rfl, hR, hW, hF⟩
      g0_norm hW
      g0_norm hF
      simp only [Post.bind_ok']
      rw [hw] at hW hF
      rw [ag_arg0 hG hj1, a01, ag_arg hG hj1 32 (by decide), a11] at hW
      simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hRVK] at hW
      replace hG := rk_ag hG hF (by decide)
      replace v32 : W m12 (M.wb + 32) = EXP := (rk_Wo hF (by decide) (by decide)).trans v32
      replace v1088 : W m12 (M.wb + 1088) = 1 := (rk_Wo hF (by decide) (by decide)).trans v1088
      replace v1056 : W m12 (M.wb + 1056) = RVK := hW
      clear hF hW
      repeat sx_step
      refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
      · ak_side
      · ak_side
      rintro o τ ⟨rfl, m13, _, rfl, hW, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      rw [hw] at hW hF
      rw [v1056] at hW
      replace hR := rk_rel H hR hF (by decide)
      replace hG := rk_agf hG hF (by decide)
      replace v32 : W m13 (M.wb + 32) = EXP := (rk_Wf hF (by decide)).trans v32
      replace v1088 : W m13 (M.wb + 1088) = 1 := (rk_Wf hF (by decide)).trans v1088
      replace v1056 : W m13 (M.wb + 1056) = (if RVK = 0 then 0 else 1) := by simpa using hW
      clear hF hW
      by_cases k3 : RVK = 0
      · rw [if_pos k3] at v1056
        repeat sx_step
        refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
        · ak_side
        · ak_side
        · ak_side
        rintro o τ ⟨rfl, rfl⟩
        simp only [Post.bind_ok']
        g0_norm_goal
        try rw [hw]
        rw [v1056, ag_z hG, z1]
        by_cases k3b : 0 = 0
        · rw [if_pos ((rk_cmp_eq_one (0) (0)).mpr k3b)]
          repeat sx_step
          refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
          · ak_side
          · ak_side
          · ak_side
          rintro o τ ⟨rfl, rfl⟩
          simp only [Post.bind_ok']
          g0_norm_goal
          try rw [hw]
          rw [v32, ag_z hG, z1]
          by_cases k4 : EXP = 0
          · rw [if_neg (fun e => e ((rk_cmp_eq_one (EXP) (0)).mpr k4))]
            repeat sx_step
            refine ⟨0, _, _, rfl, rfl, ?_⟩
            exact rk_ok (by rw [hrun]; simp [rk_grl, k1, k2, k3, k4]) hR
          · rw [if_pos (fun e => k4 ((rk_cmp_eq_one (EXP) (0)).mp e))]
            repeat sx_step
            refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
            · ak_side
            · ak_side
            · ak_side
            rintro o τ ⟨⟨r, rfl⟩, m14, _, rfl, hR, hW, hF⟩
            g0_norm hW
            g0_norm hF
            simp only [Post.bind_ok']
            rw [hw] at hW hF
            rw [ag_arg hG hj1 96 (by decide), a31, ag_arg hG hj1 64 (by decide), a21] at hW
            simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hREM] at hW
            replace hG := rk_ag hG hF (by decide)
            replace v32 : W m14 (M.wb + 32) = EXP := (rk_Wo hF (by decide) (by decide)).trans v32
            replace v1088 : W m14 (M.wb + 1088) = 1 := (rk_Wo hF (by decide) (by decide)).trans v1088
            replace v1056 : W m14 (M.wb + 1056) = REM := hW
            clear hF hW
            repeat sx_step
            refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
            · ak_side
            · intro hb; simp only [BitVec.reduceToNat, BoolSt] at hb; omega
            rintro o τ ⟨⟨r, rfl⟩, m15, _, rfl, hR, hF⟩
            simp only [Post.bind_ok']
            g0_norm hR
            rw [hw, ag_z hG, z1, v1056] at hR
            replace hG := Ag.keep hG hF
            replace v32 : W m15 (M.wb + 32) = EXP := (rk_Wk hF (by decide)).trans v32
            replace v1056 : W m15 (M.wb + 1056) = REM := (rk_Wk hF (by decide)).trans v1056
            replace v1088 : W m15 (M.wb + 1088) = 1 := (rk_Wk hF (by decide)).trans v1088
            clear hF
            repeat sx_step
            refine ⟨0, _, _, rfl, rfl, ?_⟩
            exact rk_ok (by rw [hrun]; simp [rk_grl, k1, k2, k3, k4]) hR
        · exact absurd rfl k3b
      · rw [if_neg k3] at v1056
        repeat sx_step
        refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
        · ak_side
        · ak_side
        · ak_side
        rintro o τ ⟨rfl, rfl⟩
        simp only [Post.bind_ok']
        g0_norm_goal
        try rw [hw]
        rw [v1056, ag_z hG, z1]
        by_cases k3b : 1 = 0
        · exact absurd k3b (by decide)
        · rw [if_neg (fun e => k3b ((rk_cmp_eq_one (1) (0)).mp e))]
          repeat sx_step
          refine ⟨0, _, _, rfl, rfl, ?_⟩
          exact rk_ok (by rw [hrun]; simp [rk_grl, k1, k2, k3]) hR
    · rw [if_neg (fun e => k2 ((rk_cmp_eq_one (T3) (1)).mp e))]
      repeat sx_step
      refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
      · ak_side
      · ak_side
      · ak_side
      rintro o τ ⟨rfl, rfl⟩
      simp only [Post.bind_ok']
      g0_norm_goal
      try rw [hw]
      rw [ag_arg hG hj1 32 (by decide), a11, ag_z hG, z1]
      by_cases k3 : A1 = 0
      · rw [if_neg (fun e => e ((rk_cmp_eq_one (A1) (0)).mpr k3))]
        repeat sx_step
        refine ⟨0, _, _, rfl, rfl, ?_⟩
        exact rk_ok (by rw [hrun]; simp [rk_grl, k1, k2, k3]) hR
      · rw [if_pos (fun e => k3 ((rk_cmp_eq_one (A1) (0)).mp e))]
        repeat sx_step
        refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
        · ak_side
        · ak_side
        · ak_side
        rintro o τ ⟨⟨r, rfl⟩, m16, _, rfl, hR, hW, hF⟩
        g0_norm hW
        g0_norm hF
        simp only [Post.bind_ok']
        rw [hw] at hW hF
        rw [ag_arg0 hG hj1, a01, ag_arg hG hj1 32 (by decide), a11] at hW
        simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hEXP] at hW
        replace hG := rk_ag hG hF (by decide)
        replace v1088 : W m16 (M.wb + 1088) = 1 := (rk_Wo hF (by decide) (by decide)).trans v1088
        replace v1056 : W m16 (M.wb + 1056) = EXP := hW
        clear hF hW
        repeat sx_step
        refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
        · ak_side
        · ak_side
        · ak_side
        rintro o τ ⟨rfl, m17, _, rfl, hW, hF⟩
        simp only [Post.bind_ok']
        g0_norm hW
        g0_norm hF
        rw [hw] at hW hF
        rw [v1056] at hW
        replace hR := rk_rel H hR hF (by decide)
        replace hG := rk_agf hG hF (by decide)
        replace v1056 : W m17 (M.wb + 1056) = EXP := (rk_Wf hF (by decide)).trans v1056
        replace v1088 : W m17 (M.wb + 1088) = 1 := (rk_Wf hF (by decide)).trans v1088
        replace v64 : W m17 (M.wb + 64) = EXP := by simpa using hW
        clear hF hW
        repeat sx_step
        refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
        · ak_side
        · ak_side
        · ak_side
        rintro o τ ⟨⟨r, rfl⟩, m18, _, rfl, hR, hW, hF⟩
        g0_norm hW
        g0_norm hF
        simp only [Post.bind_ok']
        rw [hw] at hW hF
        rw [ag_arg0 hG hj1, a01, ag_arg hG hj1 32 (by decide), a11] at hW
        simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hRVK] at hW
        replace hG := rk_ag hG hF (by decide)
        replace v64 : W m18 (M.wb + 64) = EXP := (rk_Wo hF (by decide) (by decide)).trans v64
        replace v1088 : W m18 (M.wb + 1088) = 1 := (rk_Wo hF (by decide) (by decide)).trans v1088
        replace v1056 : W m18 (M.wb + 1056) = RVK := hW
        clear hF hW
        repeat sx_step
        refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
        · ak_side
        · ak_side
        rintro o τ ⟨rfl, m19, _, rfl, hW, hF⟩
        simp only [Post.bind_ok']
        g0_norm hW
        g0_norm hF
        rw [hw] at hW hF
        rw [v1056] at hW
        replace hR := rk_rel H hR hF (by decide)
        replace hG := rk_agf hG hF (by decide)
        replace v64 : W m19 (M.wb + 64) = EXP := (rk_Wf hF (by decide)).trans v64
        replace v1088 : W m19 (M.wb + 1088) = 1 := (rk_Wf hF (by decide)).trans v1088
        replace v1056 : W m19 (M.wb + 1056) = (if RVK = 0 then 0 else 1) := by simpa using hW
        clear hF hW
        by_cases k4 : RVK = 0
        · rw [if_pos k4] at v1056
          repeat sx_step
          refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
          · ak_side
          · ak_side
          · ak_side
          rintro o τ ⟨rfl, rfl⟩
          simp only [Post.bind_ok']
          g0_norm_goal
          try rw [hw]
          rw [v1056, ag_z hG, z1]
          by_cases k4b : 0 = 0
          · rw [if_pos ((rk_cmp_eq_one (0) (0)).mpr k4b)]
            repeat sx_step
            refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
            · ak_side
            · ak_side
            · ak_side
            rintro o τ ⟨rfl, rfl⟩
            simp only [Post.bind_ok']
            g0_norm_goal
            try rw [hw]
            rw [v64, ag_z hG, z1]
            by_cases k5 : EXP = 0
            · rw [if_neg (fun e => e ((rk_cmp_eq_one (EXP) (0)).mpr k5))]
              repeat sx_step
              refine ⟨0, _, _, rfl, rfl, ?_⟩
              exact rk_ok (by rw [hrun]; simp [rk_grl, k1, k2, k3, k4, k5]) hR
            · rw [if_pos (fun e => k5 ((rk_cmp_eq_one (EXP) (0)).mp e))]
              repeat sx_step
              refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
              · ak_side
              · ak_side
              · ak_side
              rintro o τ ⟨⟨r, rfl⟩, m20, _, rfl, hR, hW, hF⟩
              g0_norm hW
              g0_norm hF
              simp only [Post.bind_ok']
              rw [hw] at hW hF
              rw [ag_z hG, z1] at hW
              simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hTS] at hW
              replace hG := rk_ag hG hF (by decide)
              replace v64 : W m20 (M.wb + 64) = EXP := (rk_Wo hF (by decide) (by decide)).trans v64
              replace v1056 : W m20 (M.wb + 1056) = 0 := (rk_Wo hF (by decide) (by decide)).trans v1056
              replace v1088 : W m20 (M.wb + 1088) = TS := hW
              clear hF hW
              repeat sx_step
              refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
              · ak_side
              · ak_side
              · ak_side
              rintro o τ ⟨rfl, rfl⟩
              simp only [Post.bind_ok']
              g0_norm_goal
              try rw [hw]
              rw [v1088, v64]
              by_cases k6 : TS < EXP
              · rw [if_pos ((rk_cmp_eq_zero (TS) (EXP)).mpr k6)]
                repeat sx_step
                refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
                · ak_side
                · ak_side
                · ak_side
                rintro o τ ⟨⟨r, rfl⟩, m21, _, rfl, hR, hW, hF⟩
                g0_norm hW
                g0_norm hF
                simp only [Post.bind_ok']
                rw [hw] at hW hF
                rw [ag_arg hG hj1 96 (by decide), a31, ag_arg hG hj1 64 (by decide), a21] at hW
                simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hREM] at hW
                replace hG := rk_ag hG hF (by decide)
                replace v64 : W m21 (M.wb + 64) = EXP := (rk_Wo hF (by decide) (by decide)).trans v64
                replace v1088 : W m21 (M.wb + 1088) = TS := (rk_Wo hF (by decide) (by decide)).trans v1088
                replace v1056 : W m21 (M.wb + 1056) = REM := hW
                clear hF hW
                repeat sx_step
                refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
                · ak_side
                · ak_side
                · ak_side
                rintro o τ ⟨rfl, m22, _, rfl, hW, hF⟩
                simp only [Post.bind_ok']
                g0_norm hW
                g0_norm hF
                rw [hw] at hW hF
                rw [v1056] at hW
                replace hR := rk_rel H hR hF (by decide)
                replace hG := rk_agf hG hF (by decide)
                replace v64 : W m22 (M.wb + 64) = EXP := (rk_Wf hF (by decide)).trans v64
                replace v1056 : W m22 (M.wb + 1056) = REM := (rk_Wf hF (by decide)).trans v1056
                replace v1088 : W m22 (M.wb + 1088) = TS := (rk_Wf hF (by decide)).trans v1088
                replace v96 : W m22 (M.wb + 96) = REM := by simpa using hW
                clear hF hW
                repeat sx_step
                refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
                · ak_side
                · intro hb; simp only [BitVec.reduceToNat, BoolSt] at hb; omega
                rintro o τ ⟨⟨r, rfl⟩, m23, _, rfl, hR, hF⟩
                simp only [Post.bind_ok']
                g0_norm hR
                rw [hw, ag_z hG, z1, v96] at hR
                replace hG := Ag.keep hG hF
                replace v64 : W m23 (M.wb + 64) = EXP := (rk_Wk hF (by decide)).trans v64
                replace v96 : W m23 (M.wb + 96) = REM := (rk_Wk hF (by decide)).trans v96
                replace v1056 : W m23 (M.wb + 1056) = REM := (rk_Wk hF (by decide)).trans v1056
                replace v1088 : W m23 (M.wb + 1088) = TS := (rk_Wk hF (by decide)).trans v1088
                clear hF
                repeat sx_step
                refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
                · ak_side
                · ak_side
                · ak_side
                rintro o τ ⟨⟨r, rfl⟩, m24, _, rfl, hR, hW, hF⟩
                g0_norm hW
                g0_norm hF
                simp only [Post.bind_ok']
                rw [hw] at hW hF
                rw [ag_z hG, z1] at hW
                simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hT3] at hW
                replace hG := rk_ag hG hF (by decide)
                replace v64 : W m24 (M.wb + 64) = EXP := (rk_Wo hF (by decide) (by decide)).trans v64
                replace v96 : W m24 (M.wb + 96) = REM := (rk_Wo hF (by decide) (by decide)).trans v96
                replace v1088 : W m24 (M.wb + 1088) = TS := (rk_Wo hF (by decide) (by decide)).trans v1088
                replace v1056 : W m24 (M.wb + 1056) = T3 := hW
                clear hF hW
                repeat sx_step
                refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
                · ak_side
                · ak_side
                · ak_side
                rintro o τ ⟨rfl, rfl⟩
                simp only [Post.bind_ok']
                g0_norm_goal
                try rw [hw]
                rw [v1056, ag_z hG, z1]
                by_cases k7 : T3 = 0
                · rw [if_pos ((rk_cmp_eq_one (T3) (0)).mpr k7)]
                  repeat sx_step
                  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
                  · ak_side
                  · ak_side
                  · ak_side
                  rintro o τ ⟨⟨r, rfl⟩, m25, _, rfl, hR, hW, hF⟩
                  g0_norm hW
                  g0_norm hF
                  simp only [Post.bind_ok']
                  rw [hw] at hW hF
                  rw [ag_arg hG hj1 96 (by decide), a31, ag_arg hG hj1 64 (by decide), a21] at hW
                  simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hPER] at hW
                  replace hG := rk_ag hG hF (by decide)
                  replace v64 : W m25 (M.wb + 64) = EXP := (rk_Wo hF (by decide) (by decide)).trans v64
                  replace v96 : W m25 (M.wb + 96) = REM := (rk_Wo hF (by decide) (by decide)).trans v96
                  replace v1088 : W m25 (M.wb + 1088) = TS := (rk_Wo hF (by decide) (by decide)).trans v1088
                  replace v1056 : W m25 (M.wb + 1056) = PER := hW
                  clear hF hW
                  repeat sx_step
                  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
                  · ak_side
                  · ak_side
                  · ak_side
                  rintro o τ ⟨rfl, m26, _, rfl, hW, hF⟩
                  simp only [Post.bind_ok']
                  g0_norm hW
                  g0_norm hF
                  rw [hw] at hW hF
                  rw [v1056] at hW
                  replace hR := rk_rel H hR hF (by decide)
                  replace hG := rk_agf hG hF (by decide)
                  replace v64 : W m26 (M.wb + 64) = EXP := (rk_Wf hF (by decide)).trans v64
                  replace v96 : W m26 (M.wb + 96) = REM := (rk_Wf hF (by decide)).trans v96
                  replace v1056 : W m26 (M.wb + 1056) = PER := (rk_Wf hF (by decide)).trans v1056
                  replace v1088 : W m26 (M.wb + 1088) = TS := (rk_Wf hF (by decide)).trans v1088
                  replace v128 : W m26 (M.wb + 128) = PER := by simpa using hW
                  clear hF hW
                  repeat sx_step
                  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
                  · ak_side
                  · ak_side
                  · ak_side
                  rintro o τ ⟨rfl, rfl⟩
                  simp only [Post.bind_ok']
                  g0_norm_goal
                  try rw [hw]
                  rw [v128, ag_z hG, z1]
                  by_cases k8 : PER = 0
                  · rw [if_neg (fun e => e ((rk_cmp_eq_one (PER) (0)).mpr k8))]
                    repeat sx_step
                    refine ⟨0, _, _, rfl, rfl, ?_⟩
                    exact rk_ok (by rw [hrun]; simp [rk_grl, k1, k2, k3, k4, k5, k6, k7, k8]) hR
                  · rw [if_pos (fun e => k8 ((rk_cmp_eq_one (PER) (0)).mp e))]
                    sx_step
                    sx_step
                    sx_step
                    clear v64 v1056 v1088 v128
                    refine rk_join (pre := [_, _, _, _]) (fun s => ∃ (m : Mem) (cr : Bool) (cv : Word) (S2 : Ledger.Store),
                        s = bst σ M.w a cv m cr ∧ H.Rel m S2 ∧ Ag (Own M.wb M.fl a.toNat) M.wb m1 m ∧ S2.get (13, A3, A2) = PEND ∧
                        S2.get (25, 0, 0) = TS ∧ S2.get (27, 0, 0) = NE ∧ S2.get (11, A3, A2) = MX ∧
                        Ledger.runOp Ledger.Specs.account_keychain op_get_remaining_limit (argv σ.mem a.toNat) arrs S = rk_grlT S2 TS NE PEND MX) ?_ ?_
                    · repeat sx_step
                      refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
                      · ak_side
                      · ak_side
                      · ak_side
                      rintro o τ ⟨⟨r, rfl⟩, m101, _, rfl, hR, hW, hF⟩
                      g0_norm hW
                      g0_norm hF
                      simp only [Post.bind_ok']
                      rw [hw] at hW hF
                      rw [ag_z hG, z1] at hW
                      simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hT7] at hW
                      replace hG := rk_ag hG hF (by decide)
                      replace v96 : W m101 (M.wb + 96) = REM := (rk_Wo hF (by decide) (by decide)).trans v96
                      replace v1056 : W m101 (M.wb + 1056) = T7 := hW
                      clear hF hW
                      repeat sx_step
                      refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
                      · ak_side
                      · ak_side
                      · ak_side
                      rintro o τ ⟨rfl, rfl⟩
                      simp only [Post.bind_ok']
                      g0_norm_goal
                      try rw [hw]
                      rw [v1056, ag_z hG, z1]
                      by_cases k9 : T7 = 0
                      · rw [if_pos ((rk_cmp_eq_one (T7) (0)).mpr k9)]
                        repeat sx_step
                        refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
                        · ak_side
                        · ak_side
                        rintro o τ ⟨rfl, m102, _, rfl, hW, hF⟩
                        simp only [Post.bind_ok']
                        g0_norm hW
                        g0_norm hF
                        rw [hw] at hW hF
                        replace hR := rk_rel H hR hF (by decide)
                        replace hG := rk_agf hG hF (by decide)
                        replace v96 : W m102 (M.wb + 96) = REM := (rk_Wf hF (by decide)).trans v96
                        replace v1056 : W m102 (M.wb + 1056) = T7 := (rk_Wf hF (by decide)).trans v1056
                        replace v1088 : W m102 (M.wb + 1088) = rkM := by simpa using hW
                        clear hF hW
                        repeat sx_step
                        refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
                        · ak_side
                        · ak_side
                        · ak_side
                        rintro o τ ⟨rfl, rfl⟩
                        simp only [Post.bind_ok']
                        g0_norm_goal
                        try rw [hw]
                        rw [v96, v1088]
                        by_cases k10 : REM = rkM
                        · rw [if_pos ((rk_cmp_eq_one (REM) (rkM)).mpr k10)]
                          repeat sx_step
                          refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
                          · ak_side
                          · intro hb; simp only [BitVec.reduceToNat, BoolSt] at hb; omega
                          rintro o τ ⟨⟨r, rfl⟩, m103, _, rfl, hR, hF⟩
                          simp only [Post.bind_ok']
                          g0_norm hR
                          rw [hw, ag_z hG, z1] at hR
                          replace hG := Ag.keep hG hF
                          replace v96 : W m103 (M.wb + 96) = REM := (rk_Wk hF (by decide)).trans v96
                          replace v1056 : W m103 (M.wb + 1056) = T7 := (rk_Wk hF (by decide)).trans v1056
                          replace v1088 : W m103 (M.wb + 1088) = rkM := (rk_Wk hF (by decide)).trans v1088
                          clear hF
                          repeat sx_step
                          rk_inv ⟨_, _, _, _, rfl, hR, hG, by simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hPEND], by simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hTS], by simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hNE], by simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hMX],
                                by rw [hrun]; simp [rk_grl, k1, k2, k3, k4, k5, k6, k7, k8, k9, k10]⟩
                        · rw [if_neg (fun e => k10 ((rk_cmp_eq_one (REM) (rkM)).mp e))]
                          repeat sx_step
                          rk_inv ⟨_, _, _, _, rfl, hR, hG, by simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hPEND], by simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hTS], by simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hNE], by simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hMX],
                                by rw [hrun]; simp [rk_grl, k1, k2, k3, k4, k5, k6, k7, k8, k9, k10]⟩
                      · rw [if_neg (fun e => k9 ((rk_cmp_eq_one (T7) (0)).mp e))]
                        repeat sx_step
                        rk_inv ⟨_, _, _, _, rfl, hR, hG, by simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hPEND], by simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hTS], by simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hNE], by simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hMX],
                              by rw [hrun]; simp [rk_grl, k1, k2, k3, k4, k5, k6, k7, k8, k9]⟩
                    · rintro s ⟨m99, cr, cv, S2, rfl, hR, hG, e13, e25, e27, e11, hrun2⟩
                      simp only [bst]
                      repeat sx_step
                      refine (H.pforget _ _ _ _ _ hR ?_).mono ?_
                      · ak_side
                      rintro o τ ⟨⟨r, rfl⟩, m104, _, rfl, hR, hF⟩
                      simp only [Post.bind_ok']
                      replace hG := Ag.keep hG hF
                      clear hF
                      repeat sx_step
                      refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
                      · ak_side
                      · ak_side
                      · ak_side
                      rintro o τ ⟨⟨r, rfl⟩, m105, _, rfl, hR, hW, hF⟩
                      g0_norm hW
                      g0_norm hF
                      simp only [Post.bind_ok']
                      rw [hw] at hW hF
                      rw [ag_arg hG hj1 96 (by decide), a31, ag_arg hG hj1 64 (by decide), a21] at hW
                      simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, e13] at hW
                      replace hG := rk_ag hG hF (by decide)
                      replace v1056 : W m105 (M.wb + 1056) = PEND := hW
                      clear hF hW
                      repeat sx_step
                      refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
                      · ak_side
                      · ak_side
                      · ak_side
                      rintro o τ ⟨rfl, m106, _, rfl, hW, hF⟩
                      simp only [Post.bind_ok']
                      g0_norm hW
                      g0_norm hF
                      rw [hw] at hW hF
                      rw [v1056] at hW
                      replace hR := rk_rel H hR hF (by decide)
                      replace hG := rk_agf hG hF (by decide)
                      replace v1056 : W m106 (M.wb + 1056) = PEND := (rk_Wf hF (by decide)).trans v1056
                      replace v160 : W m106 (M.wb + 160) = PEND := by simpa using hW
                      clear hF hW
                      repeat sx_step
                      refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
                      · ak_side
                      · ak_side
                      · ak_side
                      rintro o τ ⟨⟨r, rfl⟩, m107, _, rfl, hR, hW, hF⟩
                      g0_norm hW
                      g0_norm hF
                      simp only [Post.bind_ok']
                      rw [hw] at hW hF
                      rw [ag_z hG, z1] at hW
                      simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, e25] at hW
                      replace hG := rk_ag hG hF (by decide)
                      replace v160 : W m107 (M.wb + 160) = PEND := (rk_Wo hF (by decide) (by decide)).trans v160
                      replace v1056 : W m107 (M.wb + 1056) = TS := hW
                      clear hF hW
                      repeat sx_step
                      refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
                      · ak_side
                      · ak_side
                      · ak_side
                      rintro o τ ⟨rfl, rfl⟩
                      simp only [Post.bind_ok']
                      g0_norm_goal
                      try rw [hw]
                      rw [v1056, v160]
                      by_cases k11 : TS < PEND
                      · rw [if_pos ((rk_cmp_eq_zero (TS) (PEND)).mpr k11)]
                        repeat sx_step
                        refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
                        · ak_side
                        · intro hb; simp only [BitVec.reduceToNat, BoolSt] at hb; omega
                        rintro o τ ⟨⟨r, rfl⟩, m108, _, rfl, hR, hF⟩
                        simp only [Post.bind_ok']
                        g0_norm hR
                        rw [hw, ag_z hG, z1, v160] at hR
                        replace hG := Ag.keep hG hF
                        replace v160 : W m108 (M.wb + 160) = PEND := (rk_Wk hF (by decide)).trans v160
                        replace v1056 : W m108 (M.wb + 1056) = TS := (rk_Wk hF (by decide)).trans v1056
                        clear hF
                        repeat sx_step
                        refine ⟨0, _, _, rfl, rfl, ?_⟩
                        exact rk_ok (by rw [hrun2]; simp [rk_grlT, k11]) hR
                      · rw [if_neg (fun e => k11 ((rk_cmp_eq_zero (TS) (PEND)).mp e))]
                        repeat sx_step
                        refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
                        · ak_side
                        · ak_side
                        · ak_side
                        rintro o τ ⟨⟨r, rfl⟩, m109, _, rfl, hR, hW, hF⟩
                        g0_norm hW
                        g0_norm hF
                        simp only [Post.bind_ok']
                        rw [hw] at hW hF
                        rw [ag_z hG, z1] at hW
                        simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, e27] at hW
                        replace hG := rk_ag hG hF (by decide)
                        replace v160 : W m109 (M.wb + 160) = PEND := (rk_Wo hF (by decide) (by decide)).trans v160
                        replace v1056 : W m109 (M.wb + 1056) = NE := hW
                        clear hF hW
                        repeat sx_step
                        refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
                        · ak_side
                        · intro hb; simp only [BitVec.reduceToNat, BoolSt] at hb; omega
                        rintro o τ ⟨⟨r, rfl⟩, m110, _, rfl, hR, hF⟩
                        simp only [Post.bind_ok']
                        g0_norm hR
                        rw [hw, ag_z hG, z1, v1056] at hR
                        replace hG := Ag.keep hG hF
                        replace v160 : W m110 (M.wb + 160) = PEND := (rk_Wk hF (by decide)).trans v160
                        replace v1056 : W m110 (M.wb + 1056) = NE := (rk_Wk hF (by decide)).trans v1056
                        clear hF
                        repeat sx_step
                        refine (H.pforget _ _ _ _ _ hR ?_).mono ?_
                        · ak_side
                        rintro o τ ⟨⟨r, rfl⟩, m111, _, rfl, hR, hF⟩
                        simp only [Post.bind_ok']
                        replace hG := Ag.keep hG hF
                        replace v160 : W m111 (M.wb + 160) = PEND := (rk_Wk hF (by decide)).trans v160
                        replace v1056 : W m111 (M.wb + 1056) = NE := (rk_Wk hF (by decide)).trans v1056
                        clear hF
                        repeat sx_step
                        refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
                        · ak_side
                        · ak_side
                        · ak_side
                        rintro o τ ⟨⟨r, rfl⟩, m112, _, rfl, hR, hW, hF⟩
                        g0_norm hW
                        g0_norm hF
                        simp only [Post.bind_ok']
                        rw [hw] at hW hF
                        rw [ag_arg hG hj1 96 (by decide), a31, ag_arg hG hj1 64 (by decide), a21] at hW
                        simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, e13] at hW
                        replace hG := rk_ag hG hF (by decide)
                        replace v160 : W m112 (M.wb + 160) = PEND := (rk_Wo hF (by decide) (by decide)).trans v160
                        replace v1056 : W m112 (M.wb + 1056) = PEND := hW
                        clear hF hW
                        repeat sx_step
                        refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
                        · ak_side
                        · ak_side
                        · ak_side
                        rintro o τ ⟨rfl, m113, _, rfl, hW, hF⟩
                        simp only [Post.bind_ok']
                        g0_norm hW
                        g0_norm hF
                        rw [hw] at hW hF
                        rw [v1056] at hW
                        replace hR := rk_rel H hR hF (by decide)
                        replace hG := rk_agf hG hF (by decide)
                        replace v160 : W m113 (M.wb + 160) = PEND := (rk_Wf hF (by decide)).trans v160
                        replace v1056 : W m113 (M.wb + 1056) = PEND := (rk_Wf hF (by decide)).trans v1056
                        replace v192 : W m113 (M.wb + 192) = PEND := by simpa using hW
                        clear hF hW
                        repeat sx_step
                        refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
                        · ak_side
                        · ak_side
                        · ak_side
                        rintro o τ ⟨rfl, rfl⟩
                        simp only [Post.bind_ok']
                        g0_norm_goal
                        try rw [hw]
                        rw [v192, v160]
                        by_cases k12 : PEND = PEND
                        · rw [if_pos ((rk_cmp_eq_one (PEND) (PEND)).mpr k12)]
                          repeat sx_step
                          refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
                          · ak_side
                          · ak_side
                          · ak_side
                          rintro o τ ⟨⟨r, rfl⟩, m114, _, rfl, hR, hW, hF⟩
                          g0_norm hW
                          g0_norm hF
                          simp only [Post.bind_ok']
                          rw [hw] at hW hF
                          rw [ag_arg hG hj1 96 (by decide), a31, ag_arg hG hj1 64 (by decide), a21] at hW
                          simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, e11] at hW
                          replace hG := rk_ag hG hF (by decide)
                          replace v160 : W m114 (M.wb + 160) = PEND := (rk_Wo hF (by decide) (by decide)).trans v160
                          replace v192 : W m114 (M.wb + 192) = PEND := (rk_Wo hF (by decide) (by decide)).trans v192
                          replace v1056 : W m114 (M.wb + 1056) = MX := hW
                          clear hF hW
                          repeat sx_step
                          refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
                          · ak_side
                          · ak_side
                          · ak_side
                          rintro o τ ⟨rfl, m115, _, rfl, hW, hF⟩
                          simp only [Post.bind_ok']
                          g0_norm hW
                          g0_norm hF
                          rw [hw] at hW hF
                          rw [v1056] at hW
                          replace hR := rk_rel H hR hF (by decide)
                          replace hG := rk_agf hG hF (by decide)
                          replace v160 : W m115 (M.wb + 160) = PEND := (rk_Wf hF (by decide)).trans v160
                          replace v192 : W m115 (M.wb + 192) = PEND := (rk_Wf hF (by decide)).trans v192
                          replace v1056 : W m115 (M.wb + 1056) = MX := (rk_Wf hF (by decide)).trans v1056
                          replace v224 : W m115 (M.wb + 224) = MX := by simpa using hW
                          clear hF hW
                          repeat sx_step
                          refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
                          · ak_side
                          · intro hb; simp only [BitVec.reduceToNat, BoolSt] at hb; omega
                          rintro o τ ⟨⟨r, rfl⟩, m116, _, rfl, hR, hF⟩
                          simp only [Post.bind_ok']
                          g0_norm hR
                          rw [hw, ag_z hG, z1, v224] at hR
                          replace hG := Ag.keep hG hF
                          replace v160 : W m116 (M.wb + 160) = PEND := (rk_Wk hF (by decide)).trans v160
                          replace v192 : W m116 (M.wb + 192) = PEND := (rk_Wk hF (by decide)).trans v192
                          replace v224 : W m116 (M.wb + 224) = MX := (rk_Wk hF (by decide)).trans v224
                          replace v1056 : W m116 (M.wb + 1056) = MX := (rk_Wk hF (by decide)).trans v1056
                          clear hF
                          repeat sx_step
                          refine ⟨0, _, _, rfl, rfl, ?_⟩
                          exact rk_ok (by rw [hrun2]; simp [rk_grlT, k11]) hR
                        · exact absurd rfl k12
                · rw [if_neg (fun e => k7 ((rk_cmp_eq_one (T3) (0)).mp e))]
                  repeat sx_step
                  refine ⟨0, _, _, rfl, rfl, ?_⟩
                  exact rk_ok (by rw [hrun]; simp [rk_grl, k1, k2, k3, k4, k5, k6, k7]) hR
              · rw [if_neg (fun e => k6 ((rk_cmp_eq_zero (TS) (EXP)).mp e))]
                repeat sx_step
                refine ⟨0, _, _, rfl, rfl, ?_⟩
                exact rk_ok (by rw [hrun]; simp [rk_grl, k1, k2, k3, k4, k5, k6]) hR
          · exact absurd rfl k4b
        · rw [if_neg k4] at v1056
          repeat sx_step
          refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
          · ak_side
          · ak_side
          · ak_side
          rintro o τ ⟨rfl, rfl⟩
          simp only [Post.bind_ok']
          g0_norm_goal
          try rw [hw]
          rw [v1056, ag_z hG, z1]
          by_cases k4b : 1 = 0
          · exact absurd k4b (by decide)
          · rw [if_neg (fun e => k4b ((rk_cmp_eq_one (1) (0)).mp e))]
            repeat sx_step
            refine ⟨0, _, _, rfl, rfl, ?_⟩
            exact rk_ok (by rw [hrun]; simp [rk_grl, k1, k2, k3, k4]) hR

set_option maxHeartbeats 8000000 in
theorem update_spending_limit_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_account_keychain_update_spending_limit" [a]) σ
      (OpPostRB H σ (Ledger.runOp Ledger.Specs.account_keychain op_update_spending_limit (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1344 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1344 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA0 : W σ.mem a.toNat = A0
  generalize hA1 : W σ.mem (a.toNat + 32) = A1
  generalize hA2 : W σ.mem (a.toNat + 64) = A2
  generalize hA3 : W σ.mem (a.toNat + 96) = A3
  generalize hA4 : W σ.mem (a.toNat + 128) = A4
  have hx0 : argv σ.mem a.toNat 0 = A0 := by simp only [argv, Nat.mul_zero, Nat.add_zero]; exact hA0
  have hx1 : argv σ.mem a.toNat 1 = A1 := by simp only [argv]; exact hA1
  have hx2 : argv σ.mem a.toNat 2 = A2 := by simp only [argv]; exact hA2
  have hx3 : argv σ.mem a.toNat 3 = A3 := by simp only [argv]; exact hA3
  have hx4 : argv σ.mem a.toNat 4 = A4 := by simp only [argv]; exact hA4
  obtain ⟨EXP, hEXP⟩ : ∃ x, S.get (6, A0, A1) = x := ⟨_, rfl⟩
  obtain ⟨RVK, hRVK⟩ : ∃ x, S.get (8, A0, A1) = x := ⟨_, rfl⟩
  obtain ⟨TS, hTS⟩ : ∃ x, S.get (25, 0, 0) = x := ⟨_, rfl⟩
  obtain ⟨T14, hT14⟩ : ∃ x, S.get (32, 0, 0) = x := ⟨_, rfl⟩
  obtain ⟨ADM, hADM⟩ : ∃ x, S.get (9, A0, A1) = x := ⟨_, rfl⟩
  obtain ⟨ENF, hENF⟩ : ∃ x, S.get (7, A0, A1) = x := ⟨_, rfl⟩
  obtain ⟨T3, hT3⟩ : ∃ x, S.get (29, 0, 0) = x := ⟨_, rfl⟩
  apply sx_call F.update_spending_limit rfl (by omega)
  rw [body_update_spending_limit]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  replace hR : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have a01 : W m1 a.toNat = A0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA0]
  have a11 : W m1 (a.toNat + 32) = A1 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA1]
  have a21 : W m1 (a.toNat + 64) = A2 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA2]
  have a31 : W m1 (a.toNat + 96) = A3 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA3]
  have a41 : W m1 (a.toNat + 128) = A4 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA4]
  clear hX1 hC1 hF1 hA0 hA1 hA2 hA3 hA4 hz hI
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  apply sx_decl'; sx_red
  refine adminA_spec M H ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ σ S m1 m1 0 _ A0 hR hG z1 a01 hdep _ _ ?_ ?_
  · intro m' cr cv hR' hG' hn
    exact rk_admin_ret opbody_update_spending_limit hR' (by rw [hx0]; exact hn)
  intro m20 cr20 cv20 hR hG hAd
  have hrun := (runOp_admin_ok opbody_update_spending_limit (argv σ.mem a.toNat) arrs S (by rw [hx0]; exact hAd)).trans
    (rk_usl_run (argv σ.mem a.toNat) arrs S A0 A1 A2 A3 A4 EXP RVK TS T14 ADM ENF T3 hx0 hx1 hx2 hx3 hx4
      hEXP hRVK hTS hT14 hADM hENF hT3)
  simp only [restA_update_spending_limit, g0_tlg_account_keychain_update_spending_limit, List.drop_succ_cons,
    List.drop_zero, bst]
  repeat sx_step
  refine (H.pforget _ _ _ _ _ hR ?_).mono ?_
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m21, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  replace hG := Ag.keep hG hF
  clear hF
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m22, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_arg0 hG hj1, a01, ag_arg hG hj1 32 (by decide), a11] at hW
  simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hEXP] at hW
  replace hG := rk_ag hG hF (by decide)
  replace v1056 : W m22 (M.wb + 1056) = EXP := hW
  clear hF hW
  repeat sx_step
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m23, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  rw [v1056] at hW
  replace hR := rk_rel H hR hF (by decide)
  replace hG := rk_agf hG hF (by decide)
  replace v1056 : W m23 (M.wb + 1056) = EXP := (rk_Wf hF (by decide)).trans v1056
  replace v32 : W m23 (M.wb + 32) = EXP := by simpa using hW
  clear hF hW
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m24, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_arg0 hG hj1, a01, ag_arg hG hj1 32 (by decide), a11] at hW
  simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hRVK] at hW
  replace hG := rk_ag hG hF (by decide)
  replace v32 : W m24 (M.wb + 32) = EXP := (rk_Wo hF (by decide) (by decide)).trans v32
  replace v1056 : W m24 (M.wb + 1056) = RVK := hW
  clear hF hW
  repeat sx_step
  refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m25, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  rw [v1056] at hW
  replace hR := rk_rel H hR hF (by decide)
  replace hG := rk_agf hG hF (by decide)
  replace v32 : W m25 (M.wb + 32) = EXP := (rk_Wf hF (by decide)).trans v32
  replace v1056 : W m25 (M.wb + 1056) = (if RVK = 0 then 0 else 1) := by simpa using hW
  clear hF hW
  by_cases k1 : RVK = 0
  · rw [if_pos k1] at v1056
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [v1056, ag_z hG, z1]
    by_cases k1b : 0 = 0
    · rw [if_pos ((rk_cmp_eq_one (0) (0)).mpr k1b)]
      repeat sx_step
      refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
      · ak_side
      · ak_side
      · ak_side
      rintro o τ ⟨rfl, rfl⟩
      simp only [Post.bind_ok']
      g0_norm_goal
      try rw [hw]
      rw [v32, ag_z hG, z1]
      by_cases k2 : EXP = 0
      · rw [if_neg (fun e => e ((rk_cmp_eq_one (EXP) (0)).mpr k2))]
        repeat sx_step
        refine ⟨11, _, _, rfl, rfl, ?_⟩
        exact rk_rev "KeyNotFound" (by rw [hrun, rk_usl, if_pos k1, if_pos k2]) rfl hR
      · rw [if_pos (fun e => k2 ((rk_cmp_eq_one (EXP) (0)).mp e))]
        repeat sx_step
        refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
        · ak_side
        · ak_side
        · ak_side
        rintro o τ ⟨⟨r, rfl⟩, m26, _, rfl, hR, hW, hF⟩
        g0_norm hW
        g0_norm hF
        simp only [Post.bind_ok']
        rw [hw] at hW hF
        rw [ag_z hG, z1] at hW
        simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hTS] at hW
        replace hG := rk_ag hG hF (by decide)
        replace v32 : W m26 (M.wb + 32) = EXP := (rk_Wo hF (by decide) (by decide)).trans v32
        replace v1056 : W m26 (M.wb + 1056) = TS := hW
        clear hF hW
        repeat sx_step
        refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
        · ak_side
        · ak_side
        · ak_side
        rintro o τ ⟨rfl, rfl⟩
        simp only [Post.bind_ok']
        g0_norm_goal
        try rw [hw]
        rw [v1056, v32]
        by_cases k3 : TS < EXP
        · rw [if_pos ((rk_cmp_eq_zero (TS) (EXP)).mpr k3)]
          sx_step
          sx_step
          sx_step
          sx_step
          clear v32 v1056
          refine rk_join (pre := [_, _, _, _, _]) (fun s => ∃ (m : Mem) (cr : Bool) (cv : Word),
              s = bst σ M.w a cv m cr ∧ H.Rel m S ∧ Ag (Own M.wb M.fl a.toNat) M.wb m1 m ∧ (T14 = 1 → ADM = 0)) ?_ ?_
          · repeat sx_step
            refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
            · ak_side
            · ak_side
            · ak_side
            rintro o τ ⟨⟨r, rfl⟩, m27, _, rfl, hR, hW, hF⟩
            g0_norm hW
            g0_norm hF
            simp only [Post.bind_ok']
            rw [hw] at hW hF
            rw [ag_z hG, z1] at hW
            simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hT14] at hW
            replace hG := rk_ag hG hF (by decide)
            replace v1056 : W m27 (M.wb + 1056) = T14 := hW
            clear hF hW
            repeat sx_step
            refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
            · ak_side
            · ak_side
            rintro o τ ⟨rfl, m28, _, rfl, hW, hF⟩
            simp only [Post.bind_ok']
            g0_norm hW
            g0_norm hF
            rw [hw] at hW hF
            replace hR := rk_rel H hR hF (by decide)
            replace hG := rk_agf hG hF (by decide)
            replace v1056 : W m28 (M.wb + 1056) = T14 := (rk_Wf hF (by decide)).trans v1056
            replace v1088 : W m28 (M.wb + 1088) = 1 := by simpa using hW
            clear hF hW
            repeat sx_step
            refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
            · ak_side
            · ak_side
            · ak_side
            rintro o τ ⟨rfl, rfl⟩
            simp only [Post.bind_ok']
            g0_norm_goal
            try rw [hw]
            rw [v1056, v1088]
            by_cases k4 : T14 = 1
            · rw [if_pos ((rk_cmp_eq_one (T14) (1)).mpr k4)]
              repeat sx_step
              refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
              · ak_side
              · ak_side
              · ak_side
              rintro o τ ⟨⟨r, rfl⟩, m29, _, rfl, hR, hW, hF⟩
              g0_norm hW
              g0_norm hF
              simp only [Post.bind_ok']
              rw [hw] at hW hF
              rw [ag_arg0 hG hj1, a01, ag_arg hG hj1 32 (by decide), a11] at hW
              simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hADM] at hW
              replace hG := rk_ag hG hF (by decide)
              replace v1088 : W m29 (M.wb + 1088) = 1 := (rk_Wo hF (by decide) (by decide)).trans v1088
              replace v1056 : W m29 (M.wb + 1056) = ADM := hW
              clear hF hW
              repeat sx_step
              refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
              · ak_side
              · ak_side
              rintro o τ ⟨rfl, m30, _, rfl, hW, hF⟩
              simp only [Post.bind_ok']
              g0_norm hW
              g0_norm hF
              rw [hw] at hW hF
              rw [v1056] at hW
              replace hR := rk_rel H hR hF (by decide)
              replace hG := rk_agf hG hF (by decide)
              replace v1088 : W m30 (M.wb + 1088) = 1 := (rk_Wf hF (by decide)).trans v1088
              replace v1056 : W m30 (M.wb + 1056) = (if ADM = 0 then 0 else 1) := by simpa using hW
              clear hF hW
              by_cases k5 : ADM = 0
              · rw [if_pos k5] at v1056
                repeat sx_step
                refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
                · ak_side
                · ak_side
                · ak_side
                rintro o τ ⟨rfl, rfl⟩
                simp only [Post.bind_ok']
                g0_norm_goal
                try rw [hw]
                rw [v1056, ag_z hG, z1]
                by_cases k5b : 0 = 0
                · rw [if_pos ((rk_cmp_eq_one (0) (0)).mpr k5b)]
                  repeat sx_step
                  rk_inv ⟨_, _, _, rfl, hR, hG, fun _ => k5⟩
                · exact absurd rfl k5b
              · rw [if_neg k5] at v1056
                repeat sx_step
                refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
                · ak_side
                · ak_side
                · ak_side
                rintro o τ ⟨rfl, rfl⟩
                simp only [Post.bind_ok']
                g0_norm_goal
                try rw [hw]
                rw [v1056, ag_z hG, z1]
                by_cases k5b : 1 = 0
                · exact absurd k5b (by decide)
                · rw [if_neg (fun e => k5b ((rk_cmp_eq_one (1) (0)).mp e))]
                  repeat sx_step
                  rk_ret ⟨2, _, _, rfl, rfl, rk_rev "InvalidKeyId" (by rw [hrun, rk_usl, if_pos k1, if_neg k2, if_pos k3, if_neg (fun h => k5 (h k4))]) rfl hR⟩
            · rw [if_neg (fun e => k4 ((rk_cmp_eq_one (T14) (1)).mp e))]
              repeat sx_step
              rk_inv ⟨_, _, _, rfl, hR, hG, fun h => absurd h k4⟩
          · rintro s ⟨m40, cr, cv, rfl, hR, hG, hT14a⟩
            simp only [bst]
            refine rk_join (pre := [_, _, _, _, _]) (fun s => ∃ (m : Mem) (cr : Bool) (cv : Word) (Sb : Ledger.Store),
                s = bst σ M.w a cv m cr ∧ H.Rel m Sb ∧ Ag (Own M.wb M.fl a.toNat) M.wb m1 m ∧ Sb = rk_uslB S A0 A1 T14 ENF) ?_ ?_
            · repeat sx_step
              refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
              · ak_side
              · ak_side
              · ak_side
              rintro o τ ⟨⟨r, rfl⟩, m31, _, rfl, hR, hW, hF⟩
              g0_norm hW
              g0_norm hF
              simp only [Post.bind_ok']
              rw [hw] at hW hF
              rw [ag_arg0 hG hj1, a01, ag_arg hG hj1 32 (by decide), a11] at hW
              simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hENF] at hW
              replace hG := rk_ag hG hF (by decide)
              replace v1056 : W m31 (M.wb + 1056) = ENF := hW
              clear hF hW
              repeat sx_step
              refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
              · ak_side
              · ak_side
              rintro o τ ⟨rfl, m32, _, rfl, hW, hF⟩
              simp only [Post.bind_ok']
              g0_norm hW
              g0_norm hF
              rw [hw] at hW hF
              rw [v1056] at hW
              replace hR := rk_rel H hR hF (by decide)
              replace hG := rk_agf hG hF (by decide)
              replace v1056 : W m32 (M.wb + 1056) = (if ENF = 0 then 0 else 1) := by simpa using hW
              clear hF hW
              by_cases k6 : ENF = 0
              · rw [if_pos k6] at v1056
                repeat sx_step
                refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
                · ak_side
                · ak_side
                · ak_side
                rintro o τ ⟨rfl, rfl⟩
                simp only [Post.bind_ok']
                g0_norm_goal
                try rw [hw]
                rw [v1056, ag_z hG, z1]
                by_cases k6b : 0 = 0
                · rw [if_pos ((rk_cmp_eq_one (0) (0)).mpr k6b)]
                  repeat sx_step
                  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
                  · ak_side
                  · ak_side
                  rintro o τ ⟨rfl, m33, _, rfl, hW, hF⟩
                  simp only [Post.bind_ok']
                  g0_norm hW
                  g0_norm hF
                  rw [hw] at hW hF
                  replace hR := rk_rel H hR hF (by decide)
                  replace hG := rk_agf hG hF (by decide)
                  replace v1056 : W m33 (M.wb + 1056) = 1 := by simpa using hW
                  clear hF hW
                  repeat sx_step
                  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
                  · ak_side
                  · intro _; try g0_norm_goal; simp only [hw, v1056]; try omega
                  rintro o τ ⟨⟨r, rfl⟩, m34, _, rfl, hR, hF⟩
                  simp only [Post.bind_ok']
                  g0_norm hR
                  rw [hw, ag_arg0 hG hj1, a01, ag_arg hG hj1 32 (by decide), a11, v1056] at hR
                  replace hG := Ag.keep hG hF
                  replace v1056 : W m34 (M.wb + 1056) = 1 := (rk_Wk hF (by decide)).trans v1056
                  clear hF
                  repeat sx_step
                  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
                  · ak_side
                  · ak_side
                  · ak_side
                  rintro o τ ⟨⟨r, rfl⟩, m35, _, rfl, hR, hW, hF⟩
                  g0_norm hW
                  g0_norm hF
                  simp only [Post.bind_ok']
                  rw [hw] at hW hF
                  rw [ag_z hG, z1] at hW
                  simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, hT14] at hW
                  replace hG := rk_ag hG hF (by decide)
                  replace v1056 : W m35 (M.wb + 1056) = T14 := hW
                  clear hF hW
                  repeat sx_step
                  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
                  · ak_side
                  · ak_side
                  rintro o τ ⟨rfl, m36, _, rfl, hW, hF⟩
                  simp only [Post.bind_ok']
                  g0_norm hW
                  g0_norm hF
                  rw [hw] at hW hF
                  replace hR := rk_rel H hR hF (by decide)
                  replace hG := rk_agf hG hF (by decide)
                  replace v1056 : W m36 (M.wb + 1056) = T14 := (rk_Wf hF (by decide)).trans v1056
                  replace v1088 : W m36 (M.wb + 1088) = 1 := by simpa using hW
                  clear hF hW
                  repeat sx_step
                  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
                  · ak_side
                  · ak_side
                  · ak_side
                  rintro o τ ⟨rfl, rfl⟩
                  simp only [Post.bind_ok']
                  g0_norm_goal
                  try rw [hw]
                  rw [v1056, v1088]
                  by_cases k7 : T14 = 1
                  · rw [if_pos ((rk_cmp_eq_one (T14) (1)).mpr k7)]
                    repeat sx_step
                    rk_inv ⟨_, _, _, _, rfl, hR, hG, by simp [rk_uslB, k6, k7]⟩
                  · rw [if_neg (fun e => k7 ((rk_cmp_eq_one (T14) (1)).mp e))]
                    repeat sx_step
                    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
                    · ak_side
                    · intro _; try g0_norm_goal; simp only [hw, ag_z hG, z1]; try omega
                    rintro o τ ⟨⟨r, rfl⟩, m37, _, rfl, hR, hF⟩
                    simp only [Post.bind_ok']
                    g0_norm hR
                    rw [hw, ag_arg0 hG hj1, a01, ag_arg hG hj1 32 (by decide), a11, ag_z hG, z1] at hR
                    replace hG := Ag.keep hG hF
                    replace v1056 : W m37 (M.wb + 1056) = T14 := (rk_Wk hF (by decide)).trans v1056
                    replace v1088 : W m37 (M.wb + 1088) = 1 := (rk_Wk hF (by decide)).trans v1088
                    clear hF
                    repeat sx_step
                    rk_inv ⟨_, _, _, _, rfl, hR, hG, by simp [rk_uslB, k6, k7]⟩
                · exact absurd rfl k6b
              · rw [if_neg k6] at v1056
                repeat sx_step
                refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
                · ak_side
                · ak_side
                · ak_side
                rintro o τ ⟨rfl, rfl⟩
                simp only [Post.bind_ok']
                g0_norm_goal
                try rw [hw]
                rw [v1056, ag_z hG, z1]
                by_cases k6b : 1 = 0
                · exact absurd k6b (by decide)
                · rw [if_neg (fun e => k6b ((rk_cmp_eq_one (1) (0)).mp e))]
                  repeat sx_step
                  rk_inv ⟨_, _, _, _, rfl, hR, hG, by simp [rk_uslB, k6]⟩
            · rintro s ⟨m60, cr, cv, Sb, rfl, hR, hG, hSb⟩
              simp only [bst]
              have e29 : Sb.get (29, 0, 0) = T3 := by
                rw [hSb]; unfold rk_uslB; split <;> (try split) <;> simp [Ledger.Store.get_set, hT3]
              repeat sx_step
              refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
              · ak_side
              · ak_side
              · ak_side
              rintro o τ ⟨⟨r, rfl⟩, m38, _, rfl, hR, hW, hF⟩
              g0_norm hW
              g0_norm hF
              simp only [Post.bind_ok']
              rw [hw] at hW hF
              rw [ag_z hG, z1] at hW
              simp only [Ledger.Store.get_set, Prod.mk.injEq, Nat.reduceEqDiff, false_and, and_false, ite_false, ↓reduceIte, e29] at hW
              replace hG := rk_ag hG hF (by decide)
              replace v1056 : W m38 (M.wb + 1056) = T3 := hW
              clear hF hW
              repeat sx_step
              refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
              · ak_side
              · ak_side
              rintro o τ ⟨rfl, m39, _, rfl, hW, hF⟩
              simp only [Post.bind_ok']
              g0_norm hW
              g0_norm hF
              rw [hw] at hW hF
              replace hR := rk_rel H hR hF (by decide)
              replace hG := rk_agf hG hF (by decide)
              replace v1056 : W m39 (M.wb + 1056) = T3 := (rk_Wf hF (by decide)).trans v1056
              replace v1088 : W m39 (M.wb + 1088) = 1 := by simpa using hW
              clear hF hW
              repeat sx_step
              refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
              · ak_side
              · ak_side
              · ak_side
              rintro o τ ⟨rfl, rfl⟩
              simp only [Post.bind_ok']
              g0_norm_goal
              try rw [hw]
              rw [v1056, v1088]
              by_cases k8 : T3 = 1
              · rw [if_pos ((rk_cmp_eq_one (T3) (1)).mpr k8)]
                repeat sx_step
                refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
                · ak_side
                · intro hb; simp only [BitVec.reduceToNat, BoolSt] at hb; omega
                rintro o τ ⟨⟨r, rfl⟩, m40, _, rfl, hR, hF⟩
                simp only [Post.bind_ok']
                g0_norm hR
                rw [ag_arg hG hj1 64 (by decide), a21, ag_arg hG hj1 96 (by decide), a31, ag_arg hG hj1 128 (by decide), a41] at hR
                replace hG := Ag.keep hG hF
                replace v1056 : W m40 (M.wb + 1056) = T3 := (rk_Wk hF (by decide)).trans v1056
                replace v1088 : W m40 (M.wb + 1088) = 1 := (rk_Wk hF (by decide)).trans v1088
                clear hF
                repeat sx_step
                refine ⟨0, _, _, rfl, rfl, ?_⟩
                exact rk_ok (by rw [hrun, rk_usl, if_pos k1, if_neg k2, if_pos k3, if_pos hT14a, ← hSb, rk_uslR, if_pos k8]) hR
              · rw [if_neg (fun e => k8 ((rk_cmp_eq_one (T3) (1)).mp e))]
                repeat sx_step
                refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
                · ak_side
                · ak_side
                · ak_side
                rintro o τ ⟨⟨r, rfl⟩, m41, _, rfl, hR, hW, hF⟩
                g0_norm hW
                g0_norm hF
                simp only [Post.bind_ok']
                rw [hw] at hW hF
                rw [ag_arg hG hj1 64 (by decide), a21, ag_arg hG hj1 96 (by decide), a31] at hW
                replace hG := rk_ag hG hF (by decide)
                replace v1088 : W m41 (M.wb + 1088) = 1 := (rk_Wo hF (by decide) (by decide)).trans v1088
                replace v1056 : W m41 (M.wb + 1056) = Sb.get (10, A2, A3) := hW
                clear hF hW
                repeat sx_step
                refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
                · ak_side
                · ak_side
                · ak_side
                rintro o τ ⟨rfl, m42, _, rfl, hW, hF⟩
                simp only [Post.bind_ok']
                g0_norm hW
                g0_norm hF
                rw [hw] at hW hF
                rw [v1056] at hW
                replace hR := rk_rel H hR hF (by decide)
                replace hG := rk_agf hG hF (by decide)
                replace v1056 : W m42 (M.wb + 1056) = Sb.get (10, A2, A3) := (rk_Wf hF (by decide)).trans v1056
                replace v1088 : W m42 (M.wb + 1088) = 1 := (rk_Wf hF (by decide)).trans v1088
                replace v64 : W m42 (M.wb + 64) = Sb.get (10, A2, A3) := by simpa using hW
                clear hF hW
                repeat sx_step
                refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
                · ak_side
                · ak_side
                · ak_side
                rintro o τ ⟨⟨r, rfl⟩, m43, _, rfl, hR, hW, hF⟩
                g0_norm hW
                g0_norm hF
                simp only [Post.bind_ok']
                rw [hw] at hW hF
                rw [ag_arg hG hj1 64 (by decide), a21, ag_arg hG hj1 96 (by decide), a31] at hW
                replace hG := rk_ag hG hF (by decide)
                replace v64 : W m43 (M.wb + 64) = Sb.get (10, A2, A3) := (rk_Wo hF (by decide) (by decide)).trans v64
                replace v1088 : W m43 (M.wb + 1088) = 1 := (rk_Wo hF (by decide) (by decide)).trans v1088
                replace v1056 : W m43 (M.wb + 1056) = Sb.get (11, A2, A3) := hW
                clear hF hW
                repeat sx_step
                refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
                · ak_side
                · ak_side
                · ak_side
                rintro o τ ⟨rfl, m44, _, rfl, hW, hF⟩
                simp only [Post.bind_ok']
                g0_norm hW
                g0_norm hF
                rw [hw] at hW hF
                rw [v1056] at hW
                replace hR := rk_rel H hR hF (by decide)
                replace hG := rk_agf hG hF (by decide)
                replace v64 : W m44 (M.wb + 64) = Sb.get (10, A2, A3) := (rk_Wf hF (by decide)).trans v64
                replace v1056 : W m44 (M.wb + 1056) = Sb.get (11, A2, A3) := (rk_Wf hF (by decide)).trans v1056
                replace v1088 : W m44 (M.wb + 1088) = 1 := (rk_Wf hF (by decide)).trans v1088
                replace v96 : W m44 (M.wb + 96) = Sb.get (11, A2, A3) := by simpa using hW
                clear hF hW
                repeat sx_step
                refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
                · ak_side
                · ak_side
                rintro o τ ⟨rfl, m45, _, rfl, hW, hF⟩
                simp only [Post.bind_ok']
                g0_norm hW
                g0_norm hF
                rw [hw] at hW hF
                replace hR := rk_rel H hR hF (by decide)
                replace hG := rk_agf hG hF (by decide)
                replace v64 : W m45 (M.wb + 64) = Sb.get (10, A2, A3) := (rk_Wf hF (by decide)).trans v64
                replace v96 : W m45 (M.wb + 96) = Sb.get (11, A2, A3) := (rk_Wf hF (by decide)).trans v96
                replace v1088 : W m45 (M.wb + 1088) = 1 := (rk_Wf hF (by decide)).trans v1088
                replace v1056 : W m45 (M.wb + 1056) = rkU := by simpa using hW
                clear hF hW
                repeat sx_step
                refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
                · ak_side
                · ak_side
                · ak_side
                rintro o τ ⟨rfl, rfl⟩
                simp only [Post.bind_ok']
                g0_norm_goal
                try rw [hw]
                rw [ag_arg hG hj1 128 (by decide), a41, v1056]
                by_cases k9 : A4 ≤ rkU
                · rw [if_pos ((rk_cmp_ne_two (A4) (rkU)).mpr k9)]
                  repeat sx_step
                  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
                  · ak_side
                  · intro hb; simp only [BitVec.reduceToNat, BoolSt] at hb; omega
                  rintro o τ ⟨⟨r, rfl⟩, m46, _, rfl, hR, hF⟩
                  simp only [Post.bind_ok']
                  g0_norm hR
                  rw [ag_arg hG hj1 64 (by decide), a21, ag_arg hG hj1 96 (by decide), a31, ag_arg hG hj1 128 (by decide), a41] at hR
                  replace hG := Ag.keep hG hF
                  replace v64 : W m46 (M.wb + 64) = Sb.get (10, A2, A3) := (rk_Wk hF (by decide)).trans v64
                  replace v96 : W m46 (M.wb + 96) = Sb.get (11, A2, A3) := (rk_Wk hF (by decide)).trans v96
                  replace v1056 : W m46 (M.wb + 1056) = rkU := (rk_Wk hF (by decide)).trans v1056
                  replace v1088 : W m46 (M.wb + 1088) = 1 := (rk_Wk hF (by decide)).trans v1088
                  clear hF
                  repeat sx_step
                  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
                  · ak_side
                  · intro hb; simp only [BitVec.reduceToNat, BoolSt] at hb; omega
                  rintro o τ ⟨⟨r, rfl⟩, m47, _, rfl, hR, hF⟩
                  simp only [Post.bind_ok']
                  g0_norm hR
                  rw [ag_arg hG hj1 64 (by decide), a21, ag_arg hG hj1 96 (by decide), a31, ag_arg hG hj1 128 (by decide), a41] at hR
                  replace hG := Ag.keep hG hF
                  replace v64 : W m47 (M.wb + 64) = Sb.get (10, A2, A3) := (rk_Wk hF (by decide)).trans v64
                  replace v96 : W m47 (M.wb + 96) = Sb.get (11, A2, A3) := (rk_Wk hF (by decide)).trans v96
                  replace v1056 : W m47 (M.wb + 1056) = rkU := (rk_Wk hF (by decide)).trans v1056
                  replace v1088 : W m47 (M.wb + 1088) = 1 := (rk_Wk hF (by decide)).trans v1088
                  clear hF
                  repeat sx_step
                  refine ⟨0, _, _, rfl, rfl, ?_⟩
                  exact rk_ok (by rw [hrun, rk_usl, if_pos k1, if_neg k2, if_pos k3, if_pos hT14a, ← hSb, rk_uslR, if_neg k8, if_pos k9]) hR
                · rw [if_neg (fun e => k9 ((rk_cmp_ne_two (A4) (rkU)).mp e))]
                  repeat sx_step
                  refine ⟨8, _, _, rfl, rfl, ?_⟩
                  exact rk_rev "InvalidSpendingLimit" (by rw [hrun, rk_usl, if_pos k1, if_neg k2, if_pos k3, if_pos hT14a, ← hSb, rk_uslR, if_neg k8, if_neg k9]) rfl hR
        · rw [if_neg (fun e => k3 ((rk_cmp_eq_zero (TS) (EXP)).mp e))]
          repeat sx_step
          refine ⟨12, _, _, rfl, rfl, ?_⟩
          exact rk_rev "KeyExpired" (by rw [hrun, rk_usl, if_pos k1, if_neg k2, if_neg k3]) rfl hR
    · exact absurd rfl k1b
  · rw [if_neg k1] at v1056
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [v1056, ag_z hG, z1]
    by_cases k1b : 1 = 0
    · exact absurd k1b (by decide)
    · rw [if_neg (fun e => k1b ((rk_cmp_eq_one (1) (0)).mp e))]
      repeat sx_step
      refine ⟨6, _, _, rfl, rfl, ?_⟩
      exact rk_rev "KeyAlreadyRevoked" (by rw [hrun, rk_usl, if_neg k1]) rfl hR

end Gen0.AK

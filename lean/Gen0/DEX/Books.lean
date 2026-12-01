/-
  gen0's stablecoin_dex_node book ops: books (a view, OpPost) and the rollback ops
  book_index_for_key, set_book_index and create_pair (OpPostRB, Gen0/DEX/Journal.lean) refine
  their ledger ops. The ledger side of each op is a closed form proved apart from the code
  (bk_*_run), evaluated statement by statement as in Gen0/FMN/Rollback.lean; the code's branches
  that join are carried over the join by bk_join with an invariant.
-/
import Gen0.DEX.Journal

set_option linter.unusedSimpArgs false
set_option linter.deprecated false

namespace Gen0.DEX
open Tl0
open Gen0.T20N (lr_copy_spec lr_iszero_spec)

local notation "bkP" => (115792089237316195423570985008687907853269984665640564039457584007913129639936 : Nat)
local notation "bkM" => (115792089237316195423570985008687907853269984665640564039457584007913129639935 : Nat)
local notation "bkN16" => (115792089237316195423570985008687907853269984665640564039457584007913129574400 : Nat)

/-! Generic steps, as Gen0/FMN/Rollback.lean's. -/

theorem bk_cmpCode_eq_one (x y : Nat) : cmpCode x y = 1#64 ↔ x = y := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]; omega
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]

theorem bk_cmpCode_eq_two (x y : Nat) : cmpCode x y = 2#64 ↔ y < x := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]; omega
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]; omega

theorem bk_cmpCode_ne_zero (x y : Nat) : cmpCode x y ≠ 0#64 ↔ y ≤ x := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]; omega

theorem bk_rev {E : Env} {O : Nat → Prop} {H : Host E O} {r : Ledger.Outcome × Ledger.Store} (n : String)
    {ret : Word} {m : Mem} {S' : Ledger.Store}
    (h : r.1 = .stop (.revert n)) (he : errCode n = some ret) (hR : H.Rel m S') : MatchesRB H r ret m := by
  obtain ⟨o, s⟩ := r
  simp only at h
  subst h
  exact ⟨he, S', hR⟩

theorem bk_fault {E : Env} {O : Nat → Prop} {H : Host E O} {r : Ledger.Outcome × Ledger.Store} {m : Mem}
    (h : r.1 = .stop .overflow) : MatchesRB H r Gen0.LR_FAULT m := by
  obtain ⟨o, s⟩ := r
  simp only at h
  subst h
  rfl

theorem bk_ok {E : Env} {O : Nat → Prop} {H : Host E O} {r : Ledger.Outcome × Ledger.Store} {m : Mem}
    {S' : Ledger.Store} (h : r = (.ok, S')) (hR : H.Rel m S') : MatchesRB H r 0 m := by
  subst h
  exact ⟨rfl, hR⟩

theorem bk_okM {E : Env} {O : Nat → Prop} {H : Host E O} {S : Ledger.Store} {r : Ledger.Outcome × Ledger.Store}
    {m : Mem} {S' : Ledger.Store} (h : r = (.ok, S')) (hR : H.Rel m S') : Matches H S r 0 m := by
  subst h
  exact ⟨rfl, hR⟩

/-- A join: run pre to an invariant, then the rest from any state in it. -/
theorem bk_join {E : Env} {pre rest : List Stmt} {σ : State} {Q : Post Flow} (I : State → Prop)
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
def bk_res (S : Ledger.Store) : Except Ledger.Stop Ledger.Ctx → Ledger.Outcome × Ledger.Store
  | .ok c => (.ok, c.store)
  | .error e => (.stop e, S)

theorem bk_res_ok (S : Ledger.Store) (c : Ledger.Ctx) : bk_res S (.ok c) = (.ok, c.store) := Eq.trans rfl rfl
theorem bk_res_err (S : Ledger.Store) (e : Ledger.Stop) : bk_res S (.error e) = (.stop e, S) := Eq.trans rfl rfl

theorem bk_runOp (sp : Ledger.Spec) (o : Ledger.Op) (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp sp o args arrs S =
      bk_res S (Except.bind (.ok { store := S, args, locs := fun _ => 0, arrs, writes := 0 }) (Ledger.execB sp.u128 o.body)) := by
  simp only [Ledger.runOp]
  split <;> simp_all [bk_res, Except.bind]

theorem bk_step (u : Nat → Bool) (s : Ledger.Stmt) (rest : List Ledger.Stmt) (c : Ledger.Ctx) :
    Except.bind (.ok c) (Ledger.execB u (s :: rest)) = Except.bind (Ledger.execS u s c) (Ledger.execB u rest) := by
  simp only [Except.bind, Ledger.execB]; rfl

theorem bk_stop (u : Nat → Bool) (c : Ledger.Ctx) : Except.bind (.ok c) (Ledger.execB u []) = .ok c := by
  simp only [Except.bind, Ledger.execB]

theorem bk_err (e : Ledger.Stop) (f : Ledger.Ctx → Except Ledger.Stop Ledger.Ctx) :
    Except.bind (.error e) f = .error e := Eq.trans rfl rfl

theorem bk_req (u : Nat → Bool) (cs : List Ledger.Atom) (n : String) (c : Ledger.Ctx) :
    Ledger.execS u (.require cs n) c = (Ledger.evalCond c cs >>= fun ok => if ok then .ok c else .error (.revert n)) := by
  simp only [Ledger.execS]

theorem bk_letL (u : Nat → Bool) (i : Nat) (e : Ledger.Expr) (c : Ledger.Ctx) :
    Ledger.execS u (.letL i e) c = (c.eval e >>= fun v => .ok { c with locs := Ledger.upd c.locs i v }) := by
  simp only [Ledger.execS]

theorem bk_asg (u : Nat → Bool) (st : Nat) (k0 k1 : Ledger.Expr) (aop : Ledger.AOp) (e : Ledger.Expr) (c : Ledger.Ctx) :
    Ledger.execS u (.assign st k0 k1 aop e) c = Ledger.assignStep u st k0 k1 aop e c := by
  simp only [Ledger.execS]

theorem bk_ite (u : Nat → Bool) (cs : List Ledger.Atom) (t f : List Ledger.Stmt) (c : Ledger.Ctx) :
    Ledger.execS u (.ite cs t f) c = (Ledger.evalCond c cs >>= fun ok =>
      if ok then Except.bind (.ok c) (Ledger.execB u t) else Except.bind (.ok c) (Ledger.execB u f)) := by
  simp only [Ledger.execS, Except.bind]

theorem bk_bind_ok' {ε α β : Type} (a : α) (f : α → Except ε β) : (Except.ok a >>= f) = f a := Eq.trans rfl rfl
theorem bk_bind_err' {ε α β : Type} (e : ε) (f : α → Except ε β) : (Except.error e >>= f) = .error e := Eq.trans rfl rfl

theorem bk_u0 : Ledger.Specs.stablecoin_dex_node.u128 0 = false := by
  rw [u128_stablecoin_dex_node]; exact decide_eq_false (by simp only [U128St]; omega)
theorem bk_u1 : Ledger.Specs.stablecoin_dex_node.u128 1 = false := by
  rw [u128_stablecoin_dex_node]; exact decide_eq_false (by simp only [U128St]; omega)
theorem bk_u2 : Ledger.Specs.stablecoin_dex_node.u128 2 = false := by
  rw [u128_stablecoin_dex_node]; exact decide_eq_false (by simp only [U128St]; omega)
theorem bk_u5 : Ledger.Specs.stablecoin_dex_node.u128 5 = false := by
  rw [u128_stablecoin_dex_node]; exact decide_eq_false (by simp only [U128St]; omega)
theorem bk_u6 : Ledger.Specs.stablecoin_dex_node.u128 6 = false := by
  rw [u128_stablecoin_dex_node]; exact decide_eq_false (by simp only [U128St]; omega)
theorem bk_u49 : Ledger.Specs.stablecoin_dex_node.u128 49 = false := by
  rw [u128_stablecoin_dex_node]; exact decide_eq_false (by simp only [U128St]; omega)
theorem bk_u50 : Ledger.Specs.stablecoin_dex_node.u128 50 = false := by
  rw [u128_stablecoin_dex_node]; exact decide_eq_false (by simp only [U128St]; omega)
theorem bk_u51 : Ledger.Specs.stablecoin_dex_node.u128 51 = false := by
  rw [u128_stablecoin_dex_node]; exact decide_eq_false (by simp only [U128St]; omega)
theorem bk_u52 : Ledger.Specs.stablecoin_dex_node.u128 52 = false := by
  rw [u128_stablecoin_dex_node]; exact decide_eq_false (by simp only [U128St]; omega)
theorem bk_u53 : Ledger.Specs.stablecoin_dex_node.u128 53 = false := by
  rw [u128_stablecoin_dex_node]; exact decide_eq_false (by simp only [U128St]; omega)
theorem bk_nz1 : ((65536 : Nat) = 0) = False := by decide
theorem bk_nz2 : ((4294967296 : Nat) = 0) = False := by decide
theorem bk_nz3 : ((18446744073709551616 : Nat) = 0) = False := by decide

/-- The ledger's run, evaluated statement by statement, with rfl-free bind steps (an rfl one leaves
the kernel a defeq check that evaluates 2^256 in unary). -/
macro "bk_run" "[" hs:Lean.Parser.Tactic.simpLemma,* "]" : tactic => `(tactic| simp only [bk_runOp, bk_res_ok,
      bk_res_err, op_books, op_book_index_for_key, op_set_book_index, op_create_pair, ↓bk_step, ↓bk_stop, bk_err,
      bk_req, bk_letL, bk_asg, bk_ite, bk_bind_ok', bk_bind_err',
      Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.assignStep, Ledger.AOp.apply, Ledger.Cmp.holds,
      Ledger.upd, bk_u0, bk_u1, bk_u2, bk_u5, bk_u6, bk_u49, bk_u50, bk_u51, bk_u52, bk_u53, bk_nz1, bk_nz2, bk_nz3, decide_eq_true_eq, decide_eq_false_iff_not, Nat.reduceEqDiff,
      reduceIte, ite_true, ite_false, Bool.false_and, Bool.and_false, Bool.true_and, Bool.false_eq_true, decide_true,
      decide_false, ge_iff_le, gt_iff_lt, ne_eq, not_false_eq_true, not_true_eq_false, false_and, and_false, true_and, $hs,*])

/-! Word bookkeeping for one step, at workspace offsets given as numbers. -/

theorem bk_Wo {wb fl an k j : Nat} {m m' : Mem}
    (hF : ∀ x, Own wb fl an x → (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (h : j + 32 ≤ k ∨ k + 32 ≤ j) (hj : j + 32 ≤ 1216) : W m' (wb + j) = W m (wb + j) :=
  W_congr fun x h1 h2 => hF x (Or.inl ⟨by omega, by omega⟩) (by omega)

theorem bk_Wf {wb k j : Nat} {m m' : Mem} (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (h : j + 32 ≤ k ∨ k + 32 ≤ j) : W m' (wb + j) = W m (wb + j) :=
  W_congr fun x h1 h2 => hF x (by omega)

theorem bk_Wk {wb fl an j : Nat} {m m' : Mem} (hF : ∀ x, Own wb fl an x → m' x = m x) (hj : j + 32 ≤ 1216) :
    W m' (wb + j) = W m (wb + j) :=
  W_congr fun x h1 h2 => hF x (Or.inl ⟨by omega, by omega⟩)

theorem bk_rel {E : Env} {wb fl an k : Nat} (H : Host E (Own wb fl an)) {m m' : Mem} {S : Ledger.Store}
    (hR : H.Rel m S) (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x) (hk : k + 32 ≤ 1216) :
    H.Rel m' S :=
  H.frame _ _ _ hR fun x hx => hF x (by simp only [Own] at hx; omega)

theorem bk_ag {wb fl an k : Nat} {m0 m m' : Mem} (hA : Ag (Own wb fl an) wb m0 m)
    (hF : ∀ x, Own wb fl an x → (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (hk : (32 ≤ k ∧ k + 32 ≤ 544) ∨ (1056 ≤ k ∧ k + 32 ≤ 1216)) : Ag (Own wb fl an) wb m0 m' :=
  Ag.word hA hF (by omega)

theorem bk_agf {wb fl an k : Nat} {m0 m m' : Mem} (hA : Ag (Own wb fl an) wb m0 m)
    (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (hk : (32 ≤ k ∧ k + 32 ≤ 544) ∨ (1056 ≤ k ∧ k + 32 ≤ 1216)) : Ag (Own wb fl an) wb m0 m' :=
  Ag.word hA (fun x _ hx => hF x hx) (by omega)

theorem bk_arg {wb fl an : Nat} {m0 m : Mem} (hA : Ag (Own wb fl an) wb m0 m) (hj1 : an + 256 ≤ wb ∨ wb + 1216 ≤ an)
    (j : Nat) (hj : j + 32 ≤ 256) : W m (an + j) = W m0 (an + j) :=
  hA.W fun x h1 h2 => ⟨by simp only [Own]; omega, by simp only [Scr]; omega⟩

theorem bk_arg0 {wb fl an : Nat} {m0 m : Mem} (hA : Ag (Own wb fl an) wb m0 m) (hj1 : an + 256 ≤ wb ∨ wb + 1216 ≤ an) :
    W m an = W m0 an :=
  hA.W fun x h1 h2 => ⟨by simp only [Own]; omega, by simp only [Scr]; omega⟩

theorem bk_z {wb fl an : Nat} {m0 m : Mem} (hA : Ag (Own wb fl an) wb m0 m) : W m wb = W m0 wb :=
  hA.W fun x h1 h2 => ⟨by simp only [Own]; omega, by simp only [Scr]; omega⟩

/-- An op body's state with c = cv, memory m and carry cr (a join's state). -/
def bk_st (σ : State) (w a cv : Word) (m : Mem) (cr : Bool) : State :=
  { mem := m, locals := [("c", cv), ("w", w), ("a", a)], carry := cr, arenaCur := σ.arenaCur,
    depth := σ.depth + 1, events := σ.events }

/-- Close a return: the op's outcome, under up to two joins' postconditions. -/
syntax "bk_ret " term : tactic
macro_rules
  | `(tactic| bk_ret $t) => `(tactic| first
    | exact $t
    | exact Or.inr ⟨by simp, $t⟩
    | exact Or.inr ⟨by simp, Or.inr ⟨by simp, $t⟩⟩)

/-- An int16 as its ABI word: b (below 2^16) sign-extended. -/
def bk_sx (b : Nat) : Nat := if 32768 ≤ b then b + bkN16 else b

/-! books -/

/-- The ledger's books. -/
theorem bk_books_run (args : Nat → Nat) (arrs : Nat → List Nat) (S S1 S2 : Ledger.Store) (A0 T HI BV H2 A : Nat)
    (hx0 : args 0 = A0) (h1 : S.set (50, 0, 0) (S.get (0, A0, 0)) = S1)
    (h2 : S1.set (51, 0, 0) (S1.get (1, A0, 0)) = S2) (hT : S2.get (2, A0, 0) = T)
    (hHI : T / 65536 = HI) (hBV : T - HI * 65536 = BV) (hH2 : HI / 65536 = H2) (hA : HI - H2 * 65536 = A)
    (k1 : HI * 65536 ≤ T) (k3 : HI * 65536 < Ledger.W256) (k2 : H2 * 65536 ≤ HI) (k4 : H2 * 65536 < Ledger.W256)
    (k5 : BV + bkN16 < Ledger.W256) (k6 : A + bkN16 < Ledger.W256) :
    Ledger.runOp Ledger.Specs.stablecoin_dex_node op_books args arrs S =
      (.ok, (S2.set (52, 0, 0) (bk_sx BV)).set (49, 0, 0) (bk_sx A)) := by
  by_cases b1 : 32768 ≤ BV <;> by_cases b2 : 32768 ≤ A <;>
  · simp only [bk_sx, b1, b2, ite_true, ite_false]
    bk_run [hx0, h1, h2, hT, hHI, hBV, hH2, hA, k1, k2, k3, k4, k5, k6, b1, b2]

theorem bk_W256 : Ledger.W256 = bkP := by simp only [Ledger.W256, Nat.reducePow]

set_option maxHeartbeats 4000000 in
theorem books_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_stablecoin_dex_node_books" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_books (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA0 : W σ.mem a.toNat = A0
  have hx0 : argv σ.mem a.toNat 0 = A0 := by simp only [argv, Nat.mul_zero, Nat.add_zero]; exact hA0
  apply sx_call F.books rfl (by omega)
  simp only [g0_tlg_stablecoin_dex_node_books]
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
  clear hX1 hC1 hF1 hA0 hz hI
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- get(w + 1056, book_base, a, w)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [a01, z1] at hW
  replace hG := bk_ag hG hF (by decide)
  clear hF
  repeat sx_step
  -- put(out_base, w, w, w + 1056)
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, bk_z hG, z1, hW] at hR
  replace hG := Ag.keep hG hF
  clear hF hW
  generalize hS1 : S.set (50, 0, 0) (S.get (0, A0, 0)) = S1 at hR
  repeat sx_step
  -- get(w + 1056, book_quote, a, w)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [bk_arg0 hG hj1, a01, bk_z hG, z1] at hW
  replace hG := bk_ag hG hF (by decide)
  clear hF
  repeat sx_step
  -- put(out_quote, w, w, w + 1056)
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m5, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, bk_z hG, z1, hW] at hR
  replace hG := Ag.keep hG hF
  clear hF hW
  generalize hS2 : S1.set (51, 0, 0) (S1.get (1, A0, 0)) = S2 at hR
  repeat sx_step
  -- get(w + 1056, book_ticks, a, w)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m6, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [bk_arg0 hG hj1, a01, bk_z hG, z1] at hW
  replace hG := bk_ag hG hF (by decide)
  clear hF
  have hTl : S2.get (2, A0, 0) < bkP := hW ▸ W_lt _ _
  generalize hT : S2.get (2, A0, 0) = T at hW hTl
  repeat sx_step
  -- lr_copy(w + 32, w + 1056)
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m7, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  rw [hw] at hW' hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  have v32 : W m7 (M.wb + 32) = T := hW'.trans hW
  clear hF hW hW'
  repeat sx_step
  -- lr_divc(w + 1056, w + 32, 65536)
  refine (H.divc _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · decide
  · dx_side
  rintro o τ ⟨rfl, m8, _, rfl, hR, hF, hW⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  rw [v32] at hW
  replace hG := bk_ag hG hF (by decide)
  replace v32 : W m8 (M.wb + 32) = T := (bk_Wo hF (by decide) (by decide)).trans v32
  clear hF
  repeat sx_step
  -- lr_copy(w + 64, w + 1056)
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m9, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  rw [hw] at hW' hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  replace v32 : W m9 (M.wb + 32) = T := (bk_Wf hF (by decide)).trans v32
  have v64 : W m9 (M.wb + 64) = T / 65536 := hW'.trans hW
  have v1056 : W m9 (M.wb + 1056) = T / 65536 := (bk_Wf hF (by decide)).trans hW
  clear hF hW hW'
  generalize hHI : T / 65536 = HI at v64 v1056
  have k1 : HI * 65536 ≤ T := hHI ▸ Nat.div_mul_le_self _ _
  repeat sx_step
  -- lr_mulc(w + 1056, w + 64, 65536) != 0: fits
  refine (H.mulc _ _ _ _ _ hR ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨m10, _, rfl, hR, hF, hM⟩
  g0_norm hM
  g0_norm hF
  rw [hw] at hF hM
  rw [v64] at hM
  rcases hM with ⟨-, rfl, hW⟩ | ⟨hov, -⟩
  case inr => exfalso; simp only [Nat.reducePow] at hov; omega
  simp only [Post.bind_ok']
  replace hG := bk_ag hG hF (by decide)
  replace v32 : W m10 (M.wb + 32) = T := (bk_Wo hF (by decide) (by decide)).trans v32
  replace v64 : W m10 (M.wb + 64) = HI := (bk_Wo hF (by decide) (by decide)).trans v64
  replace v1056 : W m10 (M.wb + 1056) = HI * 65536 := hW
  clear hF hW
  repeat sx_step
  -- lr_sub(w + 1088, w + 32, w + 1056) != 0: no borrow
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m11, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  g0_norm_goal
  rw [hw, v32, v1056] at hW
  rw [hw] at hF
  rw [hw, v32, v1056]
  rw [sub_mod_of_le hTl k1] at hW
  simp only [Nat.not_lt.mpr k1, decide_false]
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  replace v64 : W m11 (M.wb + 64) = HI := (bk_Wf hF (by decide)).trans v64
  clear hF
  generalize hBV : T - HI * 65536 = BV at hW
  have hBVl : BV < 65536 := by omega
  repeat sx_step
  -- lr_copy(w + 96, w + 1088)
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m12, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  rw [hw] at hW' hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  replace v64 : W m12 (M.wb + 64) = HI := (bk_Wf hF (by decide)).trans v64
  have v96 : W m12 (M.wb + 96) = BV := hW'.trans hW
  clear hF hW hW'
  repeat sx_step
  -- lr_set(w + 1056, 32768)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m13, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  replace v64 : W m13 (M.wb + 64) = HI := (bk_Wf hF (by decide)).trans v64
  replace v96 : W m13 (M.wb + 96) = BV := (bk_Wf hF (by decide)).trans v96
  replace v1056 : W m13 (M.wb + 1056) = 32768 := by simpa using hW
  clear hF hW
  -- the out_bid block, joined
  refine bk_join (pre := [_, _]) (fun s => ∃ (m : Mem) (cr : Bool) (cv : Word), s = bk_st σ M.w a cv m cr ∧
      H.Rel m (S2.set (52, 0, 0) (bk_sx BV)) ∧ Ag (Own M.wb M.fl a.toNat) M.wb m1 m ∧ W m (M.wb + 64) = HI) ?_ ?_
  · repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [hw, v96, v1056]
    by_cases b1 : 32768 ≤ BV
    case neg =>
      simp only [bk_cmpCode_ne_zero, b1, ite_false]
      repeat sx_step
      refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
      · dx_side
      rintro o τ ⟨⟨r, rfl⟩, m14, _, rfl, hR, hF⟩
      simp only [Post.bind_ok']
      g0_norm hR
      rw [hw, bk_z hG, z1, v96] at hR
      repeat sx_step
      exact Or.inl ⟨_, _, _, rfl, by simp only [bk_sx, b1, ite_false]; exact hR, Ag.keep hG hF,
        (bk_Wk hF (by decide)).trans v64⟩
    simp only [bk_cmpCode_ne_zero, b1, ite_true]
    repeat sx_step
    -- lr_set(w + 1056, NEG16)
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m14, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := bk_rel H hR hF (by decide)
    replace hG := bk_agf hG hF (by decide)
    replace v64 : W m14 (M.wb + 64) = HI := (bk_Wf hF (by decide)).trans v64
    replace v96 : W m14 (M.wb + 96) = BV := (bk_Wf hF (by decide)).trans v96
    replace v1056 : W m14 (M.wb + 1056) = bkN16 := by simpa using hW
    clear hF hW
    repeat sx_step
    -- lr_add(w + 1088, w + 96, w + 1056) != 0: no carry
    refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m15, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    g0_norm_goal
    rw [hw, v96, v1056] at hW
    rw [hw] at hF
    rw [hw, v96, v1056]
    have hin : BV + bkN16 < 2 ^ 256 := by simp only [Nat.reducePow]; omega
    simp only [Nat.not_le.mpr hin, decide_false]
    rw [Nat.mod_eq_of_lt hin] at hW
    replace hR := bk_rel H hR hF (by decide)
    replace hG := bk_agf hG hF (by decide)
    replace v64 : W m15 (M.wb + 64) = HI := (bk_Wf hF (by decide)).trans v64
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
    · dx_side
    rintro o τ ⟨⟨r, rfl⟩, m16, _, rfl, hR, hF⟩
    simp only [Post.bind_ok']
    g0_norm hR
    rw [hw, bk_z hG, z1, hW] at hR
    repeat sx_step
    exact Or.inl ⟨_, _, _, rfl, by simp only [bk_sx, b1, ite_true]; exact hR, Ag.keep hG hF,
      (bk_Wk hF (by decide)).trans v64⟩
  rintro s ⟨m17, _, _, rfl, hR, hG, v64⟩
  simp only [bk_st]
  repeat sx_step
  -- lr_divc(w + 1056, w + 64, 65536)
  refine (H.divc _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · decide
  · dx_side
  rintro o τ ⟨rfl, m18, _, rfl, hR, hF, hW⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  rw [v64] at hW
  replace hG := bk_ag hG hF (by decide)
  replace v64 : W m18 (M.wb + 64) = HI := (bk_Wo hF (by decide) (by decide)).trans v64
  clear hF
  generalize hH2 : HI / 65536 = H2 at hW
  have k2 : H2 * 65536 ≤ HI := hH2 ▸ Nat.div_mul_le_self _ _
  have hHIl : HI < bkP := v64 ▸ W_lt _ _
  repeat sx_step
  -- lr_mulc(w + 1088, w + 1056, 65536) != 0: fits
  refine (H.mulc _ _ _ _ _ hR ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨m19, _, rfl, hR, hF, hM⟩
  g0_norm hM
  g0_norm hF
  rw [hw] at hF hM
  rw [hW] at hM
  rcases hM with ⟨-, rfl, hW'⟩ | ⟨hov, -⟩
  case inr => exfalso; simp only [Nat.reducePow] at hov; omega
  simp only [Post.bind_ok']
  replace hG := bk_ag hG hF (by decide)
  replace v64 : W m19 (M.wb + 64) = HI := (bk_Wo hF (by decide) (by decide)).trans v64
  have v1088 : W m19 (M.wb + 1088) = H2 * 65536 := hW'
  clear hF hW hW'
  repeat sx_step
  -- lr_sub(w + 1120, w + 64, w + 1088) != 0: no borrow
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m20, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  g0_norm_goal
  rw [hw, v64, v1088] at hW
  rw [hw] at hF
  rw [hw, v64, v1088]
  rw [sub_mod_of_le hHIl k2] at hW
  simp only [Nat.not_lt.mpr k2, decide_false]
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  clear hF
  generalize hAv : HI - H2 * 65536 = A at hW
  have hAl : A < 65536 := by omega
  repeat sx_step
  -- lr_copy(w + 128, w + 1120)
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m21, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  rw [hw] at hW' hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  have v128 : W m21 (M.wb + 128) = A := hW'.trans hW
  clear hF hW hW'
  repeat sx_step
  -- lr_set(w + 1056, 32768)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m22, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  replace v128 : W m22 (M.wb + 128) = A := (bk_Wf hF (by decide)).trans v128
  have v1056 : W m22 (M.wb + 1056) = 32768 := by simpa using hW
  clear hF hW
  have hrun := bk_books_run (argv σ.mem a.toNat) arrs S S1 S2 A0 T HI BV H2 A hx0 hS1 hS2 hT hHI hBV hH2 hAv
    k1 (by rw [bk_W256]; omega) k2 (by rw [bk_W256]; omega) (by rw [bk_W256]; omega) (by rw [bk_W256]; omega)
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, v128, v1056]
  by_cases b2 : 32768 ≤ A
  case neg =>
    simp only [bk_cmpCode_ne_zero, b2, ite_false]
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
    · dx_side
    rintro o τ ⟨⟨r, rfl⟩, m23, _, rfl, hR, hF⟩
    simp only [Post.bind_ok']
    g0_norm hR
    rw [hw, bk_z hG, z1, v128] at hR
    repeat sx_step
    refine ⟨0, _, _, rfl, rfl, bk_okM hrun ?_⟩
    simp only [bk_sx, b2, ite_false]
    exact hR
  simp only [bk_cmpCode_ne_zero, b2, ite_true]
  repeat sx_step
  -- lr_set(w + 1056, NEG16)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m23, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  replace v128 : W m23 (M.wb + 128) = A := (bk_Wf hF (by decide)).trans v128
  replace v1056 : W m23 (M.wb + 1056) = bkN16 := by simpa using hW
  clear hF hW
  repeat sx_step
  -- lr_add(w + 1088, w + 128, w + 1056) != 0: no carry
  refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m24, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  g0_norm_goal
  rw [hw, v128, v1056] at hW
  rw [hw] at hF
  rw [hw, v128, v1056]
  have hin : A + bkN16 < 2 ^ 256 := by simp only [Nat.reducePow]; omega
  simp only [Nat.not_le.mpr hin, decide_false]
  rw [Nat.mod_eq_of_lt hin] at hW
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m25, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, bk_z hG, z1, hW] at hR
  repeat sx_step
  refine ⟨0, _, _, rfl, rfl, bk_okM hrun ?_⟩
  simp only [bk_sx, b2, ite_true]
  exact hR

/-! book_index_for_key -/

/-- The ledger's book_index_for_key. -/
theorem bk_bifk_run (args : Nat → Nat) (arrs : Nat → List Nat) (S S1 S2 : Ledger.Store) (A0 T LO HI ID : Nat)
    (hx0 : args 0 = A0) (h1 : S.set (50, 0, 0) (S.get (0, A0, 0)) = S1)
    (h2 : S1.set (51, 0, 0) (S1.get (1, A0, 0)) = S2) (hT : S2.get (2, A0, 0) = T)
    (hLO : T / 4294967296 = LO) (hHI : LO / 4294967296 = HI) (hID : LO - HI * 4294967296 = ID)
    (k1 : HI * 4294967296 ≤ LO) (k2 : HI * 4294967296 < Ledger.W256) :
    Ledger.runOp Ledger.Specs.stablecoin_dex_node op_book_index_for_key args arrs S =
      if S2.get (50, 0, 0) = 0 then (.stop (.revert "PairDoesNotExist"), S) else
      if 0 < ID then (.ok, (S2.set (52, 0, 0) 1).set (49, 0, 0) (ID - 1))
      else (.ok, (S2.set (52, 0, 0) 0).set (49, 0, 0) 0) := by
  by_cases hb : S2.get (50, 0, 0) = 0
  · simp only [hb, ite_true]
    bk_run [hx0, h1, h2, hT, hb, eq_self_iff_true]
  · by_cases hi : 0 < ID
    · have hi1 : 1 ≤ ID := hi
      simp only [hb, hi, ite_true, ite_false]
      bk_run [hx0, h1, h2, hT, hb, hLO, hHI, hID, k1, k2, hi, hi1]
    · simp only [hb, hi, ite_true, ite_false]
      bk_run [hx0, h1, h2, hT, hb, hLO, hHI, hID, k1, k2, hi]

set_option maxHeartbeats 4000000 in
theorem book_index_for_key_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_stablecoin_dex_node_book_index_for_key" [a]) σ
      (OpPostRB H σ (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_book_index_for_key (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA0 : W σ.mem a.toNat = A0
  have hx0 : argv σ.mem a.toNat 0 = A0 := by simp only [argv, Nat.mul_zero, Nat.add_zero]; exact hA0
  apply sx_call F.book_index_for_key rfl (by omega)
  simp only [g0_tlg_stablecoin_dex_node_book_index_for_key]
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
  clear hX1 hC1 hF1 hA0 hz hI
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- get(w + 1056, book_base, a, w)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [a01, z1] at hW
  replace hG := bk_ag hG hF (by decide)
  clear hF
  repeat sx_step
  -- put(out_base, w, w, w + 1056)
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, bk_z hG, z1, hW] at hR
  replace hG := Ag.keep hG hF
  clear hF hW
  generalize hS1 : S.set (50, 0, 0) (S.get (0, A0, 0)) = S1 at hR
  repeat sx_step
  -- get(w + 1056, book_quote, a, w)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [bk_arg0 hG hj1, a01, bk_z hG, z1] at hW
  replace hG := bk_ag hG hF (by decide)
  clear hF
  repeat sx_step
  -- put(out_quote, w, w, w + 1056)
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m5, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, bk_z hG, z1, hW] at hR
  replace hG := Ag.keep hG hF
  clear hF hW
  generalize hS2 : S1.set (51, 0, 0) (S1.get (1, A0, 0)) = S2 at hR
  repeat sx_step
  -- get(w + 1056, book_ticks, a, w)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m6, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [bk_arg0 hG hj1, a01, bk_z hG, z1] at hW
  replace hG := bk_ag hG hF (by decide)
  clear hF
  have hTl : S2.get (2, A0, 0) < bkP := hW ▸ W_lt _ _
  generalize hT : S2.get (2, A0, 0) = T at hW hTl
  repeat sx_step
  -- lr_copy(w + 32, w + 1056)
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m7, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  rw [hw] at hW' hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  have v32 : W m7 (M.wb + 32) = T := hW'.trans hW
  clear hF hW hW'
  repeat sx_step
  -- get(w + 1056, out_base, w, w)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m8, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [bk_z hG, z1] at hW
  replace hG := bk_ag hG hF (by decide)
  replace v32 : W m8 (M.wb + 32) = T := (bk_Wo hF (by decide) (by decide)).trans v32
  clear hF
  repeat sx_step
  -- lr_cmp(w + 1056, w) != 1
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW, bk_z hG, z1]
  have hrun := bk_bifk_run (argv σ.mem a.toNat) arrs S S1 S2 A0 T (T / 4294967296) (T / 4294967296 / 4294967296)
    (T / 4294967296 - T / 4294967296 / 4294967296 * 4294967296) hx0 hS1 hS2 hT rfl rfl rfl
    (Nat.div_mul_le_self _ _) (by rw [bk_W256]; omega)
  by_cases hb : S2.get (50, 0, 0) = 0
  case pos =>
    simp only [cmpCode_ne_one, hb, ne_eq, not_true_eq_false, ite_false]
    repeat sx_step
    exact ⟨1, _, _, rfl, rfl, bk_rev "PairDoesNotExist" (by rw [hrun, if_pos hb]) rfl hR⟩
  simp only [cmpCode_ne_one, hb, ne_eq, not_false_eq_true, ite_true]
  rw [if_neg hb] at hrun
  repeat sx_step
  -- lr_divc(w + 1056, w + 32, 2^32)
  refine (H.divc _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · decide
  · dx_side
  rintro o τ ⟨rfl, m9, _, rfl, hR, hF, hW⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  rw [v32] at hW
  replace hG := bk_ag hG hF (by decide)
  clear hF
  repeat sx_step
  -- lr_copy(w + 64, w + 1056)
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m10, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  rw [hw] at hW' hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  have v64 : W m10 (M.wb + 64) = T / 4294967296 := hW'.trans hW
  clear hF hW hW'
  generalize hLO : T / 4294967296 = LO at v64 hrun
  repeat sx_step
  -- lr_divc(w + 1056, w + 64, 2^32)
  refine (H.divc _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · decide
  · dx_side
  rintro o τ ⟨rfl, m11, _, rfl, hR, hF, hW⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  rw [v64] at hW
  replace hG := bk_ag hG hF (by decide)
  replace v64 : W m11 (M.wb + 64) = LO := (bk_Wo hF (by decide) (by decide)).trans v64
  clear hF
  repeat sx_step
  -- lr_copy(w + 96, w + 1056)
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m12, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  rw [hw] at hW' hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  replace v64 : W m12 (M.wb + 64) = LO := (bk_Wf hF (by decide)).trans v64
  have v96 : W m12 (M.wb + 96) = LO / 4294967296 := hW'.trans hW
  clear hF hW hW'
  generalize hHI : LO / 4294967296 = HI at v96 hrun
  have k1 : HI * 4294967296 ≤ LO := hHI ▸ Nat.div_mul_le_self _ _
  have hLOl : LO < bkP := v64 ▸ W_lt _ _
  repeat sx_step
  -- lr_mulc(w + 1056, w + 96, 2^32) != 0: fits
  refine (H.mulc _ _ _ _ _ hR ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨m13, _, rfl, hR, hF, hM⟩
  g0_norm hM
  g0_norm hF
  rw [hw] at hF hM
  rw [v96] at hM
  rcases hM with ⟨-, rfl, hW⟩ | ⟨hov, -⟩
  case inr => exfalso; simp only [Nat.reducePow] at hov; omega
  simp only [Post.bind_ok']
  replace hG := bk_ag hG hF (by decide)
  replace v64 : W m13 (M.wb + 64) = LO := (bk_Wo hF (by decide) (by decide)).trans v64
  clear hF
  repeat sx_step
  -- lr_sub(w + 1088, w + 64, w + 1056) != 0: no borrow
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m14, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  g0_norm_goal
  rw [hw, v64, hW] at hW'
  rw [hw] at hF
  rw [hw, v64, hW]
  rw [sub_mod_of_le hLOl k1] at hW'
  simp only [Nat.not_lt.mpr k1, decide_false]
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  clear hF hW
  generalize hID : LO - HI * 4294967296 = ID at hW' hrun
  repeat sx_step
  -- lr_copy(w + 128, w + 1088)
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m15, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  have v128 : W m15 (M.wb + 128) = ID := hW.trans hW'
  clear hF hW hW'
  repeat sx_step
  -- lr_cmp(w + 128, w) == 2
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, v128, bk_z hG, z1]
  by_cases hi : 0 < ID
  case neg =>
    rw [if_neg hi] at hrun
    simp only [bk_cmpCode_eq_two, hi, ite_false]
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
    · dx_side
    rintro o τ ⟨⟨r, rfl⟩, m16, _, rfl, hR, hF⟩
    simp only [Post.bind_ok']
    g0_norm hR
    rw [hw, bk_z hG, z1] at hR
    replace hG := Ag.keep hG hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
    · dx_side
    rintro o τ ⟨⟨r, rfl⟩, m17, _, rfl, hR, hF⟩
    simp only [Post.bind_ok']
    g0_norm hR
    rw [hw, bk_z hG, z1] at hR
    repeat sx_step
    exact ⟨0, _, _, rfl, rfl, bk_ok hrun hR⟩
  rw [if_pos hi] at hrun
  simp only [bk_cmpCode_eq_two, hi, ite_true]
  repeat sx_step
  -- lr_set(w + 1056, 1)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m16, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  replace v128 : W m16 (M.wb + 128) = ID := (bk_Wf hF (by decide)).trans v128
  replace hW : W m16 (M.wb + 1056) = 1 := by simpa using hW
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m17, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, bk_z hG, z1, hW] at hR
  replace hG := Ag.keep hG hF
  replace v128 : W m17 (M.wb + 128) = ID := (bk_Wk hF (by decide)).trans v128
  clear hF hW
  repeat sx_step
  -- lr_set(w + 1056, 1)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m18, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  replace v128 : W m18 (M.wb + 128) = ID := (bk_Wf hF (by decide)).trans v128
  replace hW : W m18 (M.wb + 1056) = 1 := by simpa using hW
  clear hF
  have hIDl : ID < bkP := v128 ▸ W_lt _ _
  repeat sx_step
  -- lr_sub(w + 1088, w + 128, w + 1056) != 0: no borrow
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m19, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  g0_norm_goal
  rw [hw, v128, hW] at hW'
  rw [hw] at hF
  rw [hw, v128, hW]
  have hi1 : 1 ≤ ID := hi
  rw [sub_mod_of_le hIDl hi1] at hW'
  simp only [Nat.not_lt.mpr hi1, decide_false]
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  clear hF hW
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m20, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, bk_z hG, z1, hW'] at hR
  repeat sx_step
  exact ⟨0, _, _, rfl, rfl, bk_ok hrun hR⟩

/-! set_book_index -/

theorem bk_le_max {x : Nat} (h : x < bkP) : x ≤ bkM := by omega

theorem bk_cmpCode_eq_zero (x y : Nat) : cmpCode x y = 0#64 ↔ x < y := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]

/-- The ledger's set_book_index. -/
theorem bk_sbi_run (args : Nat → Nat) (arrs : Nat → List Nat) (S S1 S2 : Ledger.Store) (I Kk T LO HI ID KW X : Nat)
    (hx0 : args 0 = I) (hx1 : args 1 = Kk) (hN : S.get (5, 0, 0) < Ledger.W256)
    (h1 : S.set (50, 0, 0) (S.get (0, Kk, 0)) = S1)
    (h2 : S1.set (51, 0, 0) (S1.get (1, Kk, 0)) = S2) (hT : S2.get (2, Kk, 0) = T)
    (hLO : T / 4294967296 = LO) (hHI : LO / 4294967296 = HI) (hID : LO - HI * 4294967296 = ID)
    (k1 : HI * 4294967296 ≤ LO) (k2 : HI * 4294967296 < Ledger.W256) (hKW : T - ID * 4294967296 = KW)
    (k3 : ID * 4294967296 ≤ T) (k4 : ID * 4294967296 < Ledger.W256) (hX : (I + 1) * 4294967296 = X) :
    Ledger.runOp Ledger.Specs.stablecoin_dex_node op_set_book_index args arrs S =
      if S.get (54, 0, 0) = 1 then
       if I < S.get (5, 0, 0) then
        if Kk = S.get (6, I, 0) then
         if S2.get (50, 0, 0) = 0 then (.stop (.revert "PairDoesNotExist"), S) else
         if 0 < ID then (if ID - 1 = I then (.ok, S2) else (.stop (.revert "IndexAlreadySet"), S)) else
         if X < Ledger.W256 then
          (if KW ≤ bkM - X then (.ok, S2.set (2, Kk, 0) (KW + X)) else (.stop (.revert "Unreachable"), S))
         else (.stop .overflow, S)
        else (.stop (.revert "Unreachable"), S)
       else (.stop (.revert "PairDoesNotExist"), S)
      else (.stop (.revert "Unreachable"), S) := by
  by_cases c1 : S.get (54, 0, 0) = 1
  case neg =>
    simp only [c1, ite_false]
    bk_run [c1]
  by_cases c2 : I < S.get (5, 0, 0)
  case neg =>
    simp only [c1, c2, ite_true, ite_false]
    bk_run [hx0, eq_true c1, c2]
  have hI1 : I + 1 < Ledger.W256 := by rw [bk_W256] at hN ⊢; omega
  by_cases c3 : Kk = S.get (6, I, 0)
  case neg =>
    simp only [c1, c2, c3, ite_true, ite_false]
    bk_run [hx0, hx1, eq_true c1, c2, c3]
  by_cases c4 : S2.get (50, 0, 0) = 0
  · simp only [c1, c2, eq_true c3, c4, ite_true, ite_false]
    bk_run [hx0, hx1, eq_true c1, c2, eq_true c3, h1, h2, eq_true c4]
  by_cases c5 : 0 < ID
  · have c5' : 1 ≤ ID := c5
    by_cases c6 : ID - 1 = I
    · simp only [c1, c2, eq_true c3, c4, c5, c6, ite_true, ite_false]
      bk_run [hx0, hx1, eq_true c1, c2, eq_true c3, h1, h2, c4, hT, hLO, hHI, hID, k1, k2, c5, c5', eq_true c6]
    · simp only [c1, c2, eq_true c3, c4, c5, c6, ite_true, ite_false]
      bk_run [hx0, hx1, eq_true c1, c2, eq_true c3, h1, h2, c4, hT, hLO, hHI, hID, k1, k2, c5, c5', c6]
  by_cases c7 : X < Ledger.W256
  case neg =>
    simp only [c1, c2, eq_true c3, c4, c5, c7, ite_true, ite_false]
    bk_run [hx0, hx1, eq_true c1, c2, eq_true c3, h1, h2, c4, hT, hLO, hHI, hID, k1, k2, c5, hKW, k3, k4, hX, hI1, c7]
  have c7' : X ≤ bkM := by rw [bk_W256] at c7; omega
  by_cases c8 : KW ≤ bkM - X
  · have c9 : KW + X < Ledger.W256 := by rw [bk_W256]; omega
    simp only [c1, c2, eq_true c3, c4, c5, c7, c8, ite_true, ite_false]
    bk_run [hx0, hx1, eq_true c1, c2, eq_true c3, h1, h2, c4, hT, hLO, hHI, hID, k1, k2, c5, hKW, k3, k4, hX, hI1, c7,
      c7', c8, c9]
  · simp only [c1, c2, eq_true c3, c4, c5, c7, c8, ite_true, ite_false]
    bk_run [hx0, hx1, eq_true c1, c2, eq_true c3, h1, h2, c4, hT, hLO, hHI, hID, k1, k2, c5, hKW, k3, k4, hX, hI1, c7,
      c7', c8]

theorem bk_sbi_r1 (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) (c1 : ¬ S.get (54, 0, 0) = 1) :
    (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_set_book_index args arrs S).1 = .stop (.revert "Unreachable") := by
  bk_run [c1]

theorem bk_sbi_r2 (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) (I : Nat) (hx0 : args 0 = I)
    (c1 : S.get (54, 0, 0) = 1) (c2 : ¬ I < S.get (5, 0, 0)) :
    (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_set_book_index args arrs S).1 =
      .stop (.revert "PairDoesNotExist") := by
  bk_run [hx0, eq_true c1, c2]

theorem bk_sbi_r3 (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) (I Kk : Nat) (hx0 : args 0 = I)
    (hx1 : args 1 = Kk) (c1 : S.get (54, 0, 0) = 1) (c2 : I < S.get (5, 0, 0)) (c3 : ¬ Kk = S.get (6, I, 0)) :
    (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_set_book_index args arrs S).1 = .stop (.revert "Unreachable") := by
  bk_run [hx0, hx1, eq_true c1, eq_true c2, c3]

set_option maxHeartbeats 8000000 in
theorem set_book_index_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_stablecoin_dex_node_set_book_index" [a]) σ
      (OpPostRB H σ (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_set_book_index (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA0 : W σ.mem a.toNat = I0
  generalize hA1 : W σ.mem (a.toNat + 32) = K0
  have hx0 : argv σ.mem a.toNat 0 = I0 := by simp only [argv, Nat.mul_zero, Nat.add_zero]; exact hA0
  have hx1 : argv σ.mem a.toNat 1 = K0 := by simp only [argv]; exact hA1
  apply sx_call F.set_book_index rfl (by omega)
  simp only [g0_tlg_stablecoin_dex_node_set_book_index]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  replace hR : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have a01 : W m1 a.toNat = I0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA0]
  have a11 : W m1 (a.toNat + 32) = K0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA1]
  clear hX1 hC1 hF1 hA0 hA1 hz hI
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  have hI0l : I0 < bkP := a01 ▸ W_lt _ _
  repeat sx_step
  -- get(w + 1056, kept, w, w); lr_set(w + 1088, 1); lr_cmp == 1
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [z1] at hW
  replace hG := bk_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m3, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  rw [hw] at hW' hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  replace hW : W m3 (M.wb + 1056) = S.get (54, 0, 0) := (bk_Wf hF (by decide)).trans hW
  replace hW' : W m3 (M.wb + 1088) = 1 := by simpa using hW'
  clear hF
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW, hW']
  clear hW hW'
  by_cases c1 : S.get (54, 0, 0) = 1
  case neg =>
    simp only [bk_cmpCode_eq_one, c1, ite_false]
    repeat sx_step
    exact ⟨4, _, _, rfl, rfl, bk_rev "Unreachable" (bk_sbi_r1 _ arrs S c1) rfl hR⟩
  simp only [bk_cmpCode_eq_one, c1, ite_true]
  repeat sx_step
  -- get(w + 1056, book_keys_len, w, w); lr_copy(w + 32, w + 1056)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [bk_z hG, z1] at hW
  replace hG := bk_ag hG hF (by decide)
  clear hF
  have hNl : S.get (5, 0, 0) < bkP := hW ▸ W_lt _ _
  repeat sx_step
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m5, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  rw [hw] at hW' hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  have v32 : W m5 (M.wb + 32) = S.get (5, 0, 0) := hW'.trans hW
  clear hF hW hW'
  repeat sx_step
  -- lr_cmp(a, w + 32) == 0
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, v32, bk_arg0 hG hj1, a01]
  by_cases c2 : I0 < S.get (5, 0, 0)
  case neg =>
    simp only [bk_cmpCode_eq_zero, c2, ite_false]
    repeat sx_step
    exact ⟨1, _, _, rfl, rfl, bk_rev "PairDoesNotExist" (bk_sbi_r2 _ arrs S I0 hx0 c1 c2) rfl hR⟩
  simp only [bk_cmpCode_eq_zero, c2, ite_true]
  repeat sx_step
  -- get(w + 1056, book_keys, a, w); lr_cmp(a + 32, w + 1056) == 1
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m6, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [bk_arg0 hG hj1, a01, bk_z hG, z1] at hW
  replace hG := bk_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW, bk_arg hG hj1 32 (by decide), a11]
  clear hW
  by_cases c3 : K0 = S.get (6, I0, 0)
  case neg =>
    simp only [bk_cmpCode_eq_one, c3, ite_false]
    repeat sx_step
    exact ⟨4, _, _, rfl, rfl, bk_rev "Unreachable" (bk_sbi_r3 _ arrs S I0 K0 hx0 hx1 c1 c2 c3) rfl hR⟩
  simp only [bk_cmpCode_eq_one, eq_true c3, ite_true]
  repeat sx_step
  -- get(w + 1056, book_base, a + 32, w)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m7, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [bk_arg hG hj1 32 (by decide), a11, bk_z hG, z1] at hW
  replace hG := bk_ag hG hF (by decide)
  clear hF
  repeat sx_step
  -- put(out_base, w, w, w + 1056)
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m8, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, bk_z hG, z1, hW] at hR
  replace hG := Ag.keep hG hF
  clear hF hW
  generalize hS1 : S.set (50, 0, 0) (S.get (0, K0, 0)) = S1 at hR
  repeat sx_step
  -- get(w + 1056, book_quote, a + 32, w)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m9, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [bk_arg hG hj1 32 (by decide), a11, bk_z hG, z1] at hW
  replace hG := bk_ag hG hF (by decide)
  clear hF
  repeat sx_step
  -- put(out_quote, w, w, w + 1056)
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m10, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, bk_z hG, z1, hW] at hR
  replace hG := Ag.keep hG hF
  clear hF hW
  generalize hS2 : S1.set (51, 0, 0) (S1.get (1, K0, 0)) = S2 at hR
  repeat sx_step
  -- get(w + 1056, book_ticks, a + 32, w); lr_copy(w + 64, w + 1056)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m11, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [bk_arg hG hj1 32 (by decide), a11, bk_z hG, z1] at hW
  replace hG := bk_ag hG hF (by decide)
  clear hF
  have hTl : S2.get (2, K0, 0) < bkP := hW ▸ W_lt _ _
  generalize hT : S2.get (2, K0, 0) = T at hW hTl
  repeat sx_step
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m12, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  rw [hw] at hW' hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  have v64 : W m12 (M.wb + 64) = T := hW'.trans hW
  clear hF hW hW'
  -- the ledger's run from here
  have hrun := bk_sbi_run (argv σ.mem a.toNat) arrs S S1 S2 I0 K0 T (T / 4294967296) (T / 4294967296 / 4294967296)
    (T / 4294967296 - T / 4294967296 / 4294967296 * 4294967296)
    (T - (T / 4294967296 - T / 4294967296 / 4294967296 * 4294967296) * 4294967296) ((I0 + 1) * 4294967296)
    hx0 hx1 (by rw [bk_W256]; exact hNl) hS1 hS2 hT rfl rfl rfl (Nat.div_mul_le_self _ _)
    (by rw [bk_W256]; omega) rfl (by omega) (by rw [bk_W256]; omega) rfl
  rw [if_pos c1, if_pos c2, if_pos c3] at hrun
  repeat sx_step
  -- get(w + 1056, out_base, w, w); lr_cmp(w + 1056, w) != 1
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m13, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [bk_z hG, z1] at hW
  replace hG := bk_ag hG hF (by decide)
  replace v64 : W m13 (M.wb + 64) = T := (bk_Wo hF (by decide) (by decide)).trans v64
  clear hF
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW, bk_z hG, z1]
  clear hW
  by_cases c4 : S2.get (50, 0, 0) = 0
  case pos =>
    simp only [cmpCode_ne_one, c4, ne_eq, not_true_eq_false, ite_false]
    repeat sx_step
    exact ⟨1, _, _, rfl, rfl, bk_rev "PairDoesNotExist" (by rw [hrun, if_pos c4]) rfl hR⟩
  simp only [cmpCode_ne_one, c4, ne_eq, not_false_eq_true, ite_true]
  rw [if_neg c4] at hrun
  repeat sx_step
  -- lr_divc(w + 1056, w + 64, 2^32); lr_copy(w + 96, w + 1056)
  refine (H.divc _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · decide
  · dx_side
  rintro o τ ⟨rfl, m14, _, rfl, hR, hF, hW⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  rw [v64] at hW
  replace hG := bk_ag hG hF (by decide)
  replace v64 : W m14 (M.wb + 64) = T := (bk_Wo hF (by decide) (by decide)).trans v64
  clear hF
  repeat sx_step
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m15, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  rw [hw] at hW' hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  replace v64 : W m15 (M.wb + 64) = T := (bk_Wf hF (by decide)).trans v64
  have v96 : W m15 (M.wb + 96) = T / 4294967296 := hW'.trans hW
  clear hF hW hW'
  generalize hLO : T / 4294967296 = LO at v96 hrun
  have hLOl : LO < bkP := v96 ▸ W_lt _ _
  repeat sx_step
  -- lr_divc(w + 1056, w + 96, 2^32)
  refine (H.divc _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · decide
  · dx_side
  rintro o τ ⟨rfl, m16, _, rfl, hR, hF, hW⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  rw [v96] at hW
  replace hG := bk_ag hG hF (by decide)
  replace v64 : W m16 (M.wb + 64) = T := (bk_Wo hF (by decide) (by decide)).trans v64
  replace v96 : W m16 (M.wb + 96) = LO := (bk_Wo hF (by decide) (by decide)).trans v96
  clear hF
  generalize hHI : LO / 4294967296 = HI at hW hrun
  have k1 : HI * 4294967296 ≤ LO := hHI ▸ Nat.div_mul_le_self _ _
  repeat sx_step
  -- lr_mulc(w + 1088, w + 1056, 2^32) != 0: fits
  refine (H.mulc _ _ _ _ _ hR ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨m17, _, rfl, hR, hF, hM⟩
  g0_norm hM
  g0_norm hF
  rw [hw] at hF hM
  rw [hW] at hM
  rcases hM with ⟨-, rfl, hW'⟩ | ⟨hov, -⟩
  case inr => exfalso; simp only [Nat.reducePow] at hov; omega
  simp only [Post.bind_ok']
  replace hG := bk_ag hG hF (by decide)
  replace v64 : W m17 (M.wb + 64) = T := (bk_Wo hF (by decide) (by decide)).trans v64
  replace v96 : W m17 (M.wb + 96) = LO := (bk_Wo hF (by decide) (by decide)).trans v96
  clear hF hW
  repeat sx_step
  -- lr_sub(w + 1120, w + 96, w + 1088) != 0: no borrow
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m18, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  g0_norm_goal
  rw [hw, v96, hW'] at hW
  rw [hw] at hF
  rw [hw, v96, hW']
  rw [sub_mod_of_le hLOl k1] at hW
  simp only [Nat.not_lt.mpr k1, decide_false]
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  replace v64 : W m18 (M.wb + 64) = T := (bk_Wf hF (by decide)).trans v64
  clear hF hW'
  generalize hID : LO - HI * 4294967296 = ID at hW hrun
  have hIDs : ID < 4294967296 := by omega
  repeat sx_step
  -- lr_copy(w + 128, w + 1120)
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m19, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  rw [hw] at hW' hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  replace v64 : W m19 (M.wb + 64) = T := (bk_Wf hF (by decide)).trans v64
  have v128 : W m19 (M.wb + 128) = ID := hW'.trans hW
  clear hF hW hW'
  repeat sx_step
  -- lr_cmp(w + 128, w) == 2
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, v128, bk_z hG, z1]
  by_cases c5 : 0 < ID
  · rw [if_pos c5] at hrun
    simp only [bk_cmpCode_eq_two, c5, ite_true]
    repeat sx_step
    -- lr_set(w + 1056, 1); lr_sub(w + 1088, w + 128, w + 1056); lr_cmp(w + 1088, a) == 1
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m20, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := bk_rel H hR hF (by decide)
    replace hG := bk_agf hG hF (by decide)
    replace v128 : W m20 (M.wb + 128) = ID := (bk_Wf hF (by decide)).trans v128
    replace hW : W m20 (M.wb + 1056) = 1 := by simpa using hW
    clear hF
    have hIDl : ID < bkP := v128 ▸ W_lt _ _
    repeat sx_step
    refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m21, _, rfl, hW', hF⟩
    simp only [Post.bind_ok']
    g0_norm hW'
    g0_norm hF
    g0_norm_goal
    rw [hw, v128, hW] at hW'
    rw [hw] at hF
    rw [hw, v128, hW]
    have c5' : 1 ≤ ID := c5
    rw [sub_mod_of_le hIDl c5'] at hW'
    simp only [Nat.not_lt.mpr c5', decide_false]
    replace hR := bk_rel H hR hF (by decide)
    replace hG := bk_agf hG hF (by decide)
    clear hF hW
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [hw, hW', bk_arg0 hG hj1, a01]
    by_cases c6 : ID - 1 = I0
    · simp only [bk_cmpCode_eq_one, c6, ite_true]
      rw [if_pos c6] at hrun
      repeat sx_step
      exact ⟨0, _, _, rfl, rfl, bk_ok hrun hR⟩
    · simp only [bk_cmpCode_eq_one, c6, ite_false]
      repeat sx_step
      exact ⟨5, _, _, rfl, rfl, bk_rev "IndexAlreadySet" (by rw [hrun, if_neg c6]) rfl hR⟩
  rw [if_neg c5] at hrun
  have hID0 : ID = 0 := by omega
  simp only [bk_cmpCode_eq_two, c5, ite_false]
  repeat sx_step
  -- get(w + 1056, book_ticks, a + 32, w); lr_copy(w + 160, w + 1056)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m20, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [bk_arg hG hj1 32 (by decide), a11, bk_z hG, z1, hT] at hW
  replace hG := bk_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m21, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  rw [hw] at hW' hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  have v160 : W m21 (M.wb + 160) = T := hW'.trans hW
  clear hF hW hW'
  repeat sx_step
  -- lr_divc(w + 1056, w + 160, 2^32); lr_copy(w + 192, w + 1056)
  refine (H.divc _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · decide
  · dx_side
  rintro o τ ⟨rfl, m22, _, rfl, hR, hF, hW⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  rw [v160, hLO] at hW
  replace hG := bk_ag hG hF (by decide)
  replace v160 : W m22 (M.wb + 160) = T := (bk_Wo hF (by decide) (by decide)).trans v160
  clear hF
  repeat sx_step
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m23, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  rw [hw] at hW' hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  replace v160 : W m23 (M.wb + 160) = T := (bk_Wf hF (by decide)).trans v160
  have v192 : W m23 (M.wb + 192) = LO := hW'.trans hW
  clear hF hW hW'
  repeat sx_step
  -- lr_divc(w + 1056, w + 192, 2^32)
  refine (H.divc _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · decide
  · dx_side
  rintro o τ ⟨rfl, m24, _, rfl, hR, hF, hW⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  rw [v192, hHI] at hW
  replace hG := bk_ag hG hF (by decide)
  replace v160 : W m24 (M.wb + 160) = T := (bk_Wo hF (by decide) (by decide)).trans v160
  replace v192 : W m24 (M.wb + 192) = LO := (bk_Wo hF (by decide) (by decide)).trans v192
  clear hF
  repeat sx_step
  -- lr_mulc(w + 1088, w + 1056, 2^32) != 0: fits
  refine (H.mulc _ _ _ _ _ hR ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨m25, _, rfl, hR, hF, hM⟩
  g0_norm hM
  g0_norm hF
  rw [hw] at hF hM
  rw [hW] at hM
  rcases hM with ⟨-, rfl, hW'⟩ | ⟨hov, -⟩
  case inr => exfalso; simp only [Nat.reducePow] at hov; omega
  simp only [Post.bind_ok']
  replace hG := bk_ag hG hF (by decide)
  replace v160 : W m25 (M.wb + 160) = T := (bk_Wo hF (by decide) (by decide)).trans v160
  replace v192 : W m25 (M.wb + 192) = LO := (bk_Wo hF (by decide) (by decide)).trans v192
  clear hF hW
  repeat sx_step
  -- lr_sub(w + 1120, w + 192, w + 1088) != 0: no borrow
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m26, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  g0_norm_goal
  rw [hw, v192, hW'] at hW
  rw [hw] at hF
  rw [hw, v192, hW']
  rw [sub_mod_of_le hLOl k1, hID] at hW
  simp only [Nat.not_lt.mpr k1, decide_false]
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  replace v160 : W m26 (M.wb + 160) = T := (bk_Wf hF (by decide)).trans v160
  clear hF hW'
  repeat sx_step
  -- lr_mulc(w + 1152, w + 1120, 2^32) != 0: fits
  refine (H.mulc _ _ _ _ _ hR ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨m27, _, rfl, hR, hF, hM⟩
  g0_norm hM
  g0_norm hF
  rw [hw] at hF hM
  rw [hW] at hM
  rcases hM with ⟨-, rfl, hW'⟩ | ⟨hov, -⟩
  case inr => exfalso; simp only [Nat.reducePow] at hov; omega
  simp only [Post.bind_ok']
  replace hG := bk_ag hG hF (by decide)
  replace v160 : W m27 (M.wb + 160) = T := (bk_Wo hF (by decide) (by decide)).trans v160
  clear hF hW
  have k3 : ID * 4294967296 ≤ T := by rw [hID0, Nat.zero_mul]; exact Nat.zero_le _
  repeat sx_step
  -- lr_sub(w + 1184, w + 160, w + 1152) != 0: no borrow
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m28, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  g0_norm_goal
  rw [hw, v160, hW'] at hW
  rw [hw] at hF
  rw [hw, v160, hW']
  rw [sub_mod_of_le hTl k3] at hW
  simp only [Nat.not_lt.mpr k3, decide_false]
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  clear hF hW'
  generalize hKW : T - ID * 4294967296 = KW at hW hrun
  repeat sx_step
  -- lr_copy(w + 224, w + 1184)
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m29, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  rw [hw] at hW' hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  have v224 : W m29 (M.wb + 224) = KW := hW'.trans hW
  clear hF hW hW'
  repeat sx_step
  -- lr_set(w + 1056, max); lr_set(w + 1088, 1)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m30, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  replace v224 : W m30 (M.wb + 224) = KW := (bk_Wf hF (by decide)).trans v224
  have v1056 : W m30 (M.wb + 1056) = bkM := by simpa using hW
  clear hF hW
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m31, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  replace v224 : W m31 (M.wb + 224) = KW := (bk_Wf hF (by decide)).trans v224
  replace v1056 : W m31 (M.wb + 1056) = bkM := (bk_Wf hF (by decide)).trans v1056
  replace hW : W m31 (M.wb + 1088) = 1 := by simpa using hW
  clear hF
  have hI1 : I0 + 1 < 2 ^ 256 := by simp only [Nat.reducePow]; omega
  repeat sx_step
  -- lr_add(w + 1120, a, w + 1088) != 0: no carry
  refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m32, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  g0_norm_goal
  rw [hw, bk_arg0 hG hj1, a01, hW] at hW'
  rw [hw] at hF
  rw [hw, bk_arg0 hG hj1, a01, hW]
  simp only [Nat.not_le.mpr hI1, decide_false]
  rw [Nat.mod_eq_of_lt hI1] at hW'
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  replace v224 : W m32 (M.wb + 224) = KW := (bk_Wf hF (by decide)).trans v224
  replace v1056 : W m32 (M.wb + 1056) = bkM := (bk_Wf hF (by decide)).trans v1056
  clear hF hW
  repeat sx_step
  -- lr_mulc(w + 1152, w + 1120, 2^32) != 0: the ledger's overflow
  refine (H.mulc _ _ _ _ _ hR ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨m33, _, rfl, hR, hF, hM⟩
  g0_norm hM
  g0_norm hF
  rw [hw] at hF hM
  rw [hW'] at hM
  rcases hM with ⟨hXl, rfl, hW⟩ | ⟨hov, rfl⟩
  case inr =>
    simp only [Post.bind_ok']
    repeat sx_step
    have c7 : ¬ (I0 + 1) * 4294967296 < Ledger.W256 := by rw [bk_W256]; simp only [Nat.reducePow] at hov; omega
    exact ⟨Gen0.LR_FAULT, _, _, rfl, rfl, bk_fault (by rw [hrun, if_neg c7])⟩
  simp only [Post.bind_ok']
  have c7 : (I0 + 1) * 4294967296 < Ledger.W256 := by rw [bk_W256]; simp only [Nat.reducePow] at hXl; omega
  rw [if_pos c7] at hrun
  replace hG := bk_ag hG hF (by decide)
  replace v224 : W m33 (M.wb + 224) = KW := (bk_Wo hF (by decide) (by decide)).trans v224
  replace v1056 : W m33 (M.wb + 1056) = bkM := (bk_Wo hF (by decide) (by decide)).trans v1056
  clear hF hW'
  have c7' : (I0 + 1) * 4294967296 ≤ bkM := bk_le_max (bk_W256 ▸ c7)
  repeat sx_step
  -- lr_sub(w + 1184, w + 1056, w + 1152) != 0: no borrow
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m34, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  g0_norm_goal
  rw [hw, v1056, hW] at hW'
  rw [hw] at hF
  rw [hw, v1056, hW]
  rw [sub_mod_of_le (by simp only [Nat.reducePow]; omega) c7'] at hW'
  simp only [Nat.not_lt.mpr c7', decide_false]
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  replace v224 : W m34 (M.wb + 224) = KW := (bk_Wf hF (by decide)).trans v224
  clear hF hW
  repeat sx_step
  -- lr_cmp(w + 224, w + 1184) != 2
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, v224, hW']
  by_cases c8 : KW ≤ bkM - (I0 + 1) * 4294967296
  case neg =>
    simp only [cmpCode_ne_two, c8, ite_false]
    repeat sx_step
    exact ⟨4, _, _, rfl, rfl, bk_rev "Unreachable" (by rw [hrun, if_neg c8]) rfl hR⟩
  rw [if_pos c8] at hrun
  simp only [cmpCode_ne_two, c8, ite_true]
  repeat sx_step
  -- lr_set(w + 1056, 1); lr_add(w + 1088, a, w + 1056)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m35, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  replace v224 : W m35 (M.wb + 224) = KW := (bk_Wf hF (by decide)).trans v224
  replace hW : W m35 (M.wb + 1056) = 1 := by simpa using hW
  clear hF hW'
  repeat sx_step
  refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m36, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  g0_norm_goal
  rw [hw, bk_arg0 hG hj1, a01, hW] at hW'
  rw [hw] at hF
  rw [hw, bk_arg0 hG hj1, a01, hW]
  simp only [Nat.not_le.mpr hI1, decide_false]
  rw [Nat.mod_eq_of_lt hI1] at hW'
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  replace v224 : W m36 (M.wb + 224) = KW := (bk_Wf hF (by decide)).trans v224
  clear hF hW
  repeat sx_step
  -- lr_mulc(w + 1120, w + 1088, 2^32) != 0: fits
  refine (H.mulc _ _ _ _ _ hR ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨m37, _, rfl, hR, hF, hM⟩
  g0_norm hM
  g0_norm hF
  rw [hw] at hF hM
  rw [hW'] at hM
  rcases hM with ⟨-, rfl, hW⟩ | ⟨hov, -⟩
  case inr => exfalso; rw [bk_W256] at c7; simp only [Nat.reducePow] at hov; omega
  simp only [Post.bind_ok']
  replace hG := bk_ag hG hF (by decide)
  replace v224 : W m37 (M.wb + 224) = KW := (bk_Wo hF (by decide) (by decide)).trans v224
  clear hF hW'
  repeat sx_step
  -- lr_add(w + 1152, w + 224, w + 1120) != 0: no carry
  refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m38, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  g0_norm_goal
  rw [hw, v224, hW] at hW'
  rw [hw] at hF
  rw [hw, v224, hW]
  have hin : KW + (I0 + 1) * 4294967296 < 2 ^ 256 := by simp only [Nat.reducePow]; omega
  simp only [Nat.not_le.mpr hin, decide_false]
  rw [Nat.mod_eq_of_lt hin] at hW'
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  clear hF hW
  repeat sx_step
  -- put(book_ticks, a + 32, w, w + 1152)
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m39, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, bk_arg hG hj1 32 (by decide), a11, bk_z hG, z1, hW'] at hR
  repeat sx_step
  exact ⟨0, _, _, rfl, rfl, bk_ok hrun hR⟩

/-! create_pair -/

local notation "bkH" => (115792089237316195423570985008687907853269984665640564039439137263839420088320 : Nat)

/-- Word 4's bytes above its low 8 bytes. -/
def bk_hi (t : Nat) : Nat := t - (t - t / 18446744073709551616 * 18446744073709551616)

/-- The book's key and base written, then its quote from pair_quote. -/
def bk_cp6 (S4 : Ledger.Store) (K B : Nat) : Ledger.Store :=
  (S4.set (0, K, 0) B).set (1, K, 0) ((S4.set (0, K, 0) B).get (58, 0, 0))

/-- create_pair's ledger tail after word 4's write: the push and the outputs. -/
def bk_cpB (S S7 : Ledger.Store) (K : Nat) : Ledger.Outcome × Ledger.Store :=
  if S7.get (5, 0, 0) < 4294967295 then
    (.ok, ((S7.set (5, 0, 0) (S7.get (5, 0, 0) + 1)).set (51, 0, 0)
      ((S7.set (5, 0, 0) (S7.get (5, 0, 0) + 1)).get (58, 0, 0))).set (53, 0, 0) K)
  else (.stop (.revert "VecFull"), S)

/-- create_pair's ledger tail from S6: word 4's write, then bk_cpB. -/
def bk_cpA (S S6 : Ledger.Store) (K : Nat) : Ledger.Outcome × Ledger.Store :=
  if S6.get (59, 0, 0) = 1 then
    if bk_hi (S6.get (2, K, 0)) ≤ bkH then
      if S6.get (49, 0, 0) * 4294967296 < Ledger.W256 then
        if bk_hi (S6.get (2, K, 0)) + 2147450880 + S6.get (49, 0, 0) * 4294967296 < Ledger.W256 then
          bk_cpB S (S6.set (2, K, 0) (bk_hi (S6.get (2, K, 0)) + 2147450880 + S6.get (49, 0, 0) * 4294967296)) K
        else (.stop .overflow, S)
      else (.stop .overflow, S)
    else (.stop (.revert "Unreachable"), S)
  else
    if S6.get (49, 0, 0) * 4294967296 < Ledger.W256 then
      if 2147450880 + S6.get (49, 0, 0) * 4294967296 < Ledger.W256 then
        bk_cpB S (S6.set (2, K, 0) (2147450880 + S6.get (49, 0, 0) * 4294967296)) K
      else (.stop .overflow, S)
    else (.stop .overflow, S)

theorem bk_cp_r1 (args : Nat → Nat) (arrs : Nat → List Nat) (S S1 S2 : Ledger.Store) (K : Nat) (hx1 : args 1 = K)
    (h1 : S.set (50, 0, 0) (S.get (0, K, 0)) = S1) (h2 : S1.set (51, 0, 0) (S1.get (1, K, 0)) = S2)
    (c50 : ¬ S2.get (50, 0, 0) = 0) :
    (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_create_pair args arrs S).1 = .stop (.revert "PairAlreadyExists") := by
  bk_run [hx1, h1, h2, c50]

theorem bk_cp_r2 (args : Nat → Nat) (arrs : Nat → List Nat) (S S1 S2 S3 : Ledger.Store) (K : Nat) (hx1 : args 1 = K)
    (h1 : S.set (50, 0, 0) (S.get (0, K, 0)) = S1) (h2 : S1.set (51, 0, 0) (S1.get (1, K, 0)) = S2)
    (h3 : S2.set (49, 0, 0) 0 = S3) (c50 : S2.get (50, 0, 0) = 0) (c60 : S3.get (60, 0, 0) = 0)
    (c5 : ¬ S3.get (5, 0, 0) < 4294967295) :
    (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_create_pair args arrs S).1 = .stop (.revert "VecFull") := by
  bk_run [hx1, h1, h2, h3, eq_true c50, eq_true c60, c5]

set_option maxHeartbeats 4000000 in
/-- The ledger's create_pair once the book is new: its tail from the store S6 (bk_cpA). -/
theorem bk_cp_mid (args : Nat → Nat) (arrs : Nat → List Nat) (S S1 S2 S3 S4 S6 : Ledger.Store) (B K : Nat)
    (hx0 : args 0 = B) (hx1 : args 1 = K)
    (h1 : S.set (50, 0, 0) (S.get (0, K, 0)) = S1) (h2 : S1.set (51, 0, 0) (S1.get (1, K, 0)) = S2)
    (h3 : S2.set (49, 0, 0) 0 = S3) (c50 : S2.get (50, 0, 0) = 0)
    (hpre : (S3.get (60, 0, 0) = 0 ∧ S3.get (5, 0, 0) < 4294967295 ∧ S3.set (49, 0, 0) (S3.get (5, 0, 0) + 1) = S4) ∨
      (¬ S3.get (60, 0, 0) = 0 ∧ S3 = S4))
    (h6 : bk_cp6 S4 K B = S6) (hT : S6.get (59, 0, 0) = 1 → S6.get (2, K, 0) < Ledger.W256) :
    Ledger.runOp Ledger.Specs.stablecoin_dex_node op_create_pair args arrs S = bk_cpA S S6 K := by
  have h6' : (S4.set (0, K, 0) B).set (1, K, 0) ((S4.set (0, K, 0) B).get (58, 0, 0)) = S6 := h6
  clear h6
  rcases hpre with ⟨c60, c5, h4⟩ | ⟨c60, h4⟩
  · have c5' : S3.get (5, 0, 0) + 1 < Ledger.W256 := by rw [bk_W256]; omega
    by_cases c59 : S6.get (59, 0, 0) = 1
    · have hT2 := hT c59
      have q1 : S6.get (2, K, 0) / 18446744073709551616 * 18446744073709551616 ≤ S6.get (2, K, 0) :=
        Nat.div_mul_le_self _ _
      have q2 : S6.get (2, K, 0) / 18446744073709551616 * 18446744073709551616 < Ledger.W256 :=
        Nat.lt_of_le_of_lt q1 hT2
      have q3 : S6.get (2, K, 0) - S6.get (2, K, 0) / 18446744073709551616 * 18446744073709551616 ≤ S6.get (2, K, 0) :=
        Nat.sub_le _ _
      by_cases d1 : bk_hi (S6.get (2, K, 0)) ≤ bkH
      case neg =>
        simp only [bk_cpA, c59, d1, ite_true, ite_false]
        simp only [bk_hi] at d1
        bk_run [Nat.reduceLeDiff, Nat.reduceSub, hx0, hx1, h1, h2, h3, eq_true c50, eq_true c60, c5, c5', h4, h6',
          eq_true c59, q1, q2, q3, d1]
      have d1' : bk_hi (S6.get (2, K, 0)) + 2147450880 < Ledger.W256 := by rw [bk_W256]; omega
      by_cases d2 : S6.get (49, 0, 0) * 4294967296 < Ledger.W256
      case neg =>
        simp only [bk_cpA, c59, d1, d2, ite_true, ite_false]
        simp only [bk_hi] at d1 d1'
        bk_run [Nat.reduceLeDiff, Nat.reduceSub, hx0, hx1, h1, h2, h3, eq_true c50, eq_true c60, c5, c5', h4, h6',
          eq_true c59, q1, q2, q3, d1, d1', d2]
      by_cases d3 : bk_hi (S6.get (2, K, 0)) + 2147450880 + S6.get (49, 0, 0) * 4294967296 < Ledger.W256
      case neg =>
        simp only [bk_cpA, c59, d1, d2, d3, ite_true, ite_false]
        simp only [bk_hi] at d1 d1' d3
        bk_run [Nat.reduceLeDiff, Nat.reduceSub, hx0, hx1, h1, h2, h3, eq_true c50, eq_true c60, c5, c5', h4, h6',
          eq_true c59, q1, q2, q3, d1, d1', d2, d3]
      generalize h7 : S6.set (2, K, 0) (bk_hi (S6.get (2, K, 0)) + 2147450880 + S6.get (49, 0, 0) * 4294967296) = S7
      have h7' := h7
      simp only [bk_hi] at h7' d1 d1' d3
      by_cases d4 : S7.get (5, 0, 0) < 4294967295
      · have d4' : S7.get (5, 0, 0) + 1 < Ledger.W256 := by rw [bk_W256]; omega
        simp only [bk_cpA, bk_cpB, c59, d4, ite_true, ite_false, bk_hi, d1, d2, d3, h7']
        bk_run [Nat.reduceLeDiff, Nat.reduceSub, hx0, hx1, h1, h2, h3, eq_true c50, eq_true c60, c5, c5', h4, h6',
          eq_true c59, q1, q2, q3, d1, d1', d2, d3, h7', d4, d4']
      · simp only [bk_cpA, bk_cpB, c59, d4, ite_true, ite_false, bk_hi, d1, d2, d3, h7']
        bk_run [Nat.reduceLeDiff, Nat.reduceSub, hx0, hx1, h1, h2, h3, eq_true c50, eq_true c60, c5, c5', h4, h6',
          eq_true c59, q1, q2, q3, d1, d1', d2, d3, h7', d4]
    · by_cases d2 : S6.get (49, 0, 0) * 4294967296 < Ledger.W256
      case neg =>
        simp only [bk_cpA, c59, d2, ite_true, ite_false]
        bk_run [hx0, hx1, h1, h2, h3, eq_true c50, eq_true c60, c5, c5', h4, h6', c59, d2]
      by_cases d3 : 2147450880 + S6.get (49, 0, 0) * 4294967296 < Ledger.W256
      case neg =>
        simp only [bk_cpA, c59, d2, d3, ite_true, ite_false]
        bk_run [hx0, hx1, h1, h2, h3, eq_true c50, eq_true c60, c5, c5', h4, h6', c59, d2, d3]
      generalize h7 : S6.set (2, K, 0) (2147450880 + S6.get (49, 0, 0) * 4294967296) = S7
      by_cases d4 : S7.get (5, 0, 0) < 4294967295
      · have d4' : S7.get (5, 0, 0) + 1 < Ledger.W256 := by rw [bk_W256]; omega
        simp only [bk_cpA, bk_cpB, c59, d2, d3, d4, h7, ite_true, ite_false]
        bk_run [hx0, hx1, h1, h2, h3, eq_true c50, eq_true c60, c5, c5', h4, h6', c59, d2, d3, h7, d4, d4']
      · simp only [bk_cpA, bk_cpB, c59, d2, d3, d4, h7, ite_true, ite_false]
        bk_run [hx0, hx1, h1, h2, h3, eq_true c50, eq_true c60, c5, c5', h4, h6', c59, d2, d3, h7, d4]
  · subst h4
    by_cases c59 : S6.get (59, 0, 0) = 1
    · have hT2 := hT c59
      have q1 : S6.get (2, K, 0) / 18446744073709551616 * 18446744073709551616 ≤ S6.get (2, K, 0) :=
        Nat.div_mul_le_self _ _
      have q2 : S6.get (2, K, 0) / 18446744073709551616 * 18446744073709551616 < Ledger.W256 :=
        Nat.lt_of_le_of_lt q1 hT2
      have q3 : S6.get (2, K, 0) - S6.get (2, K, 0) / 18446744073709551616 * 18446744073709551616 ≤ S6.get (2, K, 0) :=
        Nat.sub_le _ _
      by_cases d1 : bk_hi (S6.get (2, K, 0)) ≤ bkH
      case neg =>
        simp only [bk_cpA, c59, d1, ite_true, ite_false]
        simp only [bk_hi] at d1
        bk_run [Nat.reduceLeDiff, Nat.reduceSub, hx0, hx1, h1, h2, h3, eq_true c50, c60, h6',
          eq_true c59, q1, q2, q3, d1]
      have d1' : bk_hi (S6.get (2, K, 0)) + 2147450880 < Ledger.W256 := by rw [bk_W256]; omega
      by_cases d2 : S6.get (49, 0, 0) * 4294967296 < Ledger.W256
      case neg =>
        simp only [bk_cpA, c59, d1, d2, ite_true, ite_false]
        simp only [bk_hi] at d1 d1'
        bk_run [Nat.reduceLeDiff, Nat.reduceSub, hx0, hx1, h1, h2, h3, eq_true c50, c60, h6',
          eq_true c59, q1, q2, q3, d1, d1', d2]
      by_cases d3 : bk_hi (S6.get (2, K, 0)) + 2147450880 + S6.get (49, 0, 0) * 4294967296 < Ledger.W256
      case neg =>
        simp only [bk_cpA, c59, d1, d2, d3, ite_true, ite_false]
        simp only [bk_hi] at d1 d1' d3
        bk_run [Nat.reduceLeDiff, Nat.reduceSub, hx0, hx1, h1, h2, h3, eq_true c50, c60, h6',
          eq_true c59, q1, q2, q3, d1, d1', d2, d3]
      generalize h7 : S6.set (2, K, 0) (bk_hi (S6.get (2, K, 0)) + 2147450880 + S6.get (49, 0, 0) * 4294967296) = S7
      have h7' := h7
      simp only [bk_hi] at h7' d1 d1' d3
      by_cases d4 : S7.get (5, 0, 0) < 4294967295
      · have d4' : S7.get (5, 0, 0) + 1 < Ledger.W256 := by rw [bk_W256]; omega
        simp only [bk_cpA, bk_cpB, c59, d4, ite_true, ite_false, bk_hi, d1, d2, d3, h7']
        bk_run [Nat.reduceLeDiff, Nat.reduceSub, hx0, hx1, h1, h2, h3, eq_true c50, c60, h6',
          eq_true c59, q1, q2, q3, d1, d1', d2, d3, h7', d4, d4']
      · simp only [bk_cpA, bk_cpB, c59, d4, ite_true, ite_false, bk_hi, d1, d2, d3, h7']
        bk_run [Nat.reduceLeDiff, Nat.reduceSub, hx0, hx1, h1, h2, h3, eq_true c50, c60, h6',
          eq_true c59, q1, q2, q3, d1, d1', d2, d3, h7', d4]
    · by_cases d2 : S6.get (49, 0, 0) * 4294967296 < Ledger.W256
      case neg =>
        simp only [bk_cpA, c59, d2, ite_true, ite_false]
        bk_run [hx0, hx1, h1, h2, h3, eq_true c50, c60, h6', c59, d2]
      by_cases d3 : 2147450880 + S6.get (49, 0, 0) * 4294967296 < Ledger.W256
      case neg =>
        simp only [bk_cpA, c59, d2, d3, ite_true, ite_false]
        bk_run [hx0, hx1, h1, h2, h3, eq_true c50, c60, h6', c59, d2, d3]
      generalize h7 : S6.set (2, K, 0) (2147450880 + S6.get (49, 0, 0) * 4294967296) = S7
      by_cases d4 : S7.get (5, 0, 0) < 4294967295
      · have d4' : S7.get (5, 0, 0) + 1 < Ledger.W256 := by rw [bk_W256]; omega
        simp only [bk_cpA, bk_cpB, c59, d2, d3, d4, h7, ite_true, ite_false]
        bk_run [hx0, hx1, h1, h2, h3, eq_true c50, c60, h6', c59, d2, d3, h7, d4, d4']
      · simp only [bk_cpA, bk_cpB, c59, d2, d3, d4, h7, ite_true, ite_false]
        bk_run [hx0, hx1, h1, h2, h3, eq_true c50, c60, h6', c59, d2, d3, h7, d4]

set_option maxHeartbeats 8000000 in
theorem create_pair_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_stablecoin_dex_node_create_pair" [a]) σ
      (OpPostRB H σ (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_create_pair (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA0 : W σ.mem a.toNat = B0
  generalize hA1 : W σ.mem (a.toNat + 32) = K0
  have hx0 : argv σ.mem a.toNat 0 = B0 := by simp only [argv, Nat.mul_zero, Nat.add_zero]; exact hA0
  have hx1 : argv σ.mem a.toNat 1 = K0 := by simp only [argv]; exact hA1
  apply sx_call F.create_pair rfl (by omega)
  simp only [g0_tlg_stablecoin_dex_node_create_pair]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  replace hR : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have a01 : W m1 a.toNat = B0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA0]
  have a11 : W m1 (a.toNat + 32) = K0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA1]
  clear hX1 hC1 hF1 hA0 hA1 hz hI
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- get(w + 1056, book_base, a + 32, w); put(out_base)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [a11, z1] at hW
  replace hG := bk_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, bk_z hG, z1, hW] at hR
  replace hG := Ag.keep hG hF
  clear hF hW
  generalize hS1 : S.set (50, 0, 0) (S.get (0, K0, 0)) = S1 at hR
  repeat sx_step
  -- get(w + 1056, book_quote, a + 32, w); put(out_quote)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [bk_arg hG hj1 32 (by decide), a11, bk_z hG, z1] at hW
  replace hG := bk_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m5, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, bk_z hG, z1, hW] at hR
  replace hG := Ag.keep hG hF
  clear hF hW
  generalize hS2 : S1.set (51, 0, 0) (S1.get (1, K0, 0)) = S2 at hR
  repeat sx_step
  -- get(w + 1056, book_ticks, a + 32, w); lr_copy(w + 32, w + 1056)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m6, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  replace hG := bk_ag hG hF (by decide)
  clear hF hW
  repeat sx_step
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m7, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  rw [hw] at hW' hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  clear hF hW'
  repeat sx_step
  -- get(w + 1056, out_base, w, w); lr_cmp(w + 1056, w) == 1
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m8, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [bk_z hG, z1] at hW
  replace hG := bk_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW, bk_z hG, z1]
  clear hW
  by_cases c50 : S2.get (50, 0, 0) = 0
  case neg =>
    simp only [bk_cmpCode_eq_one, c50, ite_false]
    repeat sx_step
    exact ⟨2, _, _, rfl, rfl, bk_rev "PairAlreadyExists" (bk_cp_r1 _ arrs S S1 S2 K0 hx1 hS1 hS2 c50) rfl hR⟩
  simp only [bk_cmpCode_eq_one, c50, ite_true]
  repeat sx_step
  -- put(out, w, w, w)
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m9, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, bk_z hG, z1] at hR
  replace hG := Ag.keep hG hF
  clear hF
  generalize hS3 : S2.set (49, 0, 0) 0 = S3 at hR
  repeat sx_step
  -- get(w + 1056, pre_t8, w, w)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m10, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [bk_z hG, z1] at hW
  replace hG := bk_ag hG hF (by decide)
  clear hF
  -- the book index block, joined
  refine bk_join (pre := [_, _]) (fun s => ∃ (m : Mem) (cr : Bool) (cv : Word) (S4 : Ledger.Store),
      s = bk_st σ M.w a cv m cr ∧ H.Rel m S4 ∧ Ag (Own M.wb M.fl a.toNat) M.wb m1 m ∧
      ((S3.get (60, 0, 0) = 0 ∧ S3.get (5, 0, 0) < 4294967295 ∧ S3.set (49, 0, 0) (S3.get (5, 0, 0) + 1) = S4) ∨
        (¬ S3.get (60, 0, 0) = 0 ∧ S3 = S4))) ?_ ?_
  · repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [hw, hW, bk_z hG, z1]
    clear hW
    by_cases c60 : S3.get (60, 0, 0) = 0
    case neg =>
      simp only [bk_cmpCode_eq_one, c60, ite_false]
      repeat sx_step
      exact Or.inl ⟨_, _, _, S3, rfl, hR, hG, by simp [c60]⟩
    simp only [bk_cmpCode_eq_one, c60, ite_true]
    repeat sx_step
    -- get(w + 1056, book_keys_len, w, w); lr_copy(w + 64, w + 1056)
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨⟨r, rfl⟩, m11, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [bk_z hG, z1] at hW
    replace hG := bk_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m12, _, rfl, hW', hF⟩
    simp only [Post.bind_ok']
    g0_norm hW'
    g0_norm hF
    rw [hw] at hW' hF
    replace hR := bk_rel H hR hF (by decide)
    replace hG := bk_agf hG hF (by decide)
    have v64 : W m12 (M.wb + 64) = S3.get (5, 0, 0) := hW'.trans hW
    clear hF hW hW'
    repeat sx_step
    -- lr_set(w + 1056, 2^32 - 1); lr_cmp(w + 64, w + 1056) == 0
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m13, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := bk_rel H hR hF (by decide)
    replace hG := bk_agf hG hF (by decide)
    replace v64 : W m13 (M.wb + 64) = S3.get (5, 0, 0) := (bk_Wf hF (by decide)).trans v64
    replace hW : W m13 (M.wb + 1056) = 4294967295 := by simpa using hW
    clear hF
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [hw, v64, hW]
    clear hW
    by_cases c5 : S3.get (5, 0, 0) < 4294967295
    case neg =>
      simp only [bk_cmpCode_eq_zero, c5, ite_false]
      repeat sx_step
      bk_ret ⟨3, _, _, rfl, rfl, bk_rev "VecFull" (bk_cp_r2 _ arrs S S1 S2 S3 K0 hx1 hS1 hS2 hS3 c50 c60 c5) rfl hR⟩
    simp only [bk_cmpCode_eq_zero, c5, ite_true]
    repeat sx_step
    -- lr_set(w + 1056, 1); lr_add(w + 1088, w + 64, w + 1056)
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m14, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := bk_rel H hR hF (by decide)
    replace hG := bk_agf hG hF (by decide)
    replace v64 : W m14 (M.wb + 64) = S3.get (5, 0, 0) := (bk_Wf hF (by decide)).trans v64
    replace hW : W m14 (M.wb + 1056) = 1 := by simpa using hW
    clear hF
    repeat sx_step
    refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m15, _, rfl, hW', hF⟩
    simp only [Post.bind_ok']
    g0_norm hW'
    g0_norm hF
    g0_norm_goal
    rw [hw, v64, hW] at hW'
    rw [hw] at hF
    rw [hw, v64, hW]
    have hin : S3.get (5, 0, 0) + 1 < 2 ^ 256 := by simp only [Nat.reducePow]; omega
    simp only [Nat.not_le.mpr hin, decide_false]
    rw [Nat.mod_eq_of_lt hin] at hW'
    replace hR := bk_rel H hR hF (by decide)
    replace hG := bk_agf hG hF (by decide)
    clear hF hW
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
    · dx_side
    rintro o τ ⟨⟨r, rfl⟩, m16, _, rfl, hR, hF⟩
    simp only [Post.bind_ok']
    g0_norm hR
    rw [hw, bk_z hG, z1, hW'] at hR
    repeat sx_step
    exact Or.inl ⟨_, _, _, S3.set (49, 0, 0) (S3.get (5, 0, 0) + 1), rfl, hR, Ag.keep hG hF, by simp [c60, c5]⟩
  rintro s ⟨m17, _, _, S4, rfl, hR, hG, hpre⟩
  simp only [bk_st]
  repeat sx_step
  -- put(book_base, a + 32, w, a)
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m18, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, bk_arg hG hj1 32 (by decide), a11, bk_z hG, z1, bk_arg0 hG hj1, a01] at hR
  replace hG := Ag.keep hG hF
  clear hF
  repeat sx_step
  -- get(w + 1056, pair_quote, w, w); put(book_quote, a + 32, w, w + 1056)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m19, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [bk_z hG, z1] at hW
  replace hG := bk_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m20, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, bk_arg hG hj1 32 (by decide), a11, bk_z hG, z1, hW] at hR
  replace hG := Ag.keep hG hF
  clear hF hW
  change H.Rel _ (bk_cp6 S4 K0 B0) at hR
  generalize hS6 : bk_cp6 S4 K0 B0 = S6 at hR
  have hrun := fun hT => bk_cp_mid (argv σ.mem a.toNat) arrs S S1 S2 S3 S4 S6 B0 K0 hx0 hx1 hS1 hS2 hS3 c50 hpre hS6 hT
  clear hpre hS6
  repeat sx_step
  -- get(w + 1056, pre_t4, w, w); lr_set(w + 1088, 1)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m21, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [bk_z hG, z1] at hW
  replace hG := bk_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m22, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  rw [hw] at hW' hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  replace hW : W m22 (M.wb + 1056) = S6.get (59, 0, 0) := (bk_Wf hF (by decide)).trans hW
  replace hW' : W m22 (M.wb + 1088) = 1 := by simpa using hW'
  clear hF
  -- word 4's write, joined
  refine bk_join (pre := [_, _]) (fun s => ∃ (m : Mem) (cr : Bool) (cv : Word) (S7 : Ledger.Store),
      s = bk_st σ M.w a cv m cr ∧ H.Rel m S7 ∧ Ag (Own M.wb M.fl a.toNat) M.wb m1 m ∧
      Ledger.runOp Ledger.Specs.stablecoin_dex_node op_create_pair (argv σ.mem a.toNat) arrs S = bk_cpB S S7 K0) ?_ ?_
  · repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [hw, hW, hW']
    clear hW hW'
    by_cases c59 : S6.get (59, 0, 0) = 1
    case neg =>
      have hrun' := hrun (fun h => absurd h c59)
      clear hrun
      rw [bk_cpA, if_neg c59] at hrun'
      simp only [bk_cmpCode_eq_one, c59, ite_false]
      repeat sx_step
      -- lr_set(w + 1056, 2147450880); get(w + 1088, out, w, w)
      refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
      · dx_side
      · dx_side
      rintro o τ ⟨rfl, m23, _, rfl, hW, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      rw [hw] at hW hF
      replace hR := bk_rel H hR hF (by decide)
      replace hG := bk_agf hG hF (by decide)
      replace hW : W m23 (M.wb + 1056) = 2147450880 := by simpa using hW
      clear hF
      repeat sx_step
      refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
      · dx_side
      · dx_side
      · dx_side
      rintro o τ ⟨⟨r, rfl⟩, m24, _, rfl, hR, hW', hF⟩
      g0_norm hW'
      g0_norm hF
      simp only [Post.bind_ok']
      rw [hw] at hW' hF
      rw [bk_z hG, z1] at hW'
      replace hG := bk_ag hG hF (by decide)
      replace hW : W m24 (M.wb + 1056) = 2147450880 := (bk_Wo hF (by decide) (by decide)).trans hW
      clear hF
      repeat sx_step
      -- lr_mulc(w + 1120, w + 1088, 2^32) != 0
      refine (H.mulc _ _ _ _ _ hR ?_ ?_ ?_ ?_).mono ?_
      · dx_side
      · dx_side
      · dx_side
      · dx_side
      rintro o τ ⟨m25, _, rfl, hR, hF, hM⟩
      g0_norm hM
      g0_norm hF
      rw [hw] at hF hM
      rw [hW'] at hM
      rcases hM with ⟨hfit, rfl, hW''⟩ | ⟨hov, rfl⟩
      case inr =>
        simp only [Post.bind_ok']
        repeat sx_step
        have d2 : ¬ S6.get (49, 0, 0) * 4294967296 < Ledger.W256 := by
          rw [bk_W256]; simp only [Nat.reducePow] at hov; omega
        bk_ret ⟨Gen0.LR_FAULT, _, _, rfl, rfl, bk_fault (by rw [hrun', if_neg d2])⟩
      have d2 : S6.get (49, 0, 0) * 4294967296 < Ledger.W256 := by
        rw [bk_W256]; simp only [Nat.reducePow] at hfit; omega
      rw [if_pos d2] at hrun'
      simp only [Post.bind_ok']
      replace hG := bk_ag hG hF (by decide)
      replace hW : W m25 (M.wb + 1056) = 2147450880 := (bk_Wo hF (by decide) (by decide)).trans hW
      clear hF hW'
      repeat sx_step
      -- lr_add(w + 1152, w + 1056, w + 1120) != 0
      refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
      · dx_side
      · dx_side
      · dx_side
      · dx_side
      rintro o τ ⟨rfl, m26, _, rfl, hW', hF⟩
      simp only [Post.bind_ok']
      g0_norm hW'
      g0_norm hF
      g0_norm_goal
      rw [hw, hW, hW''] at hW'
      rw [hw] at hF
      rw [hw, hW, hW'']
      by_cases d3 : 2147450880 + S6.get (49, 0, 0) * 4294967296 < Ledger.W256
      case neg =>
        have d3' : 2 ^ 256 ≤ 2147450880 + S6.get (49, 0, 0) * 4294967296 := by
          rw [bk_W256] at d3; simp only [Nat.reducePow]; omega
        simp only [d3', decide_true]
        repeat sx_step
        bk_ret ⟨Gen0.LR_FAULT, _, _, rfl, rfl, bk_fault (by rw [hrun', if_neg d3])⟩
      rw [if_pos d3] at hrun'
      have hin : 2147450880 + S6.get (49, 0, 0) * 4294967296 < 2 ^ 256 := by
        rw [bk_W256] at d3; simp only [Nat.reducePow]; omega
      simp only [Nat.not_le.mpr hin, decide_false]
      rw [Nat.mod_eq_of_lt hin] at hW'
      replace hR := bk_rel H hR hF (by decide)
      replace hG := bk_agf hG hF (by decide)
      clear hF hW
      repeat sx_step
      refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
      · dx_side
      rintro o τ ⟨⟨r, rfl⟩, m27, _, rfl, hR, hF⟩
      simp only [Post.bind_ok']
      g0_norm hR
      rw [hw, bk_arg hG hj1 32 (by decide), a11, bk_z hG, z1, hW'] at hR
      repeat sx_step
      exact Or.inl ⟨_, _, _, _, rfl, hR, Ag.keep hG hF, hrun'⟩
    simp only [bk_cmpCode_eq_one, c59, ite_true]
    repeat sx_step
    -- get(w + 1056, book_ticks, a + 32, w); lr_copy(w + 96, w + 1056)
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨⟨r, rfl⟩, m23, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [bk_arg hG hj1 32 (by decide), a11, bk_z hG, z1] at hW
    replace hG := bk_ag hG hF (by decide)
    clear hF
    have hT2 : S6.get (2, K0, 0) < bkP := hW ▸ W_lt _ _
    have hrun' := hrun (fun _ => by rw [bk_W256]; exact hT2)
    clear hrun
    rw [bk_cpA, if_pos c59] at hrun'
    generalize hT : S6.get (2, K0, 0) = T2 at hW hT2 hrun'
    have q1 : T2 / 18446744073709551616 * 18446744073709551616 ≤ T2 := Nat.div_mul_le_self _ _
    repeat sx_step
    refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m24, _, rfl, hW', hF⟩
    simp only [Post.bind_ok']
    g0_norm hW'
    g0_norm hF
    rw [hw] at hW' hF
    replace hR := bk_rel H hR hF (by decide)
    replace hG := bk_agf hG hF (by decide)
    have v96 : W m24 (M.wb + 96) = T2 := hW'.trans hW
    clear hF hW hW'
    repeat sx_step
    -- lr_set(w + 1056, 2^64); lr_iszero(w + 1056) != 0
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m25, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := bk_rel H hR hF (by decide)
    replace hG := bk_agf hG hF (by decide)
    replace v96 : W m25 (M.wb + 96) = T2 := (bk_Wf hF (by decide)).trans v96
    replace hW : W m25 (M.wb + 1056) = 18446744073709551616 := by simpa using hW
    clear hF
    repeat sx_step
    refine (lr_iszero_spec M.iszero _ _ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [hw, hW]
    have h64 : (18446744073709551616 : Nat) ≠ 0 := by decide
    simp only [h64, decide_false, bool_eq_zero, not_true_eq_false, ite_false]
    repeat sx_step
    -- lr_div(w + 1088, w + 96, w + 1056)
    refine (H.div _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    · dx_side
    · g0_norm_goal; rw [hw, hW]; exact h64
    · dx_side
    rintro o τ ⟨rfl, m26, _, rfl, hR, hF, hW'⟩
    simp only [Post.bind_ok']
    g0_norm hW'
    g0_norm hF
    rw [hw] at hW' hF
    rw [v96, hW] at hW'
    replace hG := bk_ag hG hF (by decide)
    replace v96 : W m26 (M.wb + 96) = T2 := (bk_Wo hF (by decide) (by decide)).trans v96
    clear hF hW
    repeat sx_step
    -- lr_set(w + 1120, 2^64); lr_mul(w + 1152, w + 1088, w + 1120): fits
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m27, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := bk_rel H hR hF (by decide)
    replace hG := bk_agf hG hF (by decide)
    replace v96 : W m27 (M.wb + 96) = T2 := (bk_Wf hF (by decide)).trans v96
    replace hW' : W m27 (M.wb + 1088) = T2 / 18446744073709551616 := (bk_Wf hF (by decide)).trans hW'
    replace hW : W m27 (M.wb + 1120) = 18446744073709551616 := by simpa using hW
    clear hF
    repeat sx_step
    refine (H.mul _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨m28, _, rfl, hR, hF, hM⟩
    g0_norm hM
    g0_norm hF
    rw [hw] at hF hM
    rw [hW', hW] at hM
    rcases hM with ⟨-, rfl, hW''⟩ | ⟨hov, -⟩
    case inr => exfalso; simp only [Nat.reducePow] at hov hT2; omega
    simp only [Post.bind_ok']
    replace hG := bk_ag hG hF (by decide)
    replace v96 : W m28 (M.wb + 96) = T2 := (bk_Wo hF (by decide) (by decide)).trans v96
    clear hF hW hW'
    repeat sx_step
    -- lr_sub(w + 1184, w + 96, w + 1152): no borrow
    refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m29, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    g0_norm_goal
    rw [hw, v96, hW''] at hW
    rw [hw] at hF
    rw [hw, v96, hW'']
    rw [sub_mod_of_le hT2 q1] at hW
    simp only [Nat.not_lt.mpr q1, decide_false]
    replace hR := bk_rel H hR hF (by decide)
    replace hG := bk_agf hG hF (by decide)
    replace v96 : W m29 (M.wb + 96) = T2 := (bk_Wf hF (by decide)).trans v96
    clear hF hW''
    repeat sx_step
    -- lr_copy(w + 128, w + 1184)
    refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m30, _, rfl, hW', hF⟩
    simp only [Post.bind_ok']
    g0_norm hW'
    g0_norm hF
    rw [hw] at hW' hF
    replace hR := bk_rel H hR hF (by decide)
    replace hG := bk_agf hG hF (by decide)
    replace v96 : W m30 (M.wb + 96) = T2 := (bk_Wf hF (by decide)).trans v96
    have v128 : W m30 (M.wb + 128) = T2 - T2 / 18446744073709551616 * 18446744073709551616 := hW'.trans hW
    clear hF hW hW'
    have q3 : T2 - T2 / 18446744073709551616 * 18446744073709551616 ≤ T2 := Nat.sub_le _ _
    repeat sx_step
    -- lr_sub(w + 1056, w + 96, w + 128): no borrow
    refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m31, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    g0_norm_goal
    rw [hw, v96, v128] at hW
    rw [hw] at hF
    rw [hw, v96, v128]
    rw [sub_mod_of_le hT2 q3] at hW
    simp only [Nat.not_lt.mpr q3, decide_false]
    replace hR := bk_rel H hR hF (by decide)
    replace hG := bk_agf hG hF (by decide)
    clear hF v128 v96
    replace hW : W m31 (M.wb + 1056) = bk_hi T2 := hW
    generalize hHG : bk_hi T2 = HG at hW hrun'
    have hHGl : HG ≤ T2 := by rw [← hHG]; unfold bk_hi; omega
    repeat sx_step
    -- lr_copy(w + 160, w + 1056)
    refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m32, _, rfl, hW', hF⟩
    simp only [Post.bind_ok']
    g0_norm hW'
    g0_norm hF
    rw [hw] at hW' hF
    replace hR := bk_rel H hR hF (by decide)
    replace hG := bk_agf hG hF (by decide)
    have v160 : W m32 (M.wb + 160) = HG := hW'.trans hW
    clear hF hW hW'
    repeat sx_step
    -- lr_set(w + 1056, max); lr_set(w + 1088, 2^64 - 1); lr_sub(w + 1120, w + 1056, w + 1088)
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m33, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := bk_rel H hR hF (by decide)
    replace hG := bk_agf hG hF (by decide)
    replace v160 : W m33 (M.wb + 160) = HG := (bk_Wf hF (by decide)).trans v160
    replace hW : W m33 (M.wb + 1056) = bkM := by simpa using hW
    clear hF
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m34, _, rfl, hW', hF⟩
    simp only [Post.bind_ok']
    g0_norm hW'
    g0_norm hF
    rw [hw] at hW' hF
    replace hR := bk_rel H hR hF (by decide)
    replace hG := bk_agf hG hF (by decide)
    replace v160 : W m34 (M.wb + 160) = HG := (bk_Wf hF (by decide)).trans v160
    replace hW : W m34 (M.wb + 1056) = bkM := (bk_Wf hF (by decide)).trans hW
    replace hW' : W m34 (M.wb + 1088) = 18446744073709551615 := by simpa using hW'
    clear hF
    repeat sx_step
    refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m35, _, rfl, hW'', hF⟩
    simp only [Post.bind_ok']
    g0_norm hW''
    g0_norm hF
    g0_norm_goal
    rw [hw, hW, hW'] at hW''
    rw [hw] at hF
    rw [hw, hW, hW']
    have hk : (18446744073709551615 : Nat) ≤ bkM := by decide
    rw [sub_mod_of_le (by decide) hk] at hW''
    simp only [Nat.not_lt.mpr hk, decide_false]
    replace hR := bk_rel H hR hF (by decide)
    replace hG := bk_agf hG hF (by decide)
    replace v160 : W m35 (M.wb + 160) = HG := (bk_Wf hF (by decide)).trans v160
    replace hW'' : W m35 (M.wb + 1120) = bkH := by rw [hW'']
    clear hF hW hW'
    repeat sx_step
    -- lr_cmp(w + 160, w + 1120) != 2
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [hw, v160, hW'']
    clear hW''
    by_cases d1 : HG ≤ bkH
    case neg =>
      simp only [cmpCode_ne_two, d1, ite_false]
      repeat sx_step
      bk_ret ⟨4, _, _, rfl, rfl, bk_rev "Unreachable" (by rw [hrun', if_neg d1]) rfl hR⟩
    rw [if_pos d1] at hrun'
    simp only [cmpCode_ne_two, d1, ite_true]
    repeat sx_step
    -- lr_set(w + 1056, 2147450880); lr_add(w + 1088, w + 160, w + 1056)
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m36, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := bk_rel H hR hF (by decide)
    replace hG := bk_agf hG hF (by decide)
    replace v160 : W m36 (M.wb + 160) = HG := (bk_Wf hF (by decide)).trans v160
    replace hW : W m36 (M.wb + 1056) = 2147450880 := by simpa using hW
    clear hF
    repeat sx_step
    refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m37, _, rfl, hW', hF⟩
    simp only [Post.bind_ok']
    g0_norm hW'
    g0_norm hF
    g0_norm_goal
    rw [hw, v160, hW] at hW'
    rw [hw] at hF
    rw [hw, v160, hW]
    have hin : HG + 2147450880 < 2 ^ 256 := by simp only [Nat.reducePow]; omega
    simp only [Nat.not_le.mpr hin, decide_false]
    rw [Nat.mod_eq_of_lt hin] at hW'
    replace hR := bk_rel H hR hF (by decide)
    replace hG := bk_agf hG hF (by decide)
    clear hF hW
    repeat sx_step
    -- get(w + 1120, out, w, w); lr_mulc(w + 1152, w + 1120, 2^32) != 0
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨⟨r, rfl⟩, m38, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [bk_z hG, z1] at hW
    replace hG := bk_ag hG hF (by decide)
    replace hW' : W m38 (M.wb + 1088) = HG + 2147450880 := (bk_Wo hF (by decide) (by decide)).trans hW'
    clear hF
    repeat sx_step
    refine (H.mulc _ _ _ _ _ hR ?_ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨m39, _, rfl, hR, hF, hM⟩
    g0_norm hM
    g0_norm hF
    rw [hw] at hF hM
    rw [hW] at hM
    rcases hM with ⟨hfit, rfl, hW''⟩ | ⟨hov, rfl⟩
    case inr =>
      simp only [Post.bind_ok']
      repeat sx_step
      have d2 : ¬ S6.get (49, 0, 0) * 4294967296 < Ledger.W256 := by
        rw [bk_W256]; simp only [Nat.reducePow] at hov; omega
      bk_ret ⟨Gen0.LR_FAULT, _, _, rfl, rfl, bk_fault (by rw [hrun', if_neg d2])⟩
    have d2 : S6.get (49, 0, 0) * 4294967296 < Ledger.W256 := by
      rw [bk_W256]; simp only [Nat.reducePow] at hfit; omega
    rw [if_pos d2] at hrun'
    simp only [Post.bind_ok']
    replace hG := bk_ag hG hF (by decide)
    replace hW' : W m39 (M.wb + 1088) = HG + 2147450880 := (bk_Wo hF (by decide) (by decide)).trans hW'
    clear hF hW
    repeat sx_step
    -- lr_add(w + 1184, w + 1088, w + 1152) != 0
    refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · dx_side
    · dx_side
    · dx_side
    · dx_side
    rintro o τ ⟨rfl, m40, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    g0_norm_goal
    rw [hw, hW', hW''] at hW
    rw [hw] at hF
    rw [hw, hW', hW'']
    by_cases d3 : HG + 2147450880 + S6.get (49, 0, 0) * 4294967296 < Ledger.W256
    case neg =>
      have d3' : 2 ^ 256 ≤ HG + 2147450880 + S6.get (49, 0, 0) * 4294967296 := by
        rw [bk_W256] at d3; simp only [Nat.reducePow]; omega
      simp only [d3', decide_true]
      repeat sx_step
      bk_ret ⟨Gen0.LR_FAULT, _, _, rfl, rfl, bk_fault (by rw [hrun', if_neg d3])⟩
    rw [if_pos d3] at hrun'
    have hin' : HG + 2147450880 + S6.get (49, 0, 0) * 4294967296 < 2 ^ 256 := by
      rw [bk_W256] at d3; simp only [Nat.reducePow]; omega
    simp only [Nat.not_le.mpr hin', decide_false]
    rw [Nat.mod_eq_of_lt hin'] at hW
    replace hR := bk_rel H hR hF (by decide)
    replace hG := bk_agf hG hF (by decide)
    clear hF hW' hW''
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
    · dx_side
    rintro o τ ⟨⟨r, rfl⟩, m41, _, rfl, hR, hF⟩
    simp only [Post.bind_ok']
    g0_norm hR
    rw [hw, bk_arg hG hj1 32 (by decide), a11, bk_z hG, z1, hW] at hR
    repeat sx_step
    exact Or.inl ⟨_, _, _, _, rfl, hR, Ag.keep hG hF, hrun'⟩
  rintro s ⟨m42, _, _, S7, rfl, hR, hG, hrun⟩
  simp only [bk_st]
  repeat sx_step
  -- get(w + 1056, book_keys_len, w, w); lr_copy(w + 192, w + 1056)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m43, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [bk_z hG, z1] at hW
  replace hG := bk_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m44, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  rw [hw] at hW' hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  have v192 : W m44 (M.wb + 192) = S7.get (5, 0, 0) := hW'.trans hW
  clear hF hW hW'
  repeat sx_step
  -- lr_set(w + 1056, 2^32 - 1); lr_cmp(w + 192, w + 1056) == 0
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m45, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  replace v192 : W m45 (M.wb + 192) = S7.get (5, 0, 0) := (bk_Wf hF (by decide)).trans v192
  replace hW : W m45 (M.wb + 1056) = 4294967295 := by simpa using hW
  clear hF
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, v192, hW]
  clear hW
  by_cases d4 : S7.get (5, 0, 0) < 4294967295
  case neg =>
    simp only [bk_cmpCode_eq_zero, d4, ite_false]
    repeat sx_step
    exact ⟨3, _, _, rfl, rfl, bk_rev "VecFull" (by rw [hrun, bk_cpB, if_neg d4]) rfl hR⟩
  simp only [bk_cmpCode_eq_zero, d4, ite_true]
  repeat sx_step
  -- lr_set(w + 1056, 1); lr_add(w + 1088, w + 192, w + 1056)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m46, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  replace v192 : W m46 (M.wb + 192) = S7.get (5, 0, 0) := (bk_Wf hF (by decide)).trans v192
  replace hW : W m46 (M.wb + 1056) = 1 := by simpa using hW
  clear hF
  repeat sx_step
  refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m47, _, rfl, hW', hF⟩
  simp only [Post.bind_ok']
  g0_norm hW'
  g0_norm hF
  g0_norm_goal
  rw [hw, v192, hW] at hW'
  rw [hw] at hF
  rw [hw, v192, hW]
  have hin : S7.get (5, 0, 0) + 1 < 2 ^ 256 := by simp only [Nat.reducePow]; omega
  simp only [Nat.not_le.mpr hin, decide_false]
  rw [Nat.mod_eq_of_lt hin] at hW'
  replace hR := bk_rel H hR hF (by decide)
  replace hG := bk_agf hG hF (by decide)
  clear hF hW
  repeat sx_step
  -- put(book_keys_len, w, w, w + 1088)
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m48, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, bk_z hG, z1, hW'] at hR
  replace hG := Ag.keep hG hF
  clear hF hW'
  repeat sx_step
  -- get(w + 1056, pair_quote, w, w); put(out_quote, w, w, w + 1056)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m49, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [bk_z hG, z1] at hW
  replace hG := bk_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m50, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, bk_z hG, z1, hW] at hR
  replace hG := Ag.keep hG hF
  clear hF hW
  repeat sx_step
  -- put(out_key, w, w, a + 32)
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m51, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, bk_z hG, z1, bk_arg hG hj1 32 (by decide), a11] at hR
  repeat sx_step
  exact ⟨0, _, _, rfl, rfl, bk_ok (by rw [hrun, bk_cpB, if_pos d4]) hR⟩

end Gen0.DEX

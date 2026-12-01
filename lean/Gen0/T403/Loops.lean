/-
  gen0's two tip403_registry ops with array arguments refine their ledger ops:
  create_policy_with_accounts (a rollback op: OpPostRB) and migrate_transfer_policy_ids. The spec's
  for-in loops (Ledger.forLoop over the array) run against gen0's while loops, proved with
  sx_while_inv from an invariant that ties the code's counter to the suffix of the array the
  ledger has left. The array argument reaches the code through the globals
  tlg_tip403_registry_an and _aj and the host's ael (ArrArg). gen0's loops stop after 524288
  elements, the spec's for-in does not: ArrArg takes the spec's declared bound
  (list[address; <= 524288]), and its element words are addresses (20 bytes).
-/
import Gen0.T403.Journal
import Gen0.T403.Compound
import Gen0.Loop

set_option linter.unusedSimpArgs false
set_option linter.unusedVariables false

namespace Gen0.T403
open Tl0

/-! The loop condition and the element read. -/

/-- x < g[i] && x < K, with g a global [u64; n]. -/
theorem wp_land_idx {E : Env} {x g : String} {i K : Word} {b n : Nat} {s : State} {Q : Post Word} {j : Word}
    (hx : lookupLocal s.locals x = some j) (hg : E.glob? g = some ⟨b, .array .u64 n⟩) (hi : i.toNat < n)
    (h : Q (.ok (if j.toNat < (s.mem.read64 (b + 8 * i.toNat)).toNat ∧ j.toNat < K.toNat then 1 else 0)) s) :
    Wp E (.expr (.bin .land (.bin .lt (.var x) (.index g (.num i))) (.bin .lt (.var x) (.num K)))) s Q := by
  rw [wp_expr_unfold]
  simp only [step, WpT.bind_iff]
  rw [wp_expr_unfold]
  simp only [step, WpT.bind_iff]
  rw [wp_expr_pe (e := .var x) (v := j) (s' := s) (by simp [pe, hx])]
  simp only [Post.bind]
  rw [wp_expr_unfold]
  simp only [step, WpT.bind_iff]
  rw [wp_expr_pe (e := .num i) (v := i) (s' := s) rfl]
  simp only [Post.bind, WpT.done_iff, Post.lift, hg, hi, ite_true, R.out]
  simp only [binop_lt']
  by_cases h1 : j.toNat < (s.mem.read64 (b + 8 * i.toNat)).toNat
  · have e1 : Tl0.bool (decide (j.toNat < (s.mem.read64 (b + 8 * i.toNat)).toNat)) = 1 := by simp [h1, Tl0.bool]
    simp only [e1, show ¬ ((1 : Word) = 0) by decide, ite_false, WpT.bind_iff]
    rw [wp_expr_pe (e := .bin .lt (.var x) (.num K)) (v := Tl0.bool (decide (j.toNat < K.toNat))) (s' := s)
      (by simp [pe, hx, binop_lt'])]
    simp only [Post.bind, WpT.done_iff, Post.lift, R.out]
    by_cases h2 : j.toNat < K.toNat
    · simpa [h1, h2, Tl0.bool] using h
    · simpa [h1, h2, Tl0.bool] using h
  · have e1 : Tl0.bool (decide (j.toNat < (s.mem.read64 (b + 8 * i.toNat)).toNat)) = 0 := by simp [h1, Tl0.bool]
    simp only [e1, ite_true, WpT.done_iff, Post.lift, R.out]
    simpa [h1] using h

/-- The same with the array word's value L. -/
theorem wp_land_idx' {E : Env} {x g : String} {i K : Word} {b n : Nat} {s : State} {Q : Post Word} {j : Word} {L : Nat}
    (hx : lookupLocal s.locals x = some j) (hg : E.glob? g = some ⟨b, .array .u64 n⟩) (hi : i.toNat < n)
    (hL : (s.mem.read64 (b + 8 * i.toNat)).toNat = L)
    (h : Q (.ok (if j.toNat < L ∧ j.toNat < K.toNat then 1 else 0)) s) :
    Wp E (.expr (.bin .land (.bin .lt (.var x) (.index g (.num i))) (.bin .lt (.var x) (.num K)))) s Q :=
  wp_land_idx hx hg hi (by rw [hL]; exact h)

/-- f(e1, fa(g[i], x), o, n') as a statement: e1 pure, then the call fa, then f. -/
theorem sx_fbe {E : Env} {rest : List Stmt} {σ : State} {Q : Post Flow} {e1 : Expr} {d : Word} {g x f fa : String}
    {i o n' : Word} {b n : Nat} {kw : Word}
    (hd : pe E e1 σ = some (d, σ)) (hg : E.glob? g = some ⟨b, .array .u64 n⟩) (hi : i.toNat < n)
    (hx : lookupLocal σ.locals x = some kw)
    (h : Wp E (.call fa [σ.mem.read64 (b + 8 * i.toNat), kw]) σ (Post.bind (fun p s1 =>
        Wp E (.call f [d, p, o, n']) s1 (Post.bind (fun _ s2 => Wp E (.stmts rest) s2 Q) Q)) Q)) :
    Wp E (.stmts (.expr (.call f [e1, .call fa [.index g (.num i), .var x], .num o, .num n']) :: rest)) σ Q := by
  rw [wp_seq, wp_stmt_unfold]
  simp only [step, WpT.bind_iff]
  rw [wp_callExpr]
  show WpT E (step E (.args _) σ) _
  simp only [step, WpT.bind_iff]
  rw [wp_expr_pe hd]
  simp only [Post.bind]
  show WpT E (step E (.args _) σ) _
  simp only [step, WpT.bind_iff]
  rw [wp_callExpr]
  have ha : Wp E (.args [.index g (.num i), .var x]) σ (fun o s => o = .ok [σ.mem.read64 (b + 8 * i.toNat), kw] ∧ s = σ) := by
    show WpT E (step E (.args _) σ) _
    simp only [step, WpT.bind_iff]
    rw [wp_expr_unfold]
    simp only [step, WpT.bind_iff]
    rw [wp_expr_pe (e := .num i) (v := i) (s' := σ) rfl]
    simp only [Post.bind, WpT.done_iff, Post.lift, hg, hi, ite_true, R.out]
    show WpT E (step E (.args _) σ) _
    simp only [step, WpT.bind_iff]
    rw [wp_expr_pe (e := .var x) (v := kw) (s' := σ) (by simp [pe, hx])]
    simp only [Post.bind, WpT.bind_iff]
    show WpT E (step E (.args _) σ) _
    simp only [step, WpT.done_iff, Post.lift, R.out, Post.bind, and_self]
  refine ha.mono ?_
  rintro o s ⟨rfl, rfl⟩
  simp only [Post.bind]
  refine h.mono fun o1 s1 ho => ?_
  cases o1 with
  | ok p =>
    simp only [Post.bind] at ho ⊢
    rw [wp_args_pes (show pes E [.num o, .num n'] s1 = some ([o, n'], s1) from rfl)]
    simp only [Post.bind, WpT.done_iff, Post.lift, R.out]
    refine ho.mono fun o2 s2 ho2 => ?_
    cases o2 with
    | ok _ => simpa [Post.bind, WpT.done_iff, Post.lift, R.out, Post.seq] using ho2
    | stop _ => exact ho2
  | stop _ => exact ho

/-! The array argument as the hosts give it. -/

/-- How array argument k of an op (whose elements are xs) reaches its code: its length is word k of
the global tlg_tip403_registry_an and its handle word k of _aj (both part of what the store's
representation holds: every memory related to a store has them), and ael(handle, i), for i below
the length, returns an address whose 20 bytes at offset 12 are element i (as w_from_be reads the
element's address). The spec bounds the list at 524288 elements. -/
structure ArrArg {E : Env} {O : Nat → Prop} (H : Host E O) (k : Nat) (xs : List Nat) where
  anA : Nat
  ajA : Nat
  an : E.glob? "tlg_tip403_registry_an" = some ⟨anA, .array .u64 12⟩
  aj : E.glob? "tlg_tip403_registry_aj" = some ⟨ajA, .array .u64 12⟩
  jw : Word
  len : ∀ m S, H.Rel m S → (m.read64 (anA + 8 * k)).toNat = xs.length
  hdl : ∀ m S, H.Rel m S → m.read64 (ajA + 8 * k) = jw
  el : ∀ (σ : State) (S : Ledger.Store) (i : Word), H.Rel σ.mem S → σ.depth + 1 ≤ maxDepth → i.toNat < xs.length →
    Wp E (.call "tlg_tip403_registry_ael" [jw, i]) σ
      (fun o τ => ∃ p, o = .ok p ∧ beN τ.mem (p.toNat + 12) 20 = xs.getD i.toNat 0)
  bound : xs.length ≤ 524288

/-- The same array argument under the hosts with a journal. -/
def ArrArg.journal {E : Env} {O : Nat → Prop} {H : Host E O} {k : Nat} {xs : List Nat} (A : ArrArg H k xs)
    (J : Journal H) (S0 : Ledger.Store) : ArrArg (H.withJournal J S0) k xs where
  anA := A.anA
  ajA := A.ajA
  an := A.an
  aj := A.aj
  jw := A.jw
  len m S h := A.len m S h.1
  hdl m S h := A.hdl m S h.1
  el σ S i h hd hi := A.el σ S i h.1 hd hi
  bound := A.bound

/-- ael on an element of the array: the host's contract and the element. -/
theorem ael_spec {E : Env} {O : Nat → Prop} {H : Host E O} {k : Nat} {xs : List Nat} (A : ArrArg H k xs)
    (σ : State) (S : Ledger.Store) (i : Word) (hR : H.Rel σ.mem S) (hdep : σ.depth + 1 ≤ maxDepth)
    (hi : i.toNat < xs.length) :
    Wp E (.call "tlg_tip403_registry_ael" [A.jw, i]) σ (fun o τ => ∃ p, o = .ok p ∧ ∃ m c,
      τ = { σ with mem := m, carry := c } ∧ H.Rel m S ∧ (∀ x, O x → m x = σ.mem x) ∧
      beN m (p.toNat + 12) 20 = xs.getD i.toNat 0) :=
  ((wp_and E _ σ _ _).2 ⟨H.ael σ S A.jw i hR hdep, A.el σ S i hR hdep hi⟩).mono
    fun _ τ ⟨⟨⟨p, hp⟩, m, c, hτ, hR', hF⟩, ⟨p', hp', hB⟩⟩ => by
      subst hp hτ
      cases hp'
      exact ⟨p, rfl, m, c, rfl, hR', hF, hB⟩

/-! The owned bytes but one argument slot (the loop's element word). -/

def OwnX (wb fl an lo hi : Nat) (x : Nat) : Prop := Own wb fl an x ∧ (x < an + lo ∨ an + hi ≤ x)

theorem agx_of {wb fl an lo hi : Nat} {m0 m : Mem} (hA : Ag (Own wb fl an) wb m0 m) :
    Ag (OwnX wb fl an lo hi) wb m0 m := fun x hO hS => hA x hO.1 hS

theorem agx_word {wb fl an lo hi k : Nat} {m0 m m' : Mem} (hA : Ag (OwnX wb fl an lo hi) wb m0 m)
    (hF : ∀ x, Own wb fl an x → (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (hk : (32 ≤ k ∧ k + 32 ≤ 544) ∨ (1056 ≤ k ∧ k + 32 ≤ 1216)) : Ag (OwnX wb fl an lo hi) wb m0 m' :=
  Ag.word hA (fun x hO hx => hF x hO.1 hx) (by omega)

theorem agx_wordf {wb fl an lo hi k : Nat} {m0 m m' : Mem} (hA : Ag (OwnX wb fl an lo hi) wb m0 m)
    (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (hk : (32 ≤ k ∧ k + 32 ≤ 544) ∨ (1056 ≤ k ∧ k + 32 ≤ 1216)) : Ag (OwnX wb fl an lo hi) wb m0 m' :=
  Ag.word hA (fun x _ hx => hF x hx) (by omega)

theorem agx_keep {wb fl an lo hi : Nat} {m0 m m' : Mem} (hA : Ag (OwnX wb fl an lo hi) wb m0 m)
    (hF : ∀ x, Own wb fl an x → m' x = m x) : Ag (OwnX wb fl an lo hi) wb m0 m' :=
  Ag.keep hA fun x hO => hF x hO.1

theorem agx_slot {wb fl an lo hi d : Nat} {m0 m m' : Mem} (hA : Ag (OwnX wb fl an lo hi) wb m0 m)
    (hF : ∀ x, (x < an + d ∨ an + d + 32 ≤ x) → m' x = m x) (hd : lo ≤ d ∧ d + 32 ≤ hi) :
    Ag (OwnX wb fl an lo hi) wb m0 m' :=
  Ag.keep hA fun x hO => hF x (by simp only [OwnX] at hO; omega)

theorem agx_z {wb fl an lo hi : Nat} {m0 m : Mem} (hA : Ag (OwnX wb fl an lo hi) wb m0 m)
    (hj1 : an + 256 ≤ wb ∨ wb + 1216 ≤ an) (hhi : hi ≤ 256) : W m wb = W m0 wb :=
  hA.W fun x h1 h2 => ⟨⟨by simp only [Own]; omega, by omega⟩, by simp only [Scr]; omega⟩

theorem agx_arg {wb fl an lo hi : Nat} {m0 m : Mem} (hA : Ag (OwnX wb fl an lo hi) wb m0 m)
    (hj1 : an + 256 ≤ wb ∨ wb + 1216 ≤ an) (hhi : lo ≤ 256) (j : Nat) (hj : j + 32 ≤ lo) :
    W m (an + j) = W m0 (an + j) :=
  hA.W fun x h1 h2 => ⟨⟨by simp only [Own]; omega, by omega⟩, by simp only [Scr]; omega⟩

theorem agx_cst {wb fl an lo hi : Nat} {m0 m : Mem} (hA : Ag (OwnX wb fl an lo hi) wb m0 m)
    (hj1 : an + 256 ≤ wb ∨ wb + 1216 ≤ an) (hhi : hi ≤ 256) (j : Nat) (hj : 544 ≤ j ∧ j + 32 ≤ 1056) :
    W m (wb + j) = W m0 (wb + j) :=
  hA.W fun x h1 h2 => ⟨⟨by simp only [Own]; omega, by omega⟩, by simp only [Scr]; omega⟩

/-- An op body's state with the locals ls. -/
def lst (σ : State) (ls : List (String × Word)) (m : Mem) (cr : Bool) : State :=
  { mem := m, locals := ls, carry := cr, arenaCur := σ.arenaCur, depth := σ.depth + 1, events := σ.events }

/-! The ledger's for-in loop. -/

theorem forLoop_drop (f : Ledger.Ctx → Except Ledger.Stop Ledger.Ctx) (ep : Nat) (xs : List Nat) (j : Nat)
    (c : Ledger.Ctx) (hj : j < xs.length) :
    Ledger.forLoop f ep (xs.drop j) c =
      Except.bind (f { c with args := Ledger.upd c.args ep (xs.getD j 0) })
        (fun c' => Ledger.forLoop f ep (xs.drop (j + 1)) c') := by
  rw [List.drop_eq_getElem_cons hj]
  simp only [List.getD_eq_getElem?_getD, List.getElem?_eq_getElem hj, Option.getD_some]
  rfl

theorem forLoop_end (f : Ledger.Ctx → Except Ledger.Stop Ledger.Ctx) (ep : Nat) (xs : List Nat) (j : Nat)
    (c : Ledger.Ctx) (hj : xs.length ≤ j) : Ledger.forLoop f ep (xs.drop j) c = .ok c := by
  rw [List.drop_eq_nil_of_le hj]; rfl

theorem bind_execB_nil (u : Nat → Bool) (x : Except Ledger.Stop Ledger.Ctx) :
    Except.bind x (Ledger.execB u []) = x := by
  cases x <;> rfl

theorem bind_ok_fn {α : Type} (x : Except Ledger.Stop α) : Except.bind x (fun c => .ok c) = x := by
  cases x <;> rfl

/-! migrate_transfer_policy_ids: the ledger. -/

def u4 : Nat → Bool := Ledger.Specs.tip403_registry.u128

/-- The loop's body in the spec's op. -/
def migB : List Ledger.Stmt :=
  match op_migrate_transfer_policy_ids.body with
  | [_, .forIn _ _ b] => b
  | _ => []

def migF : Ledger.Ctx → Except Ledger.Stop Ledger.Ctx := fun c => Ledger.execB u4 migB c

theorem mig_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    ∃ c1 : Ledger.Ctx, c1.store = S.set (18, 0, 0) 0 ∧
      Ledger.runOp Ledger.Specs.tip403_registry op_migrate_transfer_policy_ids args arrs S =
        t4_res S (Ledger.forLoop migF 2 (arrs 1) c1) := by
  refine ⟨{ store := S.set (18, 0, 0) 0, args, locs := fun _ => 0, arrs, writes := 1 }, rfl, ?_⟩
  rw [t4_runOp]
  show t4_res S (Except.bind (.ok _) (Ledger.execB u4 [.assign 18 (.lit 0) (.lit 0) .set (.lit 0), .forIn 2 1 migB])) = _
  rw [t4_step, t4_asg]
  simp only [Ledger.assignStep, Ledger.Ctx.eval, Ledger.evalE, Ledger.AOp.apply, u4, u128_tip403_registry,
    Bool.false_and, Bool.false_eq_true, ite_false, t4_bind_ok']
  rw [t4_step, bind_execB_nil]
  rfl

theorem migF_skip1 (c : Ledger.Ctx) (v : Nat) (h : c.store.get (24, v, 0) ≠ 1) :
    migF { c with args := Ledger.upd c.args 2 v } = .ok { c with args := Ledger.upd c.args 2 v } := by
  simp [migF, migB, op_migrate_transfer_policy_ids, Ledger.execB, Ledger.execS, Ledger.evalCond, Ledger.Ctx.eval,
    Ledger.evalE, Ledger.Cmp.holds, Ledger.upd, h, bind, Except.bind]

theorem migF_skip2 (c : Ledger.Ctx) (v : Nat) (h1 : c.store.get (24, v, 0) = 1) (h2 : c.store.get (15, v, 0) ≠ 0) :
    migF { c with args := Ledger.upd c.args 2 v } = .ok { c with args := Ledger.upd c.args 2 v } := by
  simp [migF, migB, op_migrate_transfer_policy_ids, Ledger.execB, Ledger.execS, Ledger.evalCond, Ledger.Ctx.eval,
    Ledger.evalE, Ledger.Cmp.holds, Ledger.upd, h1, h2, bind, Except.bind]

/-- The token's legacy id moved into its binding. -/
def migSt (st : Ledger.Store) (v : Nat) : Ledger.Store :=
  ((st.set (14, v, 0) (st.get (16, v, 0))).set (15, v, 0) 1).set (16, v, 0) 0

theorem migF_move (c : Ledger.Ctx) (v : Nat) (h1 : c.store.get (24, v, 0) = 1) (h2 : c.store.get (15, v, 0) = 0) :
    migF { c with args := Ledger.upd c.args 2 v } =
      if c.store.get (18, 0, 0) + 1 < 2 ^ 256 then
        .ok { c with args := Ledger.upd c.args 2 v,
                     store := (migSt c.store v).set (18, 0, 0) (c.store.get (18, 0, 0) + 1),
                     writes := c.writes + 1 + 1 + 1 + 1 }
      else .error .overflow := by
  simp [migF, migB, migSt, op_migrate_transfer_policy_ids, Ledger.execB, Ledger.execS, Ledger.evalCond, Ledger.Ctx.eval,
    Ledger.evalE, Ledger.Cmp.holds, Ledger.upd, h1, h2, bind, Except.bind, Ledger.assignStep, Ledger.AOp.apply,
    u4, u128_tip403_registry, Ledger.Store.get_set, Ledger.W256]
  by_cases ho : c.store.get (18, 0, 0) + 1 < 2 ^ 256
  · simp only [Nat.reducePow] at ho; simp [ho]
  · simp only [Nat.reducePow] at ho; simp [ho]

theorem xb_ok {α β : Type} (a : α) (f : α → Except Ledger.Stop β) : Except.bind (.ok a) f = f a := rfl
theorem xb_err {α β : Type} (e : Ledger.Stop) (f : α → Except Ledger.Stop β) : Except.bind (.error e) f = .error e := rfl

theorem agx_trans {wb fl an lo hi : Nat} {m0 m1 m2 : Mem} (h1 : Ag (OwnX wb fl an lo hi) wb m0 m1)
    (h2 : Ag (Own wb fl an) wb m1 m2) : Ag (OwnX wb fl an lo hi) wb m0 m2 :=
  fun x hO hS => (h2 x hO.1 hS).trans (h1 x hO hS)

/-! migrate_transfer_policy_ids: the code. -/

/-- The code's loop body. -/
def migBody : List Stmt :=
  match g0_tlg_tip403_registry_migrate_transfer_policy_ids.body with
  | [_, _, _, _, .while _ _ b, _] => b
  | _ => []

/-- The loop's invariant: with k fuel left, the counter j has run k down from 524288, and the
ledger's run is the loop over the elements from j on, from a context whose store memory holds. -/
def migInv {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) (xs : List Nat) (σ : State)
    (S : Ledger.Store) (r : Ledger.Outcome × Ledger.Store) (m0 : Mem) (k : Nat) (s : State) : Prop :=
  ∃ (m : Mem) (cr : Bool) (cv j : Word) (c : Ledger.Ctx), s = lst σ [("j329", j), ("c", cv), ("w", M.w), ("a", a)] m cr ∧
    H.Rel m c.store ∧ Ag (OwnX M.wb M.fl a.toNat 64 96) M.wb m0 m ∧
    r = t4_res S (Ledger.forLoop migF 2 (xs.drop j.toNat) c) ∧ k + j.toNat = 524288 ∧ j.toNat ≤ xs.length

set_option maxHeartbeats 4000000 in
/-- One turn of the loop, from the element read on. -/
theorem mig_body {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    {xs : List Nat} (A : ArrArg H 1 xs) (σ : State) (S : Ledger.Store) (r : Ledger.Outcome × Ledger.Store)
    (m0 : Mem) (hz0 : W m0 M.wb = 0) (hA : Args M a.toNat) (hdep : σ.depth + 6 ≤ maxDepth) (k : Nat)
    (m : Mem) (cr : Bool) (cv j : Word) (c : Ledger.Ctx) (hR : H.Rel m c.store)
    (hG0 : Ag (OwnX M.wb M.fl a.toNat 64 96) M.wb m0 m)
    (hr : r = t4_res S (Ledger.forLoop migF 2 (xs.drop j.toNat) c)) (hk : k + 1 + j.toNat = 524288)
    (hj : j.toNat < xs.length) :
    Wp E (.stmts migBody) (lst σ [("j329", j), ("c", cv), ("w", M.w), ("a", a)] m cr)
      (Post.loop 4 (fun s' => migInv M H xs σ S r m0 k s')
        (Post.seq (fun s => Wp E (.stmts [.ret (some (.num 0#64))]) s (Post.leave σ (OpPost H σ S r)))
          (Post.leave σ (OpPost H σ S r)))) := by
  have hw := M.w_toNat
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  have hb := A.bound
  have hz : W m M.wb = 0 := by rw [agx_z hG0 hj1 (by decide), hz0]
  generalize hv : xs.getD j.toNat 0 = v
  rw [forLoop_drop _ _ _ _ _ hj, hv] at hr
  simp only [migBody, g0_tlg_tip403_registry_migrate_transfer_policy_ids, lst]
  -- w_from_be(a + 64, ael(aj[1], j329), 12, 20)
  refine sx_fbe (d := a + 64#64) (kw := j) (by sx_red) A.aj (by decide) (by simp [lookupLocal]) ?_
  have hjw : m.read64 (A.ajA + 8 * (1#64).toNat) = A.jw := A.hdl m _ hR
  rw [hjw]
  refine (ael_spec A _ c.store j hR (by dsimp only; omega) hj).mono ?_
  rintro o τ ⟨p, rfl, m2, c2, rfl, hR2, hF2, hB⟩
  simp only [Post.bind_ok']
  refine (H.from_be _ (a + 64#64) p 12 20 ?_ ?_ (by decide) (by dsimp only; omega)).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨⟨_, rfl⟩, m3, c3, rfl, hW3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hW3
  g0_norm hF3
  rw [hv] at hB
  replace hW3 : W m3 (a.toNat + 64) = v := by rw [hW3]; exact hB
  have hR3 : H.Rel m3 c.store := H.frame _ _ _ hR2 fun x hx => hF3 x (by simp only [Own] at hx; omega)
  have hG3 : Ag (OwnX M.wb M.fl a.toNat 64 96) M.wb m0 m3 := agx_slot (agx_keep hG0 hF2) hF3 (by omega)
  have hz3 : W m3 M.wb = 0 := by rw [agx_z hG3 hj1 (by decide), hz0]
  clear hF2 hF3 hB hR hR2
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m3
  repeat sx_step
  -- get(w + 1056, 24, a + 64, w); lr_set(w + 1088, 1); lr_cmp == 1
  refine (H.get _ _ _ _ _ _ hR3 ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨_, rfl⟩, m4, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [hW3, hz3] at hW
  replace hG := t4_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m5, _, rfl, hW1, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW1
  g0_norm hF
  rw [hw] at hW1 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW1 : W m5 (M.wb + 1088) = 1 := by simpa using hW1
  replace hW := (t4_Wf hF (by decide)).trans hW
  clear hF
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [hW, hW1]
  have hj' : (j + 1#64).toNat = j.toNat + 1 := by
    rw [BitVec.toNat_add, BitVec.toNat_ofNat]; simp only [Nat.reducePow, Nat.reduceMod]; omega
  by_cases h1 : c.store.get (24, v, 0) = 1
  case neg =>
    simp only [t4_cmp_eq_one, h1, ite_false]
    rw [migF_skip1 c v h1, xb_ok] at hr
    repeat sx_step
    exact ⟨_, _, _, _, { c with args := Ledger.upd c.args 2 v }, rfl, hR, agx_trans hG3 hG, by rw [hj']; exact hr,
      by rw [hj']; omega, by rw [hj']; omega⟩
  simp only [t4_cmp_eq_one, h1, ite_true]
  clear hW hW1
  repeat sx_step
  -- get(w + 1056, 15, a + 64, w); lr_bool; lr_cmp(w + 1056, w) == 1
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨_, rfl⟩, m6, _, rfl, hR, hB, hF⟩
  g0_norm hB
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hB hF
  rw [t4_arg hG hj1 64 (by decide), hW3, t4_z hG, hz3] at hB
  replace hG := t4_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m7, _, rfl, hB', hF⟩
  simp only [Post.bind_ok']
  g0_norm hB'
  g0_norm hF
  rw [hw] at hB' hF
  rw [hB] at hB'
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  clear hF hB
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [hB', t4_z hG, hz3]
  by_cases h2 : c.store.get (15, v, 0) = 0
  case neg =>
    simp only [h2, ite_false, t4_cmp_eq_one, Nat.one_ne_zero]
    rw [migF_skip2 c v h1 h2, xb_ok] at hr
    repeat sx_step
    exact ⟨_, _, _, _, { c with args := Ledger.upd c.args 2 v }, rfl, hR, agx_trans hG3 hG, by rw [hj']; exact hr,
      by rw [hj']; omega, by rw [hj']; omega⟩
  simp only [h2, ite_true, t4_cmp_eq_one]
  rw [migF_move c v h1 h2] at hr
  repeat sx_step
  -- get(w + 1056, 16, a + 64, w); put(14, a + 64, w, w + 1056)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨_, rfl⟩, m8, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [t4_arg hG hj1 64 (by decide), hW3, t4_z hG, hz3] at hW
  replace hG := t4_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨_, rfl⟩, m9, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_arg hG hj1 64 (by decide), hW3, t4_z hG, hz3, hW] at hR
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  -- lr_set(w + 1056, 1); put(15, a + 64, w, w + 1056); put(16, a + 64, w, w)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m10, _, rfl, hW2, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW2
  g0_norm hF
  rw [hw] at hW2 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW2 : W m10 (M.wb + 1056) = 1 := by simpa using hW2
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro _
    g0_norm_goal
    rw [hw, hW2]
    exact Nat.le_refl 1
  rintro o τ ⟨⟨_, rfl⟩, m11, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_arg hG hj1 64 (by decide), hW3, t4_z hG, hz3, hW2] at hR
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨_, rfl⟩, m12, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_arg hG hj1 64 (by decide), hW3, t4_z hG, hz3] at hR
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  -- lr_set(w + 1056, 1); get(w + 1088, 18, w, w); lr_add(w + 1120, w + 1088, w + 1056)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m13, _, rfl, hW4, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW4
  g0_norm hF
  rw [hw] at hW4 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW4 : W m13 (M.wb + 1056) = 1 := by simpa using hW4
  clear hF
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨_, rfl⟩, m14, _, rfl, hR, hW5, hF⟩
  g0_norm hW5
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW5 hF
  rw [t4_z hG, hz3] at hW5
  replace hW4 := (t4_Wo hF (by decide) (by decide)).trans hW4
  replace hG := t4_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m15, _, rfl, hWa, hF⟩
  simp only [Post.bind_ok']
  g0_norm hWa
  g0_norm hF
  rw [hw] at hWa hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  g0_norm_goal
  rw [hw, hW5, hW4]
  rw [hW5, hW4] at hWa
  simp only [Ledger.Store.get_set, migSt] at hWa ⊢ hr
  simp only [show ((18 : Nat), (0 : Nat), (0 : Nat)) ≠ (16, v, 0) by simp, show ((18 : Nat), (0 : Nat), (0 : Nat)) ≠ (15, v, 0) by simp,
    show ((18 : Nat), (0 : Nat), (0 : Nat)) ≠ (14, v, 0) by simp, ite_false] at hWa ⊢ hr
  by_cases ho : c.store.get (18, 0, 0) + 1 < 2 ^ 256
  case neg =>
    simp only [ho, ite_false, xb_err] at hr
    have hge : 2 ^ 256 ≤ c.store.get (18, 0, 0) + 1 := by omega
    simp only [hge, decide_true, Tl0.bool, ite_true, ne_eq, show ¬ ((1 : Word) = 0) by decide, not_false_eq_true]
    repeat sx_step
    exact ⟨_, _, _, rfl, rfl, by rw [hr]; rfl⟩
  simp only [ho, ite_true, xb_ok] at hr
  have hlt : ¬ 2 ^ 256 ≤ c.store.get (18, 0, 0) + 1 := by omega
  rw [Nat.mod_eq_of_lt ho] at hWa
  simp only [hlt, decide_false, Tl0.bool, Bool.false_eq_true, ite_false, ne_eq, eq_self_iff_true, not_true_eq_false]
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨_, rfl⟩, m16, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_z hG, hz3, hWa] at hR
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  exact ⟨_, _, _, _, _, rfl, hR, agx_trans hG3 hG, by rw [hj']; exact hr, by rw [hj']; omega, by rw [hj']; omega⟩

set_option maxHeartbeats 1000000 in
/-- A turn of the loop: its condition, then the body or the exit. -/
theorem mig_iter {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    {xs : List Nat} (A : ArrArg H 1 xs) (σ : State) (S : Ledger.Store) (r : Ledger.Outcome × Ledger.Store)
    (m0 : Mem) (hz0 : W m0 M.wb = 0) (hA : Args M a.toNat) (hdep : σ.depth + 6 ≤ maxDepth) (k : Nat) (s : State)
    (hs : migInv M H xs σ S r m0 k s) :
    Wp E (.expr (.bin .land (.bin .lt (.var "j329") (.index "tlg_tip403_registry_an" (.num 1#64)))
        (.bin .lt (.var "j329") (.num 524288#64)))) s
      (Post.bind (fun cv s1 =>
        if cv = 0 then Wp E (.stmts [.ret (some (.num 0#64))]) s1 (Post.leave σ (OpPost H σ S r))
        else match (generalizing := false) k with
          | 0 => Post.leave σ (OpPost H σ S r) (.stop (.trap .fuel)) s1
          | k + 1 => Wp E (.stmts migBody) s1
              (Post.loop s1.locals.length (fun s' => migInv M H xs σ S r m0 k s')
                (Post.seq (fun s => Wp E (.stmts [.ret (some (.num 0#64))]) s (Post.leave σ (OpPost H σ S r)))
                  (Post.leave σ (OpPost H σ S r)))))
        (Post.seq (fun s => Wp E (.stmts [.ret (some (.num 0#64))]) s (Post.leave σ (OpPost H σ S r)))
          (Post.leave σ (OpPost H σ S r)))) := by
  obtain ⟨m, cr, cv, j, c, rfl, hR, hG, hr, hk, hjl⟩ := hs
  have hb := A.bound
  have hlen : (m.read64 (A.anA + 8 * (1#64).toNat)).toNat = xs.length := A.len m _ hR
  refine wp_land_idx' (j := j) (L := xs.length) ?_ A.an (by decide) ?_ ?_
  · simp [lst, lookupLocal]
  · exact hlen
  simp only [Post.bind_ok']
  by_cases hj : j.toNat < xs.length
  · have hc : (j.toNat < xs.length ∧ j.toNat < (524288#64).toNat) := ⟨hj, by simp only [BitVec.reduceToNat]; omega⟩
    simp only [hc, ite_true, show ¬ ((1 : Word) = 0) by decide, ite_false]
    obtain ⟨k', rfl⟩ : ∃ k', k = k' + 1 := ⟨k - 1, by omega⟩
    simp only [lst, List.length_cons, List.length_nil, Nat.reduceAdd]
    exact mig_body M H A σ S r m0 hz0 hA hdep k' m cr cv j c hR hG hr (by omega) hj
  · have hc : ¬ (j.toNat < xs.length ∧ j.toNat < (524288#64).toNat) := fun h => hj h.1
    simp only [hc, ite_false, ite_true]
    rw [forLoop_end _ _ _ _ _ (by omega)] at hr
    simp only [lst]
    repeat sx_step
    exact ⟨0, _, _, rfl, rfl, by rw [hr]; exact ⟨rfl, hR⟩⟩

set_option maxHeartbeats 1000000 in
/-- migrate_transfer_policy_ids, for its array argument tokens (spec array 1) as ArrArg gives it. -/
theorem migrate_transfer_policy_ids_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word}
    (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth)
    (hArr : ArrArg H 1 (arrs 1)) :
    Wp E (.call "tlg_tip403_registry_migrate_transfer_policy_ids" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip403_registry op_migrate_transfer_policy_ids (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨c1, hc1, hrun⟩ := mig_run (argv σ.mem a.toNat) arrs S
  rw [hrun]
  generalize hr : t4_res S (Ledger.forLoop migF 2 (arrs 1) c1) = r
  refine t4_entry M H F.migrate_transfer_policy_ids rfl _ rfl σ S hA hz hI hR hdep _ ?_
  intro m1 hR1 hz1 ha _
  simp only [g0_tlg_tip403_registry_migrate_transfer_policy_ids, List.drop_succ_cons, List.drop_zero, bst]
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- put(18, w, w, w)
  refine (H.put _ _ _ _ _ _ hR1 ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨_, rfl⟩, m2, _, rfl, hR2, hF⟩
  g0_norm hR2
  simp only [Post.bind_ok']
  rw [hw, hz1, ← hc1] at hR2
  replace hG := hG.keep hF
  clear hF
  sx_step
  refine sx_while_inv (migInv M H (arrs 1) σ S r m1) ?_ (fun k s hs => mig_iter M H hArr σ S r m1 hz1 hA hdep k s hs)
  exact ⟨m2, _, _, 0, c1, rfl, hR2, agx_of hG, by simpa using hr.symm, by simp, by simp⟩

/-! create_policy_with_accounts: the ledger. -/

/-- The first loop's body (each account is not virtual), the writes between the loops, and the
second loop's body (each account joins the policy), in the spec's op. -/
def cpwB1 : List Ledger.Stmt :=
  match op_create_policy_with_accounts.body with
  | [_, .forIn _ _ b, _, _] => b
  | _ => []

def cpwS2 : Ledger.Stmt :=
  match op_create_policy_with_accounts.body with
  | [_, _, s, _] => s
  | _ => .require [] ""

def cpwB2 : List Ledger.Stmt :=
  match op_create_policy_with_accounts.body with
  | [_, _, _, .forIn _ _ b] => b
  | _ => []

def cpwF1 : Ledger.Ctx → Except Ledger.Stop Ledger.Ctx := fun c => Ledger.execB u4 cpwB1 c
def cpwF2 : Ledger.Ctx → Except Ledger.Stop Ledger.Ctx := fun c => Ledger.execB u4 cpwB2 c

/-- What follows the first loop. -/
def cpwK (c : Ledger.Ctx) : Except Ledger.Stop Ledger.Ctx := Ledger.execB u4 [cpwS2, .forIn 5 3 cpwB2] c

def cpwS1 : Ledger.Stmt :=
  match op_create_policy_with_accounts.body with
  | [s, _, _, _] => s
  | _ => .require [] ""

theorem cpw_body : op_create_policy_with_accounts.body = [cpwS1, .forIn 4 3 cpwB1, cpwS2, .forIn 5 3 cpwB2] := rfl

theorem cpw_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    ∃ c0 : Ledger.Ctx, c0.store = S ∧ c0.args = args ∧ c0.arrs = arrs ∧
      Ledger.runOp Ledger.Specs.tip403_registry op_create_policy_with_accounts args arrs S =
        if S.get (25, 0, 0) = 0 ∧ ¬ args 2 ≤ 1 then (.stop (.revert "IncompatiblePolicyType"), S)
        else t4_res S (Except.bind (Ledger.forLoop cpwF1 4 (arrs 3) c0) cpwK) := by
  refine ⟨{ store := S, args, locs := fun _ => 0, arrs, writes := 0 }, rfl, rfl, rfl, ?_⟩
  rw [t4_runOp, cpw_body, t4_step]
  by_cases h1 : S.get (25, 0, 0) = 0 <;> by_cases h2 : args 2 ≤ 1 <;>
    simp [cpwS1, op_create_policy_with_accounts, h1, h2, Ledger.execS, Ledger.execB, Ledger.evalCond, Ledger.Ctx.eval,
      Ledger.evalE, Ledger.Cmp.holds, Except.bind, bind, t4_res] <;> rfl

theorem cpwF1_ok (c : Ledger.Ctx) (v : Nat) (h : c.store.get (21, v, 0) = 0) :
    cpwF1 { c with args := Ledger.upd c.args 4 v } = .ok { c with args := Ledger.upd c.args 4 v } := by
  simp [cpwF1, cpwB1, op_create_policy_with_accounts, Ledger.execB, Ledger.execS, Ledger.evalCond, Ledger.Ctx.eval,
    Ledger.evalE, Ledger.Cmp.holds, Ledger.upd, h, bind, Except.bind]

theorem cpwF1_err (c : Ledger.Ctx) (v : Nat) (h : c.store.get (21, v, 0) ≠ 0) :
    cpwF1 { c with args := Ledger.upd c.args 4 v } = .error (.revert "VirtualAddressNotAllowed") := by
  simp [cpwF1, cpwB1, op_create_policy_with_accounts, Ledger.execB, Ledger.execS, Ledger.evalCond, Ledger.Ctx.eval,
    Ledger.evalE, Ledger.Cmp.holds, Ledger.upd, h, bind, Except.bind]

theorem cpwF2_virt (c : Ledger.Ctx) (v : Nat) (h : c.store.get (21, v, 0) ≠ 0) :
    cpwF2 { c with args := Ledger.upd c.args 5 v } = .error (.revert "VirtualAddressNotAllowed") := by
  simp [cpwF2, cpwB2, op_create_policy_with_accounts, Ledger.execB, Ledger.execS, Ledger.evalCond, Ledger.Ctx.eval,
    Ledger.evalE, Ledger.Cmp.holds, Ledger.upd, h, bind, Except.bind]

theorem cpwF2_inc (c : Ledger.Ctx) (v : Nat) (h : c.store.get (21, v, 0) = 0) (h2 : ¬ c.args 2 ≤ 1) :
    cpwF2 { c with args := Ledger.upd c.args 5 v } = .error (.revert "IncompatiblePolicyType") := by
  simp [cpwF2, cpwB2, op_create_policy_with_accounts, Ledger.execB, Ledger.execS, Ledger.evalCond, Ledger.Ctx.eval,
    Ledger.evalE, Ledger.Cmp.holds, Ledger.upd, h, bind, Except.bind, Ledger.assignStep, Ledger.AOp.apply, u4,
    u128_tip403_registry]
  simp only [h2, ite_false]; rfl

theorem cpwF2_ok (c : Ledger.Ctx) (v : Nat) (h : c.store.get (21, v, 0) = 0) (h2 : c.args 2 ≤ 1) :
    cpwF2 { c with args := Ledger.upd c.args 5 v } =
      .ok { c with args := Ledger.upd c.args 5 v, store := c.store.set (3, c.store.get (20, 0, 0), v) 1,
                   writes := c.writes + 1 } := by
  simp [cpwF2, cpwB2, op_create_policy_with_accounts, Ledger.execB, Ledger.execS, Ledger.evalCond, Ledger.Ctx.eval,
    Ledger.evalE, Ledger.Cmp.holds, Ledger.upd, h, bind, Except.bind, Ledger.assignStep, Ledger.AOp.apply, u4,
    u128_tip403_registry]
  simp only [h2, ite_true]

/-- The writes between the loops (create_policy's, as cpY has them). -/
def cpwX (S : Ledger.Store) (A1 A2 : Nat) : Ledger.Store :=
  if S.get (0, 0, 0) < 2 then
    (if A2 ≤ 1 then ((((S.set (20, 0, 0) 2).set (18, 0, 0) A2).set (1, 2, 0) A2).set (2, 2, 0) A1).set (0, 0, 0) 3
     else ((((S.set (20, 0, 0) 2).set (18, 0, 0) 255).set (1, 2, 0) 255).set (2, 2, 0) A1).set (0, 0, 0) 3)
  else
    (if A2 ≤ 1 then
      ((((S.set (20, 0, 0) (S.get (0, 0, 0))).set (18, 0, 0) A2).set (1, S.get (0, 0, 0), 0) A2).set
        (2, S.get (0, 0, 0), 0) A1).set (0, 0, 0) (S.get (0, 0, 0) + 1)
     else
      ((((S.set (20, 0, 0) (S.get (0, 0, 0))).set (18, 0, 0) 255).set (1, S.get (0, 0, 0), 0) 255).set
        (2, S.get (0, 0, 0), 0) A1).set (0, 0, 0) (S.get (0, 0, 0) + 1))

theorem cpwK_eq (c : Ledger.Ctx) :
    cpwK c = Except.bind (Ledger.execS u4 cpwS2 c) (fun c' => Ledger.forLoop cpwF2 5 (c'.arrs 3) c') := by
  cases h : Ledger.execS u4 cpwS2 c <;> simp [cpwK, Ledger.execB, Ledger.execS, h, bind, Except.bind, cpwF2]
  rename_i c'
  rw [show (fun c' => Ledger.execB u4 cpwB2 c') = cpwF2 from rfl]
  cases Ledger.forLoop cpwF2 5 (c'.arrs 3) c' <;> rfl

theorem cpwS2_ok (c : Ledger.Ctx) (h : c.store.get (0, 0, 0) < 18446744073709551615) :
    ∃ c', Ledger.execS u4 cpwS2 c = .ok c' ∧ c'.store = cpwX c.store (c.args 1) (c.args 2) ∧ c'.args = c.args ∧
      c'.arrs = c.arrs := by
  have h' : c.store.get (0, 0, 0) + 1 < 2 ^ 256 := by omega
  by_cases hc : c.store.get (0, 0, 0) < 2 <;> by_cases hr : c.args 2 ≤ 1 <;>
    simp [cpwS2, cpwX, op_create_policy_with_accounts, Ledger.execB, Ledger.execS, Ledger.evalCond, Ledger.Ctx.eval,
      Ledger.evalE, Ledger.Cmp.holds, hc, hr, h, h', bind, Except.bind, Ledger.assignStep, Ledger.AOp.apply, u4,
      u128_tip403_registry, Ledger.Store.get_set, Ledger.W256]

theorem cpwS2_uo (c : Ledger.Ctx) (hc : ¬ c.store.get (0, 0, 0) < 2) (h : ¬ c.store.get (0, 0, 0) < 18446744073709551615) :
    Ledger.execS u4 cpwS2 c = .error (.revert "UnderOverflow") := by
  simp [cpwS2, op_create_policy_with_accounts, Ledger.execB, Ledger.execS, Ledger.evalCond, Ledger.Ctx.eval,
    Ledger.evalE, Ledger.Cmp.holds, hc, h, bind, Except.bind]

/-! create_policy_with_accounts: the code. -/

def cpwCode : List Stmt := g0_tlg_tip403_registry_create_policy_with_accounts.body

/-- The first loop's body, what follows that loop, and the second loop's body. -/
def cpwBody1 : List Stmt :=
  match cpwCode with
  | [_, _, _, _, _, _, _, .while _ _ b, _, _, _, _, _, _, _, _] => b
  | _ => []

def cpwTail : List Stmt :=
  match cpwCode with
  | [_, _, _, _, _, _, _, _, s6, s7, s8, s9, s10, s11, s12, s13] => [s6, s7, s8, s9, s10, s11, s12, s13]
  | _ => []

def cpwBody2 : List Stmt :=
  match cpwCode with
  | [_, _, _, _, _, _, _, _, _, _, _, _, _, _, .while _ _ b, _] => b
  | _ => []

example : cpwBody1.length = 6 := rfl
example : cpwTail.length = 8 := rfl
example : cpwBody2.length = 13 := rfl

/-- The second loop and the return after it. -/
def cpwLoop2 : List Stmt := cpwTail.drop 5

/-- The second loop's invariant: as migInv, over the second loop's elements, from a context whose
store memory holds and whose requested type is A2. -/
def cpwInv2 {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) (xs : List Nat) (σ : State)
    (S : Ledger.Store) (r : Ledger.Outcome × Ledger.Store) (m0 : Mem) (A2 : Nat) (j1 : Word) (k : Nat) (s : State) : Prop :=
  ∃ (m : Mem) (cr : Bool) (cv j : Word) (c : Ledger.Ctx),
    s = lst σ [("j45", j), ("j23", j1), ("c", cv), ("w", M.w), ("a", a)] m cr ∧
    H.Rel m c.store ∧ Ag (OwnX M.wb M.fl a.toNat 128 192) M.wb m0 m ∧ c.args 2 = A2 ∧
    r = t4_res S (Ledger.forLoop cpwF2 5 (xs.drop j.toNat) c) ∧ k + j.toNat = 524288 ∧ j.toNat ≤ xs.length

set_option maxHeartbeats 4000000 in
theorem cpw_body2 {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    {xs : List Nat} (A : ArrArg H 3 xs) (σ : State) (S : Ledger.Store) (r : Ledger.Outcome × Ledger.Store)
    (m0 : Mem) (A2 : Nat) (j1 : Word) (hz0 : W m0 M.wb = 0) (ha0 : W m0 (a.toNat + 64) = A2)
    (hA : Args M a.toNat) (hdep : σ.depth + 6 ≤ maxDepth) (k : Nat)
    (m : Mem) (cr : Bool) (cv j : Word) (c : Ledger.Ctx) (hR : H.Rel m c.store)
    (hG0 : Ag (OwnX M.wb M.fl a.toNat 128 192) M.wb m0 m) (hc2 : c.args 2 = A2)
    (hr : r = t4_res S (Ledger.forLoop cpwF2 5 (xs.drop j.toNat) c)) (hk : k + 1 + j.toNat = 524288)
    (hj : j.toNat < xs.length) :
    Wp E (.stmts cpwBody2) (lst σ [("j45", j), ("j23", j1), ("c", cv), ("w", M.w), ("a", a)] m cr)
      (Post.loop 5 (fun s' => cpwInv2 M H xs σ S r m0 A2 j1 k s')
        (Post.seq (fun s => Wp E (.stmts [.ret (some (.num 0#64))]) s (Post.leave σ (OpPostRB H σ r)))
          (Post.leave σ (OpPostRB H σ r)))) := by
  have hw := M.w_toNat
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  have hb := A.bound
  generalize hv : xs.getD j.toNat 0 = v
  rw [forLoop_drop _ _ _ _ _ hj, hv] at hr
  simp only [cpwBody2, cpwCode, g0_tlg_tip403_registry_create_policy_with_accounts, lst]
  -- w_from_be(a + 160, ael(aj[3], j45), 12, 20)
  refine sx_fbe (d := a + 160#64) (kw := j) (by sx_red) A.aj (by decide) (by simp [lookupLocal]) ?_
  have hjw : m.read64 (A.ajA + 8 * (3#64).toNat) = A.jw := A.hdl m _ hR
  rw [hjw]
  refine (ael_spec A _ c.store j hR (by dsimp only; omega) hj).mono ?_
  rintro o τ ⟨p, rfl, m2, c2, rfl, hR2, hF2, hB⟩
  simp only [Post.bind_ok']
  refine (H.from_be _ (a + 160#64) p 12 20 ?_ ?_ (by decide) (by dsimp only; omega)).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨⟨_, rfl⟩, m3, c3, rfl, hW3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hW3
  g0_norm hF3
  rw [hv] at hB
  replace hW3 : W m3 (a.toNat + 160) = v := by rw [hW3]; exact hB
  have hR3 : H.Rel m3 c.store := H.frame _ _ _ hR2 fun x hx => hF3 x (by simp only [Own] at hx; omega)
  have hG3 : Ag (OwnX M.wb M.fl a.toNat 128 192) M.wb m0 m3 := agx_slot (agx_keep hG0 hF2) hF3 (by omega)
  have hz3 : W m3 M.wb = 0 := by rw [agx_z hG3 hj1 (by decide), hz0]
  have h643 : W m3 (a.toNat + 64) = A2 := by rw [agx_arg hG3 hj1 (by decide) 64 (by decide), ha0]
  clear hF2 hF3 hB hR hR2
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m3
  repeat sx_step
  -- get(w + 1056, 21, a + 160, w); lr_cmp(w + 1056, w) == 1
  refine (H.get _ _ _ _ _ _ hR3 ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨_, rfl⟩, m4, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [hW3, hz3] at hW
  replace hG := t4_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [hW, t4_z hG, hz3]
  have hj' : (j + 1#64).toNat = j.toNat + 1 := by
    rw [BitVec.toNat_add, BitVec.toNat_ofNat]; simp only [Nat.reducePow, Nat.reduceMod]; omega
  by_cases h1 : c.store.get (21, v, 0) = 0
  case neg =>
    simp only [t4_cmp_eq_one, h1, ite_false]
    rw [cpwF2_virt c v h1, xb_err] at hr
    repeat sx_step
    exact ⟨3, _, _, rfl, rfl, by rw [hr]; exact ⟨rfl, _, hR⟩⟩
  simp only [t4_cmp_eq_one, h1, ite_true]
  clear hW
  repeat sx_step
  -- lr_set(w + 1056, 1); get(w + 1088, 20, w, w); put(3, w + 1088, a + 160, w + 1056)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m5, _, rfl, hW1, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW1
  g0_norm hF
  rw [hw] at hW1 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW1 : W m5 (M.wb + 1056) = 1 := by simpa using hW1
  clear hF
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨_, rfl⟩, m6, _, rfl, hR, hW2, hF⟩
  g0_norm hW2
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW2 hF
  rw [t4_z hG, hz3] at hW2
  replace hW1 := (t4_Wo hF (by decide) (by decide)).trans hW1
  replace hG := t4_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro _
    g0_norm_goal
    rw [hw, hW1]
    exact Nat.le_refl 1
  rintro o τ ⟨⟨_, rfl⟩, m7, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, hW2, t4_arg hG hj1 160 (by decide), hW3, hW1] at hR
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  -- lr_set(w + 1056, 1); lr_cmp(a + 64, w + 1056) != 2
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m8, _, rfl, hW4, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW4
  g0_norm hF
  rw [hw] at hW4 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW4 : W m8 (M.wb + 1056) = 1 := by simpa using hW4
  clear hF
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [t4_arg hG hj1 64 (by decide), h643, hW4]
  by_cases h2 : A2 ≤ 1
  case neg =>
    simp only [t4_cmp_ne_two, h2, ite_false]
    rw [cpwF2_inc c v h1 (by rw [hc2]; exact h2), xb_err] at hr
    repeat sx_step
    exact ⟨1, _, _, rfl, rfl, by rw [hr]; exact ⟨rfl, _, hR⟩⟩
  simp only [t4_cmp_ne_two, h2, ite_true]
  rw [cpwF2_ok c v h1 (by rw [hc2]; exact h2), xb_ok] at hr
  obtain ⟨c', hc'⟩ : ∃ c' : Ledger.Ctx,
      c' = { c with args := Ledger.upd c.args 5 v, store := c.store.set (3, c.store.get (20, 0, 0), v) 1,
                    writes := c.writes + 1 } := ⟨_, rfl⟩
  rw [← hc'] at hr
  have hR' : H.Rel m8 c'.store := by rw [hc']; exact hR
  have hc2' : c'.args 2 = A2 := by rw [hc']; simp [Ledger.upd, hc2]
  repeat sx_step
  exact ⟨_, _, _, _, c', rfl, hR', agx_trans hG3 hG, hc2', by rw [hj']; exact hr,
    by rw [hj']; omega, by rw [hj']; omega⟩

set_option maxHeartbeats 1000000 in
theorem cpw_iter2 {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    {xs : List Nat} (A : ArrArg H 3 xs) (σ : State) (S : Ledger.Store) (r : Ledger.Outcome × Ledger.Store)
    (m0 : Mem) (A2 : Nat) (j1 : Word) (hz0 : W m0 M.wb = 0) (ha0 : W m0 (a.toNat + 64) = A2)
    (hA : Args M a.toNat) (hdep : σ.depth + 6 ≤ maxDepth) (k : Nat) (s : State)
    (hs : cpwInv2 M H xs σ S r m0 A2 j1 k s) :
    Wp E (.expr (.bin .land (.bin .lt (.var "j45") (.index "tlg_tip403_registry_an" (.num 3#64)))
        (.bin .lt (.var "j45") (.num 524288#64)))) s
      (Post.bind (fun cv s1 =>
        if cv = 0 then Wp E (.stmts [.ret (some (.num 0#64))]) s1 (Post.leave σ (OpPostRB H σ r))
        else match (generalizing := false) k with
          | 0 => Post.leave σ (OpPostRB H σ r) (.stop (.trap .fuel)) s1
          | k + 1 => Wp E (.stmts cpwBody2) s1
              (Post.loop s1.locals.length (fun s' => cpwInv2 M H xs σ S r m0 A2 j1 k s')
                (Post.seq (fun s => Wp E (.stmts [.ret (some (.num 0#64))]) s (Post.leave σ (OpPostRB H σ r)))
                  (Post.leave σ (OpPostRB H σ r)))))
        (Post.seq (fun s => Wp E (.stmts [.ret (some (.num 0#64))]) s (Post.leave σ (OpPostRB H σ r)))
          (Post.leave σ (OpPostRB H σ r)))) := by
  obtain ⟨m, cr, cv, j, c, rfl, hR, hG, hc2, hr, hk, hjl⟩ := hs
  have hb := A.bound
  have hlen : (m.read64 (A.anA + 8 * (3#64).toNat)).toNat = xs.length := A.len m _ hR
  refine wp_land_idx' (j := j) (L := xs.length) ?_ A.an (by decide) ?_ ?_
  · simp [lst, lookupLocal]
  · exact hlen
  simp only [Post.bind_ok']
  by_cases hj : j.toNat < xs.length
  · have hc : (j.toNat < xs.length ∧ j.toNat < (524288#64).toNat) := ⟨hj, by simp only [BitVec.reduceToNat]; omega⟩
    simp only [hc, ite_true, show ¬ ((1 : Word) = 0) by decide, ite_false]
    obtain ⟨k', rfl⟩ : ∃ k', k = k' + 1 := ⟨k - 1, by omega⟩
    simp only [lst, List.length_cons, List.length_nil, Nat.reduceAdd]
    exact cpw_body2 M H A σ S r m0 A2 j1 hz0 ha0 hA hdep k' m cr cv j c hR hG hc2 hr (by omega) hj
  · have hc : ¬ (j.toNat < xs.length ∧ j.toNat < (524288#64).toNat) := fun h => hj h.1
    simp only [hc, ite_false, ite_true]
    rw [forLoop_end _ _ _ _ _ (by omega)] at hr
    simp only [lst]
    repeat sx_step
    exact ⟨0, _, _, rfl, rfl, by rw [hr]; exact ⟨rfl, hR⟩⟩

set_option maxHeartbeats 1000000 in
/-- The second loop, from its counter's declaration. -/
theorem cpw_loop2 {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    {xs : List Nat} (A : ArrArg H 3 xs) (σ : State) (S : Ledger.Store) (r : Ledger.Outcome × Ledger.Store)
    (A2 : Nat) (hA : Args M a.toNat) (hdep : σ.depth + 6 ≤ maxDepth)
    (m : Mem) (cr : Bool) (cv j1 : Word) (c : Ledger.Ctx) (hR : H.Rel m c.store)
    (hz : W m M.wb = 0) (ha : W m (a.toNat + 64) = A2) (hc2 : c.args 2 = A2)
    (hr : r = t4_res S (Ledger.forLoop cpwF2 5 xs c)) :
    Wp E (.stmts cpwLoop2) (lst σ [("j23", j1), ("c", cv), ("w", M.w), ("a", a)] m cr) (Post.leave σ (OpPostRB H σ r)) := by
  simp only [cpwLoop2, cpwTail, cpwCode, g0_tlg_tip403_registry_create_policy_with_accounts, lst, List.drop_succ_cons,
    List.drop_zero]
  sx_step
  refine sx_while_inv (cpwInv2 M H xs σ S r m A2 j1) ?_
    (fun k s hs => cpw_iter2 M H A σ S r m A2 j1 hz ha hA hdep k s hs)
  exact ⟨m, cr, cv, 0, c, rfl, hR, Ag.refl _ _ _, hc2, by simpa using hr, by simp, by simp⟩

theorem cpw_mid_ok {S : Ledger.Store} {A1 A2 : Nat} {xs : List Nat} (c : Ledger.Ctx) (hcs : c.store = S)
    (hc1 : c.args 1 = A1) (hc2 : c.args 2 = A2) (hca : c.arrs 3 = xs) (h : S.get (0, 0, 0) < 18446744073709551615) :
    ∃ c', Except.bind (Ledger.execS u4 cpwS2 c) (fun c' => Ledger.forLoop cpwF2 5 (c'.arrs 3) c') =
      Ledger.forLoop cpwF2 5 xs c' ∧ c'.store = cpwX S A1 A2 ∧ c'.args 2 = A2 := by
  obtain ⟨c', h1, h2, h3, h4⟩ := cpwS2_ok c (by rw [hcs]; exact h)
  refine ⟨c', by rw [h1, xb_ok, h4, hca], by rw [h2, hcs, hc1, hc2], by rw [h3, hc2]⟩

theorem cpw_mid_uo {Sr S : Ledger.Store} (c : Ledger.Ctx) (hcs : c.store = S) (hc : ¬ S.get (0, 0, 0) < 2)
    (hu : ¬ S.get (0, 0, 0) < 18446744073709551615) :
    t4_res Sr (Except.bind (Ledger.execS u4 cpwS2 c) (fun c' => Ledger.forLoop cpwF2 5 (c'.arrs 3) c')) =
      (.stop (.revert "UnderOverflow"), Sr) := by
  rw [cpwS2_uo c (by rw [hcs]; exact hc) (by rw [hcs]; exact hu), xb_err]; rfl

set_option maxHeartbeats 2000000 in
/-- What follows the first loop: create_policy's writes (as Gen0/T403/Views.lean's
create_policy_refines has them), then the second loop. -/
theorem cpw_tail {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    {xs : List Nat} (A : ArrArg H 3 xs) (σ : State) (Sr S : Ledger.Store) (r : Ledger.Outcome × Ledger.Store)
    (A1 A2 : Nat) (hA : Args M a.toNat) (hdep : σ.depth + 6 ≤ maxDepth)
    (m1 : Mem) (cr : Bool) (cv j1 : Word) (c : Ledger.Ctx) (hR : H.Rel m1 S) (hcs : c.store = S)
    (hc1 : c.args 1 = A1) (hc2 : c.args 2 = A2) (hca : c.arrs 3 = xs)
    (hz1 : W m1 M.wb = 0) (a11 : W m1 (a.toNat + 32) = A1) (a21 : W m1 (a.toNat + 64) = A2)
    (k576 : W m1 (M.wb + 576) = 2) (hres : r = t4_res Sr (cpwK c)) :
    Wp E (.stmts cpwTail) (lst σ [("j23", j1), ("c", cv), ("w", M.w), ("a", a)] m1 cr) (Post.leave σ (OpPostRB H σ r)) := by
  have hw := M.w_toNat
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  rw [cpwK_eq] at hres
  simp only [cpwTail, cpwCode, g0_tlg_tip403_registry_create_policy_with_accounts, lst]
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- get(w + 1056, 0, w, w); lr_set(w + 1088, 2); lr_cmp == 0
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨_, rfl⟩, m3, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [t4_z hG, hz1] at hW
  replace hG := t4_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m4, _, rfl, hW1, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW1
  g0_norm hF
  rw [hw] at hW1 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW1 : W m4 (M.wb + 1088) = 2 := by simpa using hW1
  replace hW := (t4_Wf hF (by decide)).trans hW
  clear hF
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [hW, hW1]
  by_cases hc : S.get (0, 0, 0) < 2
  case pos =>
    simp only [t4_cmp_eq_zero, hc, ite_true]
    obtain ⟨c', hc', hst, hc2'⟩ := cpw_mid_ok c hcs hc1 hc2 hca (by omega)
    rw [hc'] at hres
    clear hW1
    repeat sx_step
    -- lr_set(w + 1088, 2); put(20, w, w, w + 1088)
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m5, _, rfl, hW2, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW2
    g0_norm hF
    rw [hw] at hW2 hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW2 : W m5 (M.wb + 1088) = 2 := by simpa using hW2
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨_, rfl⟩, m6, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, hz1, hW2] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    -- lr_set(w + 1088, 1); lr_cmp(a + 64, w + 1088) != 2
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m7, _, rfl, hW3, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW3
    g0_norm hF
    rw [hw] at hW3 hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW3 : W m7 (M.wb + 1088) = 1 := by simpa using hW3
    clear hF
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [t4_arg hG hj1 64 (by decide), a21, hW3]
    by_cases hr : A2 ≤ 1
    case pos =>
      simp only [t4_cmp_ne_two, hr, ite_true]
      repeat sx_step
      -- put(18, w, w, a + 64); put(1, w + 576, w, a + 64)
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · t4_side
      · intro h; simp [BoolSt] at h
      rintro o τ ⟨⟨_, rfl⟩, m8, _, rfl, hR, hF⟩
      g0_norm hR
      simp only [Post.bind_ok']
      rw [hw, t4_z hG, hz1, t4_arg hG hj1 64 (by decide), a21] at hR
      replace hG := hG.keep hF
      clear hF
      repeat sx_step
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · t4_side
      · intro h; simp [BoolSt] at h
      rintro o τ ⟨⟨_, rfl⟩, m9, _, rfl, hR, hF⟩
      g0_norm hR
      simp only [Post.bind_ok']
      rw [hw, t4_cst hG 576 (by decide), k576, t4_z hG, hz1, t4_arg hG hj1 64 (by decide), a21] at hR
      replace hG := hG.keep hF
      clear hF
      repeat sx_step
      -- put(2, w + 576, w, a + 32); lr_set(w + 1088, 3); put(0, w, w, w + 1088)
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · t4_side
      · intro h; simp [BoolSt] at h
      rintro o τ ⟨⟨_, rfl⟩, m12, _, rfl, hR, hF⟩
      g0_norm hR
      simp only [Post.bind_ok']
      rw [hw, t4_cst hG 576 (by decide), k576, t4_z hG, hz1, t4_arg hG hj1 32 (by decide), a11] at hR
      replace hG := hG.keep hF
      clear hF
      repeat sx_step
      refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
      · t4_side
      · t4_side
      rintro o τ ⟨rfl, m13, _, rfl, hW4, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW4
      g0_norm hF
      rw [hw] at hW4 hF
      replace hR := t4_rel H hR hF (by decide)
      replace hG := t4_agf hG hF (by decide)
      replace hW4 : W m13 (M.wb + 1088) = 3 := by simpa using hW4
      clear hF
      repeat sx_step
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · t4_side
      · intro h; simp [BoolSt] at h
      rintro o τ ⟨⟨_, rfl⟩, m14, _, rfl, hR, hF⟩
      g0_norm hR
      simp only [Post.bind_ok']
      rw [hw, t4_z hG, hz1, hW4] at hR
      replace hG := hG.keep hF
      clear hF
      sx_step
      exact cpw_loop2 M H A σ Sr r A2 hA hdep _ _ _ j1 c' (by rw [hst, cpwX, ite_eq_left hc, ite_eq_left hr]; exact hR)
        (by rw [t4_z hG, hz1]) (by rw [t4_arg hG hj1 64 (by decide), a21]) hc2' hres
    simp only [t4_cmp_ne_two, hr, ite_false]
    repeat sx_step
    -- lr_set(w + 1088, 255); put(18, w, w, w + 1088); lr_set(w + 1088, 255); put(1, w + 576, w, w + 1088)
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m8, _, rfl, hW5, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW5
    g0_norm hF
    rw [hw] at hW5 hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW5 : W m8 (M.wb + 1088) = 255 := by simpa using hW5
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨_, rfl⟩, m9, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, hz1, hW5] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m10, _, rfl, hW6, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW6
    g0_norm hF
    rw [hw] at hW6 hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW6 : W m10 (M.wb + 1088) = 255 := by simpa using hW6
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨_, rfl⟩, m11, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_cst hG 576 (by decide), k576, t4_z hG, hz1, hW6] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    -- put(2, w + 576, w, a + 32); lr_set(w + 1088, 3); put(0, w, w, w + 1088)
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨_, rfl⟩, m12, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_cst hG 576 (by decide), k576, t4_z hG, hz1, t4_arg hG hj1 32 (by decide), a11] at hR
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m13, _, rfl, hW4, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW4
    g0_norm hF
    rw [hw] at hW4 hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW4 : W m13 (M.wb + 1088) = 3 := by simpa using hW4
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨_, rfl⟩, m14, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, hz1, hW4] at hR
    replace hG := hG.keep hF
    clear hF
    sx_step
    exact cpw_loop2 M H A σ Sr r A2 hA hdep _ _ _ j1 c' (by rw [hst, cpwX, ite_eq_left hc, ite_eq_right hr]; exact hR)
      (by rw [t4_z hG, hz1]) (by rw [t4_arg hG hj1 64 (by decide), a21]) hc2' hres
  simp only [t4_cmp_eq_zero, hc, ite_false]
  clear hW1
  repeat sx_step
  -- lr_set(w + 1088, U64_MAX); lr_cmp(w + 1056, w + 1088) == 0
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m5, _, rfl, hW2, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW2
  g0_norm hF
  rw [hw] at hW2 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW2 : W m5 (M.wb + 1088) = 18446744073709551615 := by simpa using hW2
  replace hW := (t4_Wf hF (by decide)).trans hW
  clear hF
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [hW, hW2]
  by_cases hu : S.get (0, 0, 0) < 18446744073709551615
  case neg =>
    simp only [t4_cmp_eq_zero, hu, ite_false]
    repeat sx_step
    rw [cpw_mid_uo c hcs hc hu] at hres
    exact ⟨2, _, _, rfl, rfl, by rw [hres]; exact ⟨rfl, _, hR⟩⟩
  simp only [t4_cmp_eq_zero, hu, ite_true]
  obtain ⟨c', hc', hst, hc2'⟩ := cpw_mid_ok c hcs hc1 hc2 hca hu
  rw [hc'] at hres
  clear hW2
  repeat sx_step
  -- put(20, w, w, w + 1056)
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨_, rfl⟩, m6, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_z hG, hz1, hW] at hR
  replace hW := (t4_Wk hF (by decide)).trans hW
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  -- lr_set(w + 1088, 1); lr_cmp(a + 64, w + 1088) != 2
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m7, _, rfl, hW3, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW3
  g0_norm hF
  rw [hw] at hW3 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW3 : W m7 (M.wb + 1088) = 1 := by simpa using hW3
  replace hW := (t4_Wf hF (by decide)).trans hW
  clear hF
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [t4_arg hG hj1 64 (by decide), a21, hW3]
  by_cases hr : A2 ≤ 1
  case pos =>
    simp only [t4_cmp_ne_two, hr, ite_true]
    repeat sx_step
    -- put(18, w, w, a + 64); put(1, w + 1056, w, a + 64)
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨_, rfl⟩, m8, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, hz1, t4_arg hG hj1 64 (by decide), a21] at hR
    replace hW := (t4_Wk hF (by decide)).trans hW
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨_, rfl⟩, m9, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, hW, t4_z hG, hz1, t4_arg hG hj1 64 (by decide), a21] at hR
    replace hW := (t4_Wk hF (by decide)).trans hW
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    -- put(2, w + 1056, w, a + 32); lr_set(w + 1088, 1); lr_add(w + 1120, w + 1056, w + 1088)
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨_, rfl⟩, m12, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, hW, t4_z hG, hz1, t4_arg hG hj1 32 (by decide), a11] at hR
    replace hW := (t4_Wk hF (by decide)).trans hW
    replace hG := hG.keep hF
    clear hF
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m13, _, rfl, hW4, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW4
    g0_norm hF
    rw [hw] at hW4 hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW4 : W m13 (M.wb + 1088) = 1 := by simpa using hW4
    replace hW := (t4_Wf hF (by decide)).trans hW
    clear hF
    repeat sx_step
    refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m14, _, rfl, hWa, hF⟩
    simp only [Post.bind_ok']
    g0_norm hWa
    g0_norm hF
    rw [hw] at hWa hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    g0_norm_goal
    rw [hw, hW, hW4]
    have hlt : ¬ 2 ^ 256 ≤ S.get (0, 0, 0) + 1 := by omega
    rw [hW, hW4, Nat.mod_eq_of_lt (by omega)] at hWa
    simp only [hlt, decide_false, Tl0.bool, Bool.false_eq_true, ite_false, ne_eq, eq_self_iff_true, not_true_eq_false]
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · t4_side
    · intro h; simp [BoolSt] at h
    rintro o τ ⟨⟨_, rfl⟩, m15, _, rfl, hR, hF⟩
    g0_norm hR
    simp only [Post.bind_ok']
    rw [hw, t4_z hG, hz1, hWa] at hR
    replace hG := hG.keep hF
    clear hF
    sx_step
    exact cpw_loop2 M H A σ Sr r A2 hA hdep _ _ _ j1 c' (by rw [hst, cpwX, ite_eq_right hc, ite_eq_left hr]; exact hR)
      (by rw [t4_z hG, hz1]) (by rw [t4_arg hG hj1 64 (by decide), a21]) hc2' hres
  simp only [t4_cmp_ne_two, hr, ite_false]
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m8, _, rfl, hW5, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW5
  g0_norm hF
  rw [hw] at hW5 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW5 : W m8 (M.wb + 1088) = 255 := by simpa using hW5
  replace hW := (t4_Wf hF (by decide)).trans hW
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨_, rfl⟩, m9, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_z hG, hz1, hW5] at hR
  replace hW := (t4_Wk hF (by decide)).trans hW
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m10, _, rfl, hW6, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW6
  g0_norm hF
  rw [hw] at hW6 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW6 : W m10 (M.wb + 1088) = 255 := by simpa using hW6
  replace hW := (t4_Wf hF (by decide)).trans hW
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨_, rfl⟩, m11, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, hW, t4_z hG, hz1, hW6] at hR
  replace hW := (t4_Wk hF (by decide)).trans hW
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  -- put(2, w + 1056, w, a + 32); lr_set(w + 1088, 1); lr_add(w + 1120, w + 1056, w + 1088)
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨_, rfl⟩, m12, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, hW, t4_z hG, hz1, t4_arg hG hj1 32 (by decide), a11] at hR
  replace hW := (t4_Wk hF (by decide)).trans hW
  replace hG := hG.keep hF
  clear hF
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m13, _, rfl, hW4, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW4
  g0_norm hF
  rw [hw] at hW4 hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  replace hW4 : W m13 (M.wb + 1088) = 1 := by simpa using hW4
  replace hW := (t4_Wf hF (by decide)).trans hW
  clear hF
  repeat sx_step
  refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, m14, _, rfl, hWa, hF⟩
  simp only [Post.bind_ok']
  g0_norm hWa
  g0_norm hF
  rw [hw] at hWa hF
  replace hR := t4_rel H hR hF (by decide)
  replace hG := t4_agf hG hF (by decide)
  g0_norm_goal
  rw [hw, hW, hW4]
  have hlt : ¬ 2 ^ 256 ≤ S.get (0, 0, 0) + 1 := by omega
  rw [hW, hW4, Nat.mod_eq_of_lt (by omega)] at hWa
  simp only [hlt, decide_false, Tl0.bool, Bool.false_eq_true, ite_false, ne_eq, eq_self_iff_true, not_true_eq_false]
  clear hF
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · t4_side
  · intro h; simp [BoolSt] at h
  rintro o τ ⟨⟨_, rfl⟩, m15, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, t4_z hG, hz1, hWa] at hR
  replace hG := hG.keep hF
  clear hF
  sx_step
  exact cpw_loop2 M H A σ Sr r A2 hA hdep _ _ _ j1 c' (by rw [hst, cpwX, ite_eq_right hc, ite_eq_right hr]; exact hR)
    (by rw [t4_z hG, hz1]) (by rw [t4_arg hG hj1 64 (by decide), a21]) hc2' hres

/-- The first loop's invariant: the store is still S, and the ledger's run is the first loop over
the elements from j on, then cpwK. -/
def cpwInv1 {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) (xs : List Nat) (σ : State)
    (S : Ledger.Store) (r : Ledger.Outcome × Ledger.Store) (m0 : Mem) (A1 A2 : Nat) (k : Nat) (s : State) : Prop :=
  ∃ (m : Mem) (cr : Bool) (cv j : Word) (c : Ledger.Ctx), s = lst σ [("j23", j), ("c", cv), ("w", M.w), ("a", a)] m cr ∧
    H.Rel m S ∧ Ag (OwnX M.wb M.fl a.toNat 128 192) M.wb m0 m ∧ c.store = S ∧ c.args 1 = A1 ∧ c.args 2 = A2 ∧
    c.arrs 3 = xs ∧ r = t4_res S (Except.bind (Ledger.forLoop cpwF1 4 (xs.drop j.toNat) c) cpwK) ∧
    k + j.toNat = 524288 ∧ j.toNat ≤ xs.length

set_option maxHeartbeats 2000000 in
theorem cpw_body1 {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    {xs : List Nat} (A : ArrArg H 3 xs) (σ : State) (S : Ledger.Store) (r : Ledger.Outcome × Ledger.Store)
    (m0 : Mem) (A1 A2 : Nat) (hz0 : W m0 M.wb = 0) (hA : Args M a.toNat) (hdep : σ.depth + 6 ≤ maxDepth) (k : Nat)
    (m : Mem) (cr : Bool) (cv j : Word) (c : Ledger.Ctx) (hR : H.Rel m S)
    (hG0 : Ag (OwnX M.wb M.fl a.toNat 128 192) M.wb m0 m) (hcs : c.store = S) (hc1 : c.args 1 = A1)
    (hc2 : c.args 2 = A2) (hca : c.arrs 3 = xs)
    (hr : r = t4_res S (Except.bind (Ledger.forLoop cpwF1 4 (xs.drop j.toNat) c) cpwK)) (hk : k + 1 + j.toNat = 524288)
    (hj : j.toNat < xs.length) :
    Wp E (.stmts cpwBody1) (lst σ [("j23", j), ("c", cv), ("w", M.w), ("a", a)] m cr)
      (Post.loop 4 (fun s' => cpwInv1 M H xs σ S r m0 A1 A2 k s')
        (Post.seq (fun s => Wp E (.stmts cpwTail) s (Post.leave σ (OpPostRB H σ r))) (Post.leave σ (OpPostRB H σ r)))) := by
  have hw := M.w_toNat
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  have hb := A.bound
  generalize hv : xs.getD j.toNat 0 = v
  rw [forLoop_drop _ _ _ _ _ hj, hv] at hr
  simp only [cpwBody1, cpwCode, g0_tlg_tip403_registry_create_policy_with_accounts, lst]
  -- w_from_be(a + 128, ael(aj[3], j23), 12, 20)
  refine sx_fbe (d := a + 128#64) (kw := j) (by sx_red) A.aj (by decide) (by simp [lookupLocal]) ?_
  have hjw : m.read64 (A.ajA + 8 * (3#64).toNat) = A.jw := A.hdl m _ hR
  rw [hjw]
  refine (ael_spec A _ S j hR (by dsimp only; omega) hj).mono ?_
  rintro o τ ⟨p, rfl, m2, c2, rfl, hR2, hF2, hB⟩
  simp only [Post.bind_ok']
  refine (H.from_be _ (a + 128#64) p 12 20 ?_ ?_ (by decide) (by dsimp only; omega)).mono ?_
  · t4_side
  · t4_side
  rintro o τ ⟨⟨_, rfl⟩, m3, c3, rfl, hW3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hW3
  g0_norm hF3
  rw [hv] at hB
  replace hW3 : W m3 (a.toNat + 128) = v := by rw [hW3]; exact hB
  have hR3 : H.Rel m3 S := H.frame _ _ _ hR2 fun x hx => hF3 x (by simp only [Own] at hx; omega)
  have hG3 : Ag (OwnX M.wb M.fl a.toNat 128 192) M.wb m0 m3 := agx_slot (agx_keep hG0 hF2) hF3 (by omega)
  have hz3 : W m3 M.wb = 0 := by rw [agx_z hG3 hj1 (by decide), hz0]
  clear hF2 hF3 hB hR hR2
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m3
  repeat sx_step
  -- get(w + 1056, 21, a + 128, w); lr_cmp(w + 1056, w) == 1
  refine (H.get _ _ _ _ _ _ hR3 ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨⟨_, rfl⟩, m4, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [hW3, hz3] at hW
  replace hG := t4_ag hG hF (by decide)
  clear hF
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · t4_side
  · t4_side
  · t4_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [hW, t4_z hG, hz3]
  have hj' : (j + 1#64).toNat = j.toNat + 1 := by
    rw [BitVec.toNat_add, BitVec.toNat_ofNat]; simp only [Nat.reducePow, Nat.reduceMod]; omega
  by_cases h1 : S.get (21, v, 0) = 0
  case neg =>
    simp only [t4_cmp_eq_one, h1, ite_false]
    rw [cpwF1_err c v (by rw [hcs]; exact h1), xb_err, xb_err] at hr
    repeat sx_step
    exact ⟨3, _, _, rfl, rfl, by rw [hr]; exact ⟨rfl, _, hR⟩⟩
  simp only [t4_cmp_eq_one, h1, ite_true]
  rw [cpwF1_ok c v (by rw [hcs]; exact h1), xb_ok] at hr
  obtain ⟨c', hc'⟩ : ∃ c' : Ledger.Ctx, c' = { c with args := Ledger.upd c.args 4 v } := ⟨_, rfl⟩
  rw [← hc'] at hr
  have hcs' : c'.store = S := by rw [hc']; exact hcs
  have hc1' : c'.args 1 = A1 := by rw [hc']; simp [Ledger.upd, hc1]
  have hc2' : c'.args 2 = A2 := by rw [hc']; simp [Ledger.upd, hc2]
  have hca' : c'.arrs 3 = xs := by rw [hc']; exact hca
  repeat sx_step
  exact ⟨_, _, _, _, c', rfl, hR, agx_trans hG3 hG, hcs', hc1', hc2', hca', by rw [hj']; exact hr,
    by rw [hj']; omega, by rw [hj']; omega⟩

set_option maxHeartbeats 1000000 in
theorem cpw_iter1 {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    {xs : List Nat} (A : ArrArg H 3 xs) (σ : State) (S : Ledger.Store) (r : Ledger.Outcome × Ledger.Store)
    (m0 : Mem) (A1 A2 : Nat) (hz0 : W m0 M.wb = 0) (ha10 : W m0 (a.toNat + 32) = A1)
    (ha20 : W m0 (a.toNat + 64) = A2) (hk0 : W m0 (M.wb + 576) = 2)
    (hA : Args M a.toNat) (hdep : σ.depth + 6 ≤ maxDepth) (k : Nat) (s : State)
    (hs : cpwInv1 M H xs σ S r m0 A1 A2 k s) :
    Wp E (.expr (.bin .land (.bin .lt (.var "j23") (.index "tlg_tip403_registry_an" (.num 3#64)))
        (.bin .lt (.var "j23") (.num 524288#64)))) s
      (Post.bind (fun cv s1 =>
        if cv = 0 then Wp E (.stmts cpwTail) s1 (Post.leave σ (OpPostRB H σ r))
        else match (generalizing := false) k with
          | 0 => Post.leave σ (OpPostRB H σ r) (.stop (.trap .fuel)) s1
          | k + 1 => Wp E (.stmts cpwBody1) s1
              (Post.loop s1.locals.length (fun s' => cpwInv1 M H xs σ S r m0 A1 A2 k s')
                (Post.seq (fun s => Wp E (.stmts cpwTail) s (Post.leave σ (OpPostRB H σ r)))
                  (Post.leave σ (OpPostRB H σ r)))))
        (Post.seq (fun s => Wp E (.stmts cpwTail) s (Post.leave σ (OpPostRB H σ r)))
          (Post.leave σ (OpPostRB H σ r)))) := by
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  obtain ⟨m, cr, cv, j, c, rfl, hR, hG, hcs, hc1, hc2, hca, hr, hk, hjl⟩ := hs
  have hb := A.bound
  have hlen : (m.read64 (A.anA + 8 * (3#64).toNat)).toNat = xs.length := A.len m _ hR
  refine wp_land_idx' (j := j) (L := xs.length) ?_ A.an (by decide) ?_ ?_
  · simp [lst, lookupLocal]
  · exact hlen
  simp only [Post.bind_ok']
  by_cases hj : j.toNat < xs.length
  · have hc : (j.toNat < xs.length ∧ j.toNat < (524288#64).toNat) := ⟨hj, by simp only [BitVec.reduceToNat]; omega⟩
    simp only [hc, ite_true, show ¬ ((1 : Word) = 0) by decide, ite_false]
    obtain ⟨k', rfl⟩ : ∃ k', k = k' + 1 := ⟨k - 1, by omega⟩
    simp only [lst, List.length_cons, List.length_nil, Nat.reduceAdd]
    exact cpw_body1 M H A σ S r m0 A1 A2 hz0 hA hdep k' m cr cv j c hR hG hcs hc1 hc2 hca hr (by omega) hj
  · have hc : ¬ (j.toNat < xs.length ∧ j.toNat < (524288#64).toNat) := fun h => hj h.1
    simp only [hc, ite_false, ite_true]
    rw [forLoop_end _ _ _ _ _ (by omega), xb_ok] at hr
    exact cpw_tail M H A σ S S r A1 A2 hA hdep m cr cv j c hR hcs hc1 hc2 hca
      (by rw [agx_z hG hj1 (by decide), hz0]) (by rw [agx_arg hG hj1 (by decide) 32 (by decide), ha10])
      (by rw [agx_arg hG hj1 (by decide) 64 (by decide), ha20]) (by rw [agx_cst hG hj1 (by decide) 576 (by decide), hk0]) hr

set_option maxHeartbeats 2000000 in
/-- create_policy_with_accounts (a rollback op), for its array argument accounts (spec array 3) as
ArrArg gives it. -/
theorem create_policy_with_accounts_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word}
    (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth)
    (hArr : ArrArg H 3 (arrs 3)) :
    Wp E (.call "tlg_tip403_registry_create_policy_with_accounts" [a]) σ
      (OpPostRB H σ (Ledger.runOp Ledger.Specs.tip403_registry op_create_policy_with_accounts (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨c0, hcs0, hcg0, hca0, hrun⟩ := cpw_run (argv σ.mem a.toNat) arrs S
  rw [hrun]
  have e2 : argv σ.mem a.toNat 2 = W σ.mem (a.toNat + 64) := rfl
  rw [e2]
  generalize hres : (if S.get (25, 0, 0) = 0 ∧ ¬ W σ.mem (a.toNat + 64) ≤ 1 then
      ((.stop (.revert "IncompatiblePolicyType"), S) : Ledger.Outcome × Ledger.Store)
    else t4_res S (Except.bind (Ledger.forLoop cpwF1 4 (arrs 3) c0) cpwK)) = r
  refine t4_entry M H F.create_policy_with_accounts rfl _ rfl σ S hA hz hI hR hdep _ ?_
  intro m1 hR hz1 ha hC
  have a11 : W m1 (a.toNat + 32) = W σ.mem (a.toNat + 32) := ha 32 (by decide)
  have a21 : W m1 (a.toNat + 64) = W σ.mem (a.toNat + 64) := ha 64 (by decide)
  simp only [g0_tlg_tip403_registry_create_policy_with_accounts, List.drop_succ_cons, List.drop_zero, bst]
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  have k576 : W m1 (M.wb + 576) = 2 := by
    have := hC 1 (by decide)
    simpa [cval, cw, Nat.add_assoc] using this
  -- the type check from T2
  refine t4_join (pre := [_, _, _, _]) (fun s => ∃ (m : Mem) (cr : Bool) (cv : Word), s = bst σ M.w a cv m cr ∧
      H.Rel m S ∧ Ag (Own M.wb M.fl a.toNat) M.wb m1 m ∧
      ¬ (S.get (25, 0, 0) = 0 ∧ ¬ W σ.mem (a.toNat + 64) ≤ 1)) ?_ ?_
  · repeat sx_step
    -- get(w + 1056, 25, w, w); lr_cmp(w + 1056, w) == 1
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨⟨_, rfl⟩, m2, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [t4_z hG, hz1] at hW
    replace hG := t4_ag hG hF (by decide)
    clear hF
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [hW, t4_z hG, hz1]
    by_cases hp : S.get (25, 0, 0) = 0
    case neg =>
      simp only [t4_cmp_eq_one, hp, ite_false]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, by simp⟩
    simp only [t4_cmp_eq_one, hp, ite_true]
    clear hW
    repeat sx_step
    -- lr_set(w + 1056, 1); lr_cmp(a + 64, w + 1056) != 2
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, m3, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := t4_rel H hR hF (by decide)
    replace hG := t4_agf hG hF (by decide)
    replace hW : W m3 (M.wb + 1056) = 1 := by simpa using hW
    clear hF
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · t4_side
    · t4_side
    · t4_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [t4_arg hG hj1 64 (by decide), a21, hW]
    by_cases hr : W σ.mem (a.toNat + 64) ≤ 1
    case pos =>
      simp only [t4_cmp_ne_two, hr, ite_true]
      repeat sx_step
      t4_inv ⟨_, _, _, rfl, hR, hG, by simp⟩
    simp only [t4_cmp_ne_two, hr, ite_false]
    repeat sx_step
    t4_ret ⟨1, _, _, rfl, rfl, by rw [← hres, ite_eq_left ⟨hp, hr⟩]; exact ⟨rfl, _, hR⟩⟩
  rintro s ⟨m2, cr, cv, rfl, hR2, hG2, hpre⟩
  simp only [hpre, ite_false] at hres
  simp only [bst]
  sx_step
  refine sx_while_inv (cpwInv1 M H (arrs 3) σ S r m1 (W σ.mem (a.toNat + 32)) (W σ.mem (a.toNat + 64))) ?_
    (fun k s hs => cpw_iter1 M H hArr σ S r m1 _ _ hz1 a11 a21 k576 hA hdep k s hs)
  exact ⟨m2, cr, cv, 0, c0, rfl, hR2, agx_of hG2, hcs0, by rw [hcg0]; rfl, by rw [hcg0]; rfl, by rw [hca0],
    by simpa using hres.symm, by simp, by simp⟩

/-- The same over the embedder's journal: on a revert, its rollback restores S. -/
theorem create_policy_with_accounts_journal {E : Env} (M : Mod E) (F : Fns E) {a : Word}
    (H : Host E (Own M.wb M.fl a.toNat)) (J : Journal H)
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hJ : H.Rel (J.undo σ.mem) S)
    (hdep : σ.depth + 6 ≤ maxDepth) (hArr : ArrArg H 3 (arrs 3)) :
    Wp E (.call "tlg_tip403_registry_create_policy_with_accounts" [a]) σ
      (OpPostJ H J σ S (Ledger.runOp Ledger.Specs.tip403_registry op_create_policy_with_accounts (argv σ.mem a.toNat) arrs S)) :=
  (create_policy_with_accounts_refines M F (H.withJournal J S) σ S arrs hA hz hI ⟨hR, hJ⟩ hdep
    (hArr.journal J S)).mono fun _ _ h => OpPostRB.journal h

end Gen0.T403

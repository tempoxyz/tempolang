/-
  np_t20_vpol, validate_transfer's checks before the allowance spend, meets
  tip20.tl's transfer and transfer_from requires in their order: paused, then
  invalid_recipient, then the sender's and the recipient's policies.
-/
import Glue.ValidateProof

set_option linter.unusedSimpArgs false

namespace Glue.V
open Tl0 Gen0

/-- Memory m keeps every byte keep marks from m0. -/
def Kept (keep : Nat → Prop) (m0 m : Mem) : Prop := ∀ x, keep x → m x = m0 x

/-- The contracts np_t20_vpol's hosts meet, beside Hosts'. keep marks bytes no host here writes
(the sender's and the recipient's 20 bytes, as the theorem's hypotheses say). -/
structure PolHosts (E : Env) extends Hosts E where
  keep : Nat → Prop
  /-- The token's TIP-403 policy id. -/
  pid : Word
  vpol : E.fn? "np_t20_vpol" = some gv_np_t20_vpol
  rto : E.fn? "np_t20_rto" = some gv_np_t20_rto
  rvA : Nat
  rv : E.glob? "np_rv" = some ⟨rvA, .scalar .u64⟩
  flagA : Nat
  flag : E.glob? "np_flag" = some ⟨flagA, .scalar .u64⟩
  authA : Nat
  auth : E.glob? "tlg_tip403_registry_rd_auth_out" = some ⟨authA, .scalar .u64⟩
  /-- tempo_at(f): the active fork is f or later. -/
  tempoAt : ∀ (σ : State) (f : Word), σ.depth + 1 ≤ maxDepth →
    Wp E (.call "tempo_at" [f]) σ (fun o τ => o = .ok (Tl0.bool (decide (f.toNat ≤ fork))) ∧ τ = σ)
  /-- Recipient::resolve for a recipient that is no TIP-1022 virtual address (tip20.tl leaves those
  out): Ok, with np_rv = 0. -/
  recipient : ∀ (σ : State) (S : Ledger.Store) (t : Word), Rel σ.mem S → σ.depth + 1 ≤ maxDepth →
    Wp E (.call "np_t20_recipient" [t]) σ (fun r τ => ∃ m c, r = .ok 0 ∧ τ = { σ with mem := m, carry := c } ∧
      Rel m S ∧ Kept keep σ.mem m ∧ m.read64 rvA = 0)
  /-- The paused slot's read: Ok, with np_flag the paused word's != 0, the spec's paused cell (4). -/
  paused : ∀ (σ : State) (S : Ledger.Store) (tok : Word), Rel σ.mem S → σ.depth + 1 ≤ maxDepth →
    Wp E (.call "np_t20_paused" [tok]) σ (fun r τ => ∃ m c, r = .ok 0 ∧ τ = { σ with mem := m, carry := c } ∧
      Rel m S ∧ Kept keep σ.mem m ∧ m.read64 flagA = Tl0.bool (decide (S.get (4, 0, 0) ≠ 0)))
  /-- TIP403Registry.tokenPolicyId: Ok, with the token's policy id in rd_view_out. -/
  policyId : ∀ (σ : State) (S : Ledger.Store) (tok : Word), Rel σ.mem S → σ.depth + 1 ≤ maxDepth →
    Wp E (.call "tlg_tip403_registry_do_token_policy_id" [tok]) σ (fun r τ => ∃ m c, r = .ok 0 ∧
      τ = { σ with mem := m, carry := c } ∧ Rel m S ∧ Kept keep σ.mem m ∧ m.read64 viewA = pid)
  /-- TIP403Registry.isAuthorizedAs(pid, a, role) for the token's policy: Ok, with rd_auth_out the
  spec's may_send (13) for NpRole.Sender (1), may_receive (14) for NpRole.Recipient (2). -/
  isAuth : ∀ (σ : State) (S : Ledger.Store) (a role : Word), Rel σ.mem S → σ.depth + 1 ≤ maxDepth →
    (role = 1 ∨ role = 2) →
    Wp E (.call "tlg_tip403_registry_do_is_authorized_as" [pid, a, role]) σ (fun r τ => ∃ m c, r = .ok 0 ∧
      τ = { σ with mem := m, carry := c } ∧ Rel m S ∧ Kept keep σ.mem m ∧
      m.read64 authA = Tl0.bool (decide (S.get (if role = 1 then 13 else 14, A20 σ.mem a.toNat, 0) ≠ 0)))

variable {E : Env}

theorem Kept.trans {keep : Nat → Prop} {a b c : Mem} (h1 : Kept keep a b) (h2 : Kept keep b c) : Kept keep a c :=
  fun x hx => (h2 x hx).trans (h1 x hx)

theorem Kept.A20 {keep : Nat → Prop} {m0 m : Mem} {p : Nat} (h : Kept keep m0 m) (hp : ∀ i, i < 20 → keep (p + i)) :
    A20 m p = A20 m0 p :=
  Abe_congr 20 fun i hi => h _ (hp i hi)

theorem kb00 : Tl0.bool ((0 : Word) != 0#64) = 0 := by decide
theorem kb10 : Tl0.bool ((1 : Word) != 0#64) = 1 := by decide
theorem kbe0 : Tl0.bool ((0 : Word) == 0#64) = 1 := by decide
theorem kbe1 : Tl0.bool ((1 : Word) == 0#64) = 0 := by decide

/-- Evaluate the pure parts of the head statement, with variants. -/
syntax "v_red" ("[" Lean.Parser.Tactic.simpLemma,* "]")? : tactic
macro_rules
  | `(tactic| v_red) => `(tactic| v_red [])
  | `(tactic| v_red [$xs,*]) => `(tactic|
    simp (disch := sx_arith) only [reduceCtorEq, pe, pes, lookupLocal, setLocal, beq_iff_eq, String.reduceEq, ite_true, ite_false,
      reduceIte, Option.map, binop_add_ok, binop_sub_ok, binop_mul_ok, binop_eq', binop_ne', binop_lt', binop_gt',
      intr_load64', intr_store64', intr_adc', intr_sbb', intr_carry', toNat_add_lit, Post.bind_ok', Post.seq_normal, Post.seq_ret,
      Post.scope_ok, Post.leave_ok, Post.loop_normal, Post.loop_ret, Flow.value, State.trim, State.enter, State.leave, List.length_cons, List.length_nil,
      List.drop, List.zip_cons_cons, List.zip_nil_left, List.zip_nil_right, List.reverse_cons, List.reverse_nil,
      List.nil_append, List.cons_append, Nat.sub_self, Nat.add_sub_cancel, Nat.zero_add, Nat.reduceAdd, Nat.reduceSub,
      Option.some.injEq, true_and, and_true, false_or, or_false, not_false_eq_true, ne_eq, decide_true, decide_false,
      BitVec.reduceOfNat, BitVec.reduceAdd, BitVec.reduceSub, BitVec.reduceMul, BitVec.reduceToNat, intr_variant',
      List.drop_zero, not_true_eq_false, kb00, kb10, b0, b1, k_nn1, $xs,*])

/-- A pure expression's value, left to compute. -/
theorem sx_pe {e : Expr} {σ : State} {Q : Post Word}
    (h : match pe E e σ with
      | some (v, s') => Q (.ok v) s'
      | none => False) : Wp E (.expr e) σ Q := by
  split at h
  · exact (wp_expr_pe (by assumption) Q).2 h
  · exact h.elim

/-- A depth bound. -/
macro "v_dep" : tactic => `(tactic| first | omega | (dsimp only; omega) | (simp only [State.enter]; omega))

/-- np_t20_rto(to0) with np_rv = 0: to0 itself, nothing changed. -/
theorem rto_spec (H : PolHosts E) (σ : State) (t : Word) (hrv : σ.mem.read64 H.rvA = 0)
    (hdep : σ.depth + 1 ≤ maxDepth) :
    Wp E (.call "np_t20_rto" [t]) σ (fun o τ => o = .ok t ∧ τ = σ) := by
  apply sx_call H.rto rfl hdep
  simp only [gv_np_t20_rto]
  apply sx_ite'
  v_red [H.rv, hrv]
  apply sx_nil
  v_red
  apply sx_ret'
  v_red


/-- What np_t20_vpol(tok, from, to) leaves: the storage relation kept and only memory and the carry
changed; the first failing check of tip20.tl's transfer and transfer_from (paused, then
invalid_recipient, then may_send and may_receive) returns 1 (PcStatus.Rev) with its revert
selector, and with none failing it returns 0 (PcStatus.Ok) with the bytes keep marks unchanged. -/
def VPol (H : PolHosts E) (σ : State) (S : Ledger.Store) (f t : Word) : Post Word :=
  fun r τ => ∃ m c, τ = { σ with mem := m, carry := c } ∧ H.Rel m S ∧
    if S.get (4, 0, 0) ≠ 0 then r = .ok 1 ∧ H.sel m = 0xab35696f
    else if S.get (16, A20 σ.mem t.toNat, 0) ≠ 0 then r = .ok 1 ∧ H.sel m = 0x9c8d2cd2
    else if S.get (13, A20 σ.mem f.toNat, 0) = 0 ∨ S.get (14, A20 σ.mem t.toNat, 0) = 0 then
      r = .ok 1 ∧ H.sel m = 0x54cfe659
    else r = .ok 0 ∧ Kept H.keep σ.mem m

theorem vp_paused (H : PolHosts E) {σ : State} {S : Ledger.Store} {f t : Word} {m : Mem} {c : Bool}
    (hp : S.get (4, 0, 0) ≠ 0) (hR : H.Rel m S) (hs : H.sel m = 0xab35696f) :
    VPol H σ S f t (.ok 1) { σ with mem := m, carry := c } :=
  ⟨m, c, rfl, hR, by rw [if_pos hp]; exact ⟨rfl, hs⟩⟩

theorem vp_inv (H : PolHosts E) {σ : State} {S : Ledger.Store} {f t : Word} {m : Mem} {c : Bool}
    (hp : S.get (4, 0, 0) = 0) (hi : S.get (16, A20 σ.mem t.toNat, 0) ≠ 0) (hR : H.Rel m S) (hs : H.sel m = 0x9c8d2cd2) :
    VPol H σ S f t (.ok 1) { σ with mem := m, carry := c } :=
  ⟨m, c, rfl, hR, by rw [if_neg (fun h => h hp), if_pos hi]; exact ⟨rfl, hs⟩⟩

theorem vp_pol (H : PolHosts E) {σ : State} {S : Ledger.Store} {f t : Word} {m : Mem} {c : Bool}
    (hp : S.get (4, 0, 0) = 0) (hi : S.get (16, A20 σ.mem t.toNat, 0) = 0)
    (hq : S.get (13, A20 σ.mem f.toNat, 0) = 0 ∨ S.get (14, A20 σ.mem t.toNat, 0) = 0)
    (hR : H.Rel m S) (hs : H.sel m = 0x54cfe659) :
    VPol H σ S f t (.ok 1) { σ with mem := m, carry := c } :=
  ⟨m, c, rfl, hR, by rw [if_neg (fun h => h hp), if_neg (fun h => h hi), if_pos hq]; exact ⟨rfl, hs⟩⟩

theorem vp_ok (H : PolHosts E) {σ : State} {S : Ledger.Store} {f t : Word} {m : Mem} {c : Bool}
    (hp : S.get (4, 0, 0) = 0) (hi : S.get (16, A20 σ.mem t.toNat, 0) = 0)
    (h13 : S.get (13, A20 σ.mem f.toNat, 0) ≠ 0) (h14 : S.get (14, A20 σ.mem t.toNat, 0) ≠ 0)
    (hR : H.Rel m S) (hk : Kept H.keep σ.mem m) :
    VPol H σ S f t (.ok 0) { σ with mem := m, carry := c } :=
  ⟨m, c, rfl, hR, by
    rw [if_neg (fun h => h hp), if_neg (fun h => h hi), if_neg (fun h => h.elim h13 h14)]; exact ⟨rfl, hk⟩⟩

/-- validate_transfer's checks before the allowance spend, for a recipient that is no virtual
address: np_t20_vpol(tok, from, to) meets tip20.tl's paused, invalid_recipient and policy requires,
in that order, at every fork (from T2 a forbidden sender returns before the recipient's policy read,
with the same revert). -/
theorem vpol_spec (H : PolHosts E) (σ : State) (S : Ledger.Store) (tok f t : Word) (hR : H.Rel σ.mem S)
    (hinv : ∀ a, S.get (16, a, 0) = if a = 0 ∨ Tip20Pfx a then 1 else 0)
    (hf : ∀ i, i < 20 → H.keep (f.toNat + i)) (ht : ∀ i, i < 20 → H.keep (t.toNat + i))
    (hdep : σ.depth + 4 ≤ maxDepth) :
    Wp E (.call "np_t20_vpol" [tok, f, t]) σ (VPol H σ S f t) := by
  apply sx_call H.vpol rfl (by omega)
  simp only [gv_np_t20_vpol]
  -- let r = np_t20_recipient(to0)
  apply sx_decl_call'
  v_red
  refine (H.recipient _ S t ?_ ?_).mono ?_
  · exact hR
  · v_dep
  rintro r τ ⟨m1, c1, rfl, rfl, hR1, hk1, hrv1⟩
  dsimp only at hk1
  v_red
  apply sx_ite'
  v_red
  apply sx_nil
  v_red
  -- let to20 = np_t20_rto(to0)
  apply sx_decl_call'
  v_red
  refine (rto_spec H _ t ?_ ?_).mono ?_
  · exact hrv1
  · v_dep
  rintro r τ ⟨rfl, rfl⟩
  v_red
  -- r = np_t20_paused(tok)
  apply sx_assign_call
  v_red
  refine (H.paused _ S tok ?_ ?_).mono ?_
  · exact hR1
  · v_dep
  rintro r τ ⟨m2, c2, rfl, rfl, hR2, hk2, hfl⟩
  dsimp only at hk2
  v_red
  apply sx_ite'
  v_red
  apply sx_nil
  v_red
  -- if np_flag
  apply sx_ite'
  v_red [H.flag, hfl]
  by_cases hp : S.get (4, 0, 0) = 0
  case neg =>
    v_red [hp]
    refine ret_rev H.toHosts (S := S) ?_ ?_ fun m c hRm hs => ?_
    · exact hR2
    · v_dep
    v_red
    exact vp_paused H hp hRm (by simpa using hs)
  v_red [hp]
  apply sx_nil
  v_red
  -- r = np_t20_valid_to(to20)
  apply sx_assign_call
  v_red
  refine (valid_to_spec H.toHosts _ S t ?_ hinv ?_).mono ?_
  · exact hR2
  · v_dep
  rintro r τ ⟨m3, c3, rfl, hR3, hv⟩
  dsimp only at hv
  have eT : A20 m2 t.toNat = A20 σ.mem t.toNat := (hk1.trans hk2).A20 ht
  rw [eT] at hv
  by_cases hi : S.get (16, A20 σ.mem t.toNat, 0) = 0
  case neg =>
    rw [if_pos hi] at hv
    obtain ⟨rfl, hs⟩ := hv
    v_red
    apply sx_ite'
    v_red
    apply sx_ret'
    v_red
    exact vp_inv H hp hi hR3 (by simpa using hs)
  rw [if_neg (fun h => h hi)] at hv
  obtain ⟨rfl, rfl⟩ := hv
  v_red
  apply sx_ite'
  v_red
  apply sx_nil
  v_red
  -- r = token_policy_id(tok)
  apply sx_assign_call
  v_red
  refine (H.policyId _ S tok ?_ ?_).mono ?_
  · exact hR3
  · v_dep
  rintro r τ ⟨m4, c4, rfl, rfl, hR4, hk4, hpid⟩
  dsimp only at hk4
  v_red
  apply sx_ite'
  v_red
  apply sx_nil
  v_red
  -- let pid = rd_view_out
  apply sx_decl'
  v_red [H.view, hpid]
  -- r = is_authorized_as(pid, from20, Sender)
  apply sx_assign_call
  v_red
  refine (H.isAuth _ S f 1#64 ?_ ?_ (Or.inl rfl)).mono ?_
  · exact hR4
  · v_dep
  rintro r τ ⟨m5, c5, rfl, rfl, hR5, hk5, hs5⟩
  dsimp only at hk5 hs5
  rw [if_pos (show (1#64 : Word) = 1 from rfl)] at hs5
  have eF : A20 m4 f.toNat = A20 σ.mem f.toNat := ((hk1.trans hk2).trans hk4).A20 hf
  rw [eF] at hs5
  v_red
  apply sx_ite'
  v_red
  apply sx_nil
  v_red
  -- let s = rd_auth_out; if tempo_at(T2) && s == 0
  apply sx_decl'
  v_red [H.auth, hs5]
  apply sx_ite_any
  rw [wp_land]
  apply wp_call_expr_pes rfl
  refine (H.tempoAt _ _ ?_).mono ?_
  · v_dep
  rintro r τ ⟨rfl, rfl⟩
  v_red
  by_cases hms : S.get (13, A20 σ.mem f.toNat, 0) = 0
  · by_cases hT : 6 ≤ H.fork
    · v_red [hms, hT]
      apply sx_pe
      v_red [kbe0]
      refine ret_rev H.toHosts (S := S) ?_ ?_ fun m c hRm hs => ?_
      · exact hR5
      · v_dep
      v_red
      exact vp_pol H hp hi (Or.inl hms) hRm (by simpa using hs)
    · v_red [hms, hT]
      apply sx_nil
      v_red
      apply sx_assign_call
      v_red
      refine (H.isAuth _ S t 2#64 ?_ ?_ (Or.inr rfl)).mono ?_
      · exact hR5
      · v_dep
      rintro r τ ⟨m6, c6, rfl, rfl, hR6, hk6, hs6⟩
      dsimp only at hk6 hs6
      rw [if_neg (show ¬ (2#64 : Word) = 1 by decide)] at hs6
      have eT6 : A20 m5 t.toNat = A20 σ.mem t.toNat := (((hk1.trans hk2).trans hk4).trans hk5).A20 ht
      rw [eT6] at hs6
      v_red
      apply sx_ite'
      v_red
      apply sx_nil
      v_red
      apply sx_ite_any
      rw [wp_lor]
      apply sx_pe
      v_red
      refine ret_rev H.toHosts (S := S) ?_ ?_ fun m c hRm hs => ?_
      · exact hR6
      · v_dep
      v_red
      exact vp_pol H hp hi (Or.inl hms) hRm (by simpa using hs)
  · by_cases hT : 6 ≤ H.fork
    · v_red [hms, hT]
      apply sx_pe
      v_red [kbe1]
      apply sx_nil
      v_red
      apply sx_assign_call
      v_red
      refine (H.isAuth _ S t 2#64 ?_ ?_ (Or.inr rfl)).mono ?_
      · exact hR5
      · v_dep
      rintro r τ ⟨m6, c6, rfl, rfl, hR6, hk6, hs6⟩
      dsimp only at hk6 hs6
      rw [if_neg (show ¬ (2#64 : Word) = 1 by decide)] at hs6
      have eT6 : A20 m5 t.toNat = A20 σ.mem t.toNat := (((hk1.trans hk2).trans hk4).trans hk5).A20 ht
      rw [eT6] at hs6
      v_red
      apply sx_ite'
      v_red
      apply sx_nil
      v_red
      apply sx_ite_any
      rw [wp_lor]
      apply sx_pe
      v_red
      apply sx_pe
      v_red [H.auth, hs6]
      by_cases hmr : S.get (14, A20 σ.mem t.toNat, 0) = 0
      · v_red [hmr, kbe0]
        refine ret_rev H.toHosts (S := S) ?_ ?_ fun m c hRm hs => ?_
        · exact hR6
        · v_dep
        v_red
        exact vp_pol H hp hi (Or.inr hmr) hRm (by simpa using hs)
      · v_red [hmr, kbe1]
        apply sx_nil
        v_red
        apply sx_ret'
        v_red
        exact vp_ok H hp hi hms hmr hR6 ((((hk1.trans hk2).trans hk4).trans hk5).trans hk6)
    · v_red [hms, hT]
      apply sx_nil
      v_red
      apply sx_assign_call
      v_red
      refine (H.isAuth _ S t 2#64 ?_ ?_ (Or.inr rfl)).mono ?_
      · exact hR5
      · v_dep
      rintro r τ ⟨m6, c6, rfl, rfl, hR6, hk6, hs6⟩
      dsimp only at hk6 hs6
      rw [if_neg (show ¬ (2#64 : Word) = 1 by decide)] at hs6
      have eT6 : A20 m5 t.toNat = A20 σ.mem t.toNat := (((hk1.trans hk2).trans hk4).trans hk5).A20 ht
      rw [eT6] at hs6
      v_red
      apply sx_ite'
      v_red
      apply sx_nil
      v_red
      apply sx_ite_any
      rw [wp_lor]
      apply sx_pe
      v_red
      apply sx_pe
      v_red [H.auth, hs6]
      by_cases hmr : S.get (14, A20 σ.mem t.toNat, 0) = 0
      · v_red [hmr, kbe0]
        refine ret_rev H.toHosts (S := S) ?_ ?_ fun m c hRm hs => ?_
        · exact hR6
        · v_dep
        v_red
        exact vp_pol H hp hi (Or.inr hmr) hRm (by simpa using hs)
      · v_red [hmr, kbe1]
        apply sx_nil
        v_red
        apply sx_ret'
        v_red
        exact vp_ok H hp hi hms hmr hR6 ((((hk1.trans hk2).trans hk4).trans hk5).trans hk6)

end Glue.V






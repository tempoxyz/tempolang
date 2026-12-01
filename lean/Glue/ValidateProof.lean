/-
  The validate_transfer checks' theorems: np_t20_valid_to (Recipient::validate),
  np_t20_inbound (validate_inbound_or_block) and np_t20_vpol, over the hosts'
  contracts in Glue.Validate.
-/
import Glue.Validate

set_option linter.unusedSimpArgs false

namespace Glue.V
open Tl0 Gen0

section rules
variable {E : Env} {rest : List Stmt} {σ : State} {Q : Post Flow}

/-- return e for any expression: its value, then the return. -/
theorem sx_ret_expr {e : Expr} (h : Wp E (.expr e) σ (Post.bind (fun v s => Q (.ok (.ret v)) s) Q)) :
    Wp E (.stmts (.ret (some e) :: rest)) σ Q := by
  rw [wp_seq, wp_stmt_unfold]
  simp only [step, WpT.bind_iff]
  refine h.mono fun o s ho => ?_
  cases o <;> simp_all [Post.bind, WpT.done_iff, Post.lift, Post.seq]

@[simp] theorem intr_variant' {s : State} {e n : String} {v : Nat} :
    intrinsic E (.variant e n v) [] s = .ok (BitVec.ofNat 64 v) s := rfl

end rules

variable {E : Env}

theorem leave_enter (σ : State) (fn : Fn) (vs : List Word) : (σ.enter fn vs).leave σ = σ := by
  cases σ; rfl

/-- np_nz20(a): 1 when the 20 bytes at a are not all zero, else 0; nothing changes. -/
theorem nz20_spec (H : Hosts E) (σ : State) (a : Word) (hdep : σ.depth + 2 ≤ maxDepth) :
    Wp E (.call "np_nz20" [a]) σ
      (fun o τ => o = .ok (Tl0.bool (!decide (A20 σ.mem a.toNat = 0))) ∧ τ = σ) := by
  apply sx_call H.nz20 rfl (by omega)
  simp only [gv_np_nz20]
  apply sx_ret_expr
  apply wp_eq_call (vs := [a, 20#64]) (σ1 := σ.enter gv_np_nz20 [a]) (by rfl)
  refine (H.hdIszero _ a (by simp only [State.enter]; omega)).mono ?_
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok', Post.leave_ok, Flow.value, leave_enter]
  by_cases h : A20 σ.mem a.toNat = 0 <;> simp [h, Tl0.bool, State.enter]

theorem leave_mc {s σ : State} (m : Mem) (c : Bool) (h1 : s.arenaCur = σ.arenaCur) (h2 : s.events = σ.events) :
    ({ s with mem := m, carry := c } : State).leave σ = { σ with mem := m, carry := c } := by
  cases s; cases σ; simp only at h1 h2; subst h1 h2; rfl

theorem leave_trim (s σ : State) (n : Nat) : (s.trim n).leave σ = s.leave σ := rfl

/-- A check's result: storage kept (Rel to the same S) and only memory and the carry changed; on bad
it returns 1 (PcStatus.Rev) with the revert data's selector k, else 0 (PcStatus.Ok) with memory as it was. -/
def Chk (H : Hosts E) (σ : State) (S : Ledger.Store) (bad : Prop) [Decidable bad] (k : Nat) : Post Word :=
  fun o τ => ∃ m c, τ = { σ with mem := m, carry := c } ∧ H.Rel m S ∧
    if bad then o = .ok 1 ∧ H.sel m = k else o = .ok 0 ∧ m = σ.mem

/-- return np_rev(k): 1, with the revert data's selector k and the storage relation kept. -/
theorem ret_rev (H : Hosts E) {s : State} {S : Ledger.Store} {k : Word} {rest : List Stmt} {Q : Post Flow}
    (hR : H.Rel s.mem S) (hd : s.depth + 1 ≤ maxDepth)
    (h : ∀ m c, H.Rel m S → H.sel m = k.toNat → Q (.ok (.ret 1)) { s with mem := m, carry := c }) :
    Wp E (.stmts (.ret (some (.call "np_rev" [.num k])) :: rest)) s Q := by
  apply sx_ret_call (vs := [k]) (σ1 := s) rfl
  refine (H.rev s S k hR hd).mono ?_
  rintro o τ ⟨m, c, rfl, rfl, hR', hs⟩
  exact h m c hR' hs

theorem b0 : Tl0.bool false = 0 := rfl
theorem b1 : Tl0.bool true = 1 := rfl
theorem one_ne : (1 : Word) ≠ 0 := by decide
theorem k_eq0 : Tl0.bool ((0 : Word) == 0#64) ≠ 0 := by decide
theorem k_eq1 : ¬ Tl0.bool ((1 : Word) == 0#64) ≠ 0 := by decide
theorem k_ne1 : Tl0.bool ((1 : Word) != 0) ≠ 0 := by decide
theorem k_ne0 : ¬ Tl0.bool ((0 : Word) != 0) ≠ 0 := by decide

/-- Recipient::validate: np_t20_valid_to(to) reverts with InvalidRecipient exactly when the spec's
invalid_recipient cell (16) is set for the 20 bytes at to, given that cell is the reference's
predicate (to is zero or carries the TIP-20 prefix). -/
theorem valid_to_spec (H : Hosts E) (σ : State) (S : Ledger.Store) (t : Word) (hR : H.Rel σ.mem S)
    (hinv : ∀ a, S.get (16, a, 0) = if a = 0 ∨ Tip20Pfx a then 1 else 0) (hdep : σ.depth + 3 ≤ maxDepth) :
    Wp E (.call "np_t20_valid_to" [t]) σ
      (Chk H σ S (S.get (16, A20 σ.mem t.toNat, 0) ≠ 0) 0x9c8d2cd2) := by
  apply sx_call H.validTo rfl (by omega)
  simp only [gv_np_t20_valid_to]
  apply sx_ite_any
  rw [wp_lor]
  apply wp_eq_call (vs := [t]) (σ1 := σ.enter gv_np_t20_valid_to [t]) rfl
  refine (nz20_spec H _ t (by simp only [State.enter]; omega)).mono ?_
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  have em : (σ.enter gv_np_t20_valid_to [t]).mem = σ.mem := rfl
  rw [em]
  have tail : S.get (16, A20 σ.mem t.toNat, 0) ≠ 0 → ∀ (s : State) (n : Nat) K, s.mem = σ.mem →
      s.arenaCur = σ.arenaCur → s.events = σ.events → s.depth + 1 ≤ maxDepth →
      Wp E (.stmts [.ret (some (.call "np_rev" [.num 0x9c8d2cd2#64]))]) s
        (Post.scope n (Post.seq K (Post.leave σ (Chk H σ S (S.get (16, A20 σ.mem t.toNat, 0) ≠ 0) 0x9c8d2cd2)))) := by
    intro hb s n K h1 h2 h3 hd
    refine ret_rev H (by rw [h1]; exact hR) hd fun m c hR' hs => ?_
    simp only [Post.scope_ok, Post.seq_ret, Post.leave_ok, Flow.value, leave_trim, leave_mc m c h2 h3]
    exact ⟨m, c, rfl, hR', by rw [if_pos hb]; exact ⟨rfl, hs⟩⟩
  by_cases hz : A20 σ.mem t.toNat = 0
  · have hb : S.get (16, A20 σ.mem t.toNat, 0) ≠ 0 := by rw [hinv]; simp [hz]
    simp only [hz, decide_true, Bool.not_true, b0, beq_self_eq_true, b1]
    rw [if_pos k_eq0, if_pos one_ne]
    exact tail hb _ _ _ rfl rfl rfl (by simp only [State.enter]; omega)
  · simp only [hz, decide_false, Bool.not_false, b1]
    rw [if_neg k_eq1]
    apply wp_call_expr' (vs := [t]) (σ1 := σ.enter gv_np_t20_valid_to [t]) rfl
    refine (H.isTip20 _ t (by simp only [State.enter]; omega)).mono ?_
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok', em]
    by_cases hp : Tip20Pfx (A20 σ.mem t.toNat)
    · have hb : S.get (16, A20 σ.mem t.toNat, 0) ≠ 0 := by rw [hinv]; simp [hp]
      simp only [hp, decide_true, b1]
      rw [if_pos k_ne1]
      exact tail hb _ _ _ rfl rfl rfl (by simp only [State.enter]; omega)
    · have hb : ¬ S.get (16, A20 σ.mem t.toNat, 0) ≠ 0 := by rw [hinv]; simp [hz, hp]
      simp only [hp, decide_false, b0]
      rw [if_neg k_ne0]
      apply sx_nil
      simp only [Post.scope_ok, Post.seq_normal]
      apply sx_ret'
      sx_red
      simp only [intr_variant', leave_trim]
      refine ⟨σ.mem, σ.carry, ?_, hR, by rw [if_neg hb]; exact ⟨rfl, rfl⟩⟩
      cases σ; rfl

end Glue.V

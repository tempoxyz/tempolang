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

theorem leave_eq {s σ : State} (h1 : s.arenaCur = σ.arenaCur) (h2 : s.events = σ.events) :
    s.leave σ = { σ with mem := s.mem, carry := s.carry } := by
  cases s; cases σ; simp only at h1 h2; subst h1 h2; rfl

theorem trim_self (s : State) : s.trim s.locals.length = s := by
  cases s; simp [State.trim]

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
theorem k_nn0 : ¬ ¬ Tl0.bool ((0 : Word) != 0#64) = 0 := by decide
theorem k_nn1 : ¬ (1 : Word) = 0 := by decide
theorem bne_one {v : Word} (h : ¬ v = 0) : Tl0.bool (v != 0#64) = 1 := by
  have e : (v != 0#64) = true := by simpa [bne_iff_ne] using h
  rw [e]; rfl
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
    apply wp_call_expr_pes (vs := [t]) (σ1 := σ.enter gv_np_t20_valid_to [t]) rfl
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


/-- validate_inbound_or_block from T6 on: np_t20_inbound(tok, o, to) clears gd_pend, then reverts
with AddressReserved exactly when the spec's reserved_recipient cell (17) is set for the 20 bytes at
to, given that cell is the reference's predicate (to is the ReceivePolicyGuard's address); otherwise
it returns Ok with gd_pend set exactly when the receive policy blocks (o, to). The storage relation
is kept and only memory and the carry change. -/
theorem inbound_spec (H : Hosts E) (σ : State) (S : Ledger.Store) (tok o t : Word) (hR : H.Rel σ.mem S)
    (hfork : 10 ≤ H.fork) (hres : ∀ a, S.get (17, a, 0) = if a = H.guard then 1 else 0)
    (ho : o.toNat + 20 ≤ H.pendA ∨ H.pendA + 8 ≤ o.toNat) (ht : t.toNat + 20 ≤ H.pendA ∨ H.pendA + 8 ≤ t.toNat)
    (hdep : σ.depth + 2 ≤ maxDepth) :
    Wp E (.call "np_t20_inbound" [tok, o, t]) σ (fun r τ => ∃ m c, τ = { σ with mem := m, carry := c } ∧
      H.Rel m S ∧
      if S.get (17, A20 σ.mem t.toNat, 0) ≠ 0 then r = .ok 1 ∧ H.sel m = 0x98387502
      else r = .ok 0 ∧ m.read64 H.pendA = if H.blocked (A20 σ.mem o.toNat) (A20 σ.mem t.toNat) ≠ 0 then 1 else 0) := by
  apply sx_call H.inbound rfl (by omega)
  simp only [gv_np_t20_inbound]
  apply sx_assign_glob (v := 0) (σ1 := σ.enter gv_np_t20_inbound [tok, o, t]) rfl rfl H.pend
  apply sx_ite_callb
  simp only [pes, pe, intr_variant']
  refine (H.tempoBefore _ 10#64 (by simp only [State.enter]; omega)).mono ?_
  rintro r τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok', BitVec.reduceToNat]
  rw [decide_eq_false (by omega : ¬ H.fork < 10), b0, if_neg (by decide : ¬ (0 : Word) ≠ 0)]
  apply sx_nil
  simp only [Post.scope_ok, Post.seq_normal, trim_self]
  apply sx_ite_callb
  simp only [pes, pe, lookupLocal, State.enter, gv_np_t20_inbound, List.zip, List.reverse_cons, List.reverse_nil,
    List.nil_append, List.cons_append, List.zipWith, beq_iff_eq, String.reduceEq, ite_true, ite_false, H.guardG]
  have hR1 : H.Rel (σ.mem.write64 H.pendA 0) S := H.relPend _ _ _ hR
  refine (H.hdEq ⟨σ.mem.write64 H.pendA 0, [("to20", t), ("orig20", o), ("tok", tok)], σ.carry, σ.arenaCur,
    σ.depth + 1, σ.events⟩ t (by dsimp only; omega)).mono ?_
  rintro r τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  rw [A20_write64 ht]
  by_cases hg : A20 σ.mem t.toNat = H.guard
  · have hb : S.get (17, A20 σ.mem t.toNat, 0) ≠ 0 := by rw [hres]; simp [hg]
    rw [decide_eq_true hg, b1, if_pos one_ne]
    refine ret_rev H hR1 (by omega) fun m c hR' hs => ?_
    simp only [Post.scope_ok, Post.seq_ret, Post.leave_ok, Flow.value, leave_trim]
    exact ⟨m, c, leave_eq rfl rfl, hR', by rw [if_pos hb]; exact ⟨by trivial, hs⟩⟩
  have hb : ¬ S.get (17, A20 σ.mem t.toNat, 0) ≠ 0 := by rw [hres]; simp [hg]
  rw [decide_eq_false hg, b0, if_neg (by decide : ¬ (0 : Word) ≠ 0)]
  apply sx_nil
  simp only [Post.scope_ok, Post.seq_normal, State.trim, List.length_cons, List.length_nil, Nat.reduceAdd, Nat.sub_self,
    List.drop_zero]
  apply sx_decl_call'
  simp only [pes, pe, lookupLocal, beq_iff_eq, String.reduceEq, ite_true, ite_false]
  refine (H.receive _ S tok o t hR1 (by omega)).mono ?_
  rintro r τ ⟨m, c, rfl, rfl, hR2, hv, hp⟩
  simp only [Post.bind_ok']
  rw [A20_write64 ho, A20_write64 ht] at hv
  apply sx_ite'
  sx_red
  simp only [intr_variant', binop_ne', BitVec.reduceOfNat]
  rw [if_neg k_nn0]
  have hb' : ¬ ¬ S.get (17, A20 σ.mem t.toNat, 0) = 0 := hb
  apply sx_nil
  simp only [Post.scope_ok, Post.seq_normal, State.trim, List.length_cons, List.length_nil, Nat.reduceAdd, Nat.sub_self,
    List.drop_zero]
  apply sx_ite'
  simp only [pe, lookupLocal, beq_iff_eq, String.reduceEq, ite_true, ite_false, H.view, binop_ne']
  sx_red
  rw [hv]
  simp only [Mem.read64_write64_same] at hp
  by_cases hk : H.blocked (A20 σ.mem o.toNat) (A20 σ.mem t.toNat) = 0
  · rw [hk, if_neg k_nn0]
    apply sx_nil
    simp only [Post.scope_ok, Post.seq_normal, State.trim, List.length_cons, List.length_nil, Nat.reduceAdd,
      Nat.sub_self, List.drop_zero]
    apply sx_ret'
    sx_red
    simp only [intr_variant', leave_trim]
    exact ⟨m, c, rfl, hR2, by rw [if_neg hb']; exact ⟨by trivial, by simp [hp, hk]⟩⟩
  · rw [bne_one hk, if_pos k_nn1]
    apply sx_ret_call'
    simp only [pes, pe, lookupLocal, beq_iff_eq, String.reduceEq, ite_true, ite_false]
    refine (H.block _ S o t hR2 (by dsimp only; omega)).mono ?_
    rintro r τ ⟨m', c', rfl, rfl, hR3, hp'⟩
    simp only [Post.bind_ok', Post.scope_ok, Post.seq_ret, Post.leave_ok, Flow.value, leave_trim]
    exact ⟨m', c', leave_eq rfl rfl, hR3, by rw [if_neg hb']; exact ⟨by trivial, by rw [hp', if_pos hk]⟩⟩

end Glue.V









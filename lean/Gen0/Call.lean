/-
  gen0's dispatcher tlg_tip20_core_call(op, a) refines the ledger's run of
  tip20_core's op number op (the spec's order, which gen0's O_ constants
  follow): for op < 6 it is that op's refinement theorem, for any other op it
  returns LR_FAULT and changes nothing. The dispatcher's span is 256 bytes of
  arguments, so the hosts' contract is over that span; a host for it meets
  each op's narrower contract (Host.mono).
-/
import Gen0.Approve
import Gen0.Burn
import Gen0.TransferFrom

set_option linter.unusedSimpArgs false

namespace Gen0
open Tl0

section rules
variable {E : Env} {rest : List Stmt} {σ : State} {Q : Post Flow}

/-- return f(args): the call, then the return of its value. -/
theorem sx_ret_call {f : String} {args : List Expr} {vs : List Word} {σ1 : State}
    (ha : pes E args σ = some (vs, σ1))
    (h : Wp E (.call f vs) σ1 (Post.bind (fun v s => Q (.ok (.ret v)) s) Q)) :
    Wp E (.stmts (.ret (some (.call f args)) :: rest)) σ Q := by
  rw [wp_seq, wp_stmt_unfold]
  simp only [step, WpT.bind_iff]
  rw [wp_callExpr, wp_args_pes ha]
  simp only [Post.bind]
  refine h.mono fun o s ho => ?_
  cases o <;> simp_all [Post.bind, WpT.done_iff, Post.lift, Post.seq]

theorem sx_ret_call' {f : String} {args : List Expr}
    (h : match pes E args σ with
      | some (vs, σ1) => Wp E (.call f vs) σ1 (Post.bind (fun v s => Q (.ok (.ret v)) s) Q)
      | none => False) : Wp E (.stmts (.ret (some (.call f args)) :: rest)) σ Q := by
  split at h
  · exact sx_ret_call (by assumption) h
  · exact h.elim

end rules

/-- A host for the bytes O' is one for any O inside them, with the same store relation. -/
def Host.mono {E : Env} {O O' : Nat → Prop} (hO : ∀ x, O x → O' x) (H : Host E O') : Host E O where
  Rel := H.Rel
  frame m m' S hR hm := H.frame m m' S hR fun x hx => hm x fun h => hx (hO x h)
  get σ S d st k0 k1 hR hd hdd hdep := (H.get σ S d st k0 k1 hR (fun x h1 h2 => hO x (hd x h1 h2)) hdd hdep).mono
    fun _ _ ⟨ho, m, c, hτ, hR', hW, hF⟩ => ⟨ho, m, c, hτ, hR', hW, fun x hx h => hF x (hO x hx) h⟩
  put σ S st k0 k1 v hR hdep := (H.put σ S st k0 k1 v hR hdep).mono
    fun _ _ ⟨ho, m, c, hτ, hR', hF⟩ => ⟨ho, m, c, hτ, hR', fun x hx => hF x (hO x hx)⟩

theorem OpPost_mono {E : Env} {O O' : Nat → Prop} (hO : ∀ x, O x → O' x) (H : Host E O') (σ : State)
    (S : Ledger.Store) (r : Ledger.Outcome × Ledger.Store) : OpPost (H.mono hO) σ S r = OpPost H σ S r := rfl

theorem Own_mono {wb a n n' : Nat} (h : n ≤ n') : ∀ x, Own wb a n x → Own wb a n' x := by
  intro x hx; simp only [Own] at *; omega

/-- What tlg_tip20_core_call(op, a) leaves: the spec's op number op run from S, or LR_FAULT and
nothing changed for a number past the spec's ops. -/
def CallPost {E : Env} {O : Nat → Prop} (H : Host E O) (σ : State) (S : Ledger.Store) (op : Nat)
    (args : Nat → Nat) (arrs : Nat → List Nat) : Post Word :=
  match Ledger.Specs.tip20_core.ops[op]? with
  | some o => OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_core o args arrs S)
  | none => fun r τ => r = .ok LR_FAULT ∧ τ = σ

theorem ops_transfer : Ledger.Specs.tip20_core.ops[0]? = some opTransfer := rfl
theorem ops_mint : Ledger.Specs.tip20_core.ops[1]? = some opMint := rfl
theorem ops_burn : Ledger.Specs.tip20_core.ops[2]? = some opBurn := rfl
theorem ops_approve : Ledger.Specs.tip20_core.ops[3]? = some opApprove := rfl
theorem ops_transfer_from : Ledger.Specs.tip20_core.ops[4]? = some opTransferFrom := rfl
theorem ops_set_supply_cap : Ledger.Specs.tip20_core.ops[5]? = some opSetSupplyCap := rfl
theorem ops_none (i : Nat) (h : 6 ≤ i) : Ledger.Specs.tip20_core.ops[i]? = none := by
  simp only [Ledger.Specs.tip20_core, List.getElem?_eq_none_iff, List.length_cons, List.length_nil]; omega

theorem call_refines {E : Env} (M : ModC E) {op a : Word} (H : Host E (Own M.wb a.toNat 256)) (σ : State)
    (S : Ledger.Store) (arrs : Nat → List Nat)
    (ha : InData E a.toNat 256) (hdisj : a.toNat + 256 ≤ M.wb ∨ M.wb + 1152 ≤ a.toNat)
    (hz : W σ.mem M.wb = 0) (hR : H.Rel σ.mem S) (hdep : σ.depth + 4 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_core_call" [op, a]) σ (CallPost H σ S op.toNat (argv σ.mem a.toNat) arrs) := by
  have hd : ∀ n, n ≤ 256 → InData E a.toNat n := fun n hn => by
    obtain ⟨h1, h2, h3⟩ := ha; exact ⟨h1, by omega, h3⟩
  have hj : ∀ n, n ≤ 256 → a.toNat + n ≤ M.wb ∨ M.wb + 1152 ≤ a.toNat := fun n hn => by omega
  apply sx_call M.call rfl (by omega)
  simp only [g0_tlg_tip20_core_call]
  rcases (by omega : op.toNat = 0 ∨ op.toNat = 1 ∨ op.toNat = 2 ∨ op.toNat = 3 ∨ op.toNat = 4 ∨ op.toNat = 5 ∨
    6 ≤ op.toNat) with h | h | h | h | h | h | h
  · obtain rfl : op = 0#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, ops_transfer]
    iterate 1 sx_step
    apply sx_ret_call'; sx_red
    refine (transfer_refines M.toMod (H.mono (Own_mono (by omega))) { σ with locals := [("a", a), ("op", 0#64)], depth := σ.depth + 1 } S arrs (hd 96 (by omega)) (hj 96 (by omega)) hz hR (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 1#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, ops_mint]
    iterate 3 sx_step
    apply sx_ret_call'; sx_red
    refine (mint_refines M.toMod (H.mono (Own_mono (by omega))) { σ with locals := [("a", a), ("op", 1#64)], depth := σ.depth + 1 } S arrs (hd 64 (by omega)) (hj 64 (by omega)) hz hR (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 2#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, ops_burn]
    iterate 5 sx_step
    apply sx_ret_call'; sx_red
    refine (burn_refines M.toMod (H.mono (Own_mono (by omega))) { σ with locals := [("a", a), ("op", 2#64)], depth := σ.depth + 1 } S arrs (hd 64 (by omega)) (hj 64 (by omega)) hz hR (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 3#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, ops_approve]
    iterate 7 sx_step
    apply sx_ret_call'; sx_red
    refine (approve_refines M (H.mono (Own_mono (by omega))) { σ with locals := [("a", a), ("op", 3#64)], depth := σ.depth + 1 } S arrs (hd 96 (by omega)) hR (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 4#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, ops_transfer_from]
    iterate 9 sx_step
    apply sx_ret_call'; sx_red
    refine (transfer_from_refines M.toMod (H.mono (Own_mono (by omega))) { σ with locals := [("a", a), ("op", 4#64)], depth := σ.depth + 1 } S arrs (hd 128 (by omega)) (hj 128 (by omega)) hz hR (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 5#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, ops_set_supply_cap]
    iterate 11 sx_step
    apply sx_ret_call'; sx_red
    refine (set_supply_cap_refines M (H.mono (Own_mono (by omega))) { σ with locals := [("a", a), ("op", 5#64)], depth := σ.depth + 1 } S arrs (hd 32 (by omega)) (hj 32 (by omega)) hz hR (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · have hn : ∀ k : Nat, k < 6 → (op == BitVec.ofNat 64 k) = false := fun k hk => by
      simp only [beq_eq_false_iff_ne, ne_eq, BitVec.toNat_eq, BitVec.toNat_ofNat]; omega
    have e0 : (op == 0#64) = false := hn 0 (by omega)
    have e1 : (op == 1#64) = false := hn 1 (by omega)
    have e2 : (op == 2#64) = false := hn 2 (by omega)
    have e3 : (op == 3#64) = false := hn 3 (by omega)
    have e4 : (op == 4#64) = false := hn 4 (by omega)
    have e5 : (op == 5#64) = false := hn 5 (by omega)
    simp only [CallPost, ops_none _ h]
    iterate 6 (apply sx_ite'; sx_red; simp only [e0, e1, e2, e3, e4, e5, bool_ne_zero, Bool.false_eq_true,
      ite_false, ne_eq, not_true_eq_false, not_false_eq_true]; sx_step)
    sx_step
    rfl

end Gen0

/-
  The node's validate_transfer checks for TIP-20 transfer and transferFrom
  (src-tl/node/pc_tip20.tl) meet tip20.tl's transfer and transfer_from
  requires that are not the balance or allowance ones.

  The code map (np_t20_xfer_em, the module's emit host for transfer,
  transferWithMemo, transferFrom and transferFromWithMemo):

    np_t20_xfer_em(a)                     pure: the kind word, np_t20_xw (the
                                          argument words as BE bytes), the
                                          spender (np_t20_spender: the caller
                                          np_t20_c for kind >= 2), the memo;
                                          tlg_tip20_node_acct, np_is_tip20(tok)
      np_t20_transfer(tok, from, sp, hs, to, amount, memo, hm)
        hs = 1 (transferFrom): np_t20_validate_s = vpol; np_t20_consume; vin
        hs = 0 (transfer):     np_t20_validate_k = vpol; np_kc_authorize; vin
        then np_t20_xfer_tail (np_t20_move and the events)

    np_t20_vpol(tok, from20, to0)         EXECUTED here
      np_t20_recipient(to0)               contract: Recipient::resolve (T3+:
                                          a TIP-1022 virtual recipient reads
                                          the AddressRegistry, a metered
                                          SLOAD); tip20.tl leaves virtual
                                          addresses out, so np_rv = 0
      np_t20_rto(to0)                     EXECUTED (np_rv = 0: to0 itself)
      np_t20_paused(tok)                  contract: the paused slot's SLOAD
                                          (np_sload, outside the core), np_flag
                                          = its word != 0
      np_t20_valid_to(to20)               EXECUTED: Recipient::validate
        np_nz20                           EXECUTED
          hd_iszero(a, 20)                contract (viszero: pure byte test)
        np_is_tip20                       contract (load8 / viszero: pure
                                          byte test of the 12-byte prefix)
      tlg_tip403_registry_do_token_policy_id   contract (registry, metered)
      tlg_tip403_registry_do_is_authorized_as  contract (registry, metered):
                                          sender then recipient; from T2 a
                                          forbidden sender returns before the
                                          recipient's read
      tempo_at, tempo_before              contract: the fork gates (@expand,
                                          gas_tempo's ordinal)
      np_rev(sel)                         contract (writes the revert data)
    np_t20_consume                        the allowance spend (another proof)
    np_kc_authorize                       AccountKeychain spending limit
                                          (outside tip20.tl: contract, not
                                          used here)
    np_t20_vin(tok, from20, to0)          EXECUTED
      np_t20_rto(to0)                     EXECUTED
      np_t20_inbound(tok, from20, to20)   EXECUTED: validate_inbound_or_block
        hd_eq(to20, np_a_guard, 20)       contract (pure byte compare)
        tlg_tip403_registry_do_check_receive_policy  contract (registry)
        gd_block                          contract (TIP-1028 escrow: sets
                                          gd_pend; tip20.tl leaves it out)

  Hosts' contracts (Hosts): every host returns normally, changes only memory
  and the carry, keeps the storage relation Rel (no host here writes
  storage), and keeps the bytes the checks read (Keep: the 20 bytes at the
  sender and the recipient, and the words of np_rv and gd_pend), except
  where it is the host's job to write them. Out-of-gas and other host
  failures are outside the contracts.

  The spec's cells (tip20.tl, Ledger.Store): paused (4), may_send (13),
  may_receive (14), invalid_recipient (16), reserved_recipient (17).
  Extern cells are the reference's predicates, as the theorems' hypotheses
  say: invalid_recipient[a] is a == 0 or a carries the TIP-20 prefix,
  reserved_recipient[a] is a == the ReceivePolicyGuard's address.
-/
import Glue.ValidateAst
import Glue.ValidateSrc
import Gen0.Call

set_option linter.unusedSimpArgs false

namespace Glue.V
open Tl0 Gen0

/-! Statement rules the Gen0 rules do not cover. -/

section rules
variable {E : Env} {rest : List Stmt} {σ : State} {Q : Post Flow}

/-- if f(args) { t } else { e }: a bare call as the condition. -/
theorem sx_ite_callb {g : String} {args : List Expr} {t f : List Stmt}
    (h : match pes E args σ with
      | some (vs, σ1) => Wp E (.call g vs) σ1 (Post.bind (fun va s =>
          if va ≠ 0 then
            Wp E (.stmts t) s (Post.scope s.locals.length (Post.seq (fun s => Wp E (.stmts rest) s Q) Q))
          else Wp E (.stmts f) s (Post.scope s.locals.length (Post.seq (fun s => Wp E (.stmts rest) s Q) Q))) Q)
      | none => False) :
    Wp E (.stmts (.ite (.call g args) t f :: rest)) σ Q := by
  split at h
  case h_2 => exact h.elim
  rename_i vs σ1 ha
  rw [wp_seq, wp_ite, wp_callExpr, wp_args_pes ha]
  simp only [Post.bind]
  refine h.mono fun o s ho => ?_
  cases o <;> simpa [Post.bind] using ho

/-- x = f(args) for a local x. -/
theorem sx_assign_call {x f : String} {args : List Expr}
    (h : match pes E args σ with
      | some (vs, σ1) => Wp E (.call f vs) σ1 (Post.bind (fun v s =>
          match setLocal s.locals x v with
          | some ls => Wp E (.stmts rest) { s with locals := ls } Q
          | none => False) Q)
      | none => False) :
    Wp E (.stmts (.assign x (.call f args) :: rest)) σ Q := by
  split at h
  case h_2 => exact h.elim
  rename_i vs σ1 ha
  rw [wp_seq, wp_stmt_unfold]
  simp only [step, WpT.bind_iff]
  rw [wp_callExpr, wp_args_pes ha]
  simp only [Post.bind]
  refine h.mono fun o s ho => ?_
  cases o with
  | ok v =>
    simp only [Post.bind] at ho ⊢
    split at ho
    · rename_i ls hl
      simp only [hl, WpT.done_iff, Post.lift, Post.seq]
      exact ho
    · exact ho.elim
  | stop x => simpa [Post.bind] using ho

/-- g = e for a u64 global g that is no local. -/
theorem sx_assign_glob {x : String} {e : Expr} {v : Word} {σ1 : State} {a : Nat}
    (he : pe E e σ = some (v, σ1)) (hl : setLocal σ1.locals x v = none)
    (hg : E.glob? x = some ⟨a, .scalar .u64⟩)
    (h : Wp E (.stmts rest) { σ1 with mem := σ1.mem.write64 a v } Q) :
    Wp E (.stmts (.assign x e :: rest)) σ Q := by
  rw [wp_seq, wp_stmt_unfold]
  simp only [step, WpT.bind_iff]
  rw [wp_expr_pe he]
  simp only [Post.bind, WpT.done_iff, hl, hg, Post.lift, Post.seq]
  exact h

/-- a || b as an expression. -/
theorem wp_lor {a b : Expr} {P : Post Word} :
    Wp E (.expr (.bin .lor a b)) σ P ↔ Wp E (.expr a) σ (Post.bind (fun av s =>
      if av ≠ 0 then P (.ok 1) s else Wp E (.expr b) s (Post.bind (fun bv s => P (.ok (Tl0.bool (bv != 0))) s) P)) P) := by
  rw [wp_expr_unfold]
  simp only [step, WpT.bind_iff]
  apply Wp.congr
  intro o s
  cases o with
  | ok av =>
    simp only [Post.bind]
    by_cases h : av = 0
    · simp only [h, ne_eq, not_true_eq_false, ite_false, WpT.bind_iff]
      apply Wp.congr
      intro o s
      cases o <;> simp [Post.bind, WpT.done_iff, Post.lift]
    · simp only [h, ne_eq, not_false_eq_true, ite_true, WpT.done_iff, Post.lift]
  | stop x => simp [Post.bind]

/-- a && b as an expression. -/
theorem wp_land {a b : Expr} {P : Post Word} :
    Wp E (.expr (.bin .land a b)) σ P ↔ Wp E (.expr a) σ (Post.bind (fun av s =>
      if av = 0 then P (.ok 0) s else Wp E (.expr b) s (Post.bind (fun bv s => P (.ok (Tl0.bool (bv != 0))) s) P)) P) := by
  rw [wp_expr_unfold]
  simp only [step, WpT.bind_iff]
  apply Wp.congr
  intro o s
  cases o with
  | ok av =>
    simp only [Post.bind]
    by_cases h : av = 0
    · simp only [h, ite_true, WpT.done_iff, Post.lift]
    · simp only [h, ite_false, WpT.bind_iff]
      apply Wp.congr
      intro o s
      cases o <;> simp [Post.bind, WpT.done_iff, Post.lift]
  | stop x => simp [Post.bind]

/-- if c { t } else { e } with any condition: its value, then the branch. -/
theorem sx_ite_any {c : Expr} {t f : List Stmt}
    (h : Wp E (.expr c) σ (Post.bind (fun cv s =>
      if cv ≠ 0 then Wp E (.stmts t) s (Post.scope s.locals.length (Post.seq (fun s => Wp E (.stmts rest) s Q) Q))
      else Wp E (.stmts f) s (Post.scope s.locals.length (Post.seq (fun s => Wp E (.stmts rest) s Q) Q))) Q)) :
    Wp E (.stmts (.ite c t f :: rest)) σ Q := by
  rw [wp_seq, wp_ite]; exact h

/-- f(args) as an expression. -/
theorem wp_call_expr' {f : String} {args : List Expr} {vs : List Word} {σ1 : State} {P : Post Word}
    (ha : pes E args σ = some (vs, σ1)) (h : Wp E (.call f vs) σ1 P) : Wp E (.expr (.call f args)) σ P := by
  rw [wp_callExpr, wp_args_pes ha]; exact h

/-- f(args) == k as an expression. -/
theorem wp_eq_call {g : String} {args : List Expr} {k : Word} {vs : List Word} {σ1 : State} {P : Post Word}
    (ha : pes E args σ = some (vs, σ1))
    (h : Wp E (.call g vs) σ1 (Post.bind (fun va s => P (.ok (Tl0.bool (va == k))) s) P)) :
    Wp E (.expr (.bin .eq (.call g args) (.num k))) σ P :=
  wp_cmp_call (Or.inl rfl) ha (by simpa using h)

end rules


/-! The hosts' contracts. -/

/-- The n bytes at p as a big-endian number. -/
def Abe (m : Mem) (p : Nat) : Nat → Nat
  | 0 => 0
  | n + 1 => Abe m p n * 256 + (m (p + n)).toNat

/-- The 20 bytes at p as an address. -/
def A20 (m : Mem) (p : Nat) : Nat := Abe m p 20

theorem Abe_congr {m m' : Mem} {p : Nat} : ∀ n, (∀ i, i < n → m' (p + i) = m (p + i)) → Abe m' p n = Abe m p n
  | 0, _ => rfl
  | n + 1, h => by
    simp only [Abe]
    rw [Abe_congr n (fun i hi => h i (by omega)), h n (by omega)]

theorem A20_write64 {m : Mem} {p a : Nat} {v : Word} (h : p + 20 ≤ a ∨ a + 8 ≤ p) :
    A20 (m.write64 a v) p = A20 m p :=
  Abe_congr 20 fun i hi => Mem.write64_far m a (p + i) v (by omega)

/-- The TIP-20 prefix (tip20 is_tip20_prefix): the address's top 12 bytes are 20 c0 00 .. 00. -/
def Tip20Pfx (a : Nat) : Prop := a / 2 ^ 64 = 0x20c0 * 2 ^ 80

instance (a : Nat) : Decidable (Tip20Pfx a) := inferInstanceAs (Decidable (_ = _))

/-- What the checks run against: the extract's functions in E, the globals they read and write,
and the hosts' contracts over a storage relation Rel (to a Ledger.Store) and the fork ordinal. -/
structure Hosts (E : Env) where
  Rel : Mem → Ledger.Store → Prop
  /-- gas_tempo's ordinal (Fork.T2 = 6, T3 = 7, T6 = 10). -/
  fork : Nat
  /-- RECEIVE_POLICY_GUARD_ADDRESS, the 20 bytes np_a_guard points at. -/
  guard : Nat
  /-- The revert data's selector. -/
  sel : Mem → Nat
  /-- check_receive_policy's verdict for (origin, recipient): nonzero blocks. -/
  blocked : Nat → Nat → Word
  pendA : Nat
  pend : E.glob? "gd_pend" = some ⟨pendA, .scalar .u64⟩
  guardA : Nat
  guardG : E.glob? "np_a_guard" = some ⟨guardA, .scalar .u64⟩
  viewA : Nat
  view : E.glob? "tlg_tip403_registry_rd_view_out" = some ⟨viewA, .scalar .u64⟩
  inbound : E.fn? "np_t20_inbound" = some gv_np_t20_inbound
  validTo : E.fn? "np_t20_valid_to" = some gv_np_t20_valid_to
  nz20 : E.fn? "np_nz20" = some gv_np_nz20
  /-- gd_pend is no storage. -/
  relPend : ∀ m S v, Rel m S → Rel (m.write64 pendA v) S
  tempoBefore : ∀ (σ : State) (f : Word), σ.depth + 1 ≤ maxDepth →
    Wp E (.call "tempo_before" [f]) σ (fun o τ => o = .ok (Tl0.bool (decide (fork < f.toNat))) ∧ τ = σ)
  hdEq : ∀ (σ : State) (a : Word), σ.depth + 1 ≤ maxDepth →
    Wp E (.call "hd_eq" [a, σ.mem.read64 guardA, 20#64]) σ
      (fun o τ => o = .ok (Tl0.bool (decide (A20 σ.mem a.toNat = guard))) ∧ τ = σ)
  hdIszero : ∀ (σ : State) (a : Word), σ.depth + 1 ≤ maxDepth →
    Wp E (.call "hd_iszero" [a, 20#64]) σ (fun o τ => o = .ok (Tl0.bool (decide (A20 σ.mem a.toNat = 0))) ∧ τ = σ)
  isTip20 : ∀ (σ : State) (a : Word), σ.depth + 1 ≤ maxDepth →
    Wp E (.call "np_is_tip20" [a]) σ (fun o τ => o = .ok (Tl0.bool (decide (Tip20Pfx (A20 σ.mem a.toNat)))) ∧ τ = σ)
  rev : ∀ (σ : State) (S : Ledger.Store) (k : Word), Rel σ.mem S → σ.depth + 1 ≤ maxDepth →
    Wp E (.call "np_rev" [k]) σ (fun o τ => ∃ m c, o = .ok 1 ∧ τ = { σ with mem := m, carry := c } ∧ Rel m S ∧ sel m = k.toNat)
  receive : ∀ (σ : State) (S : Ledger.Store) (tok o t : Word), Rel σ.mem S → σ.depth + 1 ≤ maxDepth →
    Wp E (.call "tlg_tip403_registry_do_check_receive_policy" [tok, o, t]) σ (fun r τ => ∃ m c, r = .ok 0 ∧
      τ = { σ with mem := m, carry := c } ∧ Rel m S ∧ m.read64 viewA = blocked (A20 σ.mem o.toNat) (A20 σ.mem t.toNat) ∧
      m.read64 pendA = σ.mem.read64 pendA)
  block : ∀ (σ : State) (S : Ledger.Store) (o t : Word), Rel σ.mem S → σ.depth + 1 ≤ maxDepth →
    Wp E (.call "gd_block" [o, t]) σ (fun r τ => ∃ m c, r = .ok 0 ∧ τ = { σ with mem := m, carry := c } ∧ Rel m S ∧
      m.read64 pendA = 1)


/-! validate_inbound_or_block: tip20.tl's !reserved_recipient[to] check (T6+). -/

/-- np_t20_inbound(tok, orig20, to20) from T6: AddressReserved exactly when the recipient is
reserved_recipient (the guard's address); otherwise Ok, gd_pend set exactly when the receive
policy blocks (the TIP-1028 escrow tip20.tl leaves out). Storage is unchanged either way. -/
theorem inbound_spec {E : Env} (H : Hosts E) (S : Ledger.Store) (σ : State) (tok o t : Word)
    (hR : H.Rel σ.mem S) (hdep : σ.depth + 2 ≤ maxDepth) (hT6 : 10 ≤ H.fork)
    (hres : ∀ a, S.get (17, a, 0) = if a = H.guard then 1 else 0)
    (ho : o.toNat + 20 ≤ H.pendA ∨ H.pendA + 8 ≤ o.toNat) (ht : t.toNat + 20 ≤ H.pendA ∨ H.pendA + 8 ≤ t.toNat) :
    Wp E (.call "np_t20_inbound" [tok, o, t]) σ (fun r τ => ∃ v m c, r = .ok v ∧
      τ = { σ with mem := m, carry := c } ∧ H.Rel m S ∧
      (S.get (17, A20 σ.mem t.toNat, 0) = 0 →
        v = 0 ∧ m.read64 H.pendA = (if H.blocked (A20 σ.mem o.toNat) (A20 σ.mem t.toNat) ≠ 0 then 1 else 0)) ∧
      (S.get (17, A20 σ.mem t.toNat, 0) ≠ 0 → v = 1 ∧ H.sel m = 0x98387502)) := by
  apply sx_call H.inbound rfl (by omega)
  simp only [gv_np_t20_inbound]
  apply sx_assign_glob (v := 0) (a := H.pendA) (by simp [pe]) (by simp [State.enter, setLocal]) H.pend
  have hR1 := H.relPend σ.mem S 0 hR
  have At := A20_write64 (m := σ.mem) (v := 0) ht
  have Ao := A20_write64 (m := σ.mem) (v := 0) ho
  apply sx_ite_callb; sx_red
  refine (H.tempoBefore _ _ (by simp [State.enter]; omega)).mono ?_
  rintro r τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok', BitVec.reduceToNat, show ¬ H.fork < 10 by omega, decide_false]
  simp only [Tl0.bool, ne_eq, not_true_eq_false, ite_false, Bool.false_eq_true]
  repeat sx_step
  apply sx_ite_callb
  simp only [pes, pe, lookupLocal, State.enter, H.guardG, String.reduceEq, ite_false, ite_true, beq_iff_eq,
    List.zip_cons_cons, List.zip_nil_left, List.reverse_cons, List.reverse_nil, List.nil_append, List.cons_append,
    Option.some.injEq, Scalar.u64, reduceCtorEq]
  sorry

end Glue.V


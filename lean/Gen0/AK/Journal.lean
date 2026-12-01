/-
  account_keychain's rollback ops (update_spending_limit and
  get_remaining_limit, marked rollback in
  examples/precompiles/account_keychain.tl) may revert after a put, as
  fee_manager_node's mint and burn do (Gen0/FMN/Journal.lean, which this file
  instantiates): the cells written before a revert are the embedder's to roll
  back, so their revert case says what the embedder's rollback leaves,
  through the same explicit obligation on the hosts (Journal): undo m is the
  memory after the embedder rolls the call's journal back, get, put and
  pforget keep "undo m holds S0", and so does any change to bytes outside
  the op's own. The node meets it as for fee_manager_node: the module's puts
  go through np_sstore or hd_sstore (sx_sto_write, journaled), its pending
  packed word is flushed through the same store, a nonzero return is a
  revert status (tlg_account_keychain_rev), and every caller of the
  precompile seam rolls the journal back on a failed call.
-/
import Gen0.AK.Base

set_option linter.unusedSimpArgs false

namespace Gen0.AK
open Tl0

/-- The embedder's journal of the call, as an obligation on the hosts. -/
structure Journal {E : Env} {O : Nat → Prop} (H : Host E O) where
  /-- The memory after the embedder rolls the call's journal back. -/
  undo : Mem → Mem
  frame : ∀ m m' S0, H.Rel (undo m) S0 → (∀ x, ¬ O x → m' x = m x) → H.Rel (undo m') S0
  get : ∀ (σ : State) (S0 : Ledger.Store) (d st k0 k1 : Word), H.Rel (undo σ.mem) S0 →
    (∀ x, d.toNat ≤ x → x < d.toNat + 32 → O x) → InData E d.toNat 32 → σ.depth + 1 ≤ maxDepth →
    Wp E (.call "tlg_account_keychain_get" [d, st, k0, k1]) σ (fun _ τ => H.Rel (undo τ.mem) S0)
  put : ∀ (σ : State) (S0 : Ledger.Store) (st k0 k1 v : Word), H.Rel (undo σ.mem) S0 → σ.depth + 1 ≤ maxDepth →
    Wp E (.call "tlg_account_keychain_put" [st, k0, k1, v]) σ (fun _ τ => H.Rel (undo τ.mem) S0)
  pforget : ∀ (σ : State) (S0 : Ledger.Store) (st k0 k1 : Word), H.Rel (undo σ.mem) S0 → σ.depth + 1 ≤ maxDepth →
    Wp E (.call "tlg_account_keychain_pforget" [st, k0, k1]) σ (fun _ τ => H.Rel (undo τ.mem) S0)

/-- The hosts H with the journal J of a call that started from S0: the store relation also says the
embedder's rollback gives back S0. -/
def Host.withJournal {E : Env} {O : Nat → Prop} (H : Host E O) (J : Journal H) (S0 : Ledger.Store) : Host E O where
  Rel m S := H.Rel m S ∧ H.Rel (J.undo m) S0
  frame m m' S h hm := ⟨H.frame m m' S h.1 hm, J.frame m m' S0 h.2 hm⟩
  bools m S h := H.bools m S h.1
  get σ S d st k0 k1 h hd hdd hdep :=
    ((wp_and E _ σ _ _).2 ⟨H.get σ S d st k0 k1 h.1 hd hdd hdep, J.get σ S0 d st k0 k1 h.2 hd hdd hdep⟩).mono
      fun _ τ ⟨⟨hr, m, c, hτ, hR, hW, hF⟩, hJ⟩ => ⟨hr, m, c, hτ, ⟨hR, by rw [hτ] at hJ; exact hJ⟩, hW, hF⟩
  put σ S st k0 k1 v h hdep hb :=
    ((wp_and E _ σ _ _).2 ⟨H.put σ S st k0 k1 v h.1 hdep hb, J.put σ S0 st k0 k1 v h.2 hdep⟩).mono
      fun _ τ ⟨⟨hr, m, c, hτ, hR, hF⟩, hJ⟩ => ⟨hr, m, c, hτ, ⟨hR, by rw [hτ] at hJ; exact hJ⟩, hF⟩
  pforget σ S st k0 k1 h hdep :=
    ((wp_and E _ σ _ _).2 ⟨H.pforget σ S st k0 k1 h.1 hdep, J.pforget σ S0 st k0 k1 h.2 hdep⟩).mono
      fun _ τ ⟨⟨hr, m, c, hτ, hR, hF⟩, hJ⟩ => ⟨hr, m, c, hτ, ⟨hR, by rw [hτ] at hJ; exact hJ⟩, hF⟩

/-- A rollback op's outcome, for every host: as Matches, but a revert says only the error's number
and that memory holds some store (the writes before the revert are the embedder's to undo). -/
def MatchesRB {E : Env} {O : Nat → Prop} (H : Host E O) (r : Ledger.Outcome × Ledger.Store) (ret : Word)
    (m : Mem) : Prop :=
  match r with
  | (.ok, S') => ret = 0 ∧ H.Rel m S'
  | (.stop (.revert n), _) => errCode n = some ret ∧ ∃ S', H.Rel m S'
  | (.stop .overflow, _) => ret = Gen0.LR_FAULT
  | (.stop .underflow, _) => ret = Gen0.LR_FAULT
  | (.stop .divzero, _) => False

def OpPostRB {E : Env} {O : Nat → Prop} (H : Host E O) (σ : State) (r : Ledger.Outcome × Ledger.Store) :
    Post Word := fun o τ => ∃ ret m c, o = .ok ret ∧ τ = { σ with mem := m, carry := c } ∧ MatchesRB H r ret m

/-- A rollback op's outcome over a journal: on a revert, the embedder's rollback restores S. -/
def MatchesJ {E : Env} {O : Nat → Prop} (H : Host E O) (J : Journal H) (S : Ledger.Store)
    (r : Ledger.Outcome × Ledger.Store) (ret : Word) (m : Mem) : Prop :=
  match r with
  | (.ok, S') => ret = 0 ∧ H.Rel m S'
  | (.stop (.revert n), _) => errCode n = some ret ∧ H.Rel (J.undo m) S
  | (.stop .overflow, _) => ret = Gen0.LR_FAULT
  | (.stop .underflow, _) => ret = Gen0.LR_FAULT
  | (.stop .divzero, _) => False

def OpPostJ {E : Env} {O : Nat → Prop} (H : Host E O) (J : Journal H) (σ : State) (S : Ledger.Store)
    (r : Ledger.Outcome × Ledger.Store) : Post Word :=
  fun o τ => ∃ ret m c, o = .ok ret ∧ τ = { σ with mem := m, carry := c } ∧ MatchesJ H J S r ret m

theorem OpPostRB.journal {E : Env} {O : Nat → Prop} {H : Host E O} {J : Journal H} {σ : State} {S : Ledger.Store}
    {r : Ledger.Outcome × Ledger.Store} {o : Out Word} {τ : State}
    (h : OpPostRB (H.withJournal J S) σ r o τ) : OpPostJ H J σ S r o τ := by
  obtain ⟨ret, m, c, ho, hτ, hM⟩ := h
  refine ⟨ret, m, c, ho, hτ, ?_⟩
  revert hM
  unfold MatchesRB MatchesJ
  rcases r with ⟨_ | x, S'⟩
  · exact fun ⟨h1, h2⟩ => ⟨h1, h2.1⟩
  · rcases x with n | _ | _ | _
    · exact fun ⟨h1, _, h2⟩ => ⟨h1, h2.2⟩
    · exact id
    · exact id
    · exact id

end Gen0.AK

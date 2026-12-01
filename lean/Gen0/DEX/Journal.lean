/-
  stablecoin_dex_node's rollback ops (book_index_for_key, create_pair,
  set_book_index, get_order and get_tick_level, marked rollback in
  examples/precompiles/stablecoin_dex_node.tl) may revert after a put: gen0
  emits the writes in order and the revert after them, and the cells
  written before a revert are the embedder's to roll back (src-tl/gen0.tl's
  header; docs/ARCHITECTURE.md, Rollback ops). So their revert case cannot
  say the hosts' memory still holds the store the op started from; it says
  what the embedder's rollback leaves instead, through an explicit
  obligation on the hosts (Journal):

  - undo m is the memory after the embedder rolls the call's journal back;
  - every put is journaled: get, put and the word helpers keep "undo m holds
    S0", and so does any change to bytes outside the op's own;
  - at the call's start the journal holds nothing of it (undo σ.mem holds S).

  The node meets it (lean/README.md, Host contract): every put of a metered
  call is np_sstore (src-tl/node/pc.tl) and an unmetered one hd_sstore
  (src-tl/node/handler.tl), both through sx_sto_write, which journals the
  old value (jr_push JrKind.Sto, src-tl/exec/state.tl); a nonzero return is
  a revert status (tlg_stablecoin_dex_node_rev, then if_pc_success = 0 in
  tempo_precompile_call), and every caller of the precompile seam takes a
  journal snapshot before the call and runs jr_revert on a failed one
  (src-tl/exec/evm.tl CALL, src-tl/exec/tx.tl, src-tl/node/handler.tl).

  Host.withJournal J S0 is the host whose store relation also says undo m
  holds S0; a refinement proved for every host (MatchesRB: on a revert,
  the error's number and some store in memory) gives, over it, that the
  embedder's rollback restores the start store (OpPostJ).
-/
import Gen0.DEX.Base

set_option linter.unusedSimpArgs false

namespace Gen0.DEX
open Tl0

/-- The embedder's journal of the call, as an obligation on the hosts. -/
structure Journal {E : Env} {O : Nat → Prop} (H : Host E O) where
  /-- The memory after the embedder rolls the call's journal back. -/
  undo : Mem → Mem
  frame : ∀ m m' S0, H.Rel (undo m) S0 → (∀ x, ¬ O x → m' x = m x) → H.Rel (undo m') S0
  rv : ∀ gi, E.glob? "tlg_stablecoin_dex_node_rv" = some gi → ∀ m m' S0, H.Rel (undo m) S0 →
    (∀ x, ¬ O x → (x < gi.addr ∨ gi.addr + 32 ≤ x) → m' x = m x) → H.Rel (undo m') S0
  get : ∀ (σ : State) (S0 : Ledger.Store) (d st k0 k1 : Word), H.Rel (undo σ.mem) S0 →
    (∀ x, d.toNat ≤ x → x < d.toNat + 32 → O x) → InData E d.toNat 32 → σ.depth + 1 ≤ maxDepth →
    Wp E (.call "tlg_stablecoin_dex_node_get" [d, st, k0, k1]) σ (fun _ τ => H.Rel (undo τ.mem) S0)
  put : ∀ (σ : State) (S0 : Ledger.Store) (st k0 k1 v : Word), H.Rel (undo σ.mem) S0 → σ.depth + 1 ≤ maxDepth →
    Wp E (.call "tlg_stablecoin_dex_node_put" [st, k0, k1, v]) σ (fun _ τ => H.Rel (undo τ.mem) S0)
  mul : ∀ (σ : State) (S0 : Ledger.Store) (d x y : Word), H.Rel (undo σ.mem) S0 →
    (∀ z, d.toNat ≤ z → z < d.toNat + 32 → O z) → InData E d.toNat 32 → InData E x.toNat 32 → InData E y.toNat 32 →
    σ.depth + 4 ≤ maxDepth → Wp E (.call "lr_mul" [d, x, y]) σ (fun _ τ => H.Rel (undo τ.mem) S0)
  div : ∀ (σ : State) (S0 : Ledger.Store) (d x y : Word), H.Rel (undo σ.mem) S0 →
    (∀ z, d.toNat ≤ z → z < d.toNat + 32 → O z) → InData E d.toNat 32 → InData E x.toNat 32 → InData E y.toNat 32 →
    W σ.mem y.toNat ≠ 0 → σ.depth + 4 ≤ maxDepth → Wp E (.call "lr_div" [d, x, y]) σ (fun _ τ => H.Rel (undo τ.mem) S0)
  divc : ∀ (σ : State) (S0 : Ledger.Store) (d x k : Word), H.Rel (undo σ.mem) S0 →
    (∀ z, d.toNat ≤ z → z < d.toNat + 32 → O z) → InData E d.toNat 32 → InData E x.toNat 32 → k ≠ 0 →
    σ.depth + 4 ≤ maxDepth → Wp E (.call "lr_divc" [d, x, k]) σ (fun _ τ => H.Rel (undo τ.mem) S0)
  mulc : ∀ (σ : State) (S0 : Ledger.Store) (d x k : Word), H.Rel (undo σ.mem) S0 →
    (∀ z, d.toNat ≤ z → z < d.toNat + 32 → O z) → InData E d.toNat 32 → InData E x.toNat 32 →
    σ.depth + 4 ≤ maxDepth → Wp E (.call "lr_mulc" [d, x, k]) σ (fun _ τ => H.Rel (undo τ.mem) S0)

/-- The hosts H with the journal J of a call that started from S0: the store relation also says the
embedder's rollback gives back S0. -/
def Host.withJournal {E : Env} {O : Nat → Prop} (H : Host E O) (J : Journal H) (S0 : Ledger.Store) : Host E O where
  Rel m S := H.Rel m S ∧ H.Rel (J.undo m) S0
  frame m m' S h hm := ⟨H.frame m m' S h.1 hm, J.frame m m' S0 h.2 hm⟩
  rv gi hg m m' S h hm := ⟨H.rv gi hg m m' S h.1 hm, J.rv gi hg m m' S0 h.2 hm⟩
  get σ S d st k0 k1 h hd hdd hdep :=
    ((wp_and E _ σ _ _).2 ⟨H.get σ S d st k0 k1 h.1 hd hdd hdep, J.get σ S0 d st k0 k1 h.2 hd hdd hdep⟩).mono
      fun _ τ ⟨⟨hr, m, c, hτ, hR, hW, hF⟩, hJ⟩ => ⟨hr, m, c, hτ, ⟨hR, by rw [hτ] at hJ; exact hJ⟩, hW, hF⟩
  put σ S st k0 k1 v h hdep :=
    ((wp_and E _ σ _ _).2 ⟨H.put σ S st k0 k1 v h.1 hdep, J.put σ S0 st k0 k1 v h.2 hdep⟩).mono
      fun _ τ ⟨⟨hr, m, c, hτ, hR, hF⟩, hJ⟩ => ⟨hr, m, c, hτ, ⟨hR, by rw [hτ] at hJ; exact hJ⟩, hF⟩
  mul σ S d x y h hd h1 h2 h3 hdep :=
    ((wp_and E _ σ _ _).2 ⟨H.mul σ S d x y h.1 hd h1 h2 h3 hdep, J.mul σ S0 d x y h.2 hd h1 h2 h3 hdep⟩).mono
      fun _ τ ⟨⟨m, c, hτ, hR, hF, hM⟩, hJ⟩ => ⟨m, c, hτ, ⟨hR, by rw [hτ] at hJ; exact hJ⟩, hF, hM⟩
  div σ S d x y h hd h1 h2 h3 hy hdep :=
    ((wp_and E _ σ _ _).2 ⟨H.div σ S d x y h.1 hd h1 h2 h3 hy hdep, J.div σ S0 d x y h.2 hd h1 h2 h3 hy hdep⟩).mono
      fun _ τ ⟨⟨ho, m, c, hτ, hR, hF, hM⟩, hJ⟩ => ⟨ho, m, c, hτ, ⟨hR, by rw [hτ] at hJ; exact hJ⟩, hF, hM⟩
  divc σ S d x k h hd h1 h2 hk hdep :=
    ((wp_and E _ σ _ _).2 ⟨H.divc σ S d x k h.1 hd h1 h2 hk hdep, J.divc σ S0 d x k h.2 hd h1 h2 hk hdep⟩).mono
      fun _ τ ⟨⟨ho, m, c, hτ, hR, hF, hM⟩, hJ⟩ => ⟨ho, m, c, hτ, ⟨hR, by rw [hτ] at hJ; exact hJ⟩, hF, hM⟩
  mulc σ S d x k h hd h1 h2 hdep :=
    ((wp_and E _ σ _ _).2 ⟨H.mulc σ S d x k h.1 hd h1 h2 hdep, J.mulc σ S0 d x k h.2 hd h1 h2 hdep⟩).mono
      fun _ τ ⟨⟨m, c, hτ, hR, hF, hM⟩, hJ⟩ => ⟨m, c, hτ, ⟨hR, by rw [hτ] at hJ; exact hJ⟩, hF, hM⟩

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

end Gen0.DEX

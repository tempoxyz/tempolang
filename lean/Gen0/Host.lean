/-
  What gen0's op functions run against: the module's own functions as
  Gen0/Ast.lean has them (Mod), and the storage hosts tlg_tip20_core_get and
  _put as contracts over an abstract representation of the ledger's store in
  memory (Host). The real hosts call into the node (outside the core subset
  the Lean semantics covers), so the refinement theorems hold for every host
  that meets the contracts: get writes the cell's value into its 32-byte
  destination and touches no other byte the op owns, put stores a 32-byte
  word into the cell and touches no byte the op owns.

  The op owns (O) its workspace, the module's 1152-byte buffer wb, and its
  argument words at a. The scratch words gen0 writes are wb + 1056 ..
  wb + 1152; wb's first word is the zero key every map1 and scalar cell
  passes. Ag says a memory agrees with the op's starting memory on every
  owned byte outside the scratch words, which every step keeps.
-/
import Gen0.AddSub
import Gen0.Ops

set_option linter.unusedSimpArgs false

namespace Gen0
open Tl0

/-- gen0's tip20_core module in E. -/
structure Mod (E : Env) where
  wbI : GInfo
  glob : E.glob? "tlg_tip20_core_wb" = some wbI
  data : InData E wbI.addr 1152
  set : E.fn? "lr_set" = some g0_lr_set
  cmp : E.fn? "lr_cmp" = some g0_lr_cmp
  add : E.fn? "lr_add" = some g0_lr_add
  sub : E.fn? "lr_sub" = some g0_lr_sub
  ws : E.fn? "tlg_tip20_core_ws" = some g0_tlg_tip20_core_ws
  transfer : E.fn? "tlg_tip20_core_transfer" = some g0_tlg_tip20_core_transfer
  mint : E.fn? "tlg_tip20_core_mint" = some g0_tlg_tip20_core_mint
  burn : E.fn? "tlg_tip20_core_burn" = some g0_tlg_tip20_core_burn
  transferFrom : E.fn? "tlg_tip20_core_transfer_from" = some g0_tlg_tip20_core_transfer_from

/-- The workspace's address. -/
def Mod.wb {E : Env} (M : Mod E) : Nat := M.wbI.addr
/-- The workspace's address as ws() returns it. -/
def Mod.w {E : Env} (M : Mod E) : Word := BitVec.ofNat 64 M.wbI.addr

theorem Mod.w_toNat {E : Env} (M : Mod E) : M.w.toNat = M.wb := by
  have := M.data
  simp only [Mod.w, Mod.wb, BitVec.toNat_ofNat, InData] at *
  exact Nat.mod_eq_of_lt (by omega)

/-- The bytes an op with n bytes of arguments at a owns. -/
def Own (wb a n : Nat) (x : Nat) : Prop := (wb ≤ x ∧ x < wb + 1152) ∨ (a ≤ x ∧ x < a + n)
/-- gen0's scratch words. -/
def Scr (wb : Nat) (x : Nat) : Prop := wb + 1056 ≤ x ∧ x < wb + 1152

/-- The storage hosts' contracts, for an op that owns the bytes O. -/
structure Host (E : Env) (O : Nat → Prop) where
  /-- The store's representation in memory. -/
  Rel : Mem → Ledger.Store → Prop
  /-- It lies outside what the op owns. -/
  frame : ∀ m m' S, Rel m S → (∀ x, ¬ O x → m' x = m x) → Rel m' S
  get : ∀ (σ : State) (S : Ledger.Store) (d st k0 k1 : Word), Rel σ.mem S → (∀ x, d.toNat ≤ x → x < d.toNat + 32 → O x) →
    InData E d.toNat 32 → σ.depth + 1 ≤ maxDepth →
    Wp E (.call "tlg_tip20_core_get" [d, st, k0, k1]) σ (fun o τ => (∃ r, o = .ok r) ∧
      ∃ m c, τ = { σ with mem := m, carry := c } ∧ Rel m S ∧
        W m d.toNat = S.get (st.toNat, W σ.mem k0.toNat, W σ.mem k1.toNat) ∧
        ∀ x, O x → (x < d.toNat ∨ d.toNat + 32 ≤ x) → m x = σ.mem x)
  put : ∀ (σ : State) (S : Ledger.Store) (st k0 k1 v : Word), Rel σ.mem S → σ.depth + 1 ≤ maxDepth →
    Wp E (.call "tlg_tip20_core_put" [st, k0, k1, v]) σ (fun o τ => (∃ r, o = .ok r) ∧
      ∃ m c, τ = { σ with mem := m, carry := c } ∧
        Rel m (S.set (st.toNat, W σ.mem k0.toNat, W σ.mem k1.toNat) (W σ.mem v.toNat)) ∧
        ∀ x, O x → m x = σ.mem x)

theorem ws_spec {E : Env} (M : Mod E) (s : State) (hdep : s.depth + 1 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_core_ws" []) s (fun o τ => o = .ok M.w ∧ τ = s) := by
  apply sx_call M.ws rfl hdep
  simp only [g0_tlg_tip20_core_ws]
  apply sx_ret'
  simp only [pe, M.glob, Post.leave_ok, Flow.value, State.leave, State.enter]
  exact ⟨rfl, trivial⟩

/-! Agreement with the starting memory on the owned bytes outside the scratch words. -/

def Ag (O : Nat → Prop) (wb : Nat) (m0 m : Mem) : Prop := ∀ x, O x → ¬ Scr wb x → m x = m0 x

theorem Ag.refl (O : Nat → Prop) (wb : Nat) (m0 : Mem) : Ag O wb m0 m0 := fun _ _ _ => rfl

/-- A step that writes one scratch word d (get, or lr_set / lr_add / lr_sub). -/
theorem Ag.word {O : Nat → Prop} {wb d : Nat} {m0 m m' : Mem} (hA : Ag O wb m0 m)
    (hF : ∀ x, O x → (x < d ∨ d + 32 ≤ x) → m' x = m x) (hd : wb + 1056 ≤ d ∧ d + 32 ≤ wb + 1152) :
    Ag O wb m0 m' := fun x hO hS => by
  rw [hF x hO (by simp only [Scr] at hS; omega)]; exact hA x hO hS

/-- A step that keeps every owned byte (put). -/
theorem Ag.keep {O : Nat → Prop} {wb : Nat} {m0 m m' : Mem} (hA : Ag O wb m0 m) (hF : ∀ x, O x → m' x = m x) :
    Ag O wb m0 m' := fun x hO hS => by rw [hF x hO]; exact hA x hO hS

/-- An owned word outside the scratch words reads as at the start. -/
theorem Ag.W {O : Nat → Prop} {wb p : Nat} {m0 m : Mem} (hA : Ag O wb m0 m)
    (hp : ∀ x, p ≤ x → x < p + 32 → O x ∧ ¬ Scr wb x) : W m p = W m0 p :=
  W_congr fun x h1 h2 => hA x (hp x h1 h2).1 (hp x h1 h2).2

/-- A word the step did not write reads as before it. -/
theorem W_frame {O : Nat → Prop} {d p : Nat} {m m' : Mem} (hF : ∀ x, O x → (x < d ∨ d + 32 ≤ x) → m' x = m x)
    (hO : ∀ x, p ≤ x → x < p + 32 → O x) (hdisj : p + 32 ≤ d ∨ d + 32 ≤ p) : W m' p = W m p :=
  W_congr fun x h1 h2 => hF x (hO x h1 h2) (by omega)

theorem W_keep {O : Nat → Prop} {p : Nat} {m m' : Mem} (hF : ∀ x, O x → m' x = m x)
    (hO : ∀ x, p ≤ x → x < p + 32 → O x) : W m' p = W m p :=
  W_congr fun x h1 h2 => hF x (hO x h1 h2)

end Gen0

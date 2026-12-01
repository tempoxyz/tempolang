/-
  What gen0's tip403_registry op functions run against, as for gen0's tip20_node module
  (Gen0/T20N/Host.lean, which this file instantiates): the module's
  functions as Gen0/T403/Ast.lean has them (Mod), and the calls out of the
  extract as contracts (Host): the storage hosts tlg_tip403_registry_get and _put,
  the packed-word cache's pforget and pfresh, the array argument's ael and
  exec/word.tl's w_from_be.
  The workspace is the 1216-byte buffer wb, filled once by ws() (its @once
  flag tlg_tip403_registry_w): the zero word, gen0's let-locals at wb + 32 .. wb + 544,
  the spec's 16 constants at wb + 544 + 32 c, and the scratch words
  wb + 1056 .. wb + 1216. Generated from that framework.
-/
import Gen0.Call
import Gen0.T20N.Host
import Gen0.T403.Ast
import Gen0.T403.SpecOps

set_option linter.unusedSimpArgs false

namespace Gen0.T403
open Tl0
open Gen0.T20N (read64_eq_zero W_eq_zero bytes_zero lr_iszero_spec lr_copy_spec)

/-- The 256-bit number of four limbs. -/
def cw (l0 l1 l2 l3 : Nat) : Nat := l0 + 2 ^ 64 * l1 + 2 ^ 128 * l2 + 2 ^ 192 * l3

/-- The spec's constants as ws() stores them (gen0's C_ numbers). -/
def cval : Nat → Nat
  | 0 => cw 0 0 0 0
  | 1 => cw 2 0 0 0
  | 2 => cw 18446744073709551615 0 0 0
  | 3 => cw 0 0 0 0
  | 4 => cw 1 0 0 0
  | 5 => cw 2 0 0 0
  | 6 => cw 0 0 0 0
  | 7 => cw 1 0 0 0
  | 8 => cw 0 0 2970353664 0
  | 9 => cw 1 0 0 0
  | 10 => cw 2 0 0 0
  | 11 => cw 3 0 0 0
  | 12 => cw 4 0 0 0
  | 13 => cw 0 0 0 0
  | 14 => cw 1 0 0 0
  | 15 => cw 2 0 0 0
  | _ => 0

/-- gen0's tip403_registry module in E. -/
structure Mod (E : Env) where
  wbI : GInfo
  glob : E.glob? "tlg_tip403_registry_wb" = some wbI
  data : InData E wbI.addr 1216
  flI : GInfo
  globF : E.glob? "tlg_tip403_registry_w" = some flI
  tyF : flI.ty = .scalar .u64
  dataF : InData E flI.addr 8
  disjF : flI.addr + 8 ≤ wbI.addr ∨ wbI.addr + 1216 ≤ flI.addr
  add : E.fn? "lr_add" = some Gen0.g0_lr_add
  bool : E.fn? "lr_bool" = some g0_lr_bool
  cmp : E.fn? "lr_cmp" = some Gen0.g0_lr_cmp
  copy : E.fn? "lr_copy" = some Gen0.T20N.g0_lr_copy
  iszero : E.fn? "lr_iszero" = some Gen0.T20N.g0_lr_iszero
  set : E.fn? "lr_set" = some Gen0.g0_lr_set
  ws : E.fn? "tlg_tip403_registry_ws" = some g0_tlg_tip403_registry_ws

def Mod.wb {E : Env} (M : Mod E) : Nat := M.wbI.addr
def Mod.fl {E : Env} (M : Mod E) : Nat := M.flI.addr
def Mod.w {E : Env} (M : Mod E) : Word := BitVec.ofNat 64 M.wbI.addr

theorem Mod.w_toNat {E : Env} (M : Mod E) : M.w.toNat = M.wb := by
  have := M.data
  simp only [Mod.w, Mod.wb, BitVec.toNat_ofNat, InData] at *
  exact Nat.mod_eq_of_lt (by omega)

/-- The bytes an op owns: the workspace, the flag and its 256 bytes of arguments at a. -/
def Own (wb fl a : Nat) (x : Nat) : Prop :=
  (wb ≤ x ∧ x < wb + 1216) ∨ (fl ≤ x ∧ x < fl + 8) ∨ (a ≤ x ∧ x < a + 256)
/-- What gen0 writes: its let-locals and its scratch words. -/
def Scr (wb : Nat) (x : Nat) : Prop := (wb + 32 ≤ x ∧ x < wb + 544) ∨ (wb + 1056 ≤ x ∧ x < wb + 1216)

/-- The constants are in the workspace. -/
def Consts (m : Mem) (wb : Nat) : Prop := ∀ c, c < 16 → W m (wb + 544 + 32 * c) = cval c

/-- Once the flag is set, the constants are there. -/
def Init {E : Env} (M : Mod E) (m : Mem) : Prop := m.read64 M.fl ≠ 0 → Consts m M.wb

/-- The arguments lie in the data segment, apart from the workspace and the flag. -/
def Args {E : Env} (M : Mod E) (a : Nat) : Prop :=
  InData E a 256 ∧ (a + 256 ≤ M.wb ∨ M.wb + 1216 ≤ a) ∧ (a + 256 ≤ M.fl ∨ M.fl + 8 ≤ a)

/-- A bool cell of the spec's own state (not an extern): policy_set, has_receive_policy,
binding_is_set and the ghost auth_out, which the module only ever writes with 0 or 1. -/
def BoolSt (st : Nat) : Prop := st = 3 ∨ st = 7 ∨ st = 15 ∨ st = 17

/-- The spec's non-extern bool states. -/
def boolStB (st : Nat) : Bool :=
  match Ledger.Specs.tip403_registry.states[st]? with
  | some d => d.isBool && !d.ext
  | none => false

instance : DecidablePred BoolSt := fun st => by unfold BoolSt; infer_instance

/-- They are the cells BoolSt names. -/
theorem boolSt_iff (st : Nat) : BoolSt st ↔ boolStB st = true := by
  have h1 : ∀ n, n < 28 → (BoolSt n ↔ boolStB n = true) := by decide
  by_cases h : st < 28
  · exact h1 st h
  · have hl : Ledger.Specs.tip403_registry.states.length ≤ st := by
      simp only [Ledger.Specs.tip403_registry, List.length_cons, List.length_nil]
      omega
    have hn : boolStB st = false := by
      simp only [boolStB, List.getElem?_eq_none hl]
    simp only [hn, Bool.false_eq_true, iff_false, BoolSt]
    omega

/-- The number of the n big-endian bytes at p. -/
def beN (m : Mem) (p n : Nat) : Nat := (List.range n).foldl (fun acc i => acc * 256 + (m (p + i)).toNat) 0

/-- The calls out of the extract, for an op that owns the bytes O. -/
structure Host (E : Env) (O : Nat → Prop) where
  /-- The store's representation in memory. -/
  Rel : Mem → Ledger.Store → Prop
  /-- It lies outside what the op owns. -/
  frame : ∀ m m' S, Rel m S → (∀ x, ¬ O x → m' x = m x) → Rel m' S
  /-- A represented store holds 0 or 1 in every bool cell. -/
  bools : ∀ m S, Rel m S → ∀ st k0 k1, BoolSt st → S.get (st, k0, k1) ≤ 1
  get : ∀ (σ : State) (S : Ledger.Store) (d st k0 k1 : Word), Rel σ.mem S → (∀ x, d.toNat ≤ x → x < d.toNat + 32 → O x) →
    InData E d.toNat 32 → σ.depth + 1 ≤ maxDepth →
    Wp E (.call "tlg_tip403_registry_get" [d, st, k0, k1]) σ (fun o τ => (∃ r, o = .ok r) ∧
      ∃ m c, τ = { σ with mem := m, carry := c } ∧ Rel m S ∧
        W m d.toNat = S.get (st.toNat, W σ.mem k0.toNat, W σ.mem k1.toNat) ∧
        ∀ x, O x → (x < d.toNat ∨ d.toNat + 32 ≤ x) → m x = σ.mem x)
  /-- put(st, k0, k1, v) of 0 or 1 when st is a bool cell. -/
  put : ∀ (σ : State) (S : Ledger.Store) (st k0 k1 v : Word), Rel σ.mem S → σ.depth + 1 ≤ maxDepth →
    (BoolSt st.toNat → W σ.mem v.toNat ≤ 1) →
    Wp E (.call "tlg_tip403_registry_put" [st, k0, k1, v]) σ (fun o τ => (∃ r, o = .ok r) ∧
      ∃ m c, τ = { σ with mem := m, carry := c } ∧
        Rel m (S.set (st.toNat, W σ.mem k0.toNat, W σ.mem k1.toNat) (W σ.mem v.toNat)) ∧
        ∀ x, O x → m x = σ.mem x)
  /-- pforget(st, k0, k1): the node's write cache drops a clean pending word (the cell's slot
  before a fresh read); the store it represents is unchanged. -/
  pforget : ∀ (σ : State) (S : Ledger.Store) (st k0 k1 : Word), Rel σ.mem S → σ.depth + 1 ≤ maxDepth →
    Wp E (.call "tlg_tip403_registry_pforget" [st, k0, k1]) σ (fun o τ => (∃ r, o = .ok r) ∧
      ∃ m c, τ = { σ with mem := m, carry := c } ∧ Rel m S ∧ ∀ x, O x → m x = σ.mem x)
  /-- pfresh(): a fresh op's read; the cache forgets its clean packed words, the store it
  represents is unchanged. -/
  pfresh : ∀ (σ : State) (S : Ledger.Store), Rel σ.mem S → σ.depth + 1 ≤ maxDepth →
    Wp E (.call "tlg_tip403_registry_pfresh" []) σ (fun o τ => (∃ r, o = .ok r) ∧
      ∃ m c, τ = { σ with mem := m, carry := c } ∧ Rel m S ∧ ∀ x, O x → m x = σ.mem x)
  /-- ael(j, k): the address of element k of the array argument whose offset is in ABI word j (a
  zero word when out of range); it writes no owned byte. Which element it is, is the op's
  hypothesis about its array arguments. -/
  ael : ∀ (σ : State) (S : Ledger.Store) (j k : Word), Rel σ.mem S → σ.depth + 1 ≤ maxDepth →
    Wp E (.call "tlg_tip403_registry_ael" [j, k]) σ (fun o τ => (∃ r, o = .ok r) ∧
      ∃ m c, τ = { σ with mem := m, carry := c } ∧ Rel m S ∧ ∀ x, O x → m x = σ.mem x)
  /-- w_from_be(d, p, off, n), n <= 32: the word at d becomes the n big-endian bytes at p + off;
  no other byte changes. -/
  from_be : ∀ (σ : State) (d p off n : Word), (∀ x, d.toNat ≤ x → x < d.toNat + 32 → O x) →
    InData E d.toNat 32 → n.toNat ≤ 32 → σ.depth + 1 ≤ maxDepth →
    Wp E (.call "w_from_be" [d, p, off, n]) σ (fun o τ => (∃ r, o = .ok r) ∧
      ∃ m c, τ = { σ with mem := m, carry := c } ∧ W m d.toNat = beN σ.mem (p.toNat + off.toNat) n.toNat ∧
        ∀ x, (x < d.toNat ∨ d.toNat + 32 ≤ x) → m x = σ.mem x)

/-- lr_bool(d): the word at d becomes 1 when it was nonzero; nothing else changes. -/
theorem lr_bool_spec {E : Env} (hE : E.fn? "lr_bool" = some g0_lr_bool)
    (hZ : E.fn? "lr_iszero" = some Gen0.T20N.g0_lr_iszero) (hS : E.fn? "lr_set" = some Gen0.g0_lr_set)
    (s : State) (d : Word) (hd : InData E d.toNat 32) (hdep : s.depth + 3 ≤ maxDepth) :
    Wp E (.call "lr_bool" [d]) s (WordOut s d.toNat (if W s.mem d.toNat = 0 then 0 else 1) 0) := by
  apply sx_call hE rfl (by omega)
  simp only [g0_lr_bool]
  apply sx_ite_call' (Or.inl rfl)
  simp only [pes, pe, lookupLocal, beq_iff_eq, ite_true, State.enter, List.zip_cons_cons,
    List.zip_nil_left, List.reverse_cons, List.reverse_nil, List.nil_append, List.cons_append]
  refine (lr_iszero_spec hZ _ _ hd (by simp only [State.enter]; omega)).mono ?_
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  by_cases h0 : W s.mem d.toNat = 0
  · simp only [h0, decide_true, Tl0.bool, ite_true, show ¬ ((1 : Word) = 0) by decide, ite_false]
    apply sx_nil
    sx_red
    apply sx_ret'
    sx_red
    exact ⟨rfl, s.mem, s.carry, rfl, h0, fun _ _ => rfl⟩
  · simp only [h0, decide_false, Tl0.bool, ite_true, ite_false]
    apply sx_expr_call'
    simp only [pes, pe, lookupLocal, beq_iff_eq, ite_true]
    sx_red
    refine (lr_set_word hS _ _ _ _ _ _ hd (by simp only [State.enter]; omega)).mono ?_
    rintro o τ ⟨rfl, m, c, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    apply sx_nil
    sx_red
    apply sx_ret'
    sx_red
    exact ⟨rfl, m, c, rfl, by rw [hW]; rfl, hF⟩

end Gen0.T403

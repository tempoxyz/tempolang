/-
  What gen0's fee_manager_node op functions run against, as for gen0's tip20_node module
  (Gen0/T20N/Host.lean, which this file instantiates): the module's
  functions as Gen0/FMN/Ast.lean has them (Mod), and the calls out of the
  extract as contracts (Host): the storage hosts tlg_fee_manager_node_get and _put, and node/pc_lg.tl's lr_mul, lr_div, lr_divc, lr_mulc, which call exec/word.tl (assumptions, what the word library computes).
  The workspace is the 1184-byte buffer wb, filled once by ws() (its @once
  flag tlg_fee_manager_node_w): the zero word, gen0's let-locals at wb + 32 .. wb + 544,
  the spec's 5 constants at wb + 544 + 32 c, and the scratch words
  wb + 1056 .. wb + 1184. Generated from that framework.
-/
import Gen0.Call
import Gen0.T20N.Host
import Gen0.FMN.Ast
import Gen0.FMN.SpecOps

set_option linter.unusedSimpArgs false

namespace Gen0.FMN
open Tl0
open Gen0.T20N (read64_eq_zero W_eq_zero bytes_zero lr_iszero_spec lr_copy_spec)

/-- The 256-bit number of four limbs. -/
def cw (l0 l1 l2 l3 : Nat) : Nat := l0 + 2 ^ 64 * l1 + 2 ^ 128 * l2 + 2 ^ 192 * l3

/-- The spec's constants as ws() stores them (gen0's C_ numbers). -/
def cval : Nat → Nat
  | 0 => cw 9970 0 0 0
  | 1 => cw 9985 0 0 0
  | 2 => cw 10000 0 0 0
  | 3 => cw 1000 0 0 0
  | 4 => cw 0 0 549453824 0
  | _ => 0

/-- gen0's fee_manager_node module in E. -/
structure Mod (E : Env) where
  wbI : GInfo
  glob : E.glob? "tlg_fee_manager_node_wb" = some wbI
  data : InData E wbI.addr 1184
  flI : GInfo
  globF : E.glob? "tlg_fee_manager_node_w" = some flI
  tyF : flI.ty = .scalar .u64
  dataF : InData E flI.addr 8
  disjF : flI.addr + 8 ≤ wbI.addr ∨ wbI.addr + 1184 ≤ flI.addr
  add : E.fn? "lr_add" = some Gen0.g0_lr_add
  cmp : E.fn? "lr_cmp" = some Gen0.g0_lr_cmp
  copy : E.fn? "lr_copy" = some Gen0.T20N.g0_lr_copy
  iszero : E.fn? "lr_iszero" = some Gen0.T20N.g0_lr_iszero
  set : E.fn? "lr_set" = some Gen0.g0_lr_set
  sub : E.fn? "lr_sub" = some Gen0.g0_lr_sub
  ws : E.fn? "tlg_fee_manager_node_ws" = some g0_tlg_fee_manager_node_ws

def Mod.wb {E : Env} (M : Mod E) : Nat := M.wbI.addr
def Mod.fl {E : Env} (M : Mod E) : Nat := M.flI.addr
def Mod.w {E : Env} (M : Mod E) : Word := BitVec.ofNat 64 M.wbI.addr

theorem Mod.w_toNat {E : Env} (M : Mod E) : M.w.toNat = M.wb := by
  have := M.data
  simp only [Mod.w, Mod.wb, BitVec.toNat_ofNat, InData] at *
  exact Nat.mod_eq_of_lt (by omega)

/-- The bytes an op owns: the workspace, the flag and its 256 bytes of arguments at a. -/
def Own (wb fl a : Nat) (x : Nat) : Prop :=
  (wb ≤ x ∧ x < wb + 1184) ∨ (fl ≤ x ∧ x < fl + 8) ∨ (a ≤ x ∧ x < a + 256)
/-- What gen0 writes: its let-locals and its scratch words. -/
def Scr (wb : Nat) (x : Nat) : Prop := (wb + 32 ≤ x ∧ x < wb + 544) ∨ (wb + 1056 ≤ x ∧ x < wb + 1184)

/-- The constants are in the workspace. -/
def Consts (m : Mem) (wb : Nat) : Prop := ∀ c, c < 5 → W m (wb + 544 + 32 * c) = cval c

/-- Once the flag is set, the constants are there. -/
def Init {E : Env} (M : Mod E) (m : Mem) : Prop := m.read64 M.fl ≠ 0 → Consts m M.wb

/-- The arguments lie in the data segment, apart from the workspace and the flag. -/
def Args {E : Env} (M : Mod E) (a : Nat) : Prop :=
  InData E a 256 ∧ (a + 256 ≤ M.wb ∨ M.wb + 1184 ≤ a) ∧ (a + 256 ≤ M.fl ∨ M.fl + 8 ≤ a)

/-- The calls out of the extract, for an op that owns the bytes O. -/
structure Host (E : Env) (O : Nat → Prop) where
  /-- The store's representation in memory. -/
  Rel : Mem → Ledger.Store → Prop
  /-- It lies outside what the op owns. -/
  frame : ∀ m m' S, Rel m S → (∀ x, ¬ O x → m' x = m x) → Rel m' S
  get : ∀ (σ : State) (S : Ledger.Store) (d st k0 k1 : Word), Rel σ.mem S → (∀ x, d.toNat ≤ x → x < d.toNat + 32 → O x) →
    InData E d.toNat 32 → σ.depth + 1 ≤ maxDepth →
    Wp E (.call "tlg_fee_manager_node_get" [d, st, k0, k1]) σ (fun o τ => (∃ r, o = .ok r) ∧
      ∃ m c, τ = { σ with mem := m, carry := c } ∧ Rel m S ∧
        W m d.toNat = S.get (st.toNat, W σ.mem k0.toNat, W σ.mem k1.toNat) ∧
        ∀ x, O x → (x < d.toNat ∨ d.toNat + 32 ≤ x) → m x = σ.mem x)
  put : ∀ (σ : State) (S : Ledger.Store) (st k0 k1 v : Word), Rel σ.mem S → σ.depth + 1 ≤ maxDepth →
    Wp E (.call "tlg_fee_manager_node_put" [st, k0, k1, v]) σ (fun o τ => (∃ r, o = .ok r) ∧
      ∃ m c, τ = { σ with mem := m, carry := c } ∧
        Rel m (S.set (st.toNat, W σ.mem k0.toNat, W σ.mem k1.toNat) (W σ.mem v.toNat)) ∧
        ∀ x, O x → m x = σ.mem x)
  /-- lr_mul(d, x, y): 0 and d = x * y when the product fits, else 1. -/
  mul : ∀ (σ : State) (S : Ledger.Store) (d x y : Word), Rel σ.mem S → (∀ z, d.toNat ≤ z → z < d.toNat + 32 → O z) →
    InData E d.toNat 32 → InData E x.toNat 32 → InData E y.toNat 32 → σ.depth + 4 ≤ maxDepth →
    Wp E (.call "lr_mul" [d, x, y]) σ (fun o τ => ∃ m c, τ = { σ with mem := m, carry := c } ∧ Rel m S ∧
      (∀ z, O z → (z < d.toNat ∨ d.toNat + 32 ≤ z) → m z = σ.mem z) ∧
      ((W σ.mem x.toNat * W σ.mem y.toNat < 2 ^ 256 ∧ o = .ok 0 ∧ W m d.toNat = W σ.mem x.toNat * W σ.mem y.toNat) ∨
        (2 ^ 256 ≤ W σ.mem x.toNat * W σ.mem y.toNat ∧ o = .ok 1)))
  /-- lr_div(d, x, y), y != 0: 0 and d = x / y. -/
  div : ∀ (σ : State) (S : Ledger.Store) (d x y : Word), Rel σ.mem S → (∀ z, d.toNat ≤ z → z < d.toNat + 32 → O z) →
    InData E d.toNat 32 → InData E x.toNat 32 → InData E y.toNat 32 → W σ.mem y.toNat ≠ 0 → σ.depth + 4 ≤ maxDepth →
    Wp E (.call "lr_div" [d, x, y]) σ (fun o τ => o = .ok 0 ∧ ∃ m c, τ = { σ with mem := m, carry := c } ∧ Rel m S ∧
      (∀ z, O z → (z < d.toNat ∨ d.toNat + 32 ≤ z) → m z = σ.mem z) ∧ W m d.toNat = W σ.mem x.toNat / W σ.mem y.toNat)
  /-- lr_divc(d, x, k), 0 < k: 0 and d = x / k. -/
  divc : ∀ (σ : State) (S : Ledger.Store) (d x k : Word), Rel σ.mem S → (∀ z, d.toNat ≤ z → z < d.toNat + 32 → O z) →
    InData E d.toNat 32 → InData E x.toNat 32 → k ≠ 0 → σ.depth + 4 ≤ maxDepth →
    Wp E (.call "lr_divc" [d, x, k]) σ (fun o τ => o = .ok 0 ∧ ∃ m c, τ = { σ with mem := m, carry := c } ∧ Rel m S ∧
      (∀ z, O z → (z < d.toNat ∨ d.toNat + 32 ≤ z) → m z = σ.mem z) ∧ W m d.toNat = W σ.mem x.toNat / k.toNat)
  /-- lr_mulc(d, x, k), k < 2^64: 0 and d = x * k when the product fits, else 1. -/
  mulc : ∀ (σ : State) (S : Ledger.Store) (d x k : Word), Rel σ.mem S → (∀ z, d.toNat ≤ z → z < d.toNat + 32 → O z) →
    InData E d.toNat 32 → InData E x.toNat 32 → σ.depth + 4 ≤ maxDepth →
    Wp E (.call "lr_mulc" [d, x, k]) σ (fun o τ => ∃ m c, τ = { σ with mem := m, carry := c } ∧ Rel m S ∧
      (∀ z, O z → (z < d.toNat ∨ d.toNat + 32 ≤ z) → m z = σ.mem z) ∧
      ((W σ.mem x.toNat * k.toNat < 2 ^ 256 ∧ o = .ok 0 ∧ W m d.toNat = W σ.mem x.toNat * k.toNat) ∨
        (2 ^ 256 ≤ W σ.mem x.toNat * k.toNat ∧ o = .ok 1)))

end Gen0.FMN

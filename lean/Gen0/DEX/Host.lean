/-
  What gen0's stablecoin_dex_node op functions run against, as for gen0's tip20_node module
  (Gen0/T20N/Host.lean, which this file instantiates): the module's
  functions as Gen0/DEX/Ast.lean has them (Mod), and the calls out of the
  extract as contracts (Host): the storage hosts tlg_stablecoin_dex_node_get and _put, and node/pc_lg.tl's lr_mul, lr_div, lr_divc, lr_mulc, which call exec/word.tl (assumptions, what the word library computes).
  The workspace is the 1216-byte buffer wb, filled once by ws() (its @once
  flag tlg_stablecoin_dex_node_w): the zero word, gen0's let-locals at wb + 32 .. wb + 544,
  the spec's 10 constants at wb + 544 + 32 c, and the scratch words
  wb + 1056 .. wb + 1216. Generated from that framework. price_to_tick also
  writes the 32-byte global tlg_stablecoin_dex_node_rv (the revert value)
  before it reverts; the store does not live there (Host.rv).
-/
import Gen0.Call
import Gen0.T20N.Host
import Gen0.DEX.Ast
import Gen0.DEX.SpecOps

set_option linter.unusedSimpArgs false

namespace Gen0.DEX
open Tl0
open Gen0.T20N (read64_eq_zero W_eq_zero bytes_zero lr_iszero_spec lr_copy_spec)

/-- The 256-bit number of four limbs. -/
def cw (l0 l1 l2 l3 : Nat) : Nat := l0 + 2 ^ 64 * l1 + 2 ^ 128 * l2 + 2 ^ 192 * l3

/-- The spec's constants as ws() stores them (gen0's C_ numbers). -/
def cval : Nat → Nat
  | 0 => cw 18446744073709549616 18446744073709551615 18446744073709551615 18446744073709551615
  | 1 => cw 2000 0 0 0
  | 2 => cw 0 0 0 0
  | 3 => cw 10 0 0 0
  | 4 => cw 100000 0 0 0
  | 5 => cw 100000000 0 0 0
  | 6 => cw 98000 0 0 0
  | 7 => cw 102000 0 0 0
  | 8 => cw 18446744073709451616 18446744073709551615 18446744073709551615 18446744073709551615
  | 9 => cw 18446744073709486080 18446744073709551615 18446744073709551615 18446744073709551615
  | _ => 0

/-- gen0's stablecoin_dex_node module in E. -/
structure Mod (E : Env) where
  wbI : GInfo
  glob : E.glob? "tlg_stablecoin_dex_node_wb" = some wbI
  data : InData E wbI.addr 1216
  flI : GInfo
  globF : E.glob? "tlg_stablecoin_dex_node_w" = some flI
  tyF : flI.ty = .scalar .u64
  dataF : InData E flI.addr 8
  disjF : flI.addr + 8 ≤ wbI.addr ∨ wbI.addr + 1216 ≤ flI.addr
  add : E.fn? "lr_add" = some Gen0.g0_lr_add
  cmp : E.fn? "lr_cmp" = some Gen0.g0_lr_cmp
  copy : E.fn? "lr_copy" = some Gen0.T20N.g0_lr_copy
  hi128 : E.fn? "lr_hi128" = some g0_lr_hi128
  iszero : E.fn? "lr_iszero" = some Gen0.T20N.g0_lr_iszero
  set : E.fn? "lr_set" = some Gen0.g0_lr_set
  sub : E.fn? "lr_sub" = some Gen0.g0_lr_sub
  ws : E.fn? "tlg_stablecoin_dex_node_ws" = some g0_tlg_stablecoin_dex_node_ws
  rvI : GInfo
  globR : E.glob? "tlg_stablecoin_dex_node_rv" = some rvI
  dataR : InData E rvI.addr 32
  disjR : rvI.addr + 32 ≤ wbI.addr ∨ wbI.addr + 1216 ≤ rvI.addr
  disjRF : rvI.addr + 32 ≤ flI.addr ∨ flI.addr + 8 ≤ rvI.addr

def Mod.wb {E : Env} (M : Mod E) : Nat := M.wbI.addr
def Mod.fl {E : Env} (M : Mod E) : Nat := M.flI.addr
def Mod.rv {E : Env} (M : Mod E) : Nat := M.rvI.addr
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
def Consts (m : Mem) (wb : Nat) : Prop := ∀ c, c < 10 → W m (wb + 544 + 32 * c) = cval c

/-- Once the flag is set, the constants are there. -/
def Init {E : Env} (M : Mod E) (m : Mem) : Prop := m.read64 M.fl ≠ 0 → Consts m M.wb

/-- The arguments lie in the data segment, apart from the workspace and the flag. -/
def Args {E : Env} (M : Mod E) (a : Nat) : Prop :=
  InData E a 256 ∧ (a + 256 ≤ M.wb ∨ M.wb + 1216 ≤ a) ∧ (a + 256 ≤ M.fl ∨ M.fl + 8 ≤ a)

/-- The calls out of the extract, for an op that owns the bytes O. -/
structure Host (E : Env) (O : Nat → Prop) where
  /-- The store's representation in memory. -/
  Rel : Mem → Ledger.Store → Prop
  /-- It lies outside what the op owns. -/
  frame : ∀ m m' S, Rel m S → (∀ x, ¬ O x → m' x = m x) → Rel m' S
  /-- And outside the revert value rv. -/
  rv : ∀ gi, E.glob? "tlg_stablecoin_dex_node_rv" = some gi → ∀ m m' S, Rel m S →
    (∀ x, ¬ O x → (x < gi.addr ∨ gi.addr + 32 ≤ x) → m' x = m x) → Rel m' S
  get : ∀ (σ : State) (S : Ledger.Store) (d st k0 k1 : Word), Rel σ.mem S → (∀ x, d.toNat ≤ x → x < d.toNat + 32 → O x) →
    InData E d.toNat 32 → σ.depth + 1 ≤ maxDepth →
    Wp E (.call "tlg_stablecoin_dex_node_get" [d, st, k0, k1]) σ (fun o τ => (∃ r, o = .ok r) ∧
      ∃ m c, τ = { σ with mem := m, carry := c } ∧ Rel m S ∧
        W m d.toNat = S.get (st.toNat, W σ.mem k0.toNat, W σ.mem k1.toNat) ∧
        ∀ x, O x → (x < d.toNat ∨ d.toNat + 32 ≤ x) → m x = σ.mem x)
  put : ∀ (σ : State) (S : Ledger.Store) (st k0 k1 v : Word), Rel σ.mem S → σ.depth + 1 ≤ maxDepth →
    Wp E (.call "tlg_stablecoin_dex_node_put" [st, k0, k1, v]) σ (fun o τ => (∃ r, o = .ok r) ∧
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

theorem binop_bor' {a b : Word} {s : State} : binop .bor a b s = .ok (a ||| b) s := rfl

theorem hi128_bool (m : Mem) (p : Nat) :
    (m.read64 (p + 16) ||| m.read64 (p + 24) != 0#64) = decide (2 ^ 128 ≤ W m p) := by
  have := (m.read64 p).isLt; have := (m.read64 (p + 8)).isLt
  have := (m.read64 (p + 16)).isLt; have := (m.read64 (p + 24)).isLt
  rw [Bool.eq_iff_iff, bne_iff_ne, decide_eq_true_iff, ne_eq, BitVec.toNat_eq, BitVec.toNat_or, BitVec.toNat_ofNat,
    Nat.zero_mod, Nat.or_eq_zero_iff]
  simp only [W, Nat.reducePow] at *
  omega

/-- lr_hi128(a): 1 iff the word at a is at least 2^128. -/
theorem lr_hi128_spec {E : Env} (hE : E.fn? "lr_hi128" = some g0_lr_hi128) (s : State) (a : Word)
    (ha : InData E a.toNat 32) (hdep : s.depth + 1 ≤ maxDepth) :
    Wp E (.call "lr_hi128" [a]) s (fun o τ => o = .ok (Tl0.bool (decide (2 ^ 128 ≤ W s.mem a.toNat))) ∧ τ = s) := by
  obtain ⟨h1, h2, h3⟩ := ha
  apply sx_call hE rfl hdep
  simp only [g0_lr_hi128]
  apply sx_ret'
  sx_red
  simp only [binop_bor', hi128_bool]
  simp

end Gen0.DEX

/-
  What gen0's tip20_node op functions run against: the module's functions as
  Gen0/T20N/Ast.lean has them (Mod), and the calls out of the extract as
  contracts (Host): the storage hosts tlg_tip20_node_get and _put, as for
  tip20_core, and node/pc_lg.tl's 256-bit multiply and divides lr_mul,
  lr_div and lr_divc, which call exec/word.tl's w_mulp_s and w_div (proved
  elsewhere or not at all: here they are assumptions, stated as what the
  word library computes).

  The module's workspace is the 1312-byte buffer wb, filled once by ws()
  (its @once flag, the u64 global tlg_tip20_node_w): the zero word at
  wb .. wb + 32, gen0's let-locals at wb + 32 .. wb + 544, the spec's twelve
  constants at wb + 544 + 32 c, and the scratch words wb + 1056 .. wb + 1312.
  Init says the constants are there once the flag is set (true of the zero
  state, kept by ws and by every op).
-/
import Gen0.Call
import Gen0.T20N.Ast
import Gen0.T20N.SpecOps

set_option linter.unusedSimpArgs false

namespace Gen0.T20N
open Tl0

/-- The 256-bit number of four limbs. -/
def cw (l0 l1 l2 l3 : Nat) : Nat := l0 + 2 ^ 64 * l1 + 2 ^ 128 * l2 + 2 ^ 192 * l3

/-- The spec's constants as ws() stores them (gen0's C_ numbers: DECIMALS, the five role hashes,
DEFAULT_ADMIN_ROLE, U128_MAX, ADDR_MOD, HI_MOD, U256_MAX, ACC_PRECISION). -/
def cval : Nat → Nat
  | 0 => cw 6 0 0 0
  | 1 => cw 3328444978536309869 10620572548717070639 1215021117587684855 1413049016455721321
  | 2 => cw 14933282635796681902 8923063111234609945 15969231133622087461 2763840232775782895
  | 3 => cw 12232323844604076322 1444987589810266671 11065195199624687899 1247062750668773401
  | 4 => cw 15895650379246083246 12453631875733864332 3791656369918906728 8361211712830733259
  | 5 => cw 3169880457034140199 17434514591442237391 16911304037935886440 4176787765337967352
  | 6 => cw 0 0 0 0
  | 7 => cw 18446744073709551615 18446744073709551615 0 0
  | 8 => cw 0 0 4294967296 0
  | 9 => cw 0 0 0 4294967296
  | 10 => cw 18446744073709551615 18446744073709551615 18446744073709551615 18446744073709551615
  | 11 => cw 1000000000000000000 0 0 0
  | _ => 0

/-- gen0's tip20_node module in E. -/
structure Mod (E : Env) where
  wbI : GInfo
  glob : E.glob? "tlg_tip20_node_wb" = some wbI
  data : InData E wbI.addr 1312
  flI : GInfo
  globF : E.glob? "tlg_tip20_node_w" = some flI
  tyF : flI.ty = .scalar .u64
  dataF : InData E flI.addr 8
  disjF : flI.addr + 8 ≤ wbI.addr ∨ wbI.addr + 1312 ≤ flI.addr
  set : E.fn? "lr_set" = some Gen0.g0_lr_set
  copy : E.fn? "lr_copy" = some g0_lr_copy
  cmp : E.fn? "lr_cmp" = some Gen0.g0_lr_cmp
  iszero : E.fn? "lr_iszero" = some g0_lr_iszero
  add : E.fn? "lr_add" = some Gen0.g0_lr_add
  sub : E.fn? "lr_sub" = some Gen0.g0_lr_sub
  ws : E.fn? "tlg_tip20_node_ws" = some g0_tlg_tip20_node_ws

def Mod.wb {E : Env} (M : Mod E) : Nat := M.wbI.addr
def Mod.fl {E : Env} (M : Mod E) : Nat := M.flI.addr
def Mod.w {E : Env} (M : Mod E) : Word := BitVec.ofNat 64 M.wbI.addr

theorem Mod.w_toNat {E : Env} (M : Mod E) : M.w.toNat = M.wb := by
  have := M.data
  simp only [Mod.w, Mod.wb, BitVec.toNat_ofNat, InData] at *
  exact Nat.mod_eq_of_lt (by omega)

/-- The bytes an op owns: the workspace, the flag and its 256 bytes of arguments at a. -/
def Own (wb fl a : Nat) (x : Nat) : Prop :=
  (wb ≤ x ∧ x < wb + 1312) ∨ (fl ≤ x ∧ x < fl + 8) ∨ (a ≤ x ∧ x < a + 256)
/-- What gen0 writes: its let-locals and its scratch words. -/
def Scr (wb : Nat) (x : Nat) : Prop := (wb + 32 ≤ x ∧ x < wb + 544) ∨ (wb + 1056 ≤ x ∧ x < wb + 1312)

/-- The constants are in the workspace. -/
def Consts (m : Mem) (wb : Nat) : Prop := ∀ c, c < 12 → W m (wb + 544 + 32 * c) = cval c

/-- Once the flag is set, the constants are there. -/
def Init {E : Env} (M : Mod E) (m : Mem) : Prop := m.read64 M.fl ≠ 0 → Consts m M.wb

/-- The arguments lie in the data segment, apart from the workspace and the flag. -/
def Args {E : Env} (M : Mod E) (a : Nat) : Prop :=
  InData E a 256 ∧ (a + 256 ≤ M.wb ∨ M.wb + 1312 ≤ a) ∧ (a + 256 ≤ M.fl ∨ M.fl + 8 ≤ a)

/-- The calls out of the extract, for an op that owns the bytes O. -/
structure Host (E : Env) (O : Nat → Prop) where
  /-- The store's representation in memory. -/
  Rel : Mem → Ledger.Store → Prop
  /-- It lies outside what the op owns. -/
  frame : ∀ m m' S, Rel m S → (∀ x, ¬ O x → m' x = m x) → Rel m' S
  get : ∀ (σ : State) (S : Ledger.Store) (d st k0 k1 : Word), Rel σ.mem S → (∀ x, d.toNat ≤ x → x < d.toNat + 32 → O x) →
    InData E d.toNat 32 → σ.depth + 1 ≤ maxDepth →
    Wp E (.call "tlg_tip20_node_get" [d, st, k0, k1]) σ (fun o τ => (∃ r, o = .ok r) ∧
      ∃ m c, τ = { σ with mem := m, carry := c } ∧ Rel m S ∧
        W m d.toNat = S.get (st.toNat, W σ.mem k0.toNat, W σ.mem k1.toNat) ∧
        ∀ x, O x → (x < d.toNat ∨ d.toNat + 32 ≤ x) → m x = σ.mem x)
  put : ∀ (σ : State) (S : Ledger.Store) (st k0 k1 v : Word), Rel σ.mem S → σ.depth + 1 ≤ maxDepth →
    Wp E (.call "tlg_tip20_node_put" [st, k0, k1, v]) σ (fun o τ => (∃ r, o = .ok r) ∧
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

/-! The word library's other two functions the ops call, from their sources. -/

theorem read64_eq_zero (m : Mem) (a : Nat) : m.read64 a = 0#64 ↔ ∀ i, i < 8 → m (a + i) = 0#8 := by
  rw [BitVec.toNat_eq]
  simp only [Mem.read64, BitVec.toNat_append, Nat.or_eq_zero_iff, Nat.shiftLeft_eq_zero_iff, BitVec.toNat_ofNat,
    Nat.zero_mod]
  constructor
  · rintro ⟨⟨⟨⟨⟨⟨⟨h7, h6⟩, h5⟩, h4⟩, h3⟩, h2⟩, h1⟩, h0⟩ i hi
    rw [BitVec.toNat_eq]
    obtain _ | _ | _ | _ | _ | _ | _ | _ | i := i <;> simp_all <;> omega
  · intro h
    refine ⟨⟨⟨⟨⟨⟨⟨?_, ?_⟩, ?_⟩, ?_⟩, ?_⟩, ?_⟩, ?_⟩, ?_⟩
    · simpa using congrArg BitVec.toNat (h 7 (by omega))
    · simpa using congrArg BitVec.toNat (h 6 (by omega))
    · simpa using congrArg BitVec.toNat (h 5 (by omega))
    · simpa using congrArg BitVec.toNat (h 4 (by omega))
    · simpa using congrArg BitVec.toNat (h 3 (by omega))
    · simpa using congrArg BitVec.toNat (h 2 (by omega))
    · simpa using congrArg BitVec.toNat (h 1 (by omega))
    · simpa using congrArg BitVec.toNat (h 0 (by omega))

theorem W_eq_zero (m : Mem) (p : Nat) : W m p = 0 ↔ ∀ i, i < 32 → m (p + i) = 0#8 := by
  have e : ∀ q, (m.read64 q).toNat = 0 ↔ ∀ i, i < 8 → m (q + i) = 0#8 := fun q => by
    rw [← read64_eq_zero, BitVec.toNat_eq]; rfl
  simp only [W]
  constructor
  · intro h i hi
    have h0 : (m.read64 p).toNat = 0 := by omega
    have h1 : (m.read64 (p + 8)).toNat = 0 := by omega
    have h2 : (m.read64 (p + 16)).toNat = 0 := by omega
    have h3 : (m.read64 (p + 24)).toNat = 0 := by omega
    rcases (by omega : i < 8 ∨ (8 ≤ i ∧ i < 16) ∨ (16 ≤ i ∧ i < 24) ∨ (24 ≤ i ∧ i < 32)) with c | c | c | c
    · exact (e p).1 h0 i c
    · have := (e (p + 8)).1 h1 (i - 8) (by omega); rwa [show p + 8 + (i - 8) = p + i by omega] at this
    · have := (e (p + 16)).1 h2 (i - 16) (by omega); rwa [show p + 16 + (i - 16) = p + i by omega] at this
    · have := (e (p + 24)).1 h3 (i - 24) (by omega); rwa [show p + 24 + (i - 24) = p + i by omega] at this
  · intro h
    have h0 := (e p).2 fun i hi => h i (by omega)
    have h1 := (e (p + 8)).2 fun i hi => by rw [show p + 8 + i = p + (8 + i) by omega]; exact h _ (by omega)
    have h2 := (e (p + 16)).2 fun i hi => by rw [show p + 16 + i = p + (16 + i) by omega]; exact h _ (by omega)
    have h3 := (e (p + 24)).2 fun i hi => by rw [show p + 24 + i = p + (24 + i) by omega]; exact h _ (by omega)
    omega

theorem bytes_zero (m : Mem) (p : Nat) : (m.bytes p 32).all (fun x => x == (0 : BitVec 8)) = decide (W m p = 0) := by
  rw [Bool.eq_iff_iff, List.all_eq_true, decide_eq_true_iff, W_eq_zero]
  simp only [Mem.bytes, List.mem_map, List.mem_range, beq_iff_eq]
  constructor
  · intro h i hi; exact h _ ⟨i, hi, rfl⟩
  · rintro h _ ⟨i, hi, rfl⟩; exact h i hi

theorem lr_iszero_spec {E : Env} (hE : E.fn? "lr_iszero" = some g0_lr_iszero) (s : State) (a : Word)
    (ha : InData E a.toNat 32) (hdep : s.depth + 1 ≤ maxDepth) :
    Wp E (.call "lr_iszero" [a]) s (fun o τ => o = .ok (Tl0.bool (decide (W s.mem a.toNat = 0))) ∧ τ = s) := by
  obtain ⟨h1, h2, h3⟩ := ha
  apply sx_call hE rfl hdep
  simp only [g0_lr_iszero]
  apply sx_ret'
  simp only [pe, pes, lookupLocal, beq_iff_eq, String.reduceEq, ite_true, ite_false, State.enter, List.zip_cons_cons,
    List.zip_nil_left, List.reverse_cons, List.reverse_nil, List.nil_append, List.cons_append]
  simp only [intrinsic, BitVec.reduceToNat, show ¬ (32 < 16 ∨ 32 > 256) by omega, ite_false, valid_of_data h1 h2,
    ite_true, bytes_zero, Post.leave_ok, Flow.value, State.leave]
  trivial

theorem lr_copy_spec {E : Env} (hE : E.fn? "lr_copy" = some g0_lr_copy) (hS : E.fn? "lr_set" = some Gen0.g0_lr_set)
    (s : State) (d a : Word) (hd : InData E d.toNat 32) (ha : InData E a.toNat 32) (hdep : s.depth + 2 ≤ maxDepth) :
    Wp E (.call "lr_copy" [d, a]) s (WordOut s d.toNat (W s.mem a.toNat) 0) := by
  have hd' := hd
  obtain ⟨h1, h2, h3⟩ := ha
  apply sx_call hE rfl (by omega)
  simp only [g0_lr_copy]
  apply sx_ret_call'; sx_red
  refine (lr_set_word hS _ _ _ _ _ _ hd' (by dsimp only; omega)).mono ?_
  rintro o τ ⟨rfl, m, c, rfl, hW, hF⟩
  refine ⟨rfl, m, c, rfl, ?_, hF⟩
  rw [hW]; rfl

end Gen0.T20N

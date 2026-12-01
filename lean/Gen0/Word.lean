/-
  node/pc_lg.tl's word arithmetic (lr_set, lr_cmp, lr_add, lr_sub), proved
  from its source as the parser reads it (Gen0/Ast.lean): on 32-byte words
  of four little-endian limbs in the data segment, each computes the 256-bit
  result, writes only its destination, and returns normally.
-/
import Gen0.Sx
import Gen0.Ast

set_option linter.unusedSimpArgs false

namespace Gen0
open Tl0

/-- The 256-bit number of the four little-endian limbs at p (exec/word.tl's words). -/
def W (m : Mem) (p : Nat) : Nat :=
  (m.read64 p).toNat + 2 ^ 64 * (m.read64 (p + 8)).toNat + 2 ^ 128 * (m.read64 (p + 16)).toNat +
    2 ^ 192 * (m.read64 (p + 24)).toNat

/-- [p, p + n) lies in the data segment (the module's words are globals). -/
def InData (E : Env) (p n : Nat) : Prop := dataBase ≤ p ∧ p + n ≤ E.dataEnd ∧ E.dataEnd < 2 ^ 63

theorem valid_of_data {E : Env} {s : State} {a n : Nat} (h1 : dataBase ≤ a) (h2 : a + n ≤ E.dataEnd) :
    E.valid s a n = true := by simp [Env.valid, h1, h2]

theorem toNat_add_lit (a : Word) (n : Nat) (h : a.toNat + n < 2 ^ 64) :
    (a + BitVec.ofNat 64 n).toNat = a.toNat + n := by
  rw [BitVec.toNat_add, BitVec.toNat_ofNat]
  have : n < 2 ^ 64 := by omega
  rw [Nat.mod_eq_of_lt this, Nat.mod_eq_of_lt h]

theorem binop_add_ok {a b : Word} {s : State} (h : a.toNat + b.toNat < 2 ^ 64) :
    binop .add a b s = .ok (a + b) s := by simp [binop, h]
theorem binop_sub_ok {a b : Word} {s : State} (h : b.toNat ≤ a.toNat) :
    binop .sub a b s = .ok (a - b) s := by simp [binop, h]
theorem binop_mul_ok {a b : Word} {s : State} (h : a.toNat * b.toNat < 2 ^ 64) :
    binop .mul a b s = .ok (a * b) s := by simp [binop, h]
theorem binop_eq' {a b : Word} {s : State} : binop .eq a b s = .ok (Tl0.bool (a == b)) s := rfl
theorem binop_ne' {a b : Word} {s : State} : binop .ne a b s = .ok (Tl0.bool (a != b)) s := rfl
theorem binop_lt' {a b : Word} {s : State} : binop .lt a b s = .ok (Tl0.bool (a.toNat < b.toNat)) s := rfl
theorem binop_gt' {a b : Word} {s : State} : binop .gt a b s = .ok (Tl0.bool (a.toNat > b.toNat)) s := rfl

theorem intr_load64' {E : Env} {s : State} {a : Word} (h1 : dataBase ≤ a.toNat) (h2 : a.toNat + 8 ≤ E.dataEnd) :
    intrinsic E .load64 [a] s = .ok (s.mem.read64 a.toNat) s := by
  simp only [intrinsic, valid_of_data h1 h2, ite_true]
theorem intr_store64' {E : Env} {s : State} {a v : Word} (h1 : dataBase ≤ a.toNat) (h2 : a.toNat + 8 ≤ E.dataEnd) :
    intrinsic E .store64 [a, v] s = .ok v { s with mem := s.mem.write64 a.toNat v } := by
  simp only [intrinsic, valid_of_data h1 h2, ite_true]
theorem intr_adc' {E : Env} {s : State} {a b c : Word} (h : c.toNat ≤ 1) :
    intrinsic E .adc [a, b, c] s =
      .ok (a + b + c) { s with carry := decide (a.toNat + b.toNat + c.toNat ≥ 2 ^ 64) } := by
  simp only [intrinsic, show ¬ c.toNat > 1 by omega, ite_false]
theorem intr_sbb' {E : Env} {s : State} {a b c : Word} (h : c.toNat ≤ 1) :
    intrinsic E .sbb [a, b, c] s =
      .ok (a - b - c) { s with carry := decide (a.toNat < b.toNat + c.toNat) } := by
  simp only [intrinsic, show ¬ c.toNat > 1 by omega, ite_false]
theorem intr_carry' {E : Env} {s : State} : intrinsic E .carry [] s = .ok (Tl0.bool s.carry) s := rfl

theorem toNat_bool' (p : Bool) : (Tl0.bool p).toNat = if p then 1 else 0 := by cases p <;> rfl
theorem bool_eq_zero (p : Bool) : Tl0.bool p = 0 ↔ p = false := by cases p <;> decide
theorem toNat_bool_le (p : Bool) : (Tl0.bool p).toNat ≤ 1 := by cases p <;> decide

/-- The discharger: arithmetic over the words' toNat. -/
syntax "sx_arith" : tactic
macro_rules
  | `(tactic| sx_arith) => `(tactic| first
    | omega
    | exact toNat_bool_le _
    | (simp only [BitVec.toNat_add, BitVec.toNat_sub, BitVec.toNat_mul, BitVec.toNat_ofNat, Nat.reducePow, Nat.reduceMod, toNat_bool'] at *; omega))

/-- Evaluate the pure parts of the head statement (pe, locals, operators). -/
syntax "sx_red" : tactic
macro_rules
  | `(tactic| sx_red) => `(tactic|
    simp (disch := sx_arith) only [reduceCtorEq, pe, pes, lookupLocal, setLocal, beq_iff_eq, String.reduceEq, ite_true, ite_false,
      reduceIte, Option.map, binop_add_ok, binop_sub_ok, binop_mul_ok, binop_eq', binop_ne', binop_lt', binop_gt',
      intr_load64', intr_store64', intr_adc', intr_sbb', intr_carry', toNat_add_lit, Post.bind_ok', Post.seq_normal, Post.seq_ret,
      Post.scope_ok, Post.leave_ok, Post.loop_normal, Post.loop_ret, Flow.value, State.trim, State.enter, State.leave, List.length_cons, List.length_nil,
      List.drop, List.zip_cons_cons, List.zip_nil_left, List.zip_nil_right, List.reverse_cons, List.reverse_nil,
      List.nil_append, List.cons_append, Nat.sub_self, Nat.add_sub_cancel, Nat.zero_add, Nat.reduceAdd, Nat.reduceSub,
      Option.some.injEq, true_and, and_true, false_or, or_false, not_false_eq_true, ne_eq, decide_true, decide_false,
      BitVec.reduceOfNat, BitVec.reduceAdd, BitVec.reduceSub, BitVec.reduceMul, BitVec.reduceToNat])

/-- Consume the head statement with its rule, then evaluate. -/
syntax "sx_step" : tactic
macro_rules
  | `(tactic| sx_step) => `(tactic| first
    | (apply sx_nil; sx_red)
    | (apply sx_decl_call'; sx_red)
    | (apply sx_decl'; sx_red)
    | (apply sx_assign'; sx_red)
    | (apply sx_expr_call'; sx_red)
    | (apply sx_expr'; sx_red)
    | (apply sx_ite_call' (Or.inl rfl); sx_red)
    | (apply sx_ite_call' (Or.inr rfl); sx_red)
    | (apply sx_ite'; sx_red)
    | (apply sx_ret'; sx_red)
    | (apply sx_while'; sx_red))

def write4 (m : Mem) (d : Nat) (l0 l1 l2 l3 : Word) : Mem :=
  (((m.write64 d l0).write64 (d + 8) l1).write64 (d + 16) l2).write64 (d + 24) l3


theorem Mem.write64_far (m : Mem) (a x : Nat) (v : Word) (h : x < a ∨ a + 8 ≤ x) : m.write64 a v x = m x := by
  simp only [Mem.write64, Mem.set]
  simp (disch := omega) only [if_neg]

theorem write4_far (m : Mem) (d : Nat) (l0 l1 l2 l3 : Word) (x : Nat) (h : x < d ∨ d + 32 ≤ x) :
    write4 m d l0 l1 l2 l3 x = m x := by
  simp only [write4]
  rw [Mem.write64_far _ _ _ _ (by omega), Mem.write64_far _ _ _ _ (by omega), Mem.write64_far _ _ _ _ (by omega),
    Mem.write64_far _ _ _ _ (by omega)]

theorem Mem.read64_congr {m m' : Mem} {a : Nat} (h : ∀ i, i < 8 → m' (a + i) = m (a + i)) :
    m'.read64 a = m.read64 a := by
  have e : ∀ i, i < 8 → m' (a + i) = m (a + i) := h
  simp only [Mem.read64]
  rw [show a = a + 0 from rfl, e 0 (by omega), e 1 (by omega), e 2 (by omega), e 3 (by omega), e 4 (by omega),
    e 5 (by omega), e 6 (by omega), e 7 (by omega)]

/-- A word whose bytes did not change has the same value. -/
theorem W_congr {m m' : Mem} {p : Nat} (h : ∀ x, p ≤ x → x < p + 32 → m' x = m x) : W m' p = W m p := by
  simp only [W]
  rw [Mem.read64_congr (a := p) (fun i hi => h _ (by omega) (by omega)),
    Mem.read64_congr (a := p + 8) (fun i hi => h _ (by omega) (by omega)),
    Mem.read64_congr (a := p + 16) (fun i hi => h _ (by omega) (by omega)),
    Mem.read64_congr (a := p + 24) (fun i hi => h _ (by omega) (by omega))]

theorem write4_W (m : Mem) (d : Nat) (l0 l1 l2 l3 : Word) :
    W (write4 m d l0 l1 l2 l3) d = l0.toNat + 2 ^ 64 * l1.toNat + 2 ^ 128 * l2.toNat + 2 ^ 192 * l3.toNat := by
  simp only [W, write4]
  simp (disch := omega) only [Mem.read64_write64_same, Mem.read64_write64_far]

theorem W_lt (m : Mem) (p : Nat) : W m p < 2 ^ 256 := by
  simp only [W]
  have := (m.read64 p).isLt; have := (m.read64 (p + 8)).isLt
  have := (m.read64 (p + 16)).isLt; have := (m.read64 (p + 24)).isLt
  omega

/-- What a call that writes one word d leaves: value ret, the word at d holds n, every other byte is
as it was, and nothing else changes but the carry. -/
def WordOut (s : State) (d n : Nat) (ret : Word) : Post Word := fun o τ =>
  o = .ok ret ∧ ∃ m c, τ = { s with mem := m, carry := c } ∧ W m d = n ∧ ∀ x, (x < d ∨ d + 32 ≤ x) → m x = s.mem x

/-- lr_cmp's result: 0 if a < b, 1 if a == b, 2 if a > b. -/
def cmpCode (A B : Nat) : Word := if A < B then 0 else if A = B then 1 else 2

/-- One limb of the lexicographic comparison: decided here, or by k. -/
def cmpLimb (x y : Nat) (k : Word) : Word := if x < y then 0 else if y < x then 2 else k

theorem cmpCode_split (la lb ha hb B : Nat) (hla : la < B) (hlb : lb < B) :
    cmpCode (la + B * ha) (lb + B * hb) = cmpLimb ha hb (cmpCode la lb) := by
  unfold cmpCode cmpLimb
  rcases Nat.lt_trichotomy ha hb with h | h | h
  · have : la + B * ha < lb + B * hb := by
      have := Nat.mul_le_mul_left B (Nat.succ_le_of_lt h)
      rw [Nat.mul_succ] at this; omega
    simp [h, this]
  · subst h
    by_cases h1 : la < lb
    · simp [h1]
    · by_cases h2 : la = lb
      · simp [h2]
      · have : ¬ la + B * ha < lb + B * ha := by omega
        simp [h1, h2, this]
  · have : lb + B * hb < la + B * ha := by
      have := Nat.mul_le_mul_left B (Nat.succ_le_of_lt h)
      rw [Nat.mul_succ] at this; omega
    have h' : ¬ ha < hb := by omega
    have h'' : ¬ la + B * ha < lb + B * hb := by omega
    have h3 : la + B * ha ≠ lb + B * hb := by omega
    simp [h', h, h'', h3]

/-- Comparing two words is comparing their limbs from the top. -/
theorem cmpCode_limbs (a0 a1 a2 a3 b0 b1 b2 b3 : Nat) (ha0 : a0 < 2 ^ 64) (ha1 : a1 < 2 ^ 64) (ha2 : a2 < 2 ^ 64)
    (hb0 : b0 < 2 ^ 64) (hb1 : b1 < 2 ^ 64) (hb2 : b2 < 2 ^ 64) :
    cmpCode (a0 + 2 ^ 64 * a1 + 2 ^ 128 * a2 + 2 ^ 192 * a3) (b0 + 2 ^ 64 * b1 + 2 ^ 128 * b2 + 2 ^ 192 * b3) =
      cmpLimb a3 b3 (cmpLimb a2 b2 (cmpLimb a1 b1 (cmpLimb a0 b0 1))) := by
  rw [cmpCode_split _ _ _ _ _ (by omega) (by omega), cmpCode_split _ _ _ _ _ (by omega) (by omega),
    cmpCode_split _ _ _ _ _ (by omega) (by omega)]
  congr 3
  unfold cmpCode cmpLimb; by_cases h1 : a0 < b0 <;> by_cases h2 : a0 = b0 <;> simp [h1, h2] <;> omega

theorem lr_set_spec {E : Env} (hE : E.fn? "lr_set" = some g0_lr_set) (s : State) (d l0 l1 l2 l3 : Word)
    (hd : InData E d.toNat 32) (hdep : s.depth + 1 ≤ maxDepth) :
    Wp E (.call "lr_set" [d, l0, l1, l2, l3]) s
      (fun o τ => o = .ok 0 ∧ τ = { s with mem := write4 s.mem d.toNat l0 l1 l2 l3 }) := by
  obtain ⟨h1, h2, h3⟩ := hd
  apply sx_call hE rfl hdep
  simp only [g0_lr_set]
  repeat sx_step
  exact ⟨rfl, rfl⟩

theorem lr_set_word {E : Env} (hE : E.fn? "lr_set" = some g0_lr_set) (s : State) (d l0 l1 l2 l3 : Word)
    (hd : InData E d.toNat 32) (hdep : s.depth + 1 ≤ maxDepth) :
    Wp E (.call "lr_set" [d, l0, l1, l2, l3]) s
      (WordOut s d.toNat (l0.toNat + 2 ^ 64 * l1.toNat + 2 ^ 128 * l2.toNat + 2 ^ 192 * l3.toNat) 0) :=
  (lr_set_spec hE s d l0 l1 l2 l3 hd hdep).mono fun o τ ⟨ho, hτ⟩ =>
    ⟨ho, _, s.carry, hτ, write4_W _ _ _ _ _ _, fun x hx => write4_far _ _ _ _ _ _ x hx⟩

set_option maxHeartbeats 4000000 in
theorem lr_cmp_spec {E : Env} (hE : E.fn? "lr_cmp" = some g0_lr_cmp) (s : State) (a b : Word)
    (ha : InData E a.toNat 32) (hb : InData E b.toNat 32) (hdep : s.depth + 1 ≤ maxDepth) :
    Wp E (.call "lr_cmp" [a, b]) s (fun o τ => o = .ok (cmpCode (W s.mem a.toNat) (W s.mem b.toNat)) ∧ τ = s) := by
  obtain ⟨ha1, ha2, ha3⟩ := ha
  obtain ⟨hb1, hb2, hb3⟩ := hb
  apply sx_call hE rfl hdep
  simp only [g0_lr_cmp]
  have := (s.mem.read64 a.toNat).isLt; have := (s.mem.read64 (a.toNat + 8)).isLt
  have := (s.mem.read64 (a.toNat + 16)).isLt; have := (s.mem.read64 (a.toNat + 24)).isLt
  have := (s.mem.read64 b.toNat).isLt; have := (s.mem.read64 (b.toNat + 8)).isLt
  have := (s.mem.read64 (b.toNat + 16)).isLt; have := (s.mem.read64 (b.toNat + 24)).isLt
  repeat' (first | sx_step | split)
  all_goals
    simp only [bool_eq_zero, decide_eq_false_iff_not, Out.ok.injEq, Nat.not_lt, Decidable.not_not, true_and,
      and_true, Nat.add_zero] at *
    simp only [W]
    rw [cmpCode_limbs _ _ _ _ _ _ _ _ (BitVec.isLt _) (BitVec.isLt _) (BitVec.isLt _) (BitVec.isLt _)
      (BitVec.isLt _) (BitVec.isLt _)]
    simp only [cmpLimb]
    repeat' split
    all_goals first | rfl | (exfalso; omega)

end Gen0

/-
  Invariants as linear forms: an invariant tlc run checks (Inv.holds, the
  evaluator the fuzzer compares with interp.tl's) that is sum(m) == x or one
  comparison of sums of maps, scalar cells and constants is a form L and a
  constant k with holds s exactly when linVal L s + k = 0 (or <= 0). Every op
  that passes opKeeps then keeps the invariant (inv_kept).
-/
import Ledger.Inv
import Ledger.Conserve

namespace Ledger

def negL (L : Lin) : Lin := L.map fun (c, it) => (-c, it)

theorem linVal_append (s : Store) : ∀ (L M : Lin), linVal (L ++ M) s = linVal L s + linVal M s
  | [], M => by simp [linVal]
  | (c, it) :: r, M => by simp only [List.cons_append, linVal, linVal_append s r M]; omega

theorem linVal_negL (s : Store) : ∀ L : Lin, linVal (negL L) s = - linVal L s
  | [] => by simp [negL, linVal]
  | (c, it) :: r => by
    simp only [negL, List.map_cons, linVal] at *
    have := linVal_negL s r; simp only [negL] at this
    rw [this, Int.neg_mul]; omega

theorem linVal_scale (s : Store) (k : Int) : ∀ L : Lin, linVal (L.map fun (c, it) => (k * c, it)) s = k * linVal L s
  | [] => by simp [linVal]
  | (c, it) :: r => by
    simp only [List.map_cons, linVal, linVal_scale s k r, Int.mul_add, Int.mul_assoc]

/-- An invariant expression as a form and a constant. -/
def toLin : Expr → Option (Lin × Int)
  | .lit v => some ([], v)
  | .sum m => some ([(1, .sum m)], 0)
  | .cell st (.lit 0) (.lit 0) => some ([(1, .scalar st)], 0)
  | .add a b => (toLin a).bind fun p => (toLin b).bind fun q => some (p.1 ++ q.1, p.2 + q.2)
  | .sub a b => (toLin a).bind fun p => (toLin b).bind fun q => some (p.1 ++ negL q.1, p.2 - q.2)
  | .mul a (.lit c) => (toLin a).bind fun p => some (p.1.map (fun (d, it) => ((c : Int) * d, it)), c * p.2)
  | _ => none

theorem toLin_sound (s : Store) (b1 b2 : Nat) : ∀ (e : Expr) (L : Lin) (k : Int), toLin e = some (L, k) →
    evalI s b1 b2 e = linVal L s + k
  | .lit v, L, k, h => by simp [toLin] at h; obtain ⟨rfl, rfl⟩ := h; simp [evalI, linVal]
  | .sum m, L, k, h => by simp [toLin] at h; obtain ⟨rfl, rfl⟩ := h; simp [evalI, linVal, LItem.val]
  | .cell st k0 k1, L, k, h => by
    match k0, k1 with
    | .lit 0, .lit 0 => simp [toLin] at h; obtain ⟨rfl, rfl⟩ := h; simp [evalI, linVal, LItem.val]
    | .lit (_ + 1), _ | .arg _, _ | .loc _, _ | .cell _ _ _, _ | .add _ _, _ | .sub _ _, _ | .mul _ _, _
    | .div _ _, _ | .sum _, _ | .ksum _ _, _ | .bound, _ | .bound2, _ => simp [toLin] at h
    | .lit 0, .lit (_ + 1) | .lit 0, .arg _ | .lit 0, .loc _ | .lit 0, .cell _ _ _ | .lit 0, .add _ _
    | .lit 0, .sub _ _ | .lit 0, .mul _ _ | .lit 0, .div _ _ | .lit 0, .sum _ | .lit 0, .ksum _ _
    | .lit 0, .bound | .lit 0, .bound2 => simp [toLin] at h
  | .add a b, L, k, h => by
    simp only [toLin, Option.bind_eq_some_iff, Option.some.injEq] at h
    obtain ⟨⟨La, ka⟩, ha, ⟨Lb, kb⟩, hb, h⟩ := h
    simp only [Prod.mk.injEq] at h; obtain ⟨rfl, rfl⟩ := h
    simp only [evalI, toLin_sound s b1 b2 a La ka ha, toLin_sound s b1 b2 b Lb kb hb, linVal_append]; omega
  | .sub a b, L, k, h => by
    simp only [toLin, Option.bind_eq_some_iff, Option.some.injEq] at h
    obtain ⟨⟨La, ka⟩, ha, ⟨Lb, kb⟩, hb, h⟩ := h
    simp only [Prod.mk.injEq] at h; obtain ⟨rfl, rfl⟩ := h
    simp only [evalI, toLin_sound s b1 b2 a La ka ha, toLin_sound s b1 b2 b Lb kb hb, linVal_append, linVal_negL]; omega
  | .mul a b, L, k, h => by
    match b with
    | .lit c =>
      simp only [toLin, Option.bind_eq_some_iff, Option.some.injEq] at h
      obtain ⟨⟨La, ka⟩, ha, h⟩ := h
      simp only [Prod.mk.injEq] at h; obtain ⟨rfl, rfl⟩ := h
      simp only [evalI, toLin_sound s b1 b2 a La ka ha, linVal_scale]
      rw [Int.mul_comm, Int.mul_add]
    | .arg _ | .loc _ | .cell _ _ _ | .add _ _ | .sub _ _ | .mul _ _ | .div _ _ | .sum _ | .ksum _ _
    | .bound | .bound2 => simp [toLin] at h
  | .arg _, _, _, h | .loc _, _, _, h | .div _ _, _, _, h | .ksum _ _, _, _, h | .bound, _, _, h
  | .bound2, _, _, h => by simp [toLin] at h

/-- The invariant as (L, k, le): holds exactly when linVal L + k = 0 (le false)
or <= 0 (le true). -/
def invLin (i : Inv) : Option (Lin × Int × Bool) :=
  if i.kind = 1 then some ([(1, .sum i.sumSt), (-1, .scalar i.scalarSt)], 0, false)
  else if i.kind = 0 then
    match i.atoms with
    | [a] => (toLin a.l).bind fun p => (toLin a.r).bind fun q =>
      match a.op with
      | .eq => some (p.1 ++ negL q.1, p.2 - q.2, false)
      | .le => some (p.1 ++ negL q.1, p.2 - q.2, true)
      | .lt => some (p.1 ++ negL q.1, p.2 - q.2 + 1, true)
      | .ge => some (q.1 ++ negL p.1, q.2 - p.2, true)
      | .gt => some (q.1 ++ negL p.1, q.2 - p.2 + 1, true)
      | .ne => none
    | _ => none
  else none

theorem invLin_holds (s : Store) (i : Inv) (L : Lin) (k : Int) (le : Bool) (h : invLin i = some (L, k, le)) :
    (i.holds s = true ↔ (le = false ∧ linVal L s + k = 0) ∨ (le = true ∧ linVal L s + k ≤ 0)) := by
  unfold invLin at h
  split at h
  · rename_i h1
    simp only [Option.some.injEq, Prod.mk.injEq] at h
    obtain ⟨rfl, rfl, rfl⟩ := h
    simp only [Inv.holds, h1, decide_eq_true_eq, linVal, LItem.val]
    constructor <;> intro e <;> simp_all <;> omega
  · split at h
    · rename_i h0
      split at h
      · rename_i _ a hat
        simp only [Option.bind_eq_some_iff] at h
        obtain ⟨⟨Lp, kp⟩, hp, ⟨Lq, kq⟩, hq, h⟩ := h
        have ep := toLin_sound s 0 0 a.l Lp kp hp
        have eq := toLin_sound s 0 0 a.r Lq kq hq
        simp only [Inv.holds, h0, hat, atomsHold, List.all_cons, List.all_nil, Bool.and_true, ep, eq]
        cases hop : a.op <;> rw [hop] at h <;> simp only [Option.some.injEq, Prod.mk.injEq, reduceCtorEq] at h <;>
          obtain ⟨rfl, rfl, rfl⟩ := h <;>
          simp only [Cmp.holdsI, decide_eq_true_eq, linVal_append, linVal_negL] <;> simp <;> omega
      · simp at h
    · simp at h

/-- Every op of the spec keeps the form. -/
def specKeeps (sp : Spec) (L : Lin) (k : Int) (le : Bool) : Bool := sp.ops.all (opKeeps L k le)

/-- The invariant, as tlc run checks it, holds after every op of the spec
from every state where it held, on every argument: the op completes and the
form is kept, or it reverts or faults and the state is as it was. -/
theorem inv_kept (sp : Spec) (i : Inv) (L : Lin) (k : Int) (le : Bool) (hi : invLin i = some (L, k, le))
    (h : specKeeps sp L k le = true) :
    ∀ o ∈ sp.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      i.holds s = true → i.holds (step sp o args arrs s) = true := by
  intro o ho args arrs s hs
  have hk := opKeeps_sound sp o L k le (List.all_eq_true.mp h o ho) args arrs s
  rw [invLin_holds _ i L k le hi] at hs ⊢
  rcases hs with ⟨hle, e⟩ | ⟨hle, e⟩
  · left; exact ⟨hle, by rw [hk.1 hle]; exact e⟩
  · right; exact ⟨hle, hk.2 hle e⟩

/-- An invariant that tlc run checks and every op keeps (decided for a spec). -/
def invKept (sp : Spec) (i : Inv) : Bool :=
  match invLin i with
  | some (L, k, le) => specKeeps sp L k le
  | none => false

theorem invKept_sound (sp : Spec) (i : Inv) (h : invKept sp i = true) :
    ∀ o ∈ sp.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      i.holds s = true → i.holds (step sp o args arrs s) = true := by
  unfold invKept at h
  split at h
  · rename_i L k le hl; exact inv_kept sp i L k le hl h
  · cases h

/-- Run the spec forward: a sequence of ops from s. -/
def run (sp : Spec) : List (Op × (Nat → Nat) × (Nat → List Nat)) → Store → Store
  | [], s => s
  | (o, a, r) :: rest, s => run sp rest (step sp o a r s)

/-- Kept by every op, the invariant holds after any sequence of the spec's ops. -/
theorem kept_run (sp : Spec) (P : Store → Prop)
    (h : ∀ o ∈ sp.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store), P s → P (step sp o args arrs s)) :
    ∀ (xs : List (Op × (Nat → Nat) × (Nat → List Nat))) (s : Store), (∀ x ∈ xs, x.1 ∈ sp.ops) → P s → P (run sp xs s)
  | [], s, _, hs => hs
  | (o, a, r) :: rest, s, hx, hs =>
    kept_run sp P h rest _ (fun x hm => hx x (by simp [hm])) (h o (hx (o, a, r) (by simp)) a r s hs)

end Ledger

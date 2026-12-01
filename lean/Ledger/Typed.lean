/-
  Typed arguments: the theorems elsewhere hold for every argument value; an
  op's caller (the node's ABI decoding, drivers/interp.tl's it_args_ok)
  passes only values that fit the parameters' types: an address below 2^160,
  a u64 below 2^64, a u128 below 2^128. Under that premise (ArgsOk) the
  linear checker starts with those bounds as path facts, which proves the
  bounds that follow from a parameter's type (a u64 id stored into a cell).
-/
import Ledger.LinInv
import Ledger.Kept

namespace Ledger

/-- (argument slot, largest value) for each value parameter with a bounded type. -/
def argBounds (o : Op) : List (Nat × Nat) :=
  o.params.zipIdx.filterMap fun (p, i) =>
    if p.role = 0 then
      match p.ty with
      | 0 => some (i, 2 ^ 160 - 1)
      | 2 => some (i, 2 ^ 64 - 1)
      | 4 => some (i, 2 ^ 128 - 1)
      | _ => none
    else none

/-- The arguments fit the op's parameter types. -/
def ArgsOk (o : Op) (args : Nat → Nat) : Prop := ∀ x ∈ argBounds o, args x.1 ≤ x.2

def argFacts (o : Op) : List Form := (argBounds o).map fun (i, b) => (-(b : Int), [(1, .arg i)])

def symInitT (L : Lin) (o : Op) : Sym := { symInit L with facts := argFacts o }

theorem argFacts_ok (o : Op) (ρ args : Nat → Nat) (n : Nat) (h : ArgsOk o args) :
    ∀ f ∈ argFacts o, f.lt n ∧ formVal ρ args f ≤ 0 := by
  intro f hf
  simp only [argFacts, List.mem_map] at hf
  obtain ⟨⟨i, b⟩, hm, rfl⟩ := hf
  have := h (i, b) hm
  simp only at this
  refine ⟨by intro x hx; simp at hx; subst hx; rfl, ?_⟩
  simp only [formVal, wsum, atomVal, evalT, Option.getD_some]
  omega

theorem good_initT (L : Lin) (k : Int) (o : Op) (s0 : Store) (args : Nat → Nat) (arrs : Nat → List Nat)
    (ha : ArgsOk o args) :
    Good L k (formA L k) s0 (symInitT L o) (rho0 L s0) { store := s0, args, locs := fun _ => 0, arrs, writes := 0 } :=
  have g := good_init L k s0 args arrs
  { g with
    factsB := fun f hf => (argFacts_ok o (rho0 L s0) args L.length ha f hf).1
    factsV := fun f hf => (argFacts_ok o (rho0 L s0) args L.length ha f hf).2 }

theorem conserveT_step (sp : Spec) (o : Op) (L : Lin) (k : Int) (le : Bool) (n : Nat)
    (h : chk L (formA L k) le false n o.body (symInitT L o) = true) (args : Nat → Nat) (ha : ArgsOk o args)
    (arrs : Nat → List Nat) (s : Store) :
    (le = false → linVal L (step sp o args arrs s) = linVal L s) ∧
    (le = true → linVal L s + k ≤ 0 → linVal L (step sp o args arrs s) + k ≤ 0) := by
  unfold step runOp
  split
  · rename_i c hc
    have r := chk_sound L k (formA L k) le false sp.u128 s n o.body (symInitT L o) _ _ c (good_initT L k o s args arrs ha) h hc
    exact ⟨fun hl => r.1 hl rfl, r.2.2⟩
  · exact ⟨fun _ => rfl, fun _ h => h⟩

def opKeepsT (L : Lin) (k : Int) (le : Bool) (o : Op) : Bool :=
  okB (avoidTest (L.map (·.2.st))) o.body || chk L (formA L k) le false chkFuel o.body (symInitT L o)

theorem opKeepsT_sound (sp : Spec) (o : Op) (L : Lin) (k : Int) (le : Bool) (h : opKeepsT L k le o = true)
    (args : Nat → Nat) (ha : ArgsOk o args) (arrs : Nat → List Nat) (s : Store) :
    (le = false → linVal L (step sp o args arrs s) = linVal L s) ∧
    (le = true → linVal L s + k ≤ 0 → linVal L (step sp o args arrs s) + k ≤ 0) := by
  simp only [opKeepsT, Bool.or_eq_true] at h
  rcases h with h | h
  · have := avoid_step sp o L h args arrs s
    exact ⟨fun _ => this, fun _ hp => by rw [this]; exact hp⟩
  · exact conserveT_step sp o L k le _ h args ha arrs s

/-- P is kept by every op on every argument that fits the op's parameter types. -/
def KeptT (sp : Spec) (P : Store → Prop) : Prop :=
  ∀ o ∈ sp.ops, ∀ (args : Nat → Nat), ArgsOk o args → ∀ (arrs : Nat → List Nat) (s : Store), P s → P (step sp o args arrs s)

def invKeptT (sp : Spec) (i : Inv) : Bool :=
  match invLin i with
  | some (L, k, le) => sp.ops.all (opKeepsT L k le)
  | none => false

theorem kept_invT (sp : Spec) (n : String) (h : invKeptT sp (sp.inv n) = true) :
    KeptT sp (fun s => (sp.inv n).holds s = true) := by
  intro o ho args ha arrs s hs
  unfold invKeptT at h
  split at h
  · rename_i L k le hl
    have hk := opKeepsT_sound sp o L k le (List.all_eq_true.mp h o ho) args ha arrs s
    rw [invLin_holds _ _ L k le hl] at hs ⊢
    rcases hs with ⟨hle, e⟩ | ⟨hle, e⟩
    · left; exact ⟨hle, by rw [hk.1 hle]; exact e⟩
    · right; exact ⟨hle, hk.2 hle e⟩
  · cases h

end Ledger

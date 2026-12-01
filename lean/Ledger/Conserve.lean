/-
  A verified checker for linear invariants: sums of maps and scalar cells
  (sum(balance) == total_supply, sum(a) + sum(b) == sum(c), sum(x) <= sum(y)).
  For an op it runs every path of the body symbolically and adds up what
  each write does to the invariant's linear form: a write changes it by the
  state's coefficient times (new value - old value). Values are symbolic
  terms over the op's arguments and fresh symbols (one per cell read not
  seen on the path since its state was last written, so a let of a cell
  and a later write of the same cell agree). A path passes when the change
  normalises to 0 (or, for <=, to a sum of non-positive multiples of
  values). conserve_step proves that a passing op keeps the form unchanged
  (does not raise it) from every state, on every argument.

  Loops are outside the checker (it fails them); an op that writes none of
  the form's states keeps it by the frame theorem instead (Frame.lean).
-/
import Ledger.Semantics
import Ledger.Frame

namespace Ledger

/-- Symbolic values. -/
inductive T where
  | lit (v : Nat)
  | arg (i : Nat)
  | sym (k : Nat)
  | add (a b : T)
  | sub (a b : T)
  | mul (a b : T)
  | div (a b : T)
  deriving DecidableEq, Repr, Inhabited

def evalT (ρ args : Nat → Nat) : T → Option Nat
  | .lit v => some v
  | .arg i => some (args i)
  | .sym k => some (ρ k)
  | .add a b => (evalT ρ args a).bind fun x => (evalT ρ args b).bind fun y =>
      if x + y < W256 then some (x + y) else none
  | .sub a b => (evalT ρ args a).bind fun x => (evalT ρ args b).bind fun y =>
      if y ≤ x then some (x - y) else none
  | .mul a b => (evalT ρ args a).bind fun x => (evalT ρ args b).bind fun y =>
      if x * y < W256 then some (x * y) else none
  | .div a b => (evalT ρ args a).bind fun x => (evalT ρ args b).bind fun y =>
      if y = 0 then none else some (x / y)

/-- Every symbol of t is below n. -/
def T.lt (n : Nat) : T → Bool
  | .sym k => decide (k < n)
  | .add a b | .sub a b | .mul a b | .div a b => a.lt n && b.lt n
  | _ => true

theorem T.lt_mono {n m : Nat} (h : n ≤ m) : ∀ t : T, t.lt n = true → t.lt m = true
  | .lit _, _ => rfl
  | .arg _, _ => rfl
  | .sym k, ht => by simp only [T.lt, decide_eq_true_eq] at *; omega
  | .add a b, ht | .sub a b, ht | .mul a b, ht | .div a b, ht => by
    simp only [T.lt, Bool.and_eq_true] at *; exact ⟨T.lt_mono h a ht.1, T.lt_mono h b ht.2⟩

theorem evalT_agree {ρ ρ' : Nat → Nat} (args : Nat → Nat) (n : Nat) (hρ : ∀ k < n, ρ' k = ρ k) :
    ∀ t : T, t.lt n = true → evalT ρ' args t = evalT ρ args t
  | .lit _, _ => rfl
  | .arg _, _ => rfl
  | .sym k, ht => by simp only [T.lt, decide_eq_true_eq] at ht; simp [evalT, hρ k ht]
  | .add a b, ht | .sub a b, ht | .mul a b, ht | .div a b, ht => by
    simp only [T.lt, Bool.and_eq_true] at ht
    simp only [evalT, evalT_agree args n hρ a ht.1, evalT_agree args n hρ b ht.2]

/-! The linear form. -/

inductive LItem where
  | sum (m : Nat)
  | scalar (st : Nat)
  deriving DecidableEq, Repr

abbrev Lin := List (Int × LItem)

def LItem.val (s : Store) : LItem → Int
  | .sum m => s.sum m
  | .scalar st => s.get (st, 0, 0)

def linVal : Lin → Store → Int
  | [], _ => 0
  | (c, it) :: r, s => c * it.val s + linVal r s

def LItem.st : LItem → Nat
  | .sum m => m
  | .scalar st => st

def coefOf : Lin → Nat → Int
  | [], _ => 0
  | (c, it) :: r, st => (if it.st = st then c else 0) + coefOf r st

def scalarIn : Lin → Nat → Bool
  | [], _ => false
  | (_, .scalar s) :: r, st => s == st || scalarIn r st
  | (_, .sum _) :: r, st => scalarIn r st

theorem linVal_set (s : Store) (st a b v : Nat) :
    ∀ L : Lin, (scalarIn L st = true → a = 0 ∧ b = 0) →
      linVal L (s.set (st, a, b) v) = linVal L s + coefOf L st * ((v : Int) - s.get (st, a, b))
  | [], _ => by simp [linVal, coefOf]
  | (c, .sum m) :: r, h => by
    have ih := linVal_set s st a b v r (by intro hs; exact h (by simpa [scalarIn] using hs))
    simp only [linVal, coefOf, LItem.val, LItem.st, Store.sum_set, ih]
    by_cases hm : st = m
    · subst hm; simp only [↓reduceIte, Int.mul_add, Int.add_mul, Int.mul_sub]; omega
    · simp only [hm, Ne.symm hm, ↓reduceIte, Int.mul_zero, Int.add_zero, Int.zero_add, Int.add_mul]; omega
  | (c, .scalar t) :: r, h => by
    have ih := linVal_set s st a b v r (by intro hs; exact h (by simp [scalarIn, hs]))
    simp only [linVal, coefOf, LItem.val, LItem.st, Store.get_set, ih]
    by_cases ht : t = st
    · subst ht
      obtain ⟨rfl, rfl⟩ := h (by simp [scalarIn])
      simp only [↓reduceIte, Int.add_mul, Int.mul_sub]; omega
    · have : (t, 0, 0) ≠ (st, a, b) := by intro he; cases he; exact ht rfl
      simp only [this, ht, ↓reduceIte, Int.zero_add, Int.add_mul]; omega

/-! Symbolic state. -/


def dsum (ρ args : Nat → Nat) : List (Int × T) → Int
  | [] => 0
  | (k, t) :: r => k * ((evalT ρ args t).getD 0 : Nat) + dsum ρ args r

def scaleL (k : Int) (p : Int × List (Int × T)) : Int × List (Int × T) :=
  (k * p.1, p.2.map fun (c, t) => (k * c, t))

def linT : T → Int × List (Int × T)
  | .lit v => (v, [])
  | .add a b => let p := linT a; let q := linT b; (p.1 + q.1, p.2 ++ q.2)
  | .sub a b => let p := linT a; let q := linT b; (p.1 - q.1, p.2 ++ q.2.map fun (c, t) => (-c, t))
  | .mul a (.lit k) => scaleL k (linT a)
  | t => (0, [(1, t)])

def wsum (f : T → Int) : List (Int × T) → Int
  | [] => 0
  | (k, t) :: r => k * f t + wsum f r

theorem wsum_append (f : T → Int) (l r : List (Int × T)) : wsum f (l ++ r) = wsum f l + wsum f r := by
  induction l with
  | nil => simp [wsum]
  | cons x t ih => obtain ⟨k, u⟩ := x; simp only [List.cons_append, wsum, ih]; omega

theorem wsum_neg (f : T → Int) (l : List (Int × T)) : wsum f (l.map fun (c, t) => (-c, t)) = - wsum f l := by
  induction l with
  | nil => simp [wsum]
  | cons x t ih => obtain ⟨k, u⟩ := x; simp only [List.map, wsum, ih, Int.neg_mul]; omega

theorem wsum_scale (f : T → Int) (k : Int) (l : List (Int × T)) :
    wsum f (l.map fun (c, t) => (k * c, t)) = k * wsum f l := by
  induction l with
  | nil => simp [wsum]
  | cons x t ih => obtain ⟨c, u⟩ := x; simp only [List.map, wsum, ih, Int.mul_add, Int.mul_assoc]

/-- The atoms' values, read as Nat (0 when an atom does not evaluate). -/
def atomVal (ρ args : Nat → Nat) (t : T) : Int := ((evalT ρ args t).getD 0 : Nat)

theorem linT_val (ρ args : Nat → Nat) : ∀ (t : T) (v : Nat), evalT ρ args t = some v →
    (v : Int) = (linT t).1 + wsum (atomVal ρ args) (linT t).2
  | .lit w, v, h => by simp [evalT] at h; subst h; simp [linT, wsum]
  | .arg i, v, h => by simp [linT, wsum, atomVal, h]
  | .sym k, v, h => by simp [linT, wsum, atomVal, h]
  | .add a b, v, h => by
    simp only [evalT, Option.bind_eq_some_iff] at h
    obtain ⟨x, hx, y, hy, h⟩ := h
    split at h
    · simp at h; subst h
      have h1 := linT_val ρ args a x hx; have h2 := linT_val ρ args b y hy
      simp only [linT, wsum_append]; push_cast; omega
    · cases h
  | .sub a b, v, h => by
    simp only [evalT, Option.bind_eq_some_iff] at h
    obtain ⟨x, hx, y, hy, h⟩ := h
    split at h
    · rename_i hle; simp at h; subst h
      simp only [linT, wsum_append, wsum_neg]
      have := linT_val ρ args a x hx; have := linT_val ρ args b y hy
      rw [Int.ofNat_sub hle]; omega
    · cases h
  | .mul a b, v, h => by
    match b with
    | .lit k =>
      simp only [evalT, Option.bind_eq_some_iff] at h
      obtain ⟨x, hx, y, hy, h⟩ := h
      simp only [Option.some.injEq] at hy; subst hy
      split at h
      · simp at h; subst h
        simp only [linT, scaleL, wsum_scale]
        have := linT_val ρ args a x hx
        push_cast; rw [this, Int.mul_comm, Int.mul_add]
      · cases h
    | .arg _ | .sym _ | .add _ _ | .sub _ _ | .mul _ _ | .div _ _ => simp [linT, wsum, atomVal, h]
  | .div a b, v, h => by simp [linT, wsum, atomVal, h]

/-- Group equal atoms: one entry per atom with its total coefficient. -/
def coefSum (a : T) : List (Int × T) → Int
  | [] => 0
  | (k, t) :: r => (if t = a then k else 0) + coefSum a r

def groupL : Nat → List (Int × T) → List (Int × T)
  | 0, l => l
  | _ + 1, [] => []
  | n + 1, (k, a) :: r => (k + coefSum a r, a) :: groupL n (r.filter fun x => x.2 ≠ a)

theorem wsum_split (f : T → Int) (a : T) : ∀ l : List (Int × T),
    wsum f l = coefSum a l * f a + wsum f (l.filter fun x => x.2 ≠ a)
  | [] => by simp [wsum, coefSum]
  | (k, t) :: r => by
    have ih := wsum_split f a r
    by_cases h : t = a
    · subst h; simp [wsum, coefSum, ih, Int.add_mul]; omega
    · simp [wsum, coefSum, h, ih]; omega

theorem wsum_group (f : T → Int) : ∀ (n : Nat) (l : List (Int × T)), wsum f (groupL n l) = wsum f l
  | 0, l => rfl
  | _ + 1, [] => rfl
  | n + 1, (k, a) :: r => by
    simp only [groupL, wsum, wsum_group f n, wsum_split f a r, Int.add_mul]; omega

/-- The path's change normalised: its constant and grouped atoms. -/
def normD (ds : List (Int × T)) : Int × List (Int × T) :=
  let ps := ds.map fun (k, t) => scaleL k (linT t)
  let c := (ps.map (·.1)).foldr (· + ·) 0
  let l := ps.flatMap (·.2)
  (c, groupL l.length l)

theorem dsum_norm (ρ args : Nat → Nat) : ∀ ds : List (Int × T), (∀ d ∈ ds, (evalT ρ args d.2).isSome) →
    dsum ρ args ds = (normD ds).1 + wsum (atomVal ρ args) (normD ds).2
  | [], _ => by simp [dsum, normD, groupL, wsum]
  | (k, t) :: r, h => by
    have ih := dsum_norm ρ args r (fun d hd => h d (by simp [hd]))
    simp only [normD, wsum_group] at ih ⊢
    obtain ⟨v, hv⟩ := Option.isSome_iff_exists.mp (h (k, t) (by simp))
    simp only [dsum, hv, Option.getD_some, List.map_cons, List.foldr_cons, List.flatMap_cons, wsum_append, scaleL,
      wsum_scale, ih]
    have := linT_val ρ args t v hv
    rw [this, Int.mul_add]; omega

/-- Passes: the change is 0 (eq) or a sum of non-positive multiples of values (le). -/
def finalOk (le : Bool) (ds : List (Int × T)) : Bool :=
  let (c, l) := normD ds
  if le then decide (c ≤ 0) && l.all (fun x => decide (x.1 ≤ 0))
  else decide (c = 0) && l.all (fun x => decide (x.1 = 0))

theorem wsum_zero (f : T → Int) : ∀ l : List (Int × T), l.all (fun x => decide (x.1 = 0)) = true → wsum f l = 0
  | [], _ => rfl
  | (k, t) :: r, h => by
    simp only [List.all_cons, Bool.and_eq_true, decide_eq_true_eq] at h
    simp [wsum, h.1, wsum_zero f r h.2]

theorem wsum_nonpos (f : T → Int) (hf : ∀ t, 0 ≤ f t) : ∀ l : List (Int × T),
    l.all (fun x => decide (x.1 ≤ 0)) = true → wsum f l ≤ 0
  | [], _ => by simp [wsum]
  | (k, t) :: r, h => by
    simp only [List.all_cons, Bool.and_eq_true, decide_eq_true_eq] at h
    have := wsum_nonpos f hf r h.2
    have : k * f t ≤ 0 := Int.mul_nonpos_of_nonpos_of_nonneg h.1 (hf t)
    simp only [wsum]; omega

theorem finalOk_sound (ρ args : Nat → Nat) (le : Bool) (ds : List (Int × T))
    (hs : ∀ d ∈ ds, (evalT ρ args d.2).isSome) (h : finalOk le ds = true) :
    (le = false → dsum ρ args ds = 0) ∧ (le = true → dsum ρ args ds ≤ 0) := by
  rw [dsum_norm ρ args ds hs]
  unfold finalOk at h
  cases le
  · simp only [Bool.false_eq_true, ↓reduceIte, Bool.and_eq_true, decide_eq_true_eq] at h
    simp [h.1, wsum_zero _ _ h.2]
  · simp only [↓reduceIte, Bool.and_eq_true, decide_eq_true_eq] at h
    have := wsum_nonpos (atomVal ρ args) (fun t => by simp [atomVal]) _ h.2
    simp; omega

/-! The checker. -/


/-! Symbolic state. -/

abbrev Form := Int × List (Int × T)

def formVal (ρ args : Nat → Nat) (f : Form) : Int := f.1 + wsum (atomVal ρ args) f.2

def Form.lt (n : Nat) (f : Form) : Prop := ∀ x ∈ f.2, x.2.lt n = true

theorem wsum_agree {ρ ρ' : Nat → Nat} (args : Nat → Nat) (n : Nat) (hρ : ∀ k < n, ρ' k = ρ k) :
    ∀ l : List (Int × T), (∀ x ∈ l, x.2.lt n = true) → wsum (atomVal ρ' args) l = wsum (atomVal ρ args) l
  | [], _ => rfl
  | (k, t) :: r, h => by
    simp only [wsum, atomVal]
    rw [evalT_agree args n hρ t (h (k, t) (by simp)), wsum_agree args n hρ r (fun x hx => h x (by simp [hx]))]

theorem formVal_agree {ρ ρ' : Nat → Nat} (args : Nat → Nat) (n : Nat) (hρ : ∀ k < n, ρ' k = ρ k)
    (f : Form) (h : f.lt n) : formVal ρ' args f = formVal ρ args f := by
  simp only [formVal, wsum_agree args n hρ f.2 h]

theorem Form.lt_mono {n m : Nat} (h : n ≤ m) {f : Form} (hf : f.lt n) : f.lt m :=
  fun x hx => T.lt_mono h _ (hf x hx)

structure Sym where
  locs : Nat → T
  cache : List ((Nat × T × T) × T)
  delta : List (Int × T)
  /-- forms whose value is at most 0 on this path (its requires and taken ifs) -/
  facts : List Form
  next : Nat

def lookupCache (st : Nat) (a b : T) : List ((Nat × T × T) × T) → Option T
  | [] => none
  | ((s, x, y), v) :: r => if s = st ∧ x = a ∧ y = b then some v else lookupCache st a b r

theorem lookupCache_mem {st a b v} : ∀ l, lookupCache st a b l = some v → ((st, a, b), v) ∈ l
  | [], h => by simp [lookupCache] at h
  | ((s, x, y), w) :: r, h => by
    simp only [lookupCache] at h
    split at h
    · rename_i hc; obtain ⟨rfl, rfl, rfl⟩ := hc; simp at h; subst h; simp
    · exact List.mem_cons_of_mem _ (lookupCache_mem r h)

def readCell (σ : Sym) (st : Nat) (a b : T) : T × Sym :=
  match lookupCache st a b σ.cache with
  | some v => (v, σ)
  | none => (.sym σ.next, { σ with cache := ((st, a, b), .sym σ.next) :: σ.cache, next := σ.next + 1 })

def symE (σ : Sym) : Expr → T × Sym
  | .lit v => (.lit v, σ)
  | .arg i => (.arg i, σ)
  | .loc i => (σ.locs i, σ)
  | .cell st k0 k1 =>
    let (a, σ1) := symE σ k0
    let (b, σ2) := symE σ1 k1
    readCell σ2 st a b
  | .add x y => let (a, σ1) := symE σ x; let (b, σ2) := symE σ1 y; (.add a b, σ2)
  | .sub x y => let (a, σ1) := symE σ x; let (b, σ2) := symE σ1 y; (.sub a b, σ2)
  | .mul x y => let (a, σ1) := symE σ x; let (b, σ2) := symE σ1 y; (.mul a b, σ2)
  | .div x y => let (a, σ1) := symE σ x; let (b, σ2) := symE σ1 y; (.div a b, σ2)
  | .sum _ | .ksum _ _ | .bound | .bound2 => (.lit 0, σ)


/-- The symbolic state describes the context: locals, cached cells, path
facts, the change of the linear form since s0, and the form A, whose value
is the invariant's left side at s0 (linVal L s0 + k). -/
structure Good (L : Lin) (k : Int) (A : Form) (s0 : Store) (σ : Sym) (ρ : Nat → Nat) (c : Ctx) : Prop where
  locs : ∀ i, evalT ρ c.args (σ.locs i) = some (c.locs i)
  locsB : ∀ i, (σ.locs i).lt σ.next = true
  cache : ∀ x ∈ σ.cache, ∃ a b, evalT ρ c.args x.1.2.1 = some a ∧ evalT ρ c.args x.1.2.2 = some b ∧
    evalT ρ c.args x.2 = some (c.store.get (x.1.1, a, b))
  cacheB : ∀ x ∈ σ.cache, x.1.2.1.lt σ.next = true ∧ x.1.2.2.lt σ.next = true ∧ x.2.lt σ.next = true
  deltaB : ∀ d ∈ σ.delta, d.2.lt σ.next = true
  deltaE : ∀ d ∈ σ.delta, (evalT ρ c.args d.2).isSome
  delta : linVal L c.store - linVal L s0 = dsum ρ c.args σ.delta
  factsB : ∀ f ∈ σ.facts, f.lt σ.next
  factsV : ∀ f ∈ σ.facts, formVal ρ c.args f ≤ 0
  aB : A.lt σ.next
  aV : formVal ρ c.args A = linVal L s0 + k

theorem dsum_agree {ρ ρ' : Nat → Nat} (args : Nat → Nat) (n : Nat) (hρ : ∀ k < n, ρ' k = ρ k) :
    ∀ ds : List (Int × T), (∀ d ∈ ds, d.2.lt n = true) → dsum ρ' args ds = dsum ρ args ds
  | [], _ => rfl
  | (k, t) :: r, h => by
    simp only [dsum]
    rw [evalT_agree args n hρ t (h (k, t) (by simp)), dsum_agree args n hρ r (fun d hd => h d (by simp [hd]))]

theorem Good.extend {L k A s0 σ ρ c} (g : Good L k A s0 σ ρ c) (ρ' : Nat → Nat) (hρ : ∀ j < σ.next, ρ' j = ρ j) :
    Good L k A s0 σ ρ' c where
  locs i := by rw [evalT_agree _ _ hρ _ (g.locsB i)]; exact g.locs i
  locsB := g.locsB
  cache x hx := by
    have hb := g.cacheB x hx
    rw [evalT_agree _ _ hρ _ hb.1, evalT_agree _ _ hρ _ hb.2.1, evalT_agree _ _ hρ _ hb.2.2]
    exact g.cache x hx
  cacheB := g.cacheB
  deltaB := g.deltaB
  deltaE d hd := by rw [evalT_agree _ _ hρ _ (g.deltaB d hd)]; exact g.deltaE d hd
  delta := by rw [dsum_agree _ _ hρ _ g.deltaB]; exact g.delta
  factsB := g.factsB
  factsV f hf := by rw [formVal_agree _ _ hρ f (g.factsB f hf)]; exact g.factsV f hf
  aB := g.aB
  aV := by rw [formVal_agree _ _ hρ A g.aB]; exact g.aV

/-- A new symbol bound: everything stays below the larger bound. -/
theorem Good.bump {L k A s0 σ ρ c} (g : Good L k A s0 σ ρ c) (σ' : Sym) (hn : σ.next ≤ σ'.next)
    (hl : σ'.locs = σ.locs) (hc : σ'.cache = σ.cache) (hd : σ'.delta = σ.delta) (hf : σ'.facts = σ.facts) :
    Good L k A s0 σ' ρ c where
  locs i := by rw [hl]; exact g.locs i
  locsB i := by rw [hl]; exact T.lt_mono hn _ (g.locsB i)
  cache x hx := g.cache x (hc ▸ hx)
  cacheB x hx := by
    have h3 := g.cacheB x (hc ▸ hx)
    exact ⟨T.lt_mono hn _ h3.1, T.lt_mono hn _ h3.2.1, T.lt_mono hn _ h3.2.2⟩
  deltaB d hx := T.lt_mono hn _ (g.deltaB d (hd ▸ hx))
  deltaE d hx := g.deltaE d (hd ▸ hx)
  delta := by rw [hd]; exact g.delta
  factsB f hx := Form.lt_mono hn (g.factsB f (hf ▸ hx))
  factsV f hx := g.factsV f (hf ▸ hx)
  aB := Form.lt_mono hn g.aB
  aV := g.aV

/-- What evaluating symbolically keeps. -/
structure SymOk (L : Lin) (k : Int) (A : Form) (s0 : Store) (σ σ' : Sym) (ρ ρ' : Nat → Nat) (c : Ctx) : Prop where
  good : Good L k A s0 σ' ρ' c
  agree : ∀ j < σ.next, ρ' j = ρ j
  next : σ.next ≤ σ'.next
  locs : σ'.locs = σ.locs
  delta : σ'.delta = σ.delta

theorem SymOk.refl {L k A s0 σ ρ c} (g : Good L k A s0 σ ρ c) : SymOk L k A s0 σ σ ρ ρ c :=
  ⟨g, fun _ _ => rfl, Nat.le_refl _, rfl, rfl⟩

theorem SymOk.trans {L k A s0 σ1 σ2 σ3 ρ1 ρ2 ρ3 c} (h1 : SymOk L k A s0 σ1 σ2 ρ1 ρ2 c)
    (h2 : SymOk L k A s0 σ2 σ3 ρ2 ρ3 c) : SymOk L k A s0 σ1 σ3 ρ1 ρ3 c :=
  ⟨h2.good, fun j hj => by rw [h2.agree j (Nat.lt_of_lt_of_le hj h1.next), h1.agree j hj],
   Nat.le_trans h1.next h2.next, by rw [h2.locs, h1.locs], by rw [h2.delta, h1.delta]⟩

theorem readCell_ok {L k A s0 σ ρ c} (g : Good L k A s0 σ ρ c) (st : Nat) (a b : T) (x y : Nat)
    (ha : evalT ρ c.args a = some x) (hb : evalT ρ c.args b = some y)
    (hal : a.lt σ.next = true) (hbl : b.lt σ.next = true) :
    ∃ ρ', SymOk L k A s0 σ (readCell σ st a b).2 ρ ρ' c ∧
      evalT ρ' c.args (readCell σ st a b).1 = some (c.store.get (st, x, y)) ∧
      (readCell σ st a b).1.lt (readCell σ st a b).2.next = true ∧
      (readCell σ st a b).2.facts = σ.facts := by
  unfold readCell
  split
  · rename_i v hv
    have hm := lookupCache_mem σ.cache hv
    obtain ⟨a', b', ha', hb', hv'⟩ := g.cache _ hm
    simp only at ha' hb' hv'
    rw [ha] at ha'; rw [hb] at hb'
    cases ha'; cases hb'
    exact ⟨ρ, SymOk.refl g, hv', (g.cacheB _ hm).2.2, rfl⟩
  · let ρ' := upd ρ σ.next (c.store.get (st, x, y))
    have hρ : ∀ j < σ.next, ρ' j = ρ j := by intro j hj; simp [ρ', upd, Nat.ne_of_lt hj]
    have g' := (g.extend ρ' hρ).bump { σ with next := σ.next + 1 } (Nat.le_succ _) rfl rfl rfl rfl
    refine ⟨ρ', ⟨?_, hρ, Nat.le_succ _, rfl, rfl⟩, by simp [evalT, ρ', upd], by simp [T.lt], rfl⟩
    refine { g' with cache := ?_, cacheB := ?_ }
    · intro z hz
      simp only [List.mem_cons] at hz
      rcases hz with rfl | hz
      · refine ⟨x, y, ?_, ?_, by simp [evalT, ρ', upd]⟩
        · rw [evalT_agree _ _ hρ _ hal]; exact ha
        · rw [evalT_agree _ _ hρ _ hbl]; exact hb
      · exact g'.cache z hz
    · intro z hz
      simp only [List.mem_cons] at hz
      rcases hz with rfl | hz
      · exact ⟨T.lt_mono (Nat.le_succ _) _ hal, T.lt_mono (Nat.le_succ _) _ hbl, by simp [T.lt]⟩
      · exact g'.cacheB z hz

theorem bin_ok {ρ args} {a b : T} {x y : Nat} (ha : evalT ρ args a = some x) (hb : evalT ρ args b = some y) :
    (evalT ρ args (.add a b) = if x + y < W256 then some (x + y) else none) ∧
    (evalT ρ args (.sub a b) = if y ≤ x then some (x - y) else none) ∧
    (evalT ρ args (.mul a b) = if x * y < W256 then some (x * y) else none) ∧
    (evalT ρ args (.div a b) = if y = 0 then none else some (x / y)) := by
  simp [evalT, ha, hb]

theorem symE_ok {L k A s0 ρ c} : ∀ (e : Expr) (σ : Sym) (v : Nat), Good L k A s0 σ ρ c → c.eval e = .ok v →
    ∃ ρ', SymOk L k A s0 σ (symE σ e).2 ρ ρ' c ∧ evalT ρ' c.args (symE σ e).1 = some v ∧
      (symE σ e).1.lt (symE σ e).2.next = true
  | .lit w, σ, v, g, h => by
    simp only [Ctx.eval, evalE, Except.ok.injEq] at h; subst h
    exact ⟨ρ, SymOk.refl g, rfl, rfl⟩
  | .arg i, σ, v, g, h => by
    simp only [Ctx.eval, evalE, Except.ok.injEq] at h; subst h
    exact ⟨ρ, SymOk.refl g, rfl, rfl⟩
  | .loc i, σ, v, g, h => by
    simp only [Ctx.eval, evalE, Except.ok.injEq] at h; subst h
    exact ⟨ρ, SymOk.refl g, g.locs i, g.locsB i⟩
  | .cell st k0 k1, σ, v, g, h => by
    simp only [Ctx.eval, evalE, bind_ok, Except.ok.injEq] at h
    obtain ⟨x, hx, y, hy, rfl⟩ := h
    obtain ⟨ρ1, o1, e1, l1⟩ := symE_ok k0 σ x g hx
    obtain ⟨ρ2, o2, e2, l2⟩ := symE_ok k1 _ y o1.good hy
    have e1' : evalT ρ2 c.args (symE σ k0).1 = some x := by rw [evalT_agree _ _ o2.agree _ l1]; exact e1
    obtain ⟨ρ3, o3, e3, l3, _⟩ := readCell_ok o2.good st _ _ x y e1' e2 (T.lt_mono o2.next _ l1) l2
    exact ⟨ρ3, o1.trans (o2.trans o3), e3, l3⟩
  | .sum _, σ, v, g, h | .ksum _ _, σ, v, g, h | .bound, σ, v, g, h | .bound2, σ, v, g, h => by
    simp only [Ctx.eval, evalE, Except.ok.injEq] at h; subst h
    exact ⟨ρ, SymOk.refl g, rfl, rfl⟩
  | .add p q, σ, v, g, h | .sub p q, σ, v, g, h | .mul p q, σ, v, g, h | .div p q, σ, v, g, h => by
    simp only [Ctx.eval, evalE, bind_ok] at h
    obtain ⟨x, hx, y, hy, h⟩ := h
    obtain ⟨ρ1, o1, e1, l1⟩ := symE_ok p σ x g hx
    obtain ⟨ρ2, o2, e2, l2⟩ := symE_ok q _ y o1.good hy
    have e1' : evalT ρ2 c.args (symE σ p).1 = some x := by rw [evalT_agree _ _ o2.agree _ l1]; exact e1
    have hb := bin_ok e1' e2
    refine ⟨ρ2, o1.trans o2, ?_, ?_⟩
    all_goals simp only [symE, T.lt, Bool.and_eq_true]
    all_goals first
      | (simp only [hb]; split at h <;> simp_all)
      | exact ⟨T.lt_mono o2.next _ l1, l2⟩

/-! Path facts from conditions that held. -/

def negF (f : Form) : Form := (-f.1, f.2.map fun (c, t) => (-c, t))
def addF (f g : Form) : Form := (f.1 + g.1, f.2 ++ g.2)

theorem formVal_neg (ρ args : Nat → Nat) (f : Form) : formVal ρ args (negF f) = - formVal ρ args f := by
  simp only [formVal, negF, wsum_neg]; omega

theorem formVal_add (ρ args : Nat → Nat) (f g : Form) : formVal ρ args (addF f g) = formVal ρ args f + formVal ρ args g := by
  simp only [formVal, addF, wsum_append]; omega

theorem negF_lt {n : Nat} {f : Form} (h : f.lt n) : (negF f).lt n := by
  intro x hx
  simp only [negF, List.mem_map] at hx
  obtain ⟨y, hy, rfl⟩ := hx
  exact h y hy

theorem addF_lt {n : Nat} {f g : Form} (hf : f.lt n) (hg : g.lt n) : (addF f g).lt n := by
  intro x hx
  simp only [addF, List.mem_append] at hx
  rcases hx with hx | hx
  · exact hf x hx
  · exact hg x hx

/-- a - b as a form. -/
def diffF (a b : T) : Form := addF (linT a) (negF (linT b))

def factOf (op : Cmp) (a b : T) : List Form :=
  match op with
  | .le => [diffF a b]
  | .lt => [addF (diffF a b) (1, [])]
  | .ge => [diffF b a]
  | .gt => [addF (diffF b a) (1, [])]
  | .eq => [diffF a b, diffF b a]
  | .ne => []

theorem linT_lt {n : Nat} : ∀ t : T, t.lt n = true → Form.lt n (linT t)
  | .lit _, _ => by intro x hx; simp [linT] at hx
  | .arg i, _ => by intro x hx; simp [linT] at hx; subst hx; rfl
  | .sym j, h => by intro x hx; simp [linT] at hx; subst hx; exact h
  | .add a b, h => by
    simp only [T.lt, Bool.and_eq_true] at h
    intro x hx; simp only [linT, List.mem_append] at hx
    rcases hx with hx | hx
    · exact linT_lt a h.1 x hx
    · exact linT_lt b h.2 x hx
  | .sub a b, h => by
    simp only [T.lt, Bool.and_eq_true] at h
    intro x hx; simp only [linT, List.mem_append, List.mem_map] at hx
    rcases hx with hx | ⟨y, hy, rfl⟩
    · exact linT_lt a h.1 x hx
    · exact linT_lt b h.2 y hy
  | .mul a b, h => by
    match b with
    | .lit c =>
      simp only [T.lt, Bool.and_eq_true] at h
      intro x hx; simp only [linT, scaleL, List.mem_map] at hx
      obtain ⟨y, hy, rfl⟩ := hx
      exact linT_lt a h.1 y hy
    | .arg _ | .sym _ | .add _ _ | .sub _ _ | .mul _ _ | .div _ _ =>
      intro x hx; simp [linT] at hx; subst hx; exact h
  | .div a b, h => by intro x hx; simp [linT] at hx; subst hx; exact h

theorem linT_formVal (ρ args : Nat → Nat) (t : T) (v : Nat) (h : evalT ρ args t = some v) :
    formVal ρ args (linT t) = v := by
  simp only [formVal]; exact (linT_val ρ args t v h).symm

theorem factOf_ok (ρ args : Nat → Nat) (n : Nat) (op : Cmp) (a b : T) (x y : Nat)
    (ha : evalT ρ args a = some x) (hb : evalT ρ args b = some y) (hal : a.lt n = true) (hbl : b.lt n = true)
    (hh : op.holds x y = true) : ∀ f ∈ factOf op a b, f.lt n ∧ formVal ρ args f ≤ 0 := by
  have va := linT_formVal ρ args a x ha
  have vb := linT_formVal ρ args b y hb
  have dab : formVal ρ args (diffF a b) = x - y := by simp only [diffF, formVal_add, formVal_neg, va, vb]; omega
  have dba : formVal ρ args (diffF b a) = y - x := by simp only [diffF, formVal_add, formVal_neg, va, vb]; omega
  have lab : (diffF a b).lt n := addF_lt (linT_lt a hal) (negF_lt (linT_lt b hbl))
  have lba : (diffF b a).lt n := addF_lt (linT_lt b hbl) (negF_lt (linT_lt a hal))
  have one : Form.lt n ((1 : Int), ([] : List (Int × T))) := by intro x hx; simp at hx
  have v1 : formVal ρ args ((1 : Int), ([] : List (Int × T))) = 1 := by simp [formVal, wsum]
  intro f hf
  cases op <;> simp only [factOf, List.mem_cons, List.mem_singleton, List.not_mem_nil, or_false] at hf <;>
    simp only [Cmp.holds, decide_eq_true_eq] at hh
  · subst hf; exact ⟨lab, by rw [dab]; omega⟩
  · subst hf; exact ⟨addF_lt lab one, by rw [formVal_add, dab, v1]; omega⟩
  · subst hf; exact ⟨lba, by rw [dba]; omega⟩
  · subst hf; exact ⟨addF_lt lba one, by rw [formVal_add, dba, v1]; omega⟩
  · rcases hf with rfl | rfl
    · exact ⟨lab, by rw [dab]; omega⟩
    · exact ⟨lba, by rw [dba]; omega⟩

/-- A subtraction that evaluated did not underflow: b - a <= 0 for every
sub a b inside a term that evaluated. -/
def subFacts : T → List Form
  | .sub a b => diffF b a :: (subFacts a ++ subFacts b)
  | .add a b | .mul a b | .div a b => subFacts a ++ subFacts b
  | _ => []

theorem subFacts_ok (ρ args : Nat → Nat) (n : Nat) : ∀ (t : T) (v : Nat), evalT ρ args t = some v → t.lt n = true →
    ∀ f ∈ subFacts t, f.lt n ∧ formVal ρ args f ≤ 0
  | .lit _, _, _, _, f, hf | .arg _, _, _, _, f, hf | .sym _, _, _, _, f, hf => by simp [subFacts] at hf
  | .sub a b, v, h, hl, f, hf => by
    simp only [evalT, Option.bind_eq_some_iff] at h
    obtain ⟨x, hx, y, hy, h⟩ := h
    simp only [T.lt, Bool.and_eq_true] at hl
    simp only [subFacts, List.mem_cons, List.mem_append] at hf
    rcases hf with rfl | hf | hf
    · refine ⟨addF_lt (linT_lt b hl.2) (negF_lt (linT_lt a hl.1)), ?_⟩
      split at h
      · rename_i hle
        simp only [diffF, formVal_add, formVal_neg, linT_formVal ρ args a x hx, linT_formVal ρ args b y hy]; omega
      · cases h
    · exact subFacts_ok ρ args n a x hx hl.1 f hf
    · exact subFacts_ok ρ args n b y hy hl.2 f hf
  | .add a b, v, h, hl, f, hf | .mul a b, v, h, hl, f, hf | .div a b, v, h, hl, f, hf => by
    simp only [evalT, Option.bind_eq_some_iff] at h
    obtain ⟨x, hx, y, hy, _⟩ := h
    simp only [T.lt, Bool.and_eq_true] at hl
    simp only [subFacts, List.mem_append] at hf
    rcases hf with hf | hf
    · exact subFacts_ok ρ args n a x hx hl.1 f hf
    · exact subFacts_ok ρ args n b y hy hl.2 f hf

def condSym (σ : Sym) : List Atom → Sym
  | [] => σ
  | a :: r =>
    let x := symE σ a.l
    let y := symE x.2 a.r
    condSym { y.2 with facts := factOf a.op x.1 y.1 ++ subFacts x.1 ++ subFacts y.1 ++ y.2.facts } r

theorem evalCond_true {c : Ctx} {a : Atom} {r : List Atom} (h : evalCond c (a :: r) = .ok true) :
    ∃ x y, c.eval a.l = .ok x ∧ c.eval a.r = .ok y ∧ a.op.holds x y = true ∧ evalCond c r = .ok true := by
  simp only [evalCond, bind_ok] at h
  obtain ⟨x, hx, y, hy, h⟩ := h
  refine ⟨x, y, hx, hy, ?_⟩
  split at h
  · exact ⟨by assumption, h⟩
  · simp at h

theorem condSym_ok {L k A s0 c} : ∀ (cs : List Atom) (σ : Sym) (ρ : Nat → Nat), Good L k A s0 σ ρ c →
    evalCond c cs = .ok true → ∃ ρ', SymOk L k A s0 σ (condSym σ cs) ρ ρ' c
  | [], σ, ρ, g, _ => ⟨ρ, SymOk.refl g⟩
  | a :: r, σ, ρ, g, h => by
    obtain ⟨x, y, hx, hy, hh, hr⟩ := evalCond_true h
    obtain ⟨ρ1, o1, e1, l1⟩ := symE_ok a.l σ x g hx
    obtain ⟨ρ2, o2, e2, l2⟩ := symE_ok a.r _ y o1.good hy
    have e1' := (evalT_agree _ _ o2.agree _ l1).trans e1
    have l1' := T.lt_mono o2.next _ l1
    have fo := factOf_ok ρ2 c.args _ a.op _ _ x y e1' e2 l1' l2 hh
    have g2 := o2.good
    have s1 := subFacts_ok ρ2 c.args _ _ x e1' l1'
    have s2 := subFacts_ok ρ2 c.args _ _ y e2 l2
    have g3 : Good L k A s0 { (symE (symE σ a.l).2 a.r).2 with
        facts := factOf a.op (symE σ a.l).1 (symE (symE σ a.l).2 a.r).1 ++ subFacts (symE σ a.l).1 ++
          subFacts (symE (symE σ a.l).2 a.r).1 ++ (symE (symE σ a.l).2 a.r).2.facts } ρ2 c :=
      { g2 with
        factsB := fun f hf => by
          simp only [List.mem_append] at hf
          rcases hf with ((hf | hf) | hf) | hf
          · exact (fo f hf).1
          · exact (s1 f hf).1
          · exact (s2 f hf).1
          · exact g2.factsB f hf
        factsV := fun f hf => by
          simp only [List.mem_append] at hf
          rcases hf with ((hf | hf) | hf) | hf
          · exact (fo f hf).2
          · exact (s1 f hf).2
          · exact (s2 f hf).2
          · exact g2.factsV f hf }
    obtain ⟨ρ3, o3⟩ := condSym_ok r _ ρ2 g3 hr
    exact ⟨ρ3, o1.trans (o2.trans (SymOk.trans (⟨g3, fun _ _ => rfl, Nat.le_refl _, rfl, rfl⟩ :
      SymOk L k A s0 (symE (symE σ a.l).2 a.r).2 _ ρ2 ρ2 c) o3))⟩

/-! The final test of a path. -/

/-- f's value is at most 0: constant and grouped coefficients non-positive. -/
def nonpos (f : Form) : Bool :=
  decide (f.1 ≤ 0) && (groupL f.2.length f.2).all fun x => decide (x.1 ≤ 0)

theorem nonpos_sound (ρ args : Nat → Nat) (f : Form) (h : nonpos f = true) : formVal ρ args f ≤ 0 := by
  simp only [nonpos, Bool.and_eq_true, decide_eq_true_eq] at h
  have := wsum_nonpos (atomVal ρ args) (fun t => by simp [atomVal]) _ h.2
  rw [wsum_group] at this
  simp only [formVal]; omega

/-- For <=: the form after the path, A plus the change, is at most 0, shown
by subtracting A (at most 0 by the invariant before the op) and/or one path
fact (at most 0) and finding a non-positive remainder. -/
def certOk (A : Form) (facts : List Form) (delta : List (Int × T)) : Bool :=
  let F := addF A (normD delta)
  let G := addF F (negF A)
  nonpos F || nonpos G || facts.any (fun f => nonpos (addF F (negF f)) || nonpos (addF G (negF f)))

theorem certOk_sound (ρ args : Nat → Nat) (A : Form) (facts : List Form) (ds : List (Int × T))
    (hA : formVal ρ args A ≤ 0) (hf : ∀ f ∈ facts, formVal ρ args f ≤ 0)
    (he : ∀ d ∈ ds, (evalT ρ args d.2).isSome) (h : certOk A facts ds = true) :
    formVal ρ args A + dsum ρ args ds ≤ 0 := by
  have hd : formVal ρ args (normD ds) = dsum ρ args ds := by rw [dsum_norm ρ args ds he]; rfl
  simp only [certOk, Bool.or_eq_true, List.any_eq_true] at h
  rcases h with (h | h) | ⟨f, hm, h | h⟩
  · have := nonpos_sound ρ args _ h; simp only [formVal_add, hd] at this; omega
  · have := nonpos_sound ρ args _ h; simp only [formVal_add, formVal_neg, hd] at this; omega
  · have := nonpos_sound ρ args _ h; have := hf f hm; simp only [formVal_add, formVal_neg, hd] at *; omega
  · have := nonpos_sound ρ args _ h; have := hf f hm; simp only [formVal_add, formVal_neg, hd] at *; omega

/-- G is at most 0: directly, or less one path fact. -/
def certLe (G : Form) (facts : List Form) : Bool :=
  nonpos G || facts.any (fun f => nonpos (addF G (negF f))) ||
    facts.any (fun f => facts.any (fun g => nonpos (addF (addF G (negF f)) (negF g))))

theorem certLe_sound (ρ args : Nat → Nat) (G : Form) (facts : List Form)
    (hf : ∀ f ∈ facts, formVal ρ args f ≤ 0) (h : certLe G facts = true) : formVal ρ args G ≤ 0 := by
  simp only [certLe, Bool.or_eq_true, List.any_eq_true] at h
  rcases h with (h | ⟨f, hm, h⟩) | ⟨f, hm, g, hg, h⟩
  · exact nonpos_sound ρ args _ h
  · have := nonpos_sound ρ args _ h; have := hf f hm; simp only [formVal_add, formVal_neg] at *; omega
  · have := nonpos_sound ρ args _ h; have := hf f hm; have := hf g hg
    simp only [formVal_add, formVal_neg] at *; omega

/-- For ==: the change is at most 0 and at least 0, each shown directly or
from one path fact (a require's == gives both directions). -/
def eqOk (facts : List Form) (delta : List (Int × T)) : Bool :=
  certLe (normD delta) facts && certLe (negF (normD delta)) facts

theorem eqOk_sound (ρ args : Nat → Nat) (facts : List Form) (ds : List (Int × T))
    (hf : ∀ f ∈ facts, formVal ρ args f ≤ 0) (he : ∀ d ∈ ds, (evalT ρ args d.2).isSome)
    (h : eqOk facts ds = true) : dsum ρ args ds = 0 := by
  have hd : formVal ρ args (normD ds) = dsum ρ args ds := by rw [dsum_norm ρ args ds he]; rfl
  simp only [eqOk, Bool.and_eq_true] at h
  have h1 := certLe_sound ρ args _ facts hf h.1
  have h2 := certLe_sound ρ args _ facts hf h.2
  rw [formVal_neg] at h2
  omega

/-- The negated comparison. -/
def Cmp.neg : Cmp → Cmp
  | .le => .gt | .lt => .ge | .ge => .lt | .gt => .le | .eq => .ne | .ne => .eq

theorem Cmp.holds_neg (op : Cmp) (x y : Nat) (h : op.holds x y = false) : op.neg.holds x y = true := by
  cases op <;> simp_all [Cmp.holds, Cmp.neg] <;> omega

/-- The facts an else branch may use: the negation of a one-atom condition. -/
def elseSym (σ : Sym) : List Atom → Sym
  | [a] => condSym σ [⟨a.op.neg, a.l, a.r⟩]
  | _ => σ

theorem elseSym_ok {L k A s0 c} (cs : List Atom) (σ : Sym) (ρ : Nat → Nat) (g : Good L k A s0 σ ρ c)
    (h : evalCond c cs = .ok false) : ∃ ρ', SymOk L k A s0 σ (elseSym σ cs) ρ ρ' c := by
  match cs, h with
  | [a], h =>
    simp only [elseSym]
    apply condSym_ok _ σ ρ g
    simp only [evalCond, bind_ok] at h
    obtain ⟨x, hx, y, hy, h⟩ := h
    have hn : a.op.holds x y = false := by
      cases hh : a.op.holds x y
      · rfl
      · simp [hh, evalCond] at h
    simp only [evalCond, bind_ok]
    exact ⟨x, hx, y, hy, by simp [Cmp.holds_neg _ _ _ hn]⟩
  | [], h => exact ⟨ρ, SymOk.refl g⟩
  | _ :: _ :: _, h => exact ⟨ρ, SymOk.refl g⟩

/-! The checker. -/

def updT (f : Nat → T) (i : Nat) (t : T) : Nat → T := fun j => if j = i then t else f j

def newVal (aop : AOp) (cur e : T) : T :=
  match aop with
  | .set => e
  | .add => .add cur e
  | .sub => .sub cur e

/-- Every path of the body, from symbolic state σ, passes (fuel bounds the
statements processed; out of fuel fails). le: the invariant is a <= one
(form A), else an equality kept exactly. -/
def chk (L : Lin) (A : Form) (le up : Bool) : Nat → List Stmt → Sym → Bool
  | 0, _, _ => false
  | _ + 1, [], σ => if le then certOk A σ.facts σ.delta
    else if up then certLe (negF (normD σ.delta)) σ.facts else eqOk σ.facts σ.delta
  | n + 1, .require cs _ :: rest, σ => chk L A le up n rest (condSym σ cs)
  | n + 1, .letL i e :: rest, σ =>
    let r := symE σ e
    chk L A le up n rest { r.2 with locs := updT r.2.locs i r.1 }
  | n + 1, .assign st k0 k1 aop e :: rest, σ =>
    let r1 := symE σ e
    let r2 := symE r1.2 k0
    let r3 := symE r2.2 k1
    let r4 := readCell r3.2 st r2.1 r3.1
    let tn := newVal aop r4.1 r1.1
    let co := coefOf L st
    (!(scalarIn L st) || (r2.1 == .lit 0 && r3.1 == .lit 0)) &&
    chk L A le up n rest { r4.2 with
      cache := ((st, r2.1, r3.1), tn) :: r4.2.cache.filter (fun x => x.1.1 != st)
      delta := (co, tn) :: (-co, r4.1) :: r4.2.delta }
  | n + 1, .ite cs t f :: rest, σ => chk L A le up n (t ++ rest) (condSym σ cs) && chk L A le up n (f ++ rest) (elseSym σ cs)
  | _ + 1, .forIn _ _ _ :: _, _ => false
  | _ + 1, .walk _ _ _ _ _ :: _, _ => false

theorem execB_append (u : Nat → Bool) : ∀ (a b : List Stmt) (c : Ctx),
    execB u (a ++ b) c = (execB u a c >>= execB u b)
  | [], b, c => by simp [execB, bind, Except.bind]
  | s :: r, b, c => by
    simp only [List.cons_append, execB]
    cases execS u s c with
    | error e => simp [bind, Except.bind]
    | ok c1 => simp only [bind, Except.bind]; exact execB_append u r b c1

theorem chk_sound (L : Lin) (k : Int) (A : Form) (le up : Bool) (u : Nat → Bool) (s0 : Store) :
    ∀ (n : Nat) (ss : List Stmt) (σ : Sym) (ρ : Nat → Nat) (c c' : Ctx),
      Good L k A s0 σ ρ c → chk L A le up n ss σ = true → execB u ss c = .ok c' →
      (le = false → up = false → linVal L c'.store = linVal L s0) ∧
      (le = false → up = true → linVal L s0 ≤ linVal L c'.store) ∧
      (le = true → linVal L s0 + k ≤ 0 → linVal L c'.store + k ≤ 0)
  | 0, _, _, _, _, _, _, h, _ => by simp [chk] at h
  | n + 1, [], σ, ρ, c, c', g, h, he => by
    simp only [execB, Except.ok.injEq] at he; subst he
    have hd := g.delta
    cases le
    · cases up
      · simp only [chk, Bool.false_eq_true, ↓reduceIte] at h
        have := eqOk_sound ρ c.args σ.facts σ.delta g.factsV g.deltaE h
        exact ⟨fun _ _ => by omega, fun _ h => absurd h (by simp), fun h => absurd h (by simp)⟩
      · simp only [chk, Bool.false_eq_true, ↓reduceIte] at h
        have h1 := certLe_sound ρ c.args _ σ.facts g.factsV h
        have hd2 : formVal ρ c.args (normD σ.delta) = dsum ρ c.args σ.delta := by rw [dsum_norm ρ c.args σ.delta g.deltaE]; rfl
        rw [formVal_neg, hd2] at h1
        exact ⟨fun _ h => absurd h (by simp), fun _ _ => by omega, fun h => absurd h (by simp)⟩
    · simp only [chk, ↓reduceIte] at h
      refine ⟨fun h => absurd h (by simp), fun h => absurd h (by simp), fun _ hpre => ?_⟩
      have := certOk_sound ρ c.args A σ.facts σ.delta (by rw [g.aV]; exact hpre) g.factsV g.deltaE h
      rw [g.aV] at this; omega
  | n + 1, .require cs nm :: rest, σ, ρ, c, c', g, h, he => by
    simp only [chk] at h
    simp only [execB, execS, bind_ok] at he
    obtain ⟨c1, ⟨b, hb0, hb⟩, he⟩ := he
    cases b <;> simp at hb
    subst hb
    obtain ⟨ρ', o⟩ := condSym_ok cs σ ρ g hb0
    exact chk_sound L k A le up u s0 n rest _ ρ' c c' o.good h he
  | n + 1, .letL i e :: rest, σ, ρ, c, c', g, h, he => by
    simp only [chk] at h
    simp only [execB, execS, bind_ok] at he
    obtain ⟨c1, ⟨v, hv, hc1⟩, he⟩ := he
    simp only [Except.ok.injEq] at hc1; subst hc1
    obtain ⟨ρ', o, ev, lt⟩ := symE_ok e σ v g hv
    have g' := o.good
    refine chk_sound L k A le up u s0 n rest _ ρ' _ c' ?_ h he
    exact { g' with
      locs := fun j => by
        simp only [updT, upd]; split
        · exact ev
        · exact g'.locs j
      locsB := fun j => by
        simp only [updT]; split
        · exact lt
        · exact g'.locsB j }
  | n + 1, .assign st k0 k1 aop e :: rest, σ, ρ, c, c', g, h, he => by
    simp only [chk, Bool.and_eq_true] at h
    obtain ⟨hsc, h⟩ := h
    simp only [execB, execS, bind_ok] at he
    obtain ⟨c1, hc1, he⟩ := he
    obtain ⟨v, a, b, nv, hv, ha, hb, hnv, _, rfl⟩ := assignStep_ok hc1
    obtain ⟨ρ1, o1, e1, l1⟩ := symE_ok e σ v g hv
    obtain ⟨ρ2, o2, e2, l2⟩ := symE_ok k0 _ a o1.good ha
    obtain ⟨ρ3, o3, e3, l3⟩ := symE_ok k1 _ b o2.good hb
    have e2' := (evalT_agree _ _ o3.agree _ l2).trans e2
    obtain ⟨ρ4, o4, e4, l4, _⟩ := readCell_ok o3.good st _ _ a b e2' e3 (T.lt_mono o3.next _ l2) l3
    have g4 := o4.good
    have n12 := o2.next; have n23 := o3.next; have n34 := o4.next
    have e1' : evalT ρ4 c.args (symE σ e).1 = some v := by
      rw [evalT_agree _ _ (o2.trans (o3.trans o4)).agree _ l1]; exact e1
    have e2'' : evalT ρ4 c.args (symE (symE σ e).2 k0).1 = some a := by
      rw [evalT_agree _ _ (o3.trans o4).agree _ l2]; exact e2
    have e3' : evalT ρ4 c.args (symE (symE (symE σ e).2 k0).2 k1).1 = some b := by
      rw [evalT_agree _ _ o4.agree _ l3]; exact e3
    have hcur := e4
    have hnew : evalT ρ4 c.args (newVal aop (readCell (symE (symE (symE σ e).2 k0).2 k1).2 st
        (symE (symE σ e).2 k0).1 (symE (symE (symE σ e).2 k0).2 k1).1).1 (symE σ e).1) = some nv := by
      cases aop <;> simp only [AOp.apply] at hnv
      · simp only [Except.ok.injEq] at hnv; subst hnv; exact e1'
      · split at hnv
        · simp only [Except.ok.injEq] at hnv; subst hnv; simp [newVal, evalT, hcur, e1', *]
        · cases hnv
      · split at hnv
        · simp only [Except.ok.injEq] at hnv; subst hnv; simp [newVal, evalT, hcur, e1', *]
        · cases hnv
    have lnew : (newVal aop (readCell (symE (symE (symE σ e).2 k0).2 k1).2 st
        (symE (symE σ e).2 k0).1 (symE (symE (symE σ e).2 k0).2 k1).1).1 (symE σ e).1).lt
        (readCell (symE (symE (symE σ e).2 k0).2 k1).2 st (symE (symE σ e).2 k0).1
          (symE (symE (symE σ e).2 k0).2 k1).1).2.next = true := by
      have l1' := T.lt_mono (Nat.le_trans n12 (Nat.le_trans n23 n34)) _ l1
      cases aop <;> simp only [newVal, T.lt, Bool.and_eq_true] <;> simp_all
    have hkey : scalarIn L st = true → a = 0 ∧ b = 0 := by
      intro hs
      simp only [hs, Bool.not_true, Bool.false_or, Bool.and_eq_true, beq_iff_eq] at hsc
      rw [hsc.1] at e2''; rw [hsc.2] at e3'
      simp only [evalT, Option.some.injEq] at e2'' e3'
      exact ⟨e2''.symm, e3'.symm⟩
    refine chk_sound L k A le up u s0 n rest _ ρ4 _ c' ?_ h he
    exact { g4 with
      cache := fun x hx => by
        simp only [List.mem_cons, List.mem_filter, bne_iff_ne, ne_eq] at hx
        rcases hx with rfl | ⟨hx, hst⟩
        · exact ⟨a, b, e2'', e3', by simp [Store.get_set, hnew]⟩
        · obtain ⟨a', b', ha', hb', hv'⟩ := g4.cache x hx
          refine ⟨a', b', ha', hb', ?_⟩
          have : (x.1.1, a', b') ≠ (st, a, b) := by intro he; cases he; exact hst rfl
          simp [Store.get_set, this, hv']
      cacheB := fun x hx => by
        simp only [List.mem_cons, List.mem_filter] at hx
        rcases hx with rfl | ⟨hx, _⟩
        · exact ⟨T.lt_mono (Nat.le_trans n23 n34) _ l2, T.lt_mono n34 _ l3, lnew⟩
        · exact g4.cacheB x hx
      deltaB := fun d hd => by
        simp only [List.mem_cons] at hd
        rcases hd with rfl | rfl | hd
        · exact lnew
        · exact l4
        · exact g4.deltaB d hd
      deltaE := fun d hd => by
        simp only [List.mem_cons] at hd
        rcases hd with rfl | rfl | hd
        · simp [hnew]
        · simp [hcur]
        · exact g4.deltaE d hd
      delta := by
        simp only [dsum, hnew, hcur, Option.getD_some]
        rw [linVal_set _ _ _ _ _ L hkey]
        have := g4.delta
        simp only [Int.mul_sub, Int.neg_mul] at this ⊢; omega }
  | n + 1, .ite cs t f :: rest, σ, ρ, c, c', g, h, he => by
    simp only [chk, Bool.and_eq_true] at h
    simp only [execB, execS, bind_ok] at he
    obtain ⟨c1, ⟨b, hb0, hb⟩, he⟩ := he
    cases b
    · simp only [Bool.false_eq_true, ↓reduceIte] at hb
      obtain ⟨ρ', o⟩ := elseSym_ok cs σ ρ g hb0
      exact chk_sound L k A le up u s0 n (f ++ rest) _ ρ' c c' o.good h.2 (by rw [execB_append, hb]; exact he)
    · simp only [↓reduceIte] at hb
      obtain ⟨ρ', o⟩ := condSym_ok cs σ ρ g hb0
      exact chk_sound L k A le up u s0 n (t ++ rest) _ ρ' c c' o.good h.1 (by rw [execB_append, hb]; exact he)
  | n + 1, .forIn _ _ _ :: _, _, _, _, _, _, h, _ => by simp [chk] at h
  | n + 1, .walk _ _ _ _ _ :: _, _, _, _, _, _, h, _ => by simp [chk] at h

/-! The start of an op: one symbol per item of the form, its value at s0
(a scalar item's symbol is also its cell's cached value). -/

def LItem.nval (s : Store) : LItem → Nat
  | .sum m => s.sum m
  | .scalar st => s.get (st, 0, 0)

def initA : Nat → Lin → List (Int × T)
  | _, [] => []
  | j, (c, _) :: r => (c, .sym j) :: initA (j + 1) r

def initCache : Nat → Lin → List ((Nat × T × T) × T)
  | _, [] => []
  | j, (_, .scalar st) :: r => ((st, .lit 0, .lit 0), .sym j) :: initCache (j + 1) r
  | j, (_, .sum _) :: r => initCache (j + 1) r

def formA (L : Lin) (k : Int) : Form := (k, initA 0 L)

def symInit (L : Lin) : Sym :=
  { locs := fun _ => .lit 0, cache := initCache 0 L, delta := [], facts := [], next := L.length }

def rho0 (L : Lin) (s0 : Store) (j : Nat) : Nat :=
  match L[j]? with
  | some (_, it) => it.nval s0
  | none => 0

theorem initA_lt : ∀ (L : Lin) (j n : Nat), j + L.length ≤ n → ∀ x ∈ initA j L, x.2.lt n = true
  | [], _, _, _, x, hx => by simp [initA] at hx
  | (c, _) :: r, j, n, h, x, hx => by
    simp only [initA, List.mem_cons] at hx
    simp only [List.length_cons] at h
    rcases hx with rfl | hx
    · simp [T.lt]; omega
    · exact initA_lt r (j + 1) n (by omega) x hx

theorem initCache_lt : ∀ (L : Lin) (j n : Nat), j + L.length ≤ n → ∀ x ∈ initCache j L,
    x.1.2.1.lt n = true ∧ x.1.2.2.lt n = true ∧ x.2.lt n = true
  | [], _, _, _, x, hx => by simp [initCache] at hx
  | (c, .scalar st) :: r, j, n, h, x, hx => by
    simp only [initCache, List.mem_cons] at hx
    simp only [List.length_cons] at h
    rcases hx with rfl | hx
    · simp [T.lt]; omega
    · exact initCache_lt r (j + 1) n (by omega) x hx
  | (c, .sum _) :: r, j, n, h, x, hx => by
    simp only [initCache] at hx
    simp only [List.length_cons] at h
    exact initCache_lt r (j + 1) n (by omega) x hx

theorem rho0_shift {L0 : Lin} {s0 : Store} {it : Int × LItem} {r : Lin} {j : Nat}
    (h : ∀ i (h : i < (it :: r).length), rho0 L0 s0 (j + i) = ((it :: r)[i]'h).2.nval s0) :
    ∀ i (h : i < r.length), rho0 L0 s0 (j + 1 + i) = (r[i]'h).2.nval s0 := by
  intro i hi
  have := h (i + 1) (by simp; omega)
  simp only [List.getElem_cons_succ] at this
  rw [show j + 1 + i = j + (i + 1) by omega]; exact this

theorem initA_val (s0 : Store) (args : Nat → Nat) (L0 : Lin) : ∀ (L : Lin) (j : Nat),
    (∀ i (h : i < L.length), rho0 L0 s0 (j + i) = (L[i]'h).2.nval s0) →
    wsum (atomVal (rho0 L0 s0) args) (initA j L) = linVal L s0
  | [], _, _ => by simp [initA, wsum, linVal]
  | (c, it) :: r, j, h => by
    simp only [initA, wsum, linVal, atomVal, evalT, Option.getD_some]
    have h0 := h 0 (by simp)
    simp only [Nat.add_zero, List.getElem_cons_zero] at h0
    rw [h0, initA_val s0 args L0 r (j + 1) (rho0_shift h)]
    cases it <;> simp [LItem.nval, LItem.val]

theorem initCache_ok (s0 : Store) (args : Nat → Nat) (L0 : Lin) : ∀ (L : Lin) (j : Nat),
    (∀ i (h : i < L.length), rho0 L0 s0 (j + i) = (L[i]'h).2.nval s0) →
    ∀ x ∈ initCache j L, ∃ a b, evalT (rho0 L0 s0) args x.1.2.1 = some a ∧
      evalT (rho0 L0 s0) args x.1.2.2 = some b ∧ evalT (rho0 L0 s0) args x.2 = some (s0.get (x.1.1, a, b))
  | [], _, _, x, hx => by simp [initCache] at hx
  | (c, .scalar st) :: r, j, h, x, hx => by
    simp only [initCache, List.mem_cons] at hx
    rcases hx with rfl | hx
    · have h0 := h 0 (by simp)
      simp only [Nat.add_zero, List.getElem_cons_zero, LItem.nval] at h0
      exact ⟨0, 0, rfl, rfl, by simp [evalT, h0]⟩
    · exact initCache_ok s0 args L0 r (j + 1) (rho0_shift h) x hx
  | (c, .sum _) :: r, j, h, x, hx => by
    simp only [initCache] at hx
    exact initCache_ok s0 args L0 r (j + 1) (rho0_shift h) x hx

theorem good_init (L : Lin) (k : Int) (s0 : Store) (args : Nat → Nat) (arrs : Nat → List Nat) :
    Good L k (formA L k) s0 (symInit L) (rho0 L s0) { store := s0, args, locs := fun _ => 0, arrs, writes := 0 } := by
  have hr : ∀ i (h : i < L.length), rho0 L s0 (0 + i) = (L[i]'h).2.nval s0 := by
    intro i h; simp [rho0, List.getElem?_eq_getElem h]
  exact {
    locs := fun _ => rfl
    locsB := fun _ => rfl
    cache := initCache_ok s0 args L L 0 hr
    cacheB := initCache_lt L 0 L.length (by omega)
    deltaB := fun _ h => by simp [symInit] at h
    deltaE := fun _ h => by simp [symInit] at h
    delta := by simp [symInit, dsum]
    factsB := fun _ h => by simp [symInit] at h
    factsV := fun _ h => by simp [symInit] at h
    aB := initA_lt L 0 L.length (by omega)
    aV := by simp only [formVal, formA]; rw [initA_val s0 args L L 0 hr]; omega }

/-- Fuel for chk: more than the statements on any path of any spec's op
(chk fails when it runs out, so a larger value only costs nothing). -/
def chkFuel : Nat := 100000

/-- A passing op keeps the form (eq), or keeps linVal L + k at most 0 (le),
from every state and on every argument. -/
theorem conserve_step (sp : Spec) (o : Op) (L : Lin) (k : Int) (le : Bool) (n : Nat)
    (h : chk L (formA L k) le false n o.body (symInit L) = true) (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) :
    (le = false → linVal L (step sp o args arrs s) = linVal L s) ∧
    (le = true → linVal L s + k ≤ 0 → linVal L (step sp o args arrs s) + k ≤ 0) := by
  unfold step runOp
  split
  · rename_i c hc
    have r := chk_sound L k (formA L k) le false sp.u128 s n o.body (symInit L) _ _ c (good_init L k s args arrs) h hc
    exact ⟨fun hl => r.1 hl rfl, r.2.2⟩
  · exact ⟨fun _ => rfl, fun _ h => h⟩

/-! Ops that write none of the form's states keep it (no checker run). -/

def avoidTest (vs : List Nat) : WriteTest := fun st _ _ _ _ => !(vs.contains st)

theorem coefOf_avoid : ∀ (L : Lin) (st : Nat), (L.map (·.2.st)).contains st = false → coefOf L st = 0
  | [], _, _ => rfl
  | (c, it) :: r, st, h => by
    simp only [List.map_cons, List.contains_cons, Bool.or_eq_false_iff, beq_eq_false_iff_ne, ne_eq] at h
    simp only [coefOf, coefOf_avoid r st h.2]
    have : ¬ it.st = st := fun e => h.1 (e ▸ rfl)
    simp [this]

theorem scalarIn_avoid : ∀ (L : Lin) (st : Nat), (L.map (·.2.st)).contains st = false → scalarIn L st = false
  | [], _, _ => rfl
  | (c, .scalar s) :: r, st, h => by
    simp only [List.map_cons, LItem.st, List.contains_cons, Bool.or_eq_false_iff] at h
    simp only [scalarIn, Bool.or_eq_false_iff]
    exact ⟨by have h1 := h.1; simp only [beq_eq_false_iff_ne, ne_eq] at h1 ⊢; omega, scalarIn_avoid r st h.2⟩
  | (c, .sum _) :: r, st, h => by
    simp only [List.map_cons, List.contains_cons, Bool.or_eq_false_iff] at h
    simp only [scalarIn]; exact scalarIn_avoid r st h.2

def linRel (L : Lin) : StepRel where
  R c c' := linVal L c'.store = linVal L c.store
  refl _ := rfl
  trans h1 h2 := h2.trans h1
  locs _ _ _ := rfl
  args _ _ _ := rfl

theorem avoid_step (sp : Spec) (o : Op) (L : Lin) (hok : okB (avoidTest (L.map (·.2.st))) o.body = true)
    (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) :
    linVal L (step sp o args arrs s) = linVal L s :=
  rel_step (linRel L) (fun s s' => linVal L s' = linVal L s) (fun _ _ h => h) (fun _ => rfl) sp o
    (avoidTest (L.map (·.2.st))) (by
      intro st k0 k1 aop e c c' hp h
      obtain ⟨v, a, b, nv, _, _, _, _, _, rfl⟩ := assignStep_ok h
      simp only [avoidTest, Bool.not_eq_true'] at hp
      show linVal L (c.store.set (st, a, b) nv) = linVal L c.store
      rw [linVal_set _ _ _ _ _ L (by intro hs; rw [scalarIn_avoid L st hp] at hs; cases hs), coefOf_avoid L st hp]
      simp) hok args arrs s

/-- One op keeps the form: it writes none of its states, or chk passes. -/
def opKeeps (L : Lin) (k : Int) (le : Bool) (o : Op) : Bool :=
  okB (avoidTest (L.map (·.2.st))) o.body || chk L (formA L k) le false chkFuel o.body (symInit L)

theorem opKeeps_sound (sp : Spec) (o : Op) (L : Lin) (k : Int) (le : Bool) (h : opKeeps L k le o = true)
    (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) :
    (le = false → linVal L (step sp o args arrs s) = linVal L s) ∧
    (le = true → linVal L s + k ≤ 0 → linVal L (step sp o args arrs s) + k ≤ 0) := by
  simp only [opKeeps, Bool.or_eq_true] at h
  rcases h with h | h
  · have := avoid_step sp o L h args arrs s
    exact ⟨fun _ => this, fun _ hp => by rw [this]; exact hp⟩
  · exact conserve_step sp o L k le _ h args arrs s

/-! A form no op lowers: a step invariant old(F) <= F. -/

def opUp (L : Lin) (o : Op) : Bool :=
  okB (avoidTest (L.map (·.2.st))) o.body || chk L (formA L 0) false true chkFuel o.body (symInit L)

theorem opUp_sound (sp : Spec) (o : Op) (L : Lin) (h : opUp L o = true)
    (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) :
    linVal L s ≤ linVal L (step sp o args arrs s) := by
  simp only [opUp, Bool.or_eq_true] at h
  rcases h with h | h
  · rw [avoid_step sp o L h args arrs s]; exact Int.le_refl _
  · unfold step runOp
    split
    · rename_i c hc
      exact (chk_sound L 0 (formA L 0) false true sp.u128 s _ o.body (symInit L) _ _ c (good_init L 0 s args arrs) h hc).2.1 rfl rfl
    · exact Int.le_refl _

end Ledger

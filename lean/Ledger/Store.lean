/-
  The ledger's state: cells (state variable, key 0, key 1) holding u256
  values, every absent cell 0 (interp.tl's table, where a zero value counts
  as absent). A finite association list with distinct keys and no zero
  value, so sums over a map are finite sums and get/set are computable.
-/
namespace Ledger

/-- (state variable, key 0, key 1); a map1's key 1 and a scalar's keys are 0. -/
abbrev Cell := Nat × Nat × Nat

def lookupC (c : Cell) : List (Cell × Nat) → Nat
  | [] => 0
  | (d, v) :: t => if d = c then v else lookupC c t

def eraseC (c : Cell) : List (Cell × Nat) → List (Cell × Nat)
  | [] => []
  | (d, v) :: t => if d = c then eraseC c t else (d, v) :: eraseC c t

/-- c is no key of the list. -/
def keyFree (c : Cell) : List (Cell × Nat) → Prop
  | [] => True
  | (d, _) :: t => d ≠ c ∧ keyFree c t

def NodupK : List (Cell × Nat) → Prop
  | [] => True
  | (d, _) :: t => keyFree d t ∧ NodupK t

def setL (c : Cell) (v : Nat) (l : List (Cell × Nat)) : List (Cell × Nat) :=
  if v = 0 then eraseC c l else (c, v) :: eraseC c l

theorem lookupC_eraseC (c d : Cell) (l : List (Cell × Nat)) :
    lookupC d (eraseC c l) = if d = c then 0 else lookupC d l := by
  induction l with
  | nil => simp [eraseC, lookupC]
  | cons p t ih =>
    obtain ⟨e, v⟩ := p
    by_cases h : e = c
    · subst h; simp only [eraseC, ↓reduceIte, ih, lookupC]
      by_cases h2 : d = e
      · subst h2; simp
      · simp [h2, Ne.symm h2]
    · simp only [eraseC, h, ↓reduceIte, lookupC, ih]
      by_cases h2 : e = d
      · subst h2; simp [h]
      · simp [h2]

theorem keyFree_eraseC (c d : Cell) (l : List (Cell × Nat)) (h : keyFree d l) :
    keyFree d (eraseC c l) := by
  induction l with
  | nil => simp [eraseC, keyFree]
  | cons p t ih =>
    obtain ⟨e, v⟩ := p
    simp only [keyFree] at h
    by_cases he : e = c
    · simp only [eraseC, he, ↓reduceIte]; exact ih h.2
    · simp only [eraseC, he, ↓reduceIte, keyFree]; exact ⟨h.1, ih h.2⟩

theorem keyFree_eraseC_self (c : Cell) (l : List (Cell × Nat)) : keyFree c (eraseC c l) := by
  induction l with
  | nil => simp [eraseC, keyFree]
  | cons p t ih =>
    obtain ⟨e, v⟩ := p
    by_cases he : e = c
    · simp only [eraseC, he, ↓reduceIte]; exact ih
    · simp only [eraseC, he, ↓reduceIte, keyFree]; exact ⟨he, ih⟩

theorem nodupK_eraseC (c : Cell) (l : List (Cell × Nat)) (h : NodupK l) : NodupK (eraseC c l) := by
  induction l with
  | nil => simp [eraseC, NodupK]
  | cons p t ih =>
    obtain ⟨e, v⟩ := p
    simp only [NodupK] at h
    by_cases he : e = c
    · simp only [eraseC, he, ↓reduceIte]; exact ih h.2
    · simp only [eraseC, he, ↓reduceIte, NodupK]; exact ⟨keyFree_eraseC c e t h.1, ih h.2⟩

theorem eraseC_of_keyFree (c : Cell) (l : List (Cell × Nat)) (h : keyFree c l) : eraseC c l = l := by
  induction l with
  | nil => rfl
  | cons p t ih =>
    obtain ⟨e, v⟩ := p
    simp only [keyFree] at h
    simp [eraseC, h.1, ih h.2]

theorem nodupK_setL (c : Cell) (v : Nat) (l : List (Cell × Nat)) (h : NodupK l) : NodupK (setL c v l) := by
  unfold setL
  split
  · exact nodupK_eraseC c l h
  · exact ⟨keyFree_eraseC_self c l, nodupK_eraseC c l h⟩

structure Store where
  cells : List (Cell × Nat)
  nodup : NodupK cells

def Store.empty : Store := ⟨[], trivial⟩

instance : Inhabited Store := ⟨Store.empty⟩

def Store.get (s : Store) (c : Cell) : Nat := lookupC c s.cells

def Store.set (s : Store) (c : Cell) (v : Nat) : Store :=
  ⟨setL c v s.cells, nodupK_setL c v s.cells s.nodup⟩

theorem Store.get_set (s : Store) (c d : Cell) (v : Nat) :
    (s.set c v).get d = if d = c then v else s.get d := by
  simp only [Store.get, Store.set, setL]
  split
  · rw [lookupC_eraseC]; split <;> simp_all
  · simp only [lookupC, lookupC_eraseC]
    by_cases h : c = d
    · subst h; simp
    · simp [h, Ne.symm h]

/-- The sum of the cells whose key p accepts. -/
def sumP (p : Cell → Bool) : List (Cell × Nat) → Nat
  | [] => 0
  | (d, v) :: t => (if p d then v else 0) + sumP p t

theorem sumP_eraseC (p : Cell → Bool) (c : Cell) (l : List (Cell × Nat)) (h : NodupK l) :
    sumP p (eraseC c l) + (if p c then lookupC c l else 0) = sumP p l := by
  induction l with
  | nil => simp [eraseC, sumP, lookupC]
  | cons q t ih =>
    obtain ⟨e, v⟩ := q
    simp only [NodupK] at h
    by_cases he : e = c
    · subst he
      simp only [eraseC, ↓reduceIte, lookupC, sumP, eraseC_of_keyFree e t h.1]
      omega
    · simp only [eraseC, he, ↓reduceIte, sumP, lookupC]
      have := ih h.2
      omega

theorem sumP_setL (p : Cell → Bool) (c : Cell) (v : Nat) (l : List (Cell × Nat)) (h : NodupK l) :
    sumP p (setL c v l) + (if p c then lookupC c l else 0) = sumP p l + (if p c then v else 0) := by
  unfold setL
  have := sumP_eraseC p c l h
  split
  · subst_vars; simp only [ite_self, Nat.add_zero]; exact this
  · simp only [sumP]; omega

/-- sum(m): every cell of state m. -/
def Store.sum (s : Store) (m : Nat) : Nat := sumP (fun c => c.1 == m) s.cells
/-- sum(m[k]): the cells of map2 m whose first key is k. -/
def Store.ksum (s : Store) (m k : Nat) : Nat := sumP (fun c => c.1 == m && c.2.1 == k) s.cells

/-- The change a write makes to a sum: Int-valued, as the conservation
proofs use it. -/
theorem Store.sumP_set (s : Store) (p : Cell → Bool) (c : Cell) (v : Nat) :
    (sumP p (s.set c v).cells : Int) = sumP p s.cells + (if p c then (v : Int) - s.get c else 0) := by
  have := sumP_setL p c v s.cells s.nodup
  simp only [Store.set, Store.get]
  split <;> simp_all <;> omega

theorem Store.sum_set (s : Store) (m : Nat) (c : Cell) (v : Nat) :
    ((s.set c v).sum m : Int) = s.sum m + (if c.1 = m then (v : Int) - s.get c else 0) := by
  simp only [Store.sum]
  rw [Store.sumP_set]
  simp

/-- Nonzero cells (every cell of the list: set drops zeros). -/
def Store.count (s : Store) : Nat := s.cells.length

end Ledger

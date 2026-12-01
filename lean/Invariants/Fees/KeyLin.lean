/-
  Keyed linear forms: Conserve.lean's checker, per key. A keyed form sums,
  for one key value t, the cells of some states whose key at a given
  position (0: the first key, 1: the second) is t, each state with an
  integer coefficient, and optionally only the cells whose other key is a
  fixed value f:

    F_t(s) = Σ_i c_i * Σ { s[st_i][a][b] | key_{pos_i}(a, b) = t, other key = f_i }.

  sum(m) == total states a whole map; a keyed form states the same per
  token, per pool or per account, for every key at once: "for every token
  t, Σ_v reserve_user[t][v] + Σ_u reserve_validator[u][t] + ... ==
  fm_balance[t]", where the token sits in the first key of one state and
  the second key of another.

  The checker runs every path of an op as chk does (the same symbolic
  values, cache and path facts, through Conserve's lemmas, with the empty
  Lin so its own delta stays empty). Each write adds, per item of its
  state, the change coefficient * (new - old) tagged with the symbolic key
  at the item's position (and, for a fixed other key, the symbolic other
  key). A path passes when, for every tag, the changes with that tag pass
  Conserve's final test: they sum to 0 (eq), at most 0 (le) or at least 0
  (ge), from the path's facts; or the tag's other key cannot be f on this
  path (the path read an extern flag cell ex[other] as 0, and the caller
  proves ex[f] is not 0: a caller contract such as require
  !is_fee_manager[payer]). Soundness (kchk_sound) holds for every key value
  t at once: tags whose values are both t add up to a sum of passing
  groups, which passes too; tags whose value is not t add nothing to F_t.
-/
import Ledger.Conserve

namespace Ledger

/-- The cells of state st whose key at position pos is the form's key (and,
with fix = some f, whose other key is f). -/
structure KItem where
  st : Nat
  pos : Nat
  fix : Option Nat := none
  deriving DecidableEq, Repr

abbrev KLin := List (Int × KItem)

/-- The key at position pos (0: the first key, else the second), and the other one. -/
def keyPos (pos a b : Nat) : Nat := if pos = 0 then a else b
def keyOth (pos a b : Nat) : Nat := if pos = 0 then b else a

def fixOk : Option Nat → Nat → Bool
  | none, _ => true
  | some f, x => x == f

def KItem.sel (it : KItem) (t : Nat) (c : Cell) : Bool :=
  c.1 == it.st && keyPos it.pos c.2.1 c.2.2 == t && fixOk it.fix (keyOth it.pos c.2.1 c.2.2)

/-- The sum of the item's cells at key t. -/
def Store.keySum (s : Store) (it : KItem) (t : Nat) : Nat := sumP (it.sel t) s.cells

/-- The keyed form's value at key t. -/
def klinVal (s : Store) (t : Nat) : KLin → Int
  | [] => 0
  | (k, it) :: r => k * (s.keySum it t : Int) + klinVal s t r

/-- The coefficient a write of (st, a, b) has in F_t. -/
def kcoef (st a b t : Nat) : KLin → Int
  | [] => 0
  | (k, it) :: r => (if it.sel t (st, a, b) = true then k else 0) + kcoef st a b t r

theorem klinVal_set (s : Store) (st a b v t : Nat) : ∀ K : KLin,
    klinVal (s.set (st, a, b) v) t K = klinVal s t K + kcoef st a b t K * ((v : Int) - s.get (st, a, b))
  | [] => by simp [klinVal, kcoef]
  | (k, it) :: r => by
    have ih := klinVal_set s st a b v t r
    simp only [klinVal, kcoef, Store.keySum, Store.sumP_set, ih]
    by_cases hc : it.sel t (st, a, b) = true
    · rw [ite_cond_eq_true _ _ (eq_true hc), ite_cond_eq_true _ _ (eq_true hc), Int.mul_add, Int.add_mul]; omega
    · rw [ite_cond_eq_false _ _ (eq_false hc), ite_cond_eq_false _ _ (eq_false hc), Int.add_zero, Int.zero_add]; omega

/-! Tagged changes: (coefficient, value, tag). -/

/-- A change's tag: the symbolic key at the item's position and, for an item
with a fixed other key f, the symbolic other key with f. -/
abbrev Tag := T × Option (T × Nat)

def Tag.holds (ρ args : Nat → Nat) (t : Nat) (g : Tag) : Bool :=
  (evalT ρ args g.1 == some t) && (match g.2 with
    | none => true
    | some (o, f) => evalT ρ args o == some f)

def Tag.lt (n : Nat) (g : Tag) : Bool :=
  g.1.lt n && (match g.2 with
    | none => true
    | some (o, _) => o.lt n)

theorem Tag.holds_agree {ρ ρ' : Nat → Nat} (args : Nat → Nat) (n t : Nat) (hρ : ∀ k < n, ρ' k = ρ k)
    (g : Tag) (hl : g.lt n = true) : g.holds ρ' args t = g.holds ρ args t := by
  obtain ⟨g1, g2⟩ := g
  simp only [Tag.lt, Bool.and_eq_true] at hl
  cases g2 with
  | none => simp only [Tag.holds, evalT_agree args n hρ g1 hl.1]
  | some p =>
    obtain ⟨o, f⟩ := p
    simp only at hl
    simp only [Tag.holds, evalT_agree args n hρ g1 hl.1, evalT_agree args n hρ o hl.2]

theorem Tag.lt_mono {n m : Nat} (h : n ≤ m) (g : Tag) (hl : g.lt n = true) : g.lt m = true := by
  obtain ⟨g1, g2⟩ := g
  simp only [Tag.lt, Bool.and_eq_true] at hl ⊢
  refine ⟨T.lt_mono h _ hl.1, ?_⟩
  cases g2 with
  | none => rfl
  | some p => obtain ⟨o, f⟩ := p; exact T.lt_mono h _ hl.2

abbrev KDelta := List (Int × T × Tag)

def kdsum (ρ args : Nat → Nat) (t : Nat) : KDelta → Int
  | [] => 0
  | (k, v, g) :: r => (if g.holds ρ args t then k * ((evalT ρ args v).getD 0 : Nat) else 0) + kdsum ρ args t r

/-- The changes tagged g. -/
def ksel (g : Tag) : KDelta → List (Int × T)
  | [] => []
  | (k, v, g') :: r => if g' = g then (k, v) :: ksel g r else ksel g r

theorem ksel_mem {g : Tag} {x : Int × T} : ∀ {kd : KDelta}, x ∈ ksel g kd → ∃ g', (x.1, x.2, g') ∈ kd
  | [], h => by simp [ksel] at h
  | (k, v, g') :: r, h => by
    simp only [ksel] at h
    split at h
    · simp only [List.mem_cons] at h
      rcases h with rfl | h
      · exact ⟨g', by simp⟩
      · obtain ⟨g2, h2⟩ := ksel_mem h; exact ⟨g2, List.mem_cons_of_mem _ h2⟩
    · obtain ⟨g2, h2⟩ := ksel_mem h; exact ⟨g2, List.mem_cons_of_mem _ h2⟩

/-- The changes not tagged g0. -/
def kdrop (g0 : Tag) : KDelta → KDelta
  | [] => []
  | (k, v, g) :: r => if g = g0 then kdrop g0 r else (k, v, g) :: kdrop g0 r

theorem kdrop_length (g0 : Tag) : ∀ kd : KDelta, (kdrop g0 kd).length ≤ kd.length
  | [] => Nat.le_refl _
  | (k, v, g) :: r => by
    have := kdrop_length g0 r
    simp only [kdrop]; split <;> simp only [List.length_cons] <;> omega

theorem kdrop_mem {g0 : Tag} {d : Int × T × Tag} : ∀ {kd : KDelta}, d ∈ kdrop g0 kd → d ∈ kd ∧ d.2.2 ≠ g0
  | [], h => by simp [kdrop] at h
  | (k, v, g) :: r, h => by
    simp only [kdrop] at h
    split at h
    · have := kdrop_mem h; exact ⟨List.mem_cons_of_mem _ this.1, this.2⟩
    · rename_i hg
      simp only [List.mem_cons] at h
      rcases h with rfl | h
      · exact ⟨by simp, hg⟩
      · have := kdrop_mem h; exact ⟨List.mem_cons_of_mem _ this.1, this.2⟩

theorem kdsum_split (ρ args : Nat → Nat) (t : Nat) (g0 : Tag) : ∀ kd : KDelta,
    kdsum ρ args t kd = (if g0.holds ρ args t then dsum ρ args (ksel g0 kd) else 0) +
      kdsum ρ args t (kdrop g0 kd)
  | [] => by simp [kdsum, ksel, dsum, kdrop]
  | (k, v, g) :: r => by
    have ih := kdsum_split ρ args t g0 r
    by_cases hg : g = g0
    · subst hg
      by_cases he : g.holds ρ args t = true
      · simp only [kdsum, ksel, kdrop, he, ↓reduceIte, ih]
        rw [show dsum ρ args ((k, v) :: ksel g r) = k * ((evalT ρ args v).getD 0 : Nat) + dsum ρ args (ksel g r) from rfl]
        omega
      · simp only [Bool.not_eq_true] at he
        simp only [kdsum, ksel, kdrop, he, ↓reduceIte, ih, Bool.false_eq_true]; omega
    · simp only [kdsum, ksel, kdrop, hg, ↓reduceIte]
      rw [ih]; omega

theorem ksel_kdrop (g g0 : Tag) (h : g ≠ g0) : ∀ kd : KDelta, ksel g (kdrop g0 kd) = ksel g kd
  | [] => rfl
  | (k, v, g') :: r => by
    by_cases h1 : g' = g0
    · subst h1
      have : ¬ (g' = g) := fun e => h e.symm
      simp only [kdrop, ksel, this, ↓reduceIte]
      exact ksel_kdrop g g' h r
    · simp only [kdrop, h1, ↓reduceIte, ksel]
      split <;> simp [ksel_kdrop g g0 h r]

/-- If every tag's group of changes has property P (closed under + and true
of 0), or its tag does not hold at t, the change at t has P. -/
theorem kdsum_groups (ρ args : Nat → Nat) (t : Nat) (P : Int → Prop) (h0 : P 0)
    (hadd : ∀ x y, P x → P y → P (x + y)) :
    ∀ (n : Nat) (kd : KDelta), kd.length ≤ n →
      (∀ d ∈ kd, d.2.2.holds ρ args t = false ∨ P (dsum ρ args (ksel d.2.2 kd))) →
      P (kdsum ρ args t kd)
  | _, [], _, _ => by simpa [kdsum] using h0
  | 0, _ :: _, hl, _ => by simp at hl
  | n + 1, (k, v, g) :: r, hl, hg => by
    rw [kdsum_split ρ args t g]
    apply hadd
    · split
      · rename_i hh
        rcases hg (k, v, g) (by simp) with h | h
        · simp only at h; rw [h] at hh; cases hh
        · exact h
      · exact h0
    · apply kdsum_groups ρ args t P h0 hadd n
      · have := kdrop_length g r
        simp only [kdrop, ↓reduceIte]
        simp only [List.length_cons] at hl; omega
      · intro d hd
        obtain ⟨hdm, hne⟩ := kdrop_mem hd
        rw [ksel_kdrop _ _ hne]
        exact hg d hdm

inductive KMode where
  | eq | le | ge
  deriving DecidableEq, Repr

def KMode.rel : KMode → Int → Prop
  | .eq, x => x = 0
  | .le, x => x ≤ 0
  | .ge, x => 0 ≤ x

theorem KMode.rel_zero : ∀ m : KMode, m.rel 0
  | .eq => rfl
  | .le => Int.le_refl 0
  | .ge => Int.le_refl 0

/-- A group's test. -/
def kgroupOk (mode : KMode) (facts : List Form) (l : List (Int × T)) : Bool :=
  match mode with
  | .eq => eqOk facts l
  | .le => certLe (normD l) facts
  | .ge => certLe (negF (normD l)) facts

/-- The extern flag (state e, keys (x, 0)) the caller proves nonzero at the
values fs: a tag whose other key is f ∈ fs is refuted when the path read
the flag at that other key and its facts make it at most 0. -/
abbrev KEx := Option (Nat × List Nat)

def refuted (ex : KEx) (cache : List ((Nat × T × T) × T)) (facts : List Form) : Tag → Bool
  | (_, some (o, f)) =>
    match ex with
    | none => false
    | some (e, fs) => fs.contains f && cache.any fun x =>
        x.1.1 == e && x.1.2.1 == o && x.1.2.2 == .lit 0 && certLe (linT x.2) facts
  | (_, none) => false

/-- The final test of a path: every tag's group passes, or its tag is refuted. -/
def kfinal (mode : KMode) (ex : KEx) (σ : Sym) (kd : KDelta) : Bool :=
  kd.all fun d => refuted ex σ.cache σ.facts d.2.2 || kgroupOk mode σ.facts (ksel d.2.2 kd)

/-- The flag holds where the caller says. -/
def ExOk (ex : KEx) (s : Store) : Prop := ∀ e fs, ex = some (e, fs) → ∀ f ∈ fs, s.get (e, f, 0) ≠ 0

theorem refuted_sound {L k A s0 σ ρ c} (g : Good L k A s0 σ ρ c) (ex : KEx) (hex : ExOk ex c.store)
    (t : Nat) (tg : Tag) (h : refuted ex σ.cache σ.facts tg = true) : tg.holds ρ c.args t = false := by
  obtain ⟨g1, g2⟩ := tg
  cases g2 with
  | none => simp [refuted] at h
  | some p =>
    obtain ⟨o, f⟩ := p
    cases ex with
    | none => simp [refuted] at h
    | some ef =>
      obtain ⟨e, fs⟩ := ef
      simp only [refuted, Bool.and_eq_true, List.any_eq_true, beq_iff_eq, List.contains_iff_mem] at h
      obtain ⟨hf, x, hx, ⟨⟨he, ho⟩, hz⟩, hc⟩ := h
      obtain ⟨a, b, ha, hb, hv⟩ := g.cache x hx
      have hle := certLe_sound ρ c.args _ σ.facts g.factsV hc
      rw [linT_formVal ρ c.args x.2 _ hv] at hle
      have hne := hex e fs rfl f hf
      cases ho' : evalT ρ c.args o == some f
      · simp [Tag.holds, ho']
      · exfalso
        simp only [beq_iff_eq] at ho'
        rw [ho, ho'] at ha; cases ha
        rw [hz] at hb; simp only [evalT, Option.some.injEq] at hb; subst hb
        rw [he] at hle
        have : 0 < c.store.get (e, f, 0) := Nat.pos_of_ne_zero hne
        omega

theorem kfinal_sound {L k A s0 ρ c} (mode : KMode) (ex : KEx) (σ : Sym) (kd : KDelta)
    (g : Good L k A s0 σ ρ c) (hex : ExOk ex c.store) (he : ∀ d ∈ kd, (evalT ρ c.args d.2.1).isSome)
    (h : kfinal mode ex σ kd = true) (t : Nat) : mode.rel (kdsum ρ c.args t kd) := by
  have hsel : ∀ g, ∀ x ∈ ksel g kd, (evalT ρ c.args x.2).isSome := by
    intro g x hx
    obtain ⟨g', hm⟩ := ksel_mem hx
    exact he _ hm
  have hnorm : ∀ g, formVal ρ c.args (normD (ksel g kd)) = dsum ρ c.args (ksel g kd) := by
    intro g; rw [dsum_norm ρ c.args _ (hsel g)]; rfl
  simp only [kfinal, List.all_eq_true, Bool.or_eq_true] at h
  have hgrp : ∀ d ∈ kd, d.2.2.holds ρ c.args t = false ∨ mode.rel (dsum ρ c.args (ksel d.2.2 kd)) := by
    intro d hd
    rcases h d hd with hr | hok
    · exact Or.inl (refuted_sound g ex hex t _ hr)
    · refine Or.inr ?_
      cases mode with
      | eq => exact eqOk_sound ρ c.args σ.facts _ g.factsV (hsel _) hok
      | le =>
        have := certLe_sound ρ c.args _ σ.facts g.factsV hok; rw [hnorm] at this; exact this
      | ge =>
        have := certLe_sound ρ c.args _ σ.facts g.factsV hok; rw [formVal_neg, hnorm] at this
        show 0 ≤ dsum ρ c.args (ksel d.2.2 kd); omega
  cases mode with
  | eq => exact kdsum_groups ρ c.args t (· = 0) rfl (fun x y hx hy => by simp [hx, hy]) _ kd (Nat.le_refl _) hgrp
  | le =>
    exact kdsum_groups ρ c.args t (· ≤ 0) (Int.le_refl 0)
      (fun x y (hx : x ≤ 0) (hy : y ≤ 0) => show x + y ≤ 0 by omega) _ kd
      (Nat.le_refl _) hgrp
  | ge =>
    exact kdsum_groups ρ c.args t (0 ≤ ·) (Int.le_refl 0)
      (fun x y (hx : 0 ≤ x) (hy : 0 ≤ y) => show 0 ≤ x + y by omega) _ kd
      (Nat.le_refl _) hgrp

/-- A write's tagged changes: per item of its state, coefficient * new and
-coefficient * old, tagged with the key at the item's position (and the
other key, for an item with a fixed one). -/
def ktag (it : KItem) (ta tb : T) : Tag :=
  (if it.pos = 0 then ta else tb, it.fix.map fun f => (if it.pos = 0 then tb else ta, f))

def kentries (st : Nat) (tn cur ta tb : T) : KLin → KDelta
  | [] => []
  | (k, it) :: r =>
    (if it.st = st then [(k, tn, ktag it ta tb), (-k, cur, ktag it ta tb)] else []) ++ kentries st tn cur ta tb r

theorem kentries_mem {st : Nat} {tn tc ta tb : T} {d : Int × T × Tag} : ∀ {K : KLin},
    d ∈ kentries st tn tc ta tb K → (d.2.1 = tn ∨ d.2.1 = tc) ∧ ∃ it : KItem, d.2.2 = ktag it ta tb
  | [], h => by simp [kentries] at h
  | (k, it) :: r, h => by
    simp only [kentries, List.mem_append] at h
    rcases h with h | h
    · split at h
      · simp only [List.mem_cons, List.not_mem_nil, or_false] at h
        rcases h with rfl | rfl
        · exact ⟨Or.inl rfl, it, rfl⟩
        · exact ⟨Or.inr rfl, it, rfl⟩
      · simp at h
    · exact kentries_mem h

theorem ktag_lt (it : KItem) (ta tb : T) (n : Nat) (ha : ta.lt n = true) (hb : tb.lt n = true) :
    (ktag it ta tb).lt n = true := by
  simp only [ktag, Tag.lt, Bool.and_eq_true]
  refine ⟨by split <;> assumption, ?_⟩
  cases it.fix with
  | none => rfl
  | some f => simp only [Option.map_some]; split <;> assumption

theorem ktag_holds (ρ args : Nat → Nat) (it : KItem) (ta tb : T) (st a b t : Nat)
    (ha : evalT ρ args ta = some a) (hb : evalT ρ args tb = some b) (hs : it.st = st) :
    (ktag it ta tb).holds ρ args t = it.sel t (st, a, b) := by
  obtain ⟨ist, pos, fix⟩ := it
  simp only at hs; subst hs
  simp only [ktag, Tag.holds, KItem.sel, beq_self_eq_true, Bool.true_and]
  have h1 : evalT ρ args (if pos = 0 then ta else tb) = some (keyPos pos a b) := by
    unfold keyPos; split <;> assumption
  have h2 : evalT ρ args (if pos = 0 then tb else ta) = some (keyOth pos a b) := by
    unfold keyOth; split <;> assumption
  rw [h1]
  cases fix with
  | none => simp [fixOk]
  | some f =>
    simp only [Option.map_some, h2, fixOk]
    cases h : keyPos pos a b == t <;> cases h' : keyOth pos a b == f <;> simp_all

theorem kdsum_append (ρ args : Nat → Nat) (t : Nat) : ∀ (l r : KDelta),
    kdsum ρ args t (l ++ r) = kdsum ρ args t l + kdsum ρ args t r
  | [], r => by simp [kdsum]
  | (k, v, g) :: l, r => by simp only [List.cons_append, kdsum, kdsum_append ρ args t l r]; omega

theorem kentries_val (ρ args : Nat → Nat) (st a b t nv cur : Nat) (tn tc ta tb : T)
    (hn : evalT ρ args tn = some nv) (hc : evalT ρ args tc = some cur)
    (ha : evalT ρ args ta = some a) (hb : evalT ρ args tb = some b) : ∀ K : KLin,
    kdsum ρ args t (kentries st tn tc ta tb K) = kcoef st a b t K * ((nv : Int) - cur)
  | [] => by simp [kentries, kdsum, kcoef]
  | (k, it) :: r => by
    have ih := kentries_val ρ args st a b t nv cur tn tc ta tb hn hc ha hb r
    simp only [kentries, kcoef, kdsum_append, ih]
    by_cases hs : it.st = st
    · rw [ite_cond_eq_true _ _ (eq_true hs)]
      simp only [kdsum, ktag_holds ρ args it ta tb st a b t ha hb hs, hn, hc, Option.getD_some]
      by_cases ht : it.sel t (st, a, b) = true
      · simp only [ht, ↓reduceIte, Int.add_mul, Int.mul_sub, Int.neg_mul]; omega
      · simp only [ht, Bool.false_eq_true, ↓reduceIte, Int.zero_add, Int.add_zero]
    · have hsel : it.sel t (st, a, b) = false := by
        simp only [KItem.sel, Bool.and_eq_false_iff, beq_eq_false_iff_ne]
        exact Or.inl (Or.inl (fun e => hs e.symm))
      simp only [hs, ↓reduceIte, hsel, Bool.false_eq_true, List.nil_append, kdsum, Int.zero_add]

/-! The checker. -/

/-- Every path of the body passes; kd: the tagged changes so far. -/
def kchk (K : KLin) (mode : KMode) (ex : KEx) : Nat → List Stmt → Sym → KDelta → Bool
  | 0, _, _, _ => false
  | _ + 1, [], σ, kd => kfinal mode ex σ kd
  | n + 1, .require cs _ :: rest, σ, kd => kchk K mode ex n rest (condSym σ cs) kd
  | n + 1, .letL i e :: rest, σ, kd =>
    let r := symE σ e
    kchk K mode ex n rest { r.2 with locs := updT r.2.locs i r.1 } kd
  | n + 1, .assign st k0 k1 aop e :: rest, σ, kd =>
    let r1 := symE σ e
    let r2 := symE r1.2 k0
    let r3 := symE r2.2 k1
    let r4 := readCell r3.2 st r2.1 r3.1
    let tn := newVal aop r4.1 r1.1
    kchk K mode ex n rest { r4.2 with cache := ((st, r2.1, r3.1), tn) :: r4.2.cache.filter (fun x => x.1.1 != st) }
      (kentries st tn r4.1 r2.1 r3.1 K ++ kd)
  | n + 1, .ite cs t f :: rest, σ, kd =>
    kchk K mode ex n (t ++ rest) (condSym σ cs) kd && kchk K mode ex n (f ++ rest) (elseSym σ cs) kd
  | _ + 1, .forIn _ _ _ :: _, _, _ => false
  | _ + 1, .walk _ _ _ _ _ :: _, _, _ => false

/-- The symbolic state describes the context (Conserve's Good with the empty
form), and kd the keyed form's change since s0, at every key value. -/
structure KGood (K : KLin) (s0 : Store) (σ : Sym) (ρ : Nat → Nat) (c : Ctx) (kd : KDelta) : Prop where
  g : Good [] 0 (0, []) s0 σ ρ c
  kB : ∀ d ∈ kd, d.2.1.lt σ.next = true ∧ d.2.2.lt σ.next = true
  kE : ∀ d ∈ kd, (evalT ρ c.args d.2.1).isSome
  kV : ∀ t, klinVal c.store t K - klinVal s0 t K = kdsum ρ c.args t kd

theorem kdsum_agree {ρ ρ' : Nat → Nat} (args : Nat → Nat) (n t : Nat) (hρ : ∀ k < n, ρ' k = ρ k) :
    ∀ kd : KDelta, (∀ d ∈ kd, d.2.1.lt n = true ∧ d.2.2.lt n = true) → kdsum ρ' args t kd = kdsum ρ args t kd
  | [], _ => rfl
  | (k, v, g) :: r, h => by
    have h0 := h (k, v, g) (by simp)
    simp only [kdsum]
    rw [evalT_agree args n hρ v h0.1, Tag.holds_agree args n t hρ g h0.2,
      kdsum_agree args n t hρ r (fun d hd => h d (by simp [hd]))]

/-- Symbolic evaluation (SymOk) keeps KGood. -/
theorem KGood.of_symOk {K s0 σ σ' ρ ρ' c kd} (kg : KGood K s0 σ ρ c kd)
    (o : SymOk [] 0 (0, []) s0 σ σ' ρ ρ' c) : KGood K s0 σ' ρ' c kd where
  g := o.good
  kB d hd := ⟨T.lt_mono o.next _ (kg.kB d hd).1, Tag.lt_mono o.next _ (kg.kB d hd).2⟩
  kE d hd := by rw [evalT_agree _ _ o.agree _ (kg.kB d hd).1]; exact kg.kE d hd
  kV t := by rw [kdsum_agree _ _ t o.agree _ kg.kB]; exact kg.kV t

theorem kchk_sound (K : KLin) (mode : KMode) (ex : KEx) (u : Nat → Bool) (s0 : Store) :
    ∀ (n : Nat) (ss : List Stmt) (σ : Sym) (ρ : Nat → Nat) (c c' : Ctx) (kd : KDelta),
      KGood K s0 σ ρ c kd → kchk K mode ex n ss σ kd = true → execB u ss c = .ok c' →
      ExOk ex c'.store → ∀ t, mode.rel (klinVal c'.store t K - klinVal s0 t K)
  | 0, _, _, _, _, _, _, _, h, _ => by simp [kchk] at h
  | n + 1, [], σ, ρ, c, c', kd, kg, h, he => by
    simp only [execB, Except.ok.injEq] at he; subst he
    intro hex t
    simp only [kchk] at h
    rw [kg.kV t]
    exact kfinal_sound mode ex σ kd kg.g hex kg.kE h t
  | n + 1, .require cs nm :: rest, σ, ρ, c, c', kd, kg, h, he => by
    simp only [kchk] at h
    simp only [execB, execS, bind_ok] at he
    obtain ⟨c1, ⟨b, hb0, hb⟩, he⟩ := he
    cases b <;> simp at hb
    subst hb
    obtain ⟨ρ', o⟩ := condSym_ok cs σ ρ kg.g hb0
    exact kchk_sound K mode ex u s0 n rest _ ρ' c c' kd (kg.of_symOk o) h he
  | n + 1, .letL i e :: rest, σ, ρ, c, c', kd, kg, h, he => by
    simp only [kchk] at h
    simp only [execB, execS, bind_ok] at he
    obtain ⟨c1, ⟨v, hv, hc1⟩, he⟩ := he
    simp only [Except.ok.injEq] at hc1; subst hc1
    obtain ⟨ρ', o, ev, lt⟩ := symE_ok e σ v kg.g hv
    have kg' := kg.of_symOk o
    have g' := kg'.g
    refine kchk_sound K mode ex u s0 n rest _ ρ' _ c' kd ?_ h he
    exact { kg' with
      g := { g' with
        locs := fun j => by
          simp only [updT, upd]; split
          · exact ev
          · exact g'.locs j
        locsB := fun j => by
          simp only [updT]; split
          · exact lt
          · exact g'.locsB j }
      kV := kg'.kV }
  | n + 1, .assign st k0 k1 aop e :: rest, σ, ρ, c, c', kd, kg, h, he => by
    simp only [kchk] at h
    simp only [execB, execS, bind_ok] at he
    obtain ⟨c1, hc1, he⟩ := he
    obtain ⟨v, a, b, nv, hv, ha, hb, hnv, _, rfl⟩ := assignStep_ok hc1
    obtain ⟨ρ1, o1, e1, l1⟩ := symE_ok e σ v kg.g hv
    obtain ⟨ρ2, o2, e2, l2⟩ := symE_ok k0 _ a o1.good ha
    obtain ⟨ρ3, o3, e3, l3⟩ := symE_ok k1 _ b o2.good hb
    have e2' := (evalT_agree _ _ o3.agree _ l2).trans e2
    obtain ⟨ρ4, o4, e4, l4, _⟩ := readCell_ok o3.good st _ _ a b e2' e3 (T.lt_mono o3.next _ l2) l3
    have o14 := o1.trans (o2.trans (o3.trans o4))
    have kg4 := kg.of_symOk o14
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
    have la := T.lt_mono (Nat.le_trans n23 n34) _ l2
    have lb := T.lt_mono n34 _ l3
    refine kchk_sound K mode ex u s0 n rest _ ρ4 _ c' _ ?_ h he
    exact {
      g := { g4 with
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
          · exact ⟨la, lb, lnew⟩
          · exact g4.cacheB x hx
        delta := g4.delta }
      kB := fun d hd => by
        rcases List.mem_append.mp hd with hd | hd
        · obtain ⟨h1, it, h2⟩ := kentries_mem hd
          refine ⟨?_, ?_⟩
          · rcases h1 with h1 | h1 <;> rw [h1]
            · exact lnew
            · exact l4
          · rw [h2]; exact ktag_lt it _ _ _ la lb
        · exact kg4.kB d hd
      kE := fun d hd => by
        rcases List.mem_append.mp hd with hd | hd
        · obtain ⟨h1, _⟩ := kentries_mem hd
          rcases h1 with h1 | h1 <;> rw [h1]
          · simp [hnew]
          · simp [hcur]
        · exact kg4.kE d hd
      kV := fun t => by
        dsimp only
        rw [kdsum_append, kentries_val ρ4 c.args st a b t nv _ _ _ _ _ hnew hcur e2'' e3', klinVal_set]
        have := kg4.kV t
        omega }
  | n + 1, .ite cs t f :: rest, σ, ρ, c, c', kd, kg, h, he => by
    simp only [kchk, Bool.and_eq_true] at h
    simp only [execB, execS, bind_ok] at he
    obtain ⟨c1, ⟨b, hb0, hb⟩, he⟩ := he
    cases b
    · simp only [Bool.false_eq_true, ↓reduceIte] at hb
      obtain ⟨ρ', o⟩ := elseSym_ok cs σ ρ kg.g hb0
      exact kchk_sound K mode ex u s0 n (f ++ rest) _ ρ' c c' kd (kg.of_symOk o) h.2 (by rw [execB_append, hb]; exact he)
    · simp only [↓reduceIte] at hb
      obtain ⟨ρ', o⟩ := condSym_ok cs σ ρ kg.g hb0
      exact kchk_sound K mode ex u s0 n (t ++ rest) _ ρ' c c' kd (kg.of_symOk o) h.1 (by rw [execB_append, hb]; exact he)
  | n + 1, .forIn _ _ _ :: _, _, _, _, _, _, _, h, _ => by simp [kchk] at h
  | n + 1, .walk _ _ _ _ _ :: _, _, _, _, _, _, _, h, _ => by simp [kchk] at h

/-- One op passes the keyed checker. -/
def opKKeeps (K : KLin) (mode : KMode) (ex : KEx) (o : Op) : Bool :=
  kchk K mode ex chkFuel o.body (symInit []) []

/-- A passing op changes the keyed form, at every key value, by 0 (eq), by
at most 0 (le) or by at least 0 (ge), on every argument, from every state
whose flag cells (ex) hold after the op (they do before it, for extern
flags no op writes: kept_cells). -/
theorem kconserve_step (sp : Spec) (o : Op) (K : KLin) (mode : KMode) (ex : KEx)
    (h : opKKeeps K mode ex o = true) (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hex : ExOk ex (step sp o args arrs s)) (t : Nat) :
    mode.rel (klinVal (step sp o args arrs s) t K - klinVal s t K) := by
  revert hex
  unfold step runOp
  split
  · rename_i c hc
    intro hex
    have g0 := good_init [] 0 s args arrs
    exact kchk_sound K mode ex sp.u128 s chkFuel o.body (symInit []) _ _ c [] ⟨g0, by simp, by simp, by simp [kdsum]⟩
      h hc hex t
  · intro _; simpa using KMode.rel_zero mode

/-- Every op of the spec passes. -/
def specKKeeps (sp : Spec) (K : KLin) (mode : KMode) (ex : KEx := none) : Bool := sp.ops.all (opKKeeps K mode ex)

theorem kept_klin (sp : Spec) (K : KLin) (mode : KMode) (ex : KEx) (h : specKKeeps sp K mode ex = true) :
    ∀ o ∈ sp.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store), ExOk ex (step sp o args arrs s) →
      ∀ t, mode.rel (klinVal (step sp o args arrs s) t K - klinVal s t K) :=
  fun o ho args arrs s hex t => kconserve_step sp o K mode ex (List.all_eq_true.mp h o ho) args arrs s hex t

theorem exOk_none (s : Store) : ExOk none s := fun _ _ h => by cases h

end Ledger

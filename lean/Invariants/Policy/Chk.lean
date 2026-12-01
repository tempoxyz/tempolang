/-
  A checker for whole ops that Ledger.Conserve's chk refuses, and the
  theorems it proves. chkX is chk (the same symbolic execution, the same
  Good invariant, the same final tests) with four additions:

  - loops: a for or walk whose body writes none of the form's states (and
    none of the guarded states below) is stepped over. Afterwards the cell
    cache is empty, every local the op has bound so far or the body binds
    is a fresh symbol, and the loop's element arguments are no longer
    trusted (the change, the path facts and the form before the loop must
    not mention them).
  - infeasible paths: a path whose facts add up to 1 <= 0 (at most two of
    them, as certLe combines them) passes, since no run takes it.
  - else branches of conditions with several atoms (split = true): the
    false condition is split by its first false atom, a path per atom.
  - write guards: each guarded state names a mode, and every write of it
    must show, from the path's facts, that
      fresh: its first key is at or past every threshold (literals or the
             op's starting value of a scalar item of the form);
      down:  the same, or the write does not raise the cell (-=, or the new
             value at most the current one);
      once:  the cell is 0 when written;
      anti:  the write does not raise the cell.
    Frozen then holds between an op's start and end: cells of a fresh
    state keyed below a threshold keep their value, cells of a down state
    keyed below one do not rise, and cells of a once state holding a
    nonzero value keep it, and cells of an anti state do not rise.

  chkX_sound proves all of it for every path; opX_sound for whole ops.
-/
import Ledger.Kept

namespace Invariants.Chk

open Ledger

/-! What a statement binds: its lets' local slots and its loops' element
argument slots. -/

mutual
def letsS : Stmt → List Nat
  | .letL i _ => [i]
  | .ite _ t f => letsB t ++ letsB f
  | .forIn _ _ b => letsB b
  | .walk _ _ _ _ b => letsB b
  | .require _ _ => []
  | .assign _ _ _ _ _ => []
def letsB : List Stmt → List Nat
  | [] => []
  | s :: r => letsS s ++ letsB r
end

mutual
def elemsS : Stmt → List Nat
  | .ite _ t f => elemsB t ++ elemsB f
  | .forIn ep _ b => ep :: elemsB b
  | .walk ep _ _ _ b => ep :: elemsB b
  | .letL _ _ => []
  | .require _ _ => []
  | .assign _ _ _ _ _ => []
def elemsB : List Stmt → List Nat
  | [] => []
  | s :: r => elemsS s ++ elemsB r
end

/-- Locals outside Ls and arguments outside Es keep their values. -/
def LA (Ls Es : List Nat) (c c' : Ctx) : Prop :=
  (∀ i, i ∉ Ls → c'.locs i = c.locs i) ∧ (∀ i, i ∉ Es → c'.args i = c.args i)

theorem LA.refl (Ls Es : List Nat) (c : Ctx) : LA Ls Es c c := ⟨fun _ _ => rfl, fun _ _ => rfl⟩

theorem LA.trans {Ls Es : List Nat} {a b c : Ctx} (h1 : LA Ls Es a b) (h2 : LA Ls Es b c) : LA Ls Es a c :=
  ⟨fun i hi => (h2.1 i hi).trans (h1.1 i hi), fun i hi => (h2.2 i hi).trans (h1.2 i hi)⟩

theorem LA.arg {Ls Es : List Nat} (c : Ctx) (ep v : Nat) (h : ep ∈ Es) :
    LA Ls Es c { c with args := upd c.args ep v } := by
  refine ⟨fun _ _ => rfl, fun i hi => ?_⟩
  simp only [upd]
  split
  · rename_i he; subst he; exact absurd h hi
  · rfl

theorem forLoop_LA {Ls Es : List Nat} (f : Ctx → Except Stop Ctx) (ep : Nat) (hep : ep ∈ Es)
    (hf : ∀ c c', f c = .ok c' → LA Ls Es c c') :
    ∀ (vs : List Nat) (c c' : Ctx), forLoop f ep vs c = .ok c' → LA Ls Es c c'
  | [], c, c', h => by
    simp only [forLoop, Except.ok.injEq] at h; subst h; exact LA.refl _ _ _
  | v :: vs, c, c', h => by
    simp only [forLoop, bind_ok] at h
    obtain ⟨c1, h1, h2⟩ := h
    exact ((LA.arg c ep v hep).trans (hf _ _ h1)).trans (forLoop_LA f ep hep hf vs c1 c' h2)

theorem walkLoop_LA {Ls Es : List Nat} (f : Ctx → Except Stop Ctx) (ep next : Nat) (ns : Bool) (hep : ep ∈ Es)
    (hf : ∀ c c', f c = .ok c' → LA Ls Es c c') :
    ∀ (fuel v : Nat) (c c' : Ctx), walkLoop f ep next ns fuel v c = .ok c' → LA Ls Es c c'
  | 0, v, c, c', h => by
    simp only [walkLoop] at h
    split at h
    · simp only [Except.ok.injEq] at h; subst h; exact LA.refl _ _ _
    · cases h
  | fuel + 1, v, c, c', h => by
    simp only [walkLoop] at h
    split at h
    · simp only [Except.ok.injEq] at h; subst h; exact LA.refl _ _ _
    · split at h
      · cases h
      · simp only [bind_ok] at h
        obtain ⟨c1, h1, h2⟩ := h
        exact ((LA.arg c ep v hep).trans (hf _ _ h1)).trans (walkLoop_LA f ep next ns hep hf fuel _ c1 c' h2)

section
variable (u : Nat → Bool) (Ls Es : List Nat)

mutual
theorem la_execS : ∀ (s : Stmt) (c c' : Ctx), (∀ i ∈ letsS s, i ∈ Ls) → (∀ i ∈ elemsS s, i ∈ Es) →
    execS u s c = .ok c' → LA Ls Es c c'
  | .require cs n, c, c', _, _, h => by
    simp only [execS, bind_ok] at h
    obtain ⟨b, _, h⟩ := h
    cases b <;> simp at h
    subst h; exact LA.refl _ _ _
  | .letL i e, c, c', hl, _, h => by
    simp only [execS, bind_ok, Except.ok.injEq] at h
    obtain ⟨v, _, h⟩ := h
    subst h
    have hi : i ∈ Ls := hl i (by simp [letsS])
    refine ⟨fun j hj => ?_, fun _ _ => rfl⟩
    simp only [upd]
    split
    · rename_i he; subst he; exact absurd hi hj
    · rfl
  | .assign st k0 k1 aop e, c, c', _, _, h => by
    simp only [execS] at h
    obtain ⟨_, _, _, _, _, _, _, _, _, rfl⟩ := assignStep_ok h
    exact LA.refl _ _ _
  | .ite cs t f, c, c', hl, he, h => by
    simp only [execS, bind_ok] at h
    obtain ⟨b, _, h⟩ := h
    cases b
    · exact la_execB f c c' (fun i hi => hl i (by simp [letsS, hi])) (fun i hi => he i (by simp [elemsS, hi]))
        (by simpa using h)
    · exact la_execB t c c' (fun i hi => hl i (by simp [letsS, hi])) (fun i hi => he i (by simp [elemsS, hi]))
        (by simpa using h)
  | .forIn ep ap body, c, c', hl, he, h => by
    simp only [execS] at h
    exact forLoop_LA _ ep (he ep (by simp [elemsS]))
      (fun c1 c2 h1 => la_execB body c1 c2 (fun i hi => hl i (by simp [letsS, hi]))
        (fun i hi => he i (by simp [elemsS, hi])) h1) _ c c' h
  | .walk ep head next ns body, c, c', hl, he, h => by
    simp only [execS, bind_ok] at h
    obtain ⟨v, _, h⟩ := h
    exact walkLoop_LA _ ep next ns (he ep (by simp [elemsS]))
      (fun c1 c2 h1 => la_execB body c1 c2 (fun i hi => hl i (by simp [letsS, hi]))
        (fun i hi => he i (by simp [elemsS, hi])) h1) _ v c c' h
theorem la_execB : ∀ (ss : List Stmt) (c c' : Ctx), (∀ i ∈ letsB ss, i ∈ Ls) → (∀ i ∈ elemsB ss, i ∈ Es) →
    execB u ss c = .ok c' → LA Ls Es c c'
  | [], c, c', _, _, h => by
    simp only [execB, Except.ok.injEq] at h; subst h; exact LA.refl _ _ _
  | s :: r, c, c', hl, he, h => by
    simp only [execB, bind_ok] at h
    obtain ⟨c1, h1, h2⟩ := h
    exact (la_execS s c c1 (fun i hi => hl i (by simp [letsB, hi])) (fun i hi => he i (by simp [elemsB, hi])) h1).trans
      (la_execB r c1 c' (fun i hi => hl i (by simp [letsB, hi])) (fun i hi => he i (by simp [elemsB, hi])) h2)
end
end

/-! Frames for a loop's body: cells of states it does not write, and the
form, keep their values. -/

/-- Cells of states in W keep their values. -/
def keepRel (W : List Nat) : StepRel where
  R c c' := ∀ st a b, st ∈ W → c'.store.get (st, a, b) = c.store.get (st, a, b)
  refl _ := by intros; rfl
  trans h1 h2 := by intro st a b h; rw [h2 st a b h, h1 st a b h]
  locs _ _ _ := by intros; rfl
  args _ _ _ := by intros; rfl

theorem keep_assign (W : List Nat) (u : Nat → Bool) :
    ∀ st k0 k1 aop e c c', avoidTest W st k0 k1 aop e = true → assignStep u st k0 k1 aop e c = .ok c' →
      (keepRel W).R c c' := by
  intro st k0 k1 aop e c c' hp h st' a' b' hn
  obtain ⟨v, a, b, nv, _, _, _, _, _, rfl⟩ := assignStep_ok h
  simp only [avoidTest, Bool.not_eq_true', List.contains_eq_mem, decide_eq_false_iff_not] at hp
  simp only [Store.get_set]
  have : (st', a', b') ≠ (st, a, b) := by intro he; cases he; exact hp hn
  simp [this]

theorem lin_assign (L : Lin) (u : Nat → Bool) :
    ∀ st k0 k1 aop e c c', avoidTest (L.map (·.2.st)) st k0 k1 aop e = true → assignStep u st k0 k1 aop e c = .ok c' →
      (linRel L).R c c' := by
  intro st k0 k1 aop e c c' hp h
  obtain ⟨v, a, b, nv, _, _, _, _, _, rfl⟩ := assignStep_ok h
  simp only [avoidTest, Bool.not_eq_true'] at hp
  show linVal L (c.store.set (st, a, b) nv) = linVal L c.store
  rw [linVal_set _ _ _ _ _ L (by intro hs; rw [scalarIn_avoid L st hp] at hs; cases hs), coefOf_avoid L st hp]
  simp

/-! Terms that do not mention some arguments evaluate the same when only
those arguments change. -/

def tNoArg (E : List Nat) : T → Bool
  | .arg i => !(E.contains i)
  | .add a b | .sub a b | .mul a b | .div a b => tNoArg E a && tNoArg E b
  | _ => true

theorem evalT_args {ρ args args' : Nat → Nat} {E : List Nat} (hE : ∀ i, i ∉ E → args' i = args i) :
    ∀ t : T, tNoArg E t = true → evalT ρ args' t = evalT ρ args t
  | .lit _, _ => rfl
  | .sym _, _ => rfl
  | .arg i, h => by
    simp only [tNoArg, Bool.not_eq_true', List.contains_eq_mem, decide_eq_false_iff_not] at h
    simp [evalT, hE i h]
  | .add a b, h | .sub a b, h | .mul a b, h | .div a b, h => by
    simp only [tNoArg, Bool.and_eq_true] at h
    simp only [evalT, evalT_args hE a h.1, evalT_args hE b h.2]

def formNoArg (E : List Nat) (f : Form) : Bool := f.2.all fun x => tNoArg E x.2

theorem wsum_args {ρ args args' : Nat → Nat} {E : List Nat} (hE : ∀ i, i ∉ E → args' i = args i) :
    ∀ l : List (Int × T), l.all (fun x => tNoArg E x.2) = true →
      wsum (atomVal ρ args') l = wsum (atomVal ρ args) l
  | [], _ => rfl
  | (k, t) :: r, h => by
    simp only [List.all_cons, Bool.and_eq_true] at h
    simp only [wsum, atomVal, evalT_args hE t h.1, wsum_args hE r h.2]

theorem formVal_args {ρ args args' : Nat → Nat} {E : List Nat} (hE : ∀ i, i ∉ E → args' i = args i)
    (f : Form) (h : formNoArg E f = true) : formVal ρ args' f = formVal ρ args f := by
  simp only [formVal, wsum_args hE f.2 h]

theorem dsum_args {ρ args args' : Nat → Nat} {E : List Nat} (hE : ∀ i, i ∉ E → args' i = args i) :
    ∀ ds : List (Int × T), ds.all (fun d => tNoArg E d.2) = true → dsum ρ args' ds = dsum ρ args ds
  | [], _ => rfl
  | (k, t) :: r, h => by
    simp only [List.all_cons, Bool.and_eq_true] at h
    simp only [dsum, evalT_args hE t h.1, dsum_args hE r h.2]

/-! Write guards. -/

inductive Mode where
  | fresh
  | down
  | once
  | anti
  deriving DecidableEq, Repr

/-- A threshold: a literal, or symbol j, the op's starting value of item j of the form. -/
def thrOk (L : Lin) : T → Bool
  | .lit _ => true
  | .sym j => decide (j < L.length)
  | _ => false

def thrVal (L : Lin) (s0 : Store) : T → Nat
  | .lit n => n
  | .sym j => rho0 L s0 j
  | _ => 0

theorem thr_eval {L : Lin} {s0 : Store} {ρ args : Nat → Nat} (hρ : ∀ j < L.length, ρ j = rho0 L s0 j) :
    ∀ t : T, thrOk L t = true → evalT ρ args t = some (thrVal L s0 t)
  | .lit _, _ => rfl
  | .sym j, h => by simp only [thrOk, decide_eq_true_eq] at h; simp [evalT, thrVal, hρ j h]
  | .arg _, h | .add _ _, h | .sub _ _, h | .mul _ _, h | .div _ _, h => by simp [thrOk] at h

/-- Key a is below some threshold. -/
def Below (L : Lin) (thr : List T) (s0 : Store) (a : Nat) : Prop := ∃ t ∈ thr, a < thrVal L s0 t

/-- What the guards keep between the op's start s0 and state s. -/
def Frozen (L : Lin) (G : List (Nat × Mode)) (thr : List T) (s0 s : Store) : Prop :=
  ∀ st m a b, (st, m) ∈ G →
    (m = .fresh → Below L thr s0 a → s.get (st, a, b) = s0.get (st, a, b)) ∧
    (m = .down → Below L thr s0 a → s.get (st, a, b) ≤ s0.get (st, a, b)) ∧
    (m = .once → 1 ≤ s0.get (st, a, b) → s.get (st, a, b) = s0.get (st, a, b)) ∧
    (m = .anti → s.get (st, a, b) ≤ s0.get (st, a, b))

theorem Frozen.refl (L : Lin) (G : List (Nat × Mode)) (thr : List T) (s : Store) : Frozen L G thr s s :=
  fun _ _ _ _ _ => ⟨fun _ _ => rfl, fun _ _ => Nat.le_refl _, fun _ _ => rfl, fun _ => Nat.le_refl _⟩

theorem Frozen.congr {L G thr s0 s s'} (h : Frozen L G thr s0 s)
    (he : ∀ st a b, st ∈ G.map (·.1) → s'.get (st, a, b) = s.get (st, a, b)) : Frozen L G thr s0 s' := by
  intro st m a b hm
  have e := he st a b (List.mem_map.mpr ⟨(st, m), hm, rfl⟩)
  rw [e]; exact h st m a b hm

/-- A path whose facts sum to 1 <= 0 is never taken. -/
def infeasible (F : List Form) : Bool := certLe (1, []) F

theorem infeasible_false (ρ args : Nat → Nat) (F : List Form) (hf : ∀ f ∈ F, formVal ρ args f ≤ 0)
    (h : infeasible F = true) : False := by
  have := certLe_sound ρ args _ F hf h
  simp [formVal, wsum] at this

def freshOk (thr : List T) (F : List Form) (k : T) : Bool := thr.all fun t => certLe (diffF t k) F

def guardOk (thr : List T) (F : List Form) (k cur tn : T) (aop : AOp) : Mode → Bool
  | .fresh => freshOk thr F k
  | .down => freshOk thr F k || aop == .sub || certLe (diffF tn cur) F
  | .once => certLe (linT cur) F
  | .anti => aop == .sub || certLe (diffF tn cur) F

def guardsOk (G : List (Nat × Mode)) (thr : List T) (F : List Form) (st : Nat) (k cur tn : T) (aop : AOp) : Bool :=
  G.all fun g => g.1 != st || guardOk thr F k cur tn aop g.2

/-! Else branches split by their first false atom. -/

def negA (a : Atom) : Atom := ⟨a.op.neg, a.l, a.r⟩

def elseConds : List Atom → List (List Atom)
  | [] => []
  | a :: r => [negA a] :: (elseConds r).map (a :: ·)

theorem elseConds_ok (c : Ctx) : ∀ cs : List Atom, evalCond c cs = .ok false →
    ∃ ds ∈ elseConds cs, evalCond c ds = .ok true
  | [], h => by simp [evalCond] at h
  | a :: r, h => by
    simp only [evalCond, bind_ok] at h
    obtain ⟨x, hx, y, hy, h⟩ := h
    cases hh : a.op.holds x y
    · refine ⟨[negA a], by simp [elseConds], ?_⟩
      simp only [evalCond, bind_ok, negA]
      exact ⟨x, hx, y, hy, by simp [Cmp.holds_neg _ _ _ hh]⟩
    · simp only [hh, ↓reduceIte] at h
      obtain ⟨ds, hm, hd⟩ := elseConds_ok c r h
      refine ⟨a :: ds, by simp [elseConds, hm], ?_⟩
      simp only [evalCond, bind_ok]
      exact ⟨x, hx, y, hy, by simp [hh, hd]⟩

/-! Stepping over a loop. -/

def loopOk (L : Lin) (A : Form) (G : List (Nat × Mode)) (s : Stmt) (σ : Sym) : Bool :=
  okS (avoidTest (L.map (·.2.st))) s && okS (avoidTest (G.map (·.1))) s &&
    σ.delta.all (fun d => tNoArg (elemsS s) d.2) && σ.facts.all (formNoArg (elemsS s)) &&
    formNoArg (elemsS s) A

/-- A cached cell survives loop s: s writes none of its state, and neither
its keys nor its value mention s's element arguments. -/
def keepC (s : Stmt) (x : (Nat × T × T) × T) : Bool :=
  okS (avoidTest [x.1.1]) s && tNoArg (elemsS s) x.1.2.1 && tNoArg (elemsS s) x.1.2.2 && tNoArg (elemsS s) x.2

/-- After loop s: the cells it may change dropped from the cache, a fresh
symbol for every local in H. -/
def havoc (σ : Sym) (H : List Nat) (s : Stmt) : Sym :=
  { σ with
    locs := fun i => if i ∈ H then .sym (σ.next + H.idxOf i) else .lit 0
    cache := σ.cache.filter (keepC s)
    next := σ.next + H.length }

/-! The checker. -/

def chkX (L : Lin) (A : Form) (le up split : Bool) (G : List (Nat × Mode)) (thr : List T) :
    List Nat → Nat → List Stmt → Sym → Bool
  | _, 0, _, _ => false
  | _, _ + 1, [], σ => infeasible σ.facts ||
    (if le then certOk A σ.facts σ.delta
     else if up then certLe (negF (normD σ.delta)) σ.facts else eqOk σ.facts σ.delta)
  | ls, n + 1, .require cs _ :: rest, σ => chkX L A le up split G thr ls n rest (condSym σ cs)
  | ls, n + 1, .letL i e :: rest, σ =>
    let r := symE σ e
    chkX L A le up split G thr (i :: ls) n rest { r.2 with locs := updT r.2.locs i r.1 }
  | ls, n + 1, .assign st k0 k1 aop e :: rest, σ =>
    let r1 := symE σ e
    let r2 := symE r1.2 k0
    let r3 := symE r2.2 k1
    let r4 := readCell r3.2 st r2.1 r3.1
    let tn := newVal aop r4.1 r1.1
    let co := coefOf L st
    (!(scalarIn L st) || (r2.1 == .lit 0 && r3.1 == .lit 0)) &&
    (guardsOk G thr r4.2.facts st r2.1 r4.1 tn aop || infeasible r4.2.facts) &&
    chkX L A le up split G thr ls n rest { r4.2 with
      cache := ((st, r2.1, r3.1), tn) :: r4.2.cache.filter (fun x => x.1.1 != st)
      delta := (co, tn) :: (-co, r4.1) :: r4.2.delta }
  | ls, n + 1, .ite cs t f :: rest, σ =>
    chkX L A le up split G thr ls n (t ++ rest) (condSym σ cs) &&
    (if split then (elseConds cs).all (fun ds => chkX L A le up split G thr ls n (f ++ rest) (condSym σ ds))
     else chkX L A le up split G thr ls n (f ++ rest) (elseSym σ cs))
  | ls, n + 1, .forIn ep ap b :: rest, σ =>
    loopOk L A G (.forIn ep ap b) σ &&
    chkX L A le up split G thr (ls ++ letsS (.forIn ep ap b)) n rest
      (havoc σ (ls ++ letsS (.forIn ep ap b)) (.forIn ep ap b))
  | ls, n + 1, .walk ep hd nx ns b :: rest, σ =>
    loopOk L A G (.walk ep hd nx ns b) σ &&
    chkX L A le up split G thr (ls ++ letsS (.walk ep hd nx ns b)) n rest
      (havoc σ (ls ++ letsS (.walk ep hd nx ns b)) (.walk ep hd nx ns b))

/-! Soundness. -/

/-- What the soundness induction carries besides Good. -/
structure Inv (L : Lin) (G : List (Nat × Mode)) (thr : List T) (s0 : Store) (ls : List Nat) (σ : Sym)
    (ρ : Nat → Nat) (c : Ctx) : Prop where
  locs : ∀ i, i ∉ ls → σ.locs i = .lit 0
  next : L.length ≤ σ.next
  rho : ∀ j < L.length, ρ j = rho0 L s0 j
  frozen : Frozen L G thr s0 c.store

theorem havoc_ok {L : Lin} {k : Int} {A : Form} {G : List (Nat × Mode)} {thr : List T} {s0 : Store}
    {ls : List Nat} {σ : Sym} {ρ : Nat → Nat} {c c1 : Ctx} (u : Nat → Bool) (s : Stmt)
    (g : Good L k A s0 σ ρ c) (iv : Inv L G thr s0 ls σ ρ c) (hok : loopOk L A G s σ = true)
    (he : execS u s c = .ok c1) :
    ∃ ρ', Good L k A s0 (havoc σ (ls ++ letsS s) s) ρ' c1 ∧
      Inv L G thr s0 (ls ++ letsS s) (havoc σ (ls ++ letsS s) s) ρ' c1 := by
  simp only [loopOk, Bool.and_eq_true] at hok
  obtain ⟨⟨⟨⟨hL, hG⟩, hD⟩, hF⟩, hA⟩ := hok
  have la := la_execS u (ls ++ letsS s) (elemsS s) s c c1 (fun i hi => by simp [hi]) (fun i hi => hi) he
  have lin : linVal L c1.store = linVal L c.store := rel_execS (linRel L) u _ (lin_assign L u) s c c1 hL he
  have keep := rel_execS (keepRel (G.map (·.1))) u _ (keep_assign _ u) s c c1 hG he
  have hE := la.2
  let ρ' : Nat → Nat := fun j => if σ.next ≤ j ∧ j < σ.next + (ls ++ letsS s).length then c1.locs ((ls ++ letsS s).getD (j - σ.next) 0) else ρ j
  have agree : ∀ j < σ.next, ρ' j = ρ j := by
    intro j hj; simp only [ρ']; split
    · rename_i h; omega
    · rfl
  have hD' : ∀ d ∈ σ.delta, tNoArg (elemsS s) d.2 = true := fun d hd => List.all_eq_true.mp hD d hd
  have hF' : ∀ f ∈ σ.facts, formNoArg (elemsS s) f = true := fun f hf => List.all_eq_true.mp hF f hf
  refine ⟨ρ', ?_, ?_⟩
  · exact {
      locs := fun i => by
        simp only [havoc]
        split
        · rename_i hi
          have hl : (ls ++ letsS s).idxOf i < (ls ++ letsS s).length := List.idxOf_lt_length_iff.mpr hi
          simp only [evalT, ρ']
          rw [if_pos ⟨by omega, by omega⟩, Nat.add_sub_cancel_left, List.getD_eq_getElem?_getD,
            List.getElem?_eq_getElem hl, Option.getD_some, List.getElem_idxOf]
        · rename_i hi
          have h0 := g.locs i
          have hz : σ.locs i = .lit 0 := iv.locs i (fun h => hi (List.mem_append_left _ h))
          rw [hz] at h0
          simp only [evalT, Option.some.injEq] at h0
          rw [la.1 i hi, ← h0]; rfl
      locsB := fun i => by
        simp only [havoc]
        split
        · rename_i hi
          have hl : (ls ++ letsS s).idxOf i < (ls ++ letsS s).length := List.idxOf_lt_length_iff.mpr hi
          simp only [T.lt, decide_eq_true_eq]; omega
        · rfl
      cache := fun x hx => by
        simp only [havoc, List.mem_filter, keepC, Bool.and_eq_true] at hx
        obtain ⟨hx, ⟨⟨hw, h1⟩, h2⟩, h3⟩ := hx
        obtain ⟨a, b, ha, hb, hv⟩ := g.cache x hx
        have hB := g.cacheB x hx
        have kp := rel_execS (keepRel [x.1.1]) u _ (keep_assign _ u) s c c1 hw he
        refine ⟨a, b, ?_, ?_, ?_⟩
        · rw [evalT_args hE _ h1, evalT_agree _ _ agree _ hB.1]; exact ha
        · rw [evalT_args hE _ h2, evalT_agree _ _ agree _ hB.2.1]; exact hb
        · rw [evalT_args hE _ h3, evalT_agree _ _ agree _ hB.2.2, kp x.1.1 a b (by simp)]; exact hv
      cacheB := fun x hx => by
        simp only [havoc, List.mem_filter] at hx
        have hB := g.cacheB x hx.1
        have hn : σ.next ≤ (havoc σ (ls ++ letsS s) s).next := by simp [havoc]
        exact ⟨T.lt_mono hn _ hB.1, T.lt_mono hn _ hB.2.1, T.lt_mono hn _ hB.2.2⟩
      deltaB := fun d hd => T.lt_mono (by simp [havoc]) _ (g.deltaB d hd)
      deltaE := fun d hd => by
        rw [evalT_args hE _ (hD' d hd), evalT_agree _ _ agree _ (g.deltaB d hd)]; exact g.deltaE d hd
      delta := by
        simp only [havoc]
        rw [lin, dsum_args hE _ hD, dsum_agree _ _ agree _ g.deltaB]; exact g.delta
      factsB := fun f hf => Form.lt_mono (by simp [havoc]) (g.factsB f hf)
      factsV := fun f hf => by
        rw [formVal_args hE f (hF' f hf), formVal_agree _ _ agree f (g.factsB f hf)]; exact g.factsV f hf
      aB := Form.lt_mono (by simp [havoc]) g.aB
      aV := by rw [formVal_args hE A hA, formVal_agree _ _ agree A g.aB]; exact g.aV }
  · exact {
      locs := fun i hi => by simp only [havoc]; rw [if_neg hi]
      next := by simp only [havoc]; have := iv.next; omega
      rho := fun j hj => by rw [agree j (Nat.lt_of_lt_of_le hj iv.next)]; exact iv.rho j hj
      frozen := iv.frozen.congr (fun st a b hm => keep st a b hm) }

theorem freshOk_sound {L : Lin} {s0 : Store} {thr : List T} {F : List Form} {kT : T} {ρ args : Nat → Nat} {a : Nat}
    (hthr : thr.all (thrOk L) = true) (hρ : ∀ j < L.length, ρ j = rho0 L s0 j)
    (hf : ∀ f ∈ F, formVal ρ args f ≤ 0) (hk : evalT ρ args kT = some a) (h : freshOk thr F kT = true) :
    ∀ a', Below L thr s0 a' → a' ≠ a := by
  intro a' ⟨t, ht, hlt⟩ he
  have h1 := certLe_sound ρ args _ F hf (List.all_eq_true.mp h t ht)
  have vt := linT_formVal ρ args t _ (thr_eval hρ t (List.all_eq_true.mp hthr t ht))
  have vk := linT_formVal ρ args kT a hk
  simp only [diffF, formVal_add, formVal_neg, vt, vk] at h1
  omega

theorem guard_sound {L : Lin} {G : List (Nat × Mode)} {s0 : Store} {thr : List T} {F : List Form}
    {kT cur tn : T} {aop : AOp} {ρ args : Nat → Nat} {st a b nv : Nat} {s : Store}
    (hthr : thr.all (thrOk L) = true) (hρ : ∀ j < L.length, ρ j = rho0 L s0 j)
    (hf : ∀ f ∈ F, formVal ρ args f ≤ 0) (hk : evalT ρ args kT = some a)
    (hcur : evalT ρ args cur = some (s.get (st, a, b))) (hnew : evalT ρ args tn = some nv)
    (hsub : aop = .sub → nv ≤ s.get (st, a, b))
    (fr : Frozen L G thr s0 s) (h : (guardsOk G thr F st kT cur tn aop || infeasible F) = true) :
    Frozen L G thr s0 (s.set (st, a, b) nv) := by
  simp only [Bool.or_eq_true] at h
  rcases h with h | h
  · intro st' m a' b' hm
    have fr0 := fr st' m a' b' hm
    simp only [Store.get_set]
    by_cases hc : (st', a', b') = (st, a, b)
    · simp only [hc, ↓reduceIte]
      simp only [Prod.mk.injEq] at hc
      obtain ⟨rfl, rfl, rfl⟩ := hc
      have hg := List.all_eq_true.mp h _ hm
      simp only [bne_self_eq_false, Bool.false_or] at hg
      cases m
      · simp only [guardOk] at hg
        exact ⟨fun _ hb => absurd rfl (freshOk_sound hthr hρ hf hk hg a' hb), (fun h => by cases h),
          (fun h => by cases h), (fun h => by cases h)⟩
      · simp only [guardOk, Bool.or_eq_true, beq_iff_eq] at hg
        refine ⟨(fun h => by cases h), fun _ hb => ?_, (fun h => by cases h), (fun h => by cases h)⟩
        have old := fr0.2.1 rfl hb
        rcases hg with (hg | hg) | hg
        · exact absurd rfl (freshOk_sound hthr hρ hf hk hg a' hb)
        · exact Nat.le_trans (hsub hg) old
        · have h1 := certLe_sound ρ args _ F hf hg
          simp only [diffF, formVal_add, formVal_neg, linT_formVal ρ args _ _ hnew,
            linT_formVal ρ args _ _ hcur] at h1
          omega
      · simp only [guardOk] at hg
        refine ⟨(fun h => by cases h), (fun h => by cases h), fun _ h1 => ?_, (fun h => by cases h)⟩
        have old := fr0.2.2.1 rfl h1
        have h2 := certLe_sound ρ args _ F hf hg
        rw [linT_formVal ρ args _ _ hcur] at h2
        omega
      · simp only [guardOk, Bool.or_eq_true, beq_iff_eq] at hg
        refine ⟨(fun h => by cases h), (fun h => by cases h), (fun h => by cases h), fun _ => ?_⟩
        have old := fr0.2.2.2 rfl
        rcases hg with hg | hg
        · exact Nat.le_trans (hsub hg) old
        · have h1 := certLe_sound ρ args _ F hf hg
          simp only [diffF, formVal_add, formVal_neg, linT_formVal ρ args _ _ hnew,
            linT_formVal ρ args _ _ hcur] at h1
          omega
    · rw [if_neg hc]; exact fr0
  · exact (infeasible_false ρ args F hf h).elim

theorem execB_cons {u : Nat → Bool} {s : Stmt} {r : List Stmt} {c c' : Ctx} (h : execB u (s :: r) c = .ok c') :
    ∃ c1, execS u s c = .ok c1 ∧ execB u r c1 = .ok c' := by
  simp only [execB, bind_ok] at h; exact h

theorem chkX_sound (L : Lin) (k : Int) (A : Form) (le up split : Bool) (G : List (Nat × Mode)) (thr : List T)
    (hthr : thr.all (thrOk L) = true) (u : Nat → Bool) (s0 : Store) :
    ∀ (n : Nat) (ls : List Nat) (ss : List Stmt) (σ : Sym) (ρ : Nat → Nat) (c c' : Ctx),
      Good L k A s0 σ ρ c → Inv L G thr s0 ls σ ρ c →
      chkX L A le up split G thr ls n ss σ = true → execB u ss c = .ok c' →
      ((le = false → up = false → linVal L c'.store = linVal L s0) ∧
       (le = false → up = true → linVal L s0 ≤ linVal L c'.store) ∧
       (le = true → linVal L s0 + k ≤ 0 → linVal L c'.store + k ≤ 0)) ∧ Frozen L G thr s0 c'.store
  | 0, _, _, _, _, _, _, _, _, h, _ => by simp [chkX] at h
  | n + 1, ls, [], σ, ρ, c, c', g, iv, h, he => by
    simp only [execB, Except.ok.injEq] at he; subst he
    refine ⟨?_, iv.frozen⟩
    simp only [chkX, Bool.or_eq_true] at h
    rcases h with h | h
    · exact (infeasible_false ρ c.args _ g.factsV h).elim
    have hd := g.delta
    cases le
    · cases up
      · simp only [Bool.false_eq_true, ↓reduceIte] at h
        have := eqOk_sound ρ c.args σ.facts σ.delta g.factsV g.deltaE h
        exact ⟨fun _ _ => by omega, fun _ h => absurd h (by simp), fun h => absurd h (by simp)⟩
      · simp only [Bool.false_eq_true, ↓reduceIte] at h
        have h1 := certLe_sound ρ c.args _ σ.facts g.factsV h
        have hd2 : formVal ρ c.args (normD σ.delta) = dsum ρ c.args σ.delta := by
          rw [dsum_norm ρ c.args σ.delta g.deltaE]; rfl
        rw [formVal_neg, hd2] at h1
        exact ⟨fun _ h => absurd h (by simp), fun _ _ => by omega, fun h => absurd h (by simp)⟩
    · simp only [↓reduceIte] at h
      refine ⟨fun h => absurd h (by simp), fun h => absurd h (by simp), fun _ hpre => ?_⟩
      have := certOk_sound ρ c.args A σ.facts σ.delta (by rw [g.aV]; exact hpre) g.factsV g.deltaE h
      rw [g.aV] at this; omega
  | n + 1, ls, .require cs nm :: rest, σ, ρ, c, c', g, iv, h, he => by
    simp only [chkX] at h
    simp only [execB, execS, bind_ok] at he
    obtain ⟨c1, ⟨b, hb0, hb⟩, he⟩ := he
    cases b <;> simp at hb
    subst hb
    obtain ⟨ρ', o⟩ := condSym_ok cs σ ρ g hb0
    refine chkX_sound L k A le up split G thr hthr u s0 n ls rest _ ρ' c c' o.good ?_ h he
    exact ⟨fun i hi => by rw [o.locs]; exact iv.locs i hi, Nat.le_trans iv.next o.next,
      fun j hj => by rw [o.agree j (Nat.lt_of_lt_of_le hj iv.next)]; exact iv.rho j hj, iv.frozen⟩
  | n + 1, ls, .letL i e :: rest, σ, ρ, c, c', g, iv, h, he => by
    simp only [chkX] at h
    simp only [execB, execS, bind_ok] at he
    obtain ⟨c1, ⟨v, hv, hc1⟩, he⟩ := he
    simp only [Except.ok.injEq] at hc1; subst hc1
    obtain ⟨ρ', o, ev, lt⟩ := symE_ok e σ v g hv
    have g' := o.good
    refine chkX_sound L k A le up split G thr hthr u s0 n (i :: ls) rest _ ρ' _ c' ?_ ?_ h he
    · exact { g' with
        locs := fun j => by
          simp only [updT, upd]; split
          · exact ev
          · exact g'.locs j
        locsB := fun j => by
          simp only [updT]; split
          · exact lt
          · exact g'.locsB j }
    · refine ⟨fun j hj => ?_, Nat.le_trans iv.next o.next,
        fun j hj => by rw [o.agree j (Nat.lt_of_lt_of_le hj iv.next)]; exact iv.rho j hj, iv.frozen⟩
      simp only [List.mem_cons, not_or] at hj
      simp only [updT, if_neg hj.1, o.locs]; exact iv.locs j hj.2
  | n + 1, ls, .assign st k0 k1 aop e :: rest, σ, ρ, c, c', g, iv, h, he => by
    simp only [chkX, Bool.and_eq_true] at h
    obtain ⟨⟨hsc, hgd⟩, h⟩ := h
    simp only [execB, execS, bind_ok] at he
    obtain ⟨c1, hc1, he⟩ := he
    obtain ⟨v, a, b, nv, hv, ha, hb, hnv, _, rfl⟩ := assignStep_ok hc1
    obtain ⟨ρ1, o1, e1, l1⟩ := symE_ok e σ v g hv
    obtain ⟨ρ2, o2, e2, l2⟩ := symE_ok k0 _ a o1.good ha
    obtain ⟨ρ3, o3, e3, l3⟩ := symE_ok k1 _ b o2.good hb
    have e2' := (evalT_agree _ _ o3.agree _ l2).trans e2
    obtain ⟨ρ4, o4, e4, l4, _⟩ := readCell_ok o3.good st _ _ a b e2' e3 (T.lt_mono o3.next _ l2) l3
    have g4 := o4.good
    have oall := o1.trans (o2.trans (o3.trans o4))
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
    have hsub : aop = .sub → nv ≤ c.store.get (st, a, b) := by
      intro hs; subst hs; simp only [AOp.apply] at hnv
      split at hnv
      · simp only [Except.ok.injEq] at hnv; omega
      · cases hnv
    have hρ4 : ∀ j < L.length, ρ4 j = rho0 L s0 j := fun j hj => by
      rw [oall.agree j (Nat.lt_of_lt_of_le hj iv.next)]; exact iv.rho j hj
    have fr' := guard_sound hthr hρ4 g4.factsV e2'' hcur hnew hsub iv.frozen hgd
    refine chkX_sound L k A le up split G thr hthr u s0 n ls rest _ ρ4 _ c' ?_ ?_ h he
    · exact { g4 with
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
    · exact ⟨fun i hi => by rw [oall.locs]; exact iv.locs i hi, Nat.le_trans iv.next oall.next, hρ4, fr'⟩
  | n + 1, ls, .ite cs t f :: rest, σ, ρ, c, c', g, iv, h, he => by
    simp only [chkX, Bool.and_eq_true] at h
    simp only [execB, execS, bind_ok] at he
    obtain ⟨c1, ⟨b, hb0, hb⟩, he⟩ := he
    have ivOf : ∀ {σ' ρ'}, SymOk L k A s0 σ σ' ρ ρ' c → Inv L G thr s0 ls σ' ρ' c := fun o =>
      ⟨fun i hi => by rw [o.locs]; exact iv.locs i hi, Nat.le_trans iv.next o.next,
        fun j hj => by rw [o.agree j (Nat.lt_of_lt_of_le hj iv.next)]; exact iv.rho j hj, iv.frozen⟩
    cases b
    · simp only [Bool.false_eq_true, ↓reduceIte] at hb
      have he' : execB u (f ++ rest) c = .ok c' := by rw [execB_append, hb]; exact he
      cases split
      · simp only [Bool.false_eq_true, ↓reduceIte] at h
        obtain ⟨ρ', o⟩ := elseSym_ok cs σ ρ g hb0
        exact chkX_sound L k A le up false G thr hthr u s0 n ls (f ++ rest) _ ρ' c c' o.good (ivOf o) h.2 he'
      · simp only [↓reduceIte] at h
        obtain ⟨ds, hm, hd⟩ := elseConds_ok c cs hb0
        obtain ⟨ρ', o⟩ := condSym_ok ds σ ρ g hd
        exact chkX_sound L k A le up true G thr hthr u s0 n ls (f ++ rest) _ ρ' c c' o.good (ivOf o)
          (List.all_eq_true.mp h.2 ds hm) he'
    · simp only [↓reduceIte] at hb
      obtain ⟨ρ', o⟩ := condSym_ok cs σ ρ g hb0
      exact chkX_sound L k A le up split G thr hthr u s0 n ls (t ++ rest) _ ρ' c c' o.good (ivOf o) h.1
        (by rw [execB_append, hb]; exact he)
  | n + 1, ls, .forIn ep ap bd :: rest, σ, ρ, c, c', g, iv, h, he => by
    simp only [chkX, Bool.and_eq_true] at h
    obtain ⟨c1, h1, h2⟩ := execB_cons he
    obtain ⟨ρ', g', iv'⟩ := havoc_ok u _ g iv h.1 h1
    exact chkX_sound L k A le up split G thr hthr u s0 n _ rest _ ρ' c1 c' g' iv' h.2 h2
  | n + 1, ls, .walk ep hd nx ns bd :: rest, σ, ρ, c, c', g, iv, h, he => by
    simp only [chkX, Bool.and_eq_true] at h
    obtain ⟨c1, h1, h2⟩ := execB_cons he
    obtain ⟨ρ', g', iv'⟩ := havoc_ok u _ g iv h.1 h1
    exact chkX_sound L k A le up split G thr hthr u s0 n _ rest _ ρ' c1 c' g' iv' h.2 h2

/-! Whole ops. -/

/-- One op passes: it writes none of the form's or the guarded states, or chkX passes. -/
def opX (L : Lin) (k : Int) (le up split : Bool) (G : List (Nat × Mode)) (thr : List T) (o : Op) : Bool :=
  (okB (avoidTest (L.map (·.2.st))) o.body && okB (avoidTest (G.map (·.1))) o.body) ||
    chkX L (formA L k) le up split G thr [] chkFuel o.body (symInit L)

theorem opX_sound (sp : Spec) (o : Op) (L : Lin) (k : Int) (le up split : Bool) (G : List (Nat × Mode))
    (thr : List T) (hthr : thr.all (thrOk L) = true) (h : opX L k le up split G thr o = true)
    (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) :
    ((le = false → up = false → linVal L (step sp o args arrs s) = linVal L s) ∧
     (le = false → up = true → linVal L s ≤ linVal L (step sp o args arrs s)) ∧
     (le = true → linVal L s + k ≤ 0 → linVal L (step sp o args arrs s) + k ≤ 0)) ∧
    Frozen L G thr s (step sp o args arrs s) := by
  simp only [opX, Bool.or_eq_true, Bool.and_eq_true] at h
  rcases h with ⟨hL, hG⟩ | h
  · have e := avoid_step sp o L hL args arrs s
    have kp := rel_step (keepRel (G.map (fun x : Nat × Mode => x.1)))
      (fun (s s' : Store) => ∀ st a b, st ∈ G.map (fun x : Nat × Mode => x.1) → s'.get (st, a, b) = s.get (st, a, b))
      (fun _ _ h => h) (fun _ _ _ _ _ => rfl) sp o _ (keep_assign _ sp.u128) hG args arrs s
    refine ⟨⟨fun _ _ => e, fun _ _ => by rw [e]; exact Int.le_refl _, fun _ hp => by rw [e]; exact hp⟩, ?_⟩
    exact (Frozen.refl L G thr s).congr kp
  · unfold step runOp
    split
    · rename_i c hc
      have iv : Inv L G thr s [] (symInit L) (rho0 L s) { store := s, args, locs := fun _ => 0, arrs, writes := 0 } :=
        ⟨fun _ _ => rfl, Nat.le_refl _, fun _ _ => rfl, Frozen.refl L G thr s⟩
      exact chkX_sound L k (formA L k) le up split G thr hthr sp.u128 s _ [] o.body (symInit L) _ _ c
        (good_init L k s args arrs) iv h hc
    · exact ⟨⟨fun _ _ => rfl, fun _ _ => Int.le_refl _, fun _ hp => hp⟩, Frozen.refl L G thr s⟩

/-! The statements the theorem files use. -/

/-- The guards hold for every op of the spec. -/
theorem kept_frozen (sp : Spec) (L : Lin) (k : Int) (le up split : Bool) (G : List (Nat × Mode)) (thr : List T)
    (hthr : thr.all (thrOk L) = true) (h : sp.ops.all (opX L k le up split G thr) = true) :
    ∀ o ∈ sp.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store), Frozen L G thr s (step sp o args arrs s) :=
  fun o ho args arrs s => (opX_sound sp o L k le up split G thr hthr (List.all_eq_true.mp h o ho) args arrs s).2

/-- No op lowers the form L. -/
theorem kept_upX (sp : Spec) (L : Lin) (split : Bool) (G : List (Nat × Mode)) (thr : List T)
    (hthr : thr.all (thrOk L) = true) (h : sp.ops.all (opX L 0 false true split G thr) = true) :
    ∀ o ∈ sp.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      linVal L s ≤ linVal L (step sp o args arrs s) :=
  fun o ho args arrs s =>
    (opX_sound sp o L 0 false true split G thr hthr (List.all_eq_true.mp h o ho) args arrs s).1.2.1 rfl rfl

/-- The spec's invariant n, as tlc run checks it, decided by chkX. -/
def invKeptX (sp : Spec) (n : String) (split : Bool) : Bool :=
  match invLin (sp.inv n) with
  | some (L, k, le) => sp.ops.all (opX L k le false split [] [])
  | none => false

theorem kept_invX (sp : Spec) (n : String) (split : Bool) (h : invKeptX sp n split = true) :
    Kept sp (fun s => (sp.inv n).holds s = true) := by
  unfold invKeptX at h
  split at h
  · rename_i L k le hl
    intro o ho args arrs s hs
    have hk := (opX_sound sp o L k le false split [] [] rfl (List.all_eq_true.mp h o ho) args arrs s).1
    rw [invLin_holds _ _ L k le hl] at hs ⊢
    rcases hs with ⟨hle, e⟩ | ⟨hle, e⟩
    · left; exact ⟨hle, by rw [hk.1 hle rfl]; exact e⟩
    · right; exact ⟨hle, hk.2.2 hle e⟩
  · cases h

end Invariants.Chk

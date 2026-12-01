/-
  An op's ensures and modifies clauses as Lean statements, and the frame
  check that proves modifies clauses. The parser bridge (Ledger/Parse.lean)
  reads the clauses into OpClauses (generated into Ledger/Clauses/NAME.lean
  by scripts/ledger-specs.sh); this file gives them their meaning, as
  docs/ARCHITECTURE.md ("Properties") and check.tl read them:

  - ensures C when P: on every completed run, if P held in the state before
    the op (every atom of P), every atom of C holds, its cells read in the
    state after the op and its old(..) cells in the state before. A cell of
    state st inside old(..) is the cell of state st + OLD in the AST.
    Clause arithmetic is over the naturals (cev): - truncates at 0, + and *
    do not wrap.
  - modifies L: every cell no entry of L covers keeps its value; an entry
    names a state and, for each key, an expression (read in the state
    before) or every key.

  Ens.Holds and ModOk are the statements; mod_step proves ModOk from mfB, a
  decided check that every write of the body names a covered cell by
  literal keys or by arguments no loop rebinds. read(..) goals (read sets,
  not state) are not stated: the bridge counts them as skipped.
-/
import Ledger.Frame

namespace Ledger

/-- A cell of state st read inside old(..) is state st + OLD in a clause. -/
def OLD : Nat := 1024

/-- One ensures clause: goal atoms, when atoms, and its source text. -/
structure Ens where
  goal : List Atom
  pre : List Atom
  text : String
  deriving Repr, Inhabited

/-- One modifies entry: a state, and per key an expression or every key. -/
structure ModCell where
  st : Nat
  k0 : Option Expr
  k1 : Option Expr
  deriving Inhabited

/-- On one line: the generated files must keep a structure's fields aligned. -/
instance : Repr ModCell where
  reprPrec m _ := Std.Format.text
    s!"\{ st := {m.st}, k0 := {(repr m.k0).pretty 100000}, k1 := {(repr m.k1).pretty 100000} }"

/-- An op's clauses as the bridge reads them. -/
structure OpClauses where
  op : String
  ens : List Ens
  /-- ensures clauses not stated here (read(..) goals, forms the bridge does not read) -/
  skipped : List String
  mods : Option (List ModCell)
  deriving Repr, Inhabited

/-- A clause cell: an old(..) cell from the state before, others from the state after. -/
def cread (pre post : Store) (st a b : Nat) : Nat :=
  if OLD ≤ st then pre.get (st - OLD, a, b) else post.get (st, a, b)

/-- A clause expression's value. -/
def cev (pre post : Store) (args : Nat → Nat) : Expr → Nat
  | .lit v => v
  | .arg i => args i
  | .cell st k0 k1 => cread pre post st (cev pre post args k0) (cev pre post args k1)
  | .add a b => cev pre post args a + cev pre post args b
  | .sub a b => cev pre post args a - cev pre post args b
  | .mul a b => cev pre post args a * cev pre post args b
  | .div a b => cev pre post args a / cev pre post args b
  | _ => 0

def CAtom (pre post : Store) (args : Nat → Nat) (a : Atom) : Prop :=
  a.op.holds (cev pre post args a.l) (cev pre post args a.r) = true

/-- An ensures clause holds between the state before and the state after. -/
def Ens.Holds (e : Ens) (pre post : Store) (args : Nat → Nat) : Prop :=
  (∀ a ∈ e.pre, CAtom pre pre args a) → ∀ a ∈ e.goal, CAtom pre post args a

/-- A modifies clause holds: a cell no entry covers keeps its value. -/
def ModOk (ms : List ModCell) (pre post : Store) (args : Nat → Nat) : Prop :=
  ∀ st a b, (∀ m ∈ ms, ¬(m.st = st ∧ (∀ k, m.k0 = some k → cev pre pre args k = a) ∧
      (∀ k, m.k1 = some k → cev pre pre args k = b))) →
    post.get (st, a, b) = pre.get (st, a, b)

/-! The frame check. -/

/-- A key the check can tie to a write: a literal, or an argument outside E
(the loops' element arguments). -/
def keyOk (E : List Nat) : Expr → Bool
  | .lit _ => true
  | .arg i => !E.contains i
  | _ => false

def mkOk (E : List Nat) : Option Expr → Bool
  | none => true
  | some k => keyOk E k

def mkMatch (E : List Nat) (m : Option Expr) (k : Expr) : Bool :=
  match m with
  | none => true
  | some k' => k' == k && keyOk E k

/-- Some entry covers a write of st at keys k0, k1. -/
def coversW (ms : List ModCell) (E : List Nat) (st : Nat) (k0 k1 : Expr) : Bool :=
  ms.any fun m => m.st == st && mkMatch E m.k0 k0 && mkMatch E m.k1 k1

mutual
/-- Every write is covered, and every loop's element argument is in E. -/
def mfS (ms : List ModCell) (E : List Nat) : Stmt → Bool
  | .assign st k0 k1 _ _ => coversW ms E st k0 k1
  | .ite _ t f => mfB ms E t && mfB ms E f
  | .forIn ep _ b => E.contains ep && mfB ms E b
  | .walk ep _ _ _ b => E.contains ep && mfB ms E b
  | .require _ _ => true
  | .letL _ _ => true
def mfB (ms : List ModCell) (E : List Nat) : List Stmt → Bool
  | [] => true
  | s :: r => mfS ms E s && mfB ms E r
end

mutual
/-- The element arguments of a statement's loops. -/
def loopsS : Stmt → List Nat
  | .ite _ t f => loopsB t ++ loopsB f
  | .forIn ep _ b => ep :: loopsB b
  | .walk ep _ _ _ b => ep :: loopsB b
  | _ => []
def loopsB : List Stmt → List Nat
  | [] => []
  | s :: r => loopsS s ++ loopsB r
end

def keyV (args : Nat → Nat) : Expr → Nat
  | .lit v => v
  | .arg i => args i
  | _ => 0

def mkHolds (args : Nat → Nat) : Option Expr → Nat → Prop
  | none, _ => True
  | some k, a => keyV args k = a

/-- A good entry (keys literals or arguments outside E) covers the cell. -/
def CovG (ms : List ModCell) (E : List Nat) (args : Nat → Nat) (st a b : Nat) : Prop :=
  ∃ m ∈ ms, m.st = st ∧ mkOk E m.k0 = true ∧ mkOk E m.k1 = true ∧ mkHolds args m.k0 a ∧ mkHolds args m.k1 b

theorem keyV_congr {E : List Nat} {args args' : Nat → Nat} (h : ∀ i, i ∉ E → args' i = args i) :
    ∀ k, keyOk E k = true → keyV args' k = keyV args k
  | .lit _, _ => rfl
  | .arg i, hk => by
    simp only [keyV]; exact h i (by simpa [keyOk] using hk)
  | .loc _, hk | .cell _ _ _, hk | .add _ _, hk | .sub _ _, hk | .mul _ _, hk | .div _ _, hk
  | .sum _, hk | .ksum _ _, hk | .bound, hk | .bound2, hk => by simp [keyOk] at hk

theorem mkHolds_congr {E : List Nat} {args args' : Nat → Nat} (h : ∀ i, i ∉ E → args' i = args i) :
    ∀ m a, mkOk E m = true → (mkHolds args' m a ↔ mkHolds args m a)
  | none, _, _ => Iff.rfl
  | some k, a, hk => by simp only [mkHolds]; rw [keyV_congr h k hk]

theorem covG_congr {ms : List ModCell} {E : List Nat} {args args' : Nat → Nat}
    (h : ∀ i, i ∉ E → args' i = args i) (st a b : Nat) :
    CovG ms E args' st a b ↔ CovG ms E args st a b := by
  constructor
  · rintro ⟨m, hm, h1, h2, h3, h4, h5⟩
    exact ⟨m, hm, h1, h2, h3, (mkHolds_congr h _ _ h2).1 h4, (mkHolds_congr h _ _ h3).1 h5⟩
  · rintro ⟨m, hm, h1, h2, h3, h4, h5⟩
    exact ⟨m, hm, h1, h2, h3, (mkHolds_congr h _ _ h2).2 h4, (mkHolds_congr h _ _ h3).2 h5⟩

/-- Arguments outside E as they were; cells no good entry covers as they were. -/
def MF (ms : List ModCell) (E : List Nat) (c c' : Ctx) : Prop :=
  (∀ i, i ∉ E → c'.args i = c.args i) ∧
    ∀ st a b, ¬CovG ms E c.args st a b → c'.store.get (st, a, b) = c.store.get (st, a, b)

theorem MF.refl (ms : List ModCell) (E : List Nat) (c : Ctx) : MF ms E c c :=
  ⟨fun _ _ => rfl, fun _ _ _ _ => rfl⟩

theorem MF.trans {ms : List ModCell} {E : List Nat} {a b c : Ctx} (h1 : MF ms E a b) (h2 : MF ms E b c) :
    MF ms E a c := by
  refine ⟨fun i hi => (h2.1 i hi).trans (h1.1 i hi), fun st x y hx => ?_⟩
  rw [h2.2 st x y (by rw [covG_congr h1.1]; exact hx), h1.2 st x y hx]

theorem MF.bind {ms : List ModCell} {E : List Nat} (c : Ctx) (ep v : Nat) (h : ep ∈ E) :
    MF ms E c { c with args := upd c.args ep v } := by
  refine ⟨fun i hi => ?_, fun _ _ _ _ => rfl⟩
  have : i ≠ ep := fun he => hi (he ▸ h)
  simp [upd, this]

theorem mkMatch_holds {E : List Nat} {m : Option Expr} {k : Expr} (c : Ctx) {a : Nat}
    (hm : mkMatch E m k = true) (ha : c.eval k = .ok a) : mkOk E m = true ∧ mkHolds c.args m a := by
  cases m with
  | none => exact ⟨rfl, trivial⟩
  | some k' =>
    simp only [mkMatch, Bool.and_eq_true, beq_iff_eq] at hm
    obtain ⟨rfl, hk⟩ := hm
    refine ⟨hk, ?_⟩
    cases k' with
    | lit v => simp only [Ctx.eval, evalE, Except.ok.injEq] at ha; exact ha
    | arg i => simp only [Ctx.eval, evalE, Except.ok.injEq] at ha; exact ha
    | _ => simp [keyOk] at hk

theorem mf_assign {u : Nat → Bool} {ms : List ModCell} {E : List Nat} {st k0 k1 aop e c c'}
    (hk : coversW ms E st k0 k1 = true) (h : assignStep u st k0 k1 aop e c = .ok c') : MF ms E c c' := by
  obtain ⟨v, a, b, nv, _, ha, hb, _, _, rfl⟩ := assignStep_ok h
  refine ⟨fun _ _ => rfl, fun st' x y hx => ?_⟩
  simp only [Store.get_set]
  have hne : (st', x, y) ≠ (st, a, b) := by
    intro he
    simp only [Prod.mk.injEq] at he
    obtain ⟨rfl, rfl, rfl⟩ := he
    apply hx
    simp only [coversW, List.any_eq_true, Bool.and_eq_true, beq_iff_eq] at hk
    obtain ⟨m, hm, ⟨hs, h0⟩, h1⟩ := hk
    obtain ⟨o0, q0⟩ := mkMatch_holds c h0 ha
    obtain ⟨o1, q1⟩ := mkMatch_holds c h1 hb
    exact ⟨m, hm, hs, o0, o1, q0, q1⟩
  simp [hne]

theorem mf_forLoop {ms : List ModCell} {E : List Nat} (ep : Nat) (hep : ep ∈ E) (f : Ctx → Except Stop Ctx)
    (hf : ∀ c c', f c = .ok c' → MF ms E c c') :
    ∀ (vs : List Nat) (c c' : Ctx), forLoop f ep vs c = .ok c' → MF ms E c c'
  | [], c, c', h => by
    simp only [forLoop, Except.ok.injEq] at h; subst h; exact MF.refl ms E c
  | v :: vs, c, c', h => by
    simp only [forLoop, bind_ok] at h
    obtain ⟨c1, h1, h2⟩ := h
    exact (MF.bind c ep v hep).trans ((hf _ _ h1).trans (mf_forLoop ep hep f hf vs c1 c' h2))

theorem mf_walkLoop {ms : List ModCell} {E : List Nat} (ep next : Nat) (ns : Bool) (hep : ep ∈ E)
    (f : Ctx → Except Stop Ctx) (hf : ∀ c c', f c = .ok c' → MF ms E c c') :
    ∀ (fuel v : Nat) (c c' : Ctx), walkLoop f ep next ns fuel v c = .ok c' → MF ms E c c'
  | 0, v, c, c', h => by
    simp only [walkLoop] at h
    split at h
    · simp only [Except.ok.injEq] at h; subst h; exact MF.refl ms E c
    · cases h
  | fuel + 1, v, c, c', h => by
    simp only [walkLoop] at h
    split at h
    · simp only [Except.ok.injEq] at h; subst h; exact MF.refl ms E c
    · split at h
      · cases h
      · simp only [bind_ok] at h
        obtain ⟨c1, h1, h2⟩ := h
        exact (MF.bind c ep v hep).trans ((hf _ _ h1).trans (mf_walkLoop ep next ns hep f hf fuel _ c1 c' h2))

mutual
theorem mf_execS (u : Nat → Bool) (ms : List ModCell) (E : List Nat) : ∀ (s : Stmt) (c c' : Ctx),
    mfS ms E s = true → execS u s c = .ok c' → MF ms E c c'
  | .require cs n, c, c', _, h => by
    simp only [execS, bind_ok] at h
    obtain ⟨b, _, h⟩ := h
    cases b <;> simp at h
    subst h; exact MF.refl ms E c
  | .letL j e, c, c', _, h => by
    simp only [execS, bind_ok, Except.ok.injEq] at h
    obtain ⟨v, _, h⟩ := h
    subst h; exact ⟨fun _ _ => rfl, fun _ _ _ _ => rfl⟩
  | .assign st k0 k1 aop e, c, c', hok, h => by
    simp only [mfS] at hok
    simp only [execS] at h
    exact mf_assign hok h
  | .ite cs t f, c, c', hok, h => by
    simp only [mfS, Bool.and_eq_true] at hok
    simp only [execS, bind_ok] at h
    obtain ⟨b, _, h⟩ := h
    cases b
    · exact mf_execB u ms E f c c' hok.2 (by simpa using h)
    · exact mf_execB u ms E t c c' hok.1 (by simpa using h)
  | .forIn ep ap body, c, c', hok, h => by
    simp only [mfS, Bool.and_eq_true, List.contains_iff_mem] at hok
    simp only [execS] at h
    exact mf_forLoop ep hok.1 _ (fun c1 c2 h1 => mf_execB u ms E body c1 c2 hok.2 h1) _ c c' h
  | .walk ep head next ns body, c, c', hok, h => by
    simp only [mfS, Bool.and_eq_true, List.contains_iff_mem] at hok
    simp only [execS, bind_ok] at h
    obtain ⟨v, _, h⟩ := h
    exact mf_walkLoop ep next ns hok.1 _ (fun c1 c2 h1 => mf_execB u ms E body c1 c2 hok.2 h1) _ v c c' h
theorem mf_execB (u : Nat → Bool) (ms : List ModCell) (E : List Nat) : ∀ (ss : List Stmt) (c c' : Ctx),
    mfB ms E ss = true → execB u ss c = .ok c' → MF ms E c c'
  | [], c, c', _, h => by
    simp only [execB, Except.ok.injEq] at h; subst h; exact MF.refl ms E c
  | s :: r, c, c', hok, h => by
    simp only [mfB, Bool.and_eq_true] at hok
    simp only [execB, bind_ok] at h
    obtain ⟨c1, h1, h2⟩ := h
    exact (mf_execS u ms E s c c1 hok.1 h1).trans (mf_execB u ms E r c1 c' hok.2 h2)
end

theorem keyV_cev {E : List Nat} (pre post : Store) (args : Nat → Nat) :
    ∀ k, keyOk E k = true → cev pre post args k = keyV args k
  | .lit _, _ => rfl
  | .arg _, _ => rfl
  | .loc _, hk | .cell _ _ _, hk | .add _ _, hk | .sub _ _, hk | .mul _ _, hk | .div _ _, hk
  | .sum _, hk | .ksum _ _, hk | .bound, hk | .bound2, hk => by simp [keyOk] at hk

/-- An op whose writes all pass the frame check keeps every cell its
modifies clause does not cover (a revert or fault keeps them all). -/
theorem mod_step (sp : Spec) (o : Op) (ms : List ModCell) (hok : mfB ms (loopsB o.body) o.body = true)
    (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) : ModOk ms s (step sp o args arrs s) args := by
  intro st a b hn
  unfold step runOp
  split
  · rename_i c hc
    refine (mf_execB sp.u128 ms _ o.body _ c hok hc).2 st a b ?_
    rintro ⟨m, hm, h1, h2, h3, h4, h5⟩
    refine hn m hm ⟨h1, fun k hk => ?_, fun k hk => ?_⟩
    · rw [hk] at h2 h4; simp only [mkOk] at h2; simp only [mkHolds] at h4
      rw [keyV_cev s s args k h2]; exact h4
    · rw [hk] at h3 h5; simp only [mkOk] at h3; simp only [mkHolds] at h5
      rw [keyV_cev s s args k h3]; exact h5
  · rfl

end Ledger

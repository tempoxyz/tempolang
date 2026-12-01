/-
  Proofs about what an op's writes can do, for every op whose writes pass a
  syntactic test: a relation on contexts that every passing write, every
  let and every loop binding respects holds between an op's start and any
  context it completes in (rel_execB). Its instances: cells of a state no
  write names never change (frame), cells only += writes touch never fall
  (monotone), cells only -= writes touch never rise (antitone), and a cell
  that holds k keeps it when every write of its state sets the literal k
  (once).
-/
import Ledger.Semantics

namespace Ledger

theorem bind_ok {ε α β} {x : Except ε α} {f : α → Except ε β} {b : β} :
    (x >>= f) = .ok b ↔ ∃ a, x = .ok a ∧ f a = .ok b := by
  cases x <;> simp [bind, Except.bind]

theorem ite_ok {ε α} {p : Bool} {a b : α} {e : ε} :
    (if p then (.ok a : Except ε α) else .error e) = .ok b ↔ p = true ∧ a = b := by
  cases p <;> simp

/-- A relation every allowed step of a body respects. -/
structure StepRel where
  R : Ctx → Ctx → Prop
  refl : ∀ c, R c c
  trans : ∀ {a b c}, R a b → R b c → R a c
  locs : ∀ c i v, R c { c with locs := upd c.locs i v }
  args : ∀ c i v, R c { c with args := upd c.args i v }

abbrev WriteTest := Nat → Expr → Expr → AOp → Expr → Bool

mutual
/-- Every assignment in the statement passes p. -/
def okS (p : WriteTest) : Stmt → Bool
  | .assign st k0 k1 aop e => p st k0 k1 aop e
  | .ite _ t f => okB p t && okB p f
  | .forIn _ _ b => okB p b
  | .walk _ _ _ _ b => okB p b
  | .require _ _ => true
  | .letL _ _ => true
def okB (p : WriteTest) : List Stmt → Bool
  | [] => true
  | s :: r => okS p s && okB p r
end

theorem assignStep_ok {u st k0 k1 aop e c c'} (h : assignStep u st k0 k1 aop e c = .ok c') :
    ∃ v a b nv, c.eval e = .ok v ∧ c.eval k0 = .ok a ∧ c.eval k1 = .ok b ∧
      aop.apply (c.store.get (st, a, b)) v = .ok nv ∧ ¬(u st = true ∧ W128 ≤ nv) ∧
      c' = { c with store := c.store.set (st, a, b) nv, writes := c.writes + 1 } := by
  simp only [assignStep, bind_ok] at h
  obtain ⟨v, hv, a, ha, b, hb, nv, hnv, h⟩ := h
  refine ⟨v, a, b, nv, hv, ha, hb, hnv, ?_⟩
  split at h
  · cases h
  · rename_i hc; simp only [Except.ok.injEq] at h
    exact ⟨by simpa using hc, h.symm⟩

theorem forLoop_rel (S : StepRel) (f : Ctx → Except Stop Ctx) (ep : Nat)
    (hf : ∀ c c', f c = .ok c' → S.R c c') :
    ∀ (vs : List Nat) (c c' : Ctx), forLoop f ep vs c = .ok c' → S.R c c'
  | [], c, c', h => by
    simp only [forLoop, Except.ok.injEq] at h; subst h; exact S.refl c
  | v :: vs, c, c', h => by
    simp only [forLoop, bind_ok] at h
    obtain ⟨c1, h1, h2⟩ := h
    exact S.trans (S.trans (S.args c ep v) (hf _ _ h1)) (forLoop_rel S f ep hf vs c1 c' h2)

theorem walkLoop_rel (S : StepRel) (f : Ctx → Except Stop Ctx) (ep next : Nat) (ns : Bool)
    (hf : ∀ c c', f c = .ok c' → S.R c c') :
    ∀ (fuel v : Nat) (c c' : Ctx), walkLoop f ep next ns fuel v c = .ok c' → S.R c c'
  | 0, v, c, c', h => by
    simp only [walkLoop] at h
    split at h
    · simp only [Except.ok.injEq] at h; subst h; exact S.refl c
    · cases h
  | fuel + 1, v, c, c', h => by
    simp only [walkLoop] at h
    split at h
    · simp only [Except.ok.injEq] at h; subst h; exact S.refl c
    · split at h
      · cases h
      · simp only [bind_ok] at h
        obtain ⟨c1, h1, h2⟩ := h
        exact S.trans (S.trans (S.args c ep v) (hf _ _ h1)) (walkLoop_rel S f ep next ns hf fuel _ c1 c' h2)

section
variable (S : StepRel) (u : Nat → Bool) (p : WriteTest)
  (hp : ∀ st k0 k1 aop e c c', p st k0 k1 aop e = true → assignStep u st k0 k1 aop e c = .ok c' → S.R c c')
include hp

mutual
theorem rel_execS : ∀ (s : Stmt) (c c' : Ctx), okS p s = true → execS u s c = .ok c' → S.R c c'
  | .require cs n, c, c', _, h => by
    simp only [execS, bind_ok] at h
    obtain ⟨b, _, h⟩ := h
    cases b <;> simp at h
    subst h; exact S.refl c
  | .letL i e, c, c', _, h => by
    simp only [execS, bind_ok, Except.ok.injEq] at h
    obtain ⟨v, _, h⟩ := h
    subst h; exact S.locs c i v
  | .assign st k0 k1 aop e, c, c', hok, h => by
    simp only [okS] at hok
    simp only [execS] at h
    exact hp st k0 k1 aop e c c' hok h
  | .ite cs t f, c, c', hok, h => by
    simp only [okS, Bool.and_eq_true] at hok
    simp only [execS, bind_ok] at h
    obtain ⟨b, _, h⟩ := h
    cases b
    · exact rel_execB f c c' hok.2 (by simpa using h)
    · exact rel_execB t c c' hok.1 (by simpa using h)
  | .forIn ep ap body, c, c', hok, h => by
    simp only [okS] at hok
    simp only [execS] at h
    exact forLoop_rel S _ ep (fun c1 c2 h1 => rel_execB body c1 c2 hok h1) _ c c' h
  | .walk ep head next ns body, c, c', hok, h => by
    simp only [okS] at hok
    simp only [execS, bind_ok] at h
    obtain ⟨v, _, h⟩ := h
    exact walkLoop_rel S _ ep next ns (fun c1 c2 h1 => rel_execB body c1 c2 hok h1) _ v c c' h
theorem rel_execB : ∀ (ss : List Stmt) (c c' : Ctx), okB p ss = true → execB u ss c = .ok c' → S.R c c'
  | [], c, c', _, h => by
    simp only [execB, Except.ok.injEq] at h; subst h; exact S.refl c
  | s :: r, c, c', hok, h => by
    simp only [okB, Bool.and_eq_true] at hok
    simp only [execB, bind_ok] at h
    obtain ⟨c1, h1, h2⟩ := h
    exact S.trans (rel_execS s c c1 hok.1 h1) (rel_execB r c1 c' hok.2 h2)
end
end

/-- The relation, from an op's start to the state it ends in (a revert or
fault leaves the state as it was). -/
theorem rel_step (S : StepRel) (Q : Store → Store → Prop) (hQ : ∀ c c', S.R c c' → Q c.store c'.store)
    (hrefl : ∀ s, Q s s) (sp : Spec) (o : Op) (p : WriteTest)
    (hp : ∀ st k0 k1 aop e c c', p st k0 k1 aop e = true → assignStep sp.u128 st k0 k1 aop e c = .ok c' → S.R c c')
    (hok : okB p o.body = true) (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) :
    Q s (step sp o args arrs s) := by
  unfold step runOp
  split
  · rename_i c hc
    exact hQ _ _ (rel_execB S sp.u128 p hp o.body _ c hok hc)
  · exact hrefl s

/-! Instances. -/

/-- States in W are the only ones written: every other cell keeps its value. -/
def frameRel (W : List Nat) : StepRel where
  R c c' := ∀ st a b, st ∉ W → c'.store.get (st, a, b) = c.store.get (st, a, b)
  refl _ := by intros; rfl
  trans h1 h2 := by intro st a b h; rw [h2 st a b h, h1 st a b h]
  locs _ _ _ := by intros; rfl
  args _ _ _ := by intros; rfl

def frameTest (W : List Nat) : WriteTest := fun st _ _ _ _ => decide (st ∈ W)

theorem frame_assign (W : List Nat) (u : Nat → Bool) :
    ∀ st k0 k1 aop e c c', frameTest W st k0 k1 aop e = true → assignStep u st k0 k1 aop e c = .ok c' →
      (frameRel W).R c c' := by
  intro st k0 k1 aop e c c' hp h st' a' b' hn
  obtain ⟨v, a, b, nv, _, _, _, _, _, rfl⟩ := assignStep_ok h
  simp only [frameTest, decide_eq_true_eq] at hp
  simp only [Store.get_set]
  have : (st', a', b') ≠ (st, a, b) := by intro he; cases he; exact hn hp
  simp [this]

/-- An op whose writes all name states in W leaves every other state's
cells as they were. -/
theorem frame_step (sp : Spec) (o : Op) (W : List Nat) (hok : okB (frameTest W) o.body = true)
    (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (st a b : Nat) (hn : st ∉ W) :
    (step sp o args arrs s).get (st, a, b) = s.get (st, a, b) :=
  rel_step (frameRel W) (fun s s' => ∀ st a b, st ∉ W → s'.get (st, a, b) = s.get (st, a, b))
    (fun _ _ h => h) (fun _ _ _ _ _ => rfl) sp o (frameTest W) (frame_assign W sp.u128) hok args arrs s st a b hn

/-- Every cell of state v never falls. -/
def monoRel (v : Nat) : StepRel where
  R c c' := ∀ a b, c.store.get (v, a, b) ≤ c'.store.get (v, a, b)
  refl _ := by intros; exact Nat.le_refl _
  trans h1 h2 := by intro a b; exact Nat.le_trans (h1 a b) (h2 a b)
  locs _ _ _ := by intros; exact Nat.le_refl _
  args _ _ _ := by intros; exact Nat.le_refl _

def monoTest (v : Nat) : WriteTest := fun st _ _ aop _ => st != v || aop == .add

theorem mono_assign (v : Nat) (u : Nat → Bool) :
    ∀ st k0 k1 aop e c c', monoTest v st k0 k1 aop e = true → assignStep u st k0 k1 aop e c = .ok c' →
      (monoRel v).R c c' := by
  intro st k0 k1 aop e c c' hp h a' b'
  obtain ⟨x, a, b, nv, _, _, _, hnv, _, rfl⟩ := assignStep_ok h
  simp only [Store.get_set]
  split
  · rename_i he
    cases he
    simp only [monoTest, bne_self_eq_false, Bool.false_or, beq_iff_eq] at hp
    subst hp
    simp only [AOp.apply] at hnv
    split at hnv
    · simp only [Except.ok.injEq] at hnv; omega
    · cases hnv
  · exact Nat.le_refl _

theorem mono_step (sp : Spec) (o : Op) (v : Nat) (hok : okB (monoTest v) o.body = true)
    (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat) :
    s.get (v, a, b) ≤ (step sp o args arrs s).get (v, a, b) :=
  rel_step (monoRel v) (fun s s' => ∀ a b, s.get (v, a, b) ≤ s'.get (v, a, b))
    (fun _ _ h => h) (fun _ _ _ => Nat.le_refl _) sp o (monoTest v) (mono_assign v sp.u128) hok args arrs s a b

/-- Every cell of state v never rises. -/
def antiRel (v : Nat) : StepRel where
  R c c' := ∀ a b, c'.store.get (v, a, b) ≤ c.store.get (v, a, b)
  refl _ := by intros; exact Nat.le_refl _
  trans h1 h2 := by intro a b; exact Nat.le_trans (h2 a b) (h1 a b)
  locs _ _ _ := by intros; exact Nat.le_refl _
  args _ _ _ := by intros; exact Nat.le_refl _

def antiTest (v : Nat) : WriteTest := fun st _ _ aop _ => st != v || aop == .sub

theorem anti_assign (v : Nat) (u : Nat → Bool) :
    ∀ st k0 k1 aop e c c', antiTest v st k0 k1 aop e = true → assignStep u st k0 k1 aop e c = .ok c' →
      (antiRel v).R c c' := by
  intro st k0 k1 aop e c c' hp h a' b'
  obtain ⟨x, a, b, nv, _, _, _, hnv, _, rfl⟩ := assignStep_ok h
  simp only [Store.get_set]
  split
  · rename_i he
    cases he
    simp only [antiTest, bne_self_eq_false, Bool.false_or, beq_iff_eq] at hp
    subst hp
    simp only [AOp.apply] at hnv
    split at hnv
    · simp only [Except.ok.injEq] at hnv; omega
    · cases hnv
  · exact Nat.le_refl _

theorem anti_step (sp : Spec) (o : Op) (v : Nat) (hok : okB (antiTest v) o.body = true)
    (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat) :
    (step sp o args arrs s).get (v, a, b) ≤ s.get (v, a, b) :=
  rel_step (antiRel v) (fun s s' => ∀ a b, s'.get (v, a, b) ≤ s.get (v, a, b))
    (fun _ _ h => h) (fun _ _ _ => Nat.le_refl _) sp o (antiTest v) (anti_assign v sp.u128) hok args arrs s a b

/-- A cell of state v that holds k keeps it. -/
def onceRel (v k : Nat) : StepRel where
  R c c' := ∀ a b, c.store.get (v, a, b) = k → c'.store.get (v, a, b) = k
  refl _ := by intros; assumption
  trans h1 h2 := by intro a b h; exact h2 a b (h1 a b h)
  locs _ _ _ := by intros; assumption
  args _ _ _ := by intros; assumption

def onceTest (v k : Nat) : WriteTest := fun st _ _ aop e => st != v || (aop == .set && e == .lit k)

theorem once_assign (v k : Nat) (u : Nat → Bool) :
    ∀ st k0 k1 aop e c c', onceTest v k st k0 k1 aop e = true → assignStep u st k0 k1 aop e c = .ok c' →
      (onceRel v k).R c c' := by
  intro st k0 k1 aop e c c' hp h a' b' hk
  obtain ⟨x, a, b, nv, hx, _, _, hnv, _, rfl⟩ := assignStep_ok h
  simp only [Store.get_set]
  split
  · rename_i he
    cases he
    simp only [onceTest, bne_self_eq_false, Bool.false_or, Bool.and_eq_true, beq_iff_eq] at hp
    obtain ⟨rfl, rfl⟩ := hp
    simp only [Ctx.eval, evalE, Except.ok.injEq] at hx
    simp only [AOp.apply, Except.ok.injEq] at hnv
    omega
  · exact hk

theorem once_step (sp : Spec) (o : Op) (v k : Nat) (hok : okB (onceTest v k) o.body = true)
    (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat) (h : s.get (v, a, b) = k) :
    (step sp o args arrs s).get (v, a, b) = k :=
  rel_step (onceRel v k) (fun s s' => ∀ a b, s.get (v, a, b) = k → s'.get (v, a, b) = k)
    (fun _ _ h => h) (fun _ _ _ h => h) sp o (onceTest v k) (once_assign v k sp.u128) hok args arrs s a b h

end Ledger

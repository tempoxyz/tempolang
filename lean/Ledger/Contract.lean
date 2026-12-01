/-
  Per-op contracts: what an op that completes says about the state before
  it and the state after it. tl-ledger states them as `ensures` and
  `modifies` clauses and as requires; tempo's step checks (an update was
  signed by its account, a migration only of a fresh account, a role holder
  called) are of this kind. These are proved over the semantics, not taken
  from the clauses (Ledger/Clause.lean states the clauses themselves, and
  Invariants/Clauses/ proves the ones the tactics reach):

  - leading requires (leadReq): the require statements an op starts with,
    before any let, write or branch, hold in the state before the op
    whenever it completes (leadReq_pre). An op's authorization checks are
    such requires.
  - keyed frames (kframe_step): when every write of state st names key 0 by
    argument i and no loop rebinds argument i, an op changes no cell of st
    at another key 0.
  - exact post-states: execB_require and execB_assign unfold an op's body
    one statement at a time, so a straight-line op's completed state is
    computed as a chain of Store.set from the state before it.
-/
import Ledger.Frame

namespace Ledger

/-- An atom holds in store s, on arguments args, before any let (locals 0). -/
def AtomPre (s : Store) (args : Nat → Nat) (a : Atom) : Prop :=
  ∃ x y, evalE s args (fun _ => 0) a.l = .ok x ∧ evalE s args (fun _ => 0) a.r = .ok y ∧
    a.op.holds x y = true

theorem evalCond_atoms (c : Ctx) : ∀ (cs : List Atom), evalCond c cs = .ok true →
    ∀ a ∈ cs, ∃ x y, c.eval a.l = .ok x ∧ c.eval a.r = .ok y ∧ a.op.holds x y = true
  | [], _ => by intro a ha; cases ha
  | a :: rest, h => by
    simp only [evalCond, bind_ok] at h
    obtain ⟨x, hx, y, hy, h⟩ := h
    split at h
    · rename_i hh
      intro b hb
      cases hb with
      | head => exact ⟨x, y, hx, hy, hh⟩
      | tail _ hb => exact evalCond_atoms c rest h b hb
    · cases h

/-- The atoms of the requires an op's body starts with. -/
def leadReq : List Stmt → List Atom
  | .require cs _ :: rest => cs ++ leadReq rest
  | _ => []

theorem execB_require (u : Nat → Bool) (cs : List Atom) (n : String) (rest : List Stmt) (c c' : Ctx) :
    execB u (.require cs n :: rest) c = .ok c' ↔ evalCond c cs = .ok true ∧ execB u rest c = .ok c' := by
  simp only [execB, execS, bind_ok]
  constructor
  · rintro ⟨c1, ⟨b, hb, h1⟩, h2⟩
    cases b
    · simp at h1
    · simp only [↓reduceIte, Except.ok.injEq] at h1; subst h1; exact ⟨hb, h2⟩
  · rintro ⟨hb, h2⟩
    exact ⟨c, ⟨true, hb, rfl⟩, h2⟩

theorem leadReq_ctx (u : Nat → Bool) : ∀ (ss : List Stmt) (c c' : Ctx), execB u ss c = .ok c' →
    ∀ a ∈ leadReq ss, ∃ x y, c.eval a.l = .ok x ∧ c.eval a.r = .ok y ∧ a.op.holds x y = true
  | [], _, _, _ => by intro a ha; simp [leadReq] at ha
  | .require cs n :: rest, c, c', h => by
    rw [execB_require] at h
    intro a ha
    simp only [leadReq, List.mem_append] at ha
    rcases ha with ha | ha
    · exact evalCond_atoms c cs h.1 a ha
    · exact leadReq_ctx u rest c c' h.2 a ha
  | .letL _ _ :: _, _, _, _ => by intro a ha; simp [leadReq] at ha
  | .assign _ _ _ _ _ :: _, _, _, _ => by intro a ha; simp [leadReq] at ha
  | .ite _ _ _ :: _, _, _, _ => by intro a ha; simp [leadReq] at ha
  | .forIn _ _ _ :: _, _, _, _ => by intro a ha; simp [leadReq] at ha
  | .walk _ _ _ _ _ :: _, _, _, _ => by intro a ha; simp [leadReq] at ha

/-- An op that completes started in a state where its leading requires held. -/
theorem leadReq_pre (sp : Spec) (o : Op) (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (h : (runOp sp o args arrs s).1 = .ok) : ∀ a ∈ leadReq o.body, AtomPre s args a := by
  unfold runOp at h
  split at h
  · rename_i c hc
    exact leadReq_ctx sp.u128 o.body _ c hc
  · cases h

/-! Unfolding a body statement by statement. -/

theorem execB_assign (u : Nat → Bool) (st : Nat) (k0 k1 : Expr) (aop : AOp) (e : Expr)
    (rest : List Stmt) (c : Ctx) :
    execB u (.assign st k0 k1 aop e :: rest) c = (assignStep u st k0 k1 aop e c >>= execB u rest) := by
  simp only [execB, execS]

theorem execB_nil (u : Nat → Bool) (c c' : Ctx) : execB u [] c = .ok c' ↔ c = c' := by
  simp [execB]

/-! Keyed frames. -/

mutual
/-- Every write of state st names key 0 by argument i, and no loop binds i. -/
def kfS (st i : Nat) : Stmt → Bool
  | .assign st' k0 _ _ _ => st' != st || k0 == .arg i
  | .ite _ t f => kfB st i t && kfB st i f
  | .forIn ep _ b => ep != i && kfB st i b
  | .walk ep _ _ _ b => ep != i && kfB st i b
  | .require _ _ => true
  | .letL _ _ => true
def kfB (st i : Nat) : List Stmt → Bool
  | [] => true
  | s :: r => kfS st i s && kfB st i r
end

/-- Argument i is as it was, and st's cells at any other key 0 too. -/
def KF (st i : Nat) (c c' : Ctx) : Prop :=
  c'.args i = c.args i ∧ ∀ a b, a ≠ c.args i → c'.store.get (st, a, b) = c.store.get (st, a, b)

theorem KF.refl (st i : Nat) (c : Ctx) : KF st i c c := ⟨rfl, fun _ _ _ => rfl⟩

theorem KF.trans {st i : Nat} {a b c : Ctx} (h1 : KF st i a b) (h2 : KF st i b c) : KF st i a c := by
  refine ⟨h2.1.trans h1.1, fun x y hx => ?_⟩
  rw [h2.2 x y (by rw [h1.1]; exact hx), h1.2 x y hx]

theorem KF.bind {st i ep : Nat} (c : Ctx) (v : Nat) (h : ep ≠ i) :
    KF st i c { c with args := upd c.args ep v } := by
  refine ⟨?_, fun _ _ _ => rfl⟩
  simp [upd, Ne.symm h]

theorem kf_assign {u st i st' k0 k1 aop e c c'} (hk : (st' != st || k0 == .arg i) = true)
    (h : assignStep u st' k0 k1 aop e c = .ok c') : KF st i c c' := by
  obtain ⟨v, a, b, nv, _, ha, _, _, _, rfl⟩ := assignStep_ok h
  refine ⟨rfl, fun x y hx => ?_⟩
  simp only [Store.get_set]
  have : (st, x, y) ≠ (st', a, b) := by
    intro he
    cases he
    simp only [bne_self_eq_false, Bool.false_or, beq_iff_eq] at hk
    subst hk
    simp only [Ctx.eval, evalE, Except.ok.injEq] at ha
    exact hx ha.symm
  simp [this]

theorem kf_forLoop (st i ep : Nat) (hep : ep ≠ i) (f : Ctx → Except Stop Ctx)
    (hf : ∀ c c', f c = .ok c' → KF st i c c') :
    ∀ (vs : List Nat) (c c' : Ctx), forLoop f ep vs c = .ok c' → KF st i c c'
  | [], c, c', h => by
    simp only [forLoop, Except.ok.injEq] at h; subst h; exact KF.refl st i c
  | v :: vs, c, c', h => by
    simp only [forLoop, bind_ok] at h
    obtain ⟨c1, h1, h2⟩ := h
    exact (KF.bind c v hep).trans ((hf _ _ h1).trans (kf_forLoop st i ep hep f hf vs c1 c' h2))

theorem kf_walkLoop (st i ep next : Nat) (ns : Bool) (hep : ep ≠ i) (f : Ctx → Except Stop Ctx)
    (hf : ∀ c c', f c = .ok c' → KF st i c c') :
    ∀ (fuel v : Nat) (c c' : Ctx), walkLoop f ep next ns fuel v c = .ok c' → KF st i c c'
  | 0, v, c, c', h => by
    simp only [walkLoop] at h
    split at h
    · simp only [Except.ok.injEq] at h; subst h; exact KF.refl st i c
    · cases h
  | fuel + 1, v, c, c', h => by
    simp only [walkLoop] at h
    split at h
    · simp only [Except.ok.injEq] at h; subst h; exact KF.refl st i c
    · split at h
      · cases h
      · simp only [bind_ok] at h
        obtain ⟨c1, h1, h2⟩ := h
        exact (KF.bind c v hep).trans ((hf _ _ h1).trans (kf_walkLoop st i ep next ns hep f hf fuel _ c1 c' h2))

mutual
theorem kf_execS (u : Nat → Bool) (st i : Nat) : ∀ (s : Stmt) (c c' : Ctx), kfS st i s = true →
    execS u s c = .ok c' → KF st i c c'
  | .require cs n, c, c', _, h => by
    simp only [execS, bind_ok] at h
    obtain ⟨b, _, h⟩ := h
    cases b <;> simp at h
    subst h; exact KF.refl st i c
  | .letL j e, c, c', _, h => by
    simp only [execS, bind_ok, Except.ok.injEq] at h
    obtain ⟨v, _, h⟩ := h
    subst h; exact ⟨rfl, fun _ _ _ => rfl⟩
  | .assign st' k0 k1 aop e, c, c', hok, h => by
    simp only [kfS] at hok
    simp only [execS] at h
    exact kf_assign hok h
  | .ite cs t f, c, c', hok, h => by
    simp only [kfS, Bool.and_eq_true] at hok
    simp only [execS, bind_ok] at h
    obtain ⟨b, _, h⟩ := h
    cases b
    · exact kf_execB u st i f c c' hok.2 (by simpa using h)
    · exact kf_execB u st i t c c' hok.1 (by simpa using h)
  | .forIn ep ap body, c, c', hok, h => by
    simp only [kfS, Bool.and_eq_true, bne_iff_ne, ne_eq] at hok
    simp only [execS] at h
    exact kf_forLoop st i ep hok.1 _ (fun c1 c2 h1 => kf_execB u st i body c1 c2 hok.2 h1) _ c c' h
  | .walk ep head next ns body, c, c', hok, h => by
    simp only [kfS, Bool.and_eq_true, bne_iff_ne, ne_eq] at hok
    simp only [execS, bind_ok] at h
    obtain ⟨v, _, h⟩ := h
    exact kf_walkLoop st i ep next ns hok.1 _ (fun c1 c2 h1 => kf_execB u st i body c1 c2 hok.2 h1) _ v c c' h
theorem kf_execB (u : Nat → Bool) (st i : Nat) : ∀ (ss : List Stmt) (c c' : Ctx), kfB st i ss = true →
    execB u ss c = .ok c' → KF st i c c'
  | [], c, c', _, h => by
    simp only [execB, Except.ok.injEq] at h; subst h; exact KF.refl st i c
  | s :: r, c, c', hok, h => by
    simp only [kfB, Bool.and_eq_true] at hok
    simp only [execB, bind_ok] at h
    obtain ⟨c1, h1, h2⟩ := h
    exact (kf_execS u st i s c c1 hok.1 h1).trans (kf_execB u st i r c1 c' hok.2 h2)
end

/-- An op whose writes of st all name key 0 by argument i (and no loop
rebinds i) changes no cell of st at another key 0. -/
theorem kframe_step (sp : Spec) (o : Op) (st i : Nat) (hok : kfB st i o.body = true)
    (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat) (ha : a ≠ args i) :
    (step sp o args arrs s).get (st, a, b) = s.get (st, a, b) := by
  unfold step runOp
  split
  · rename_i c hc
    exact (kf_execB sp.u128 st i o.body _ c hok hc).2 a b ha
  · rfl

end Ledger

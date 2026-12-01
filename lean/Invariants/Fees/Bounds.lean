/-
  Cell bounds: every cell of state st stays at most C (u128 reserves:
  C = 2^128 - 1). A verified checker over Conserve.lean's symbolic paths:
  at every write of a bounded state, the new value minus C is shown at
  most 0 from the path's facts and the bound of every cell of a bounded
  state the path holds in its cache (each such cell is a current value,
  which the bound covers). An op whose every path passes keeps the bounds:
  from every state where every cell of each bounded state is within its
  bound, on every argument.

  tlc states these as keyed invariants (fee_manager_node.tl
  pool_user_u128[k]: pool_user[k] <= max_u128) or leaves them out
  (fees.tl's reserve_validator: "stating it makes the checker lose the
  overflow proof of collect_fee_post_tx"); here they are kept by every op.
-/
import Ledger.Conserve

namespace Ledger

/-- (state, bound) pairs. -/
abbrev Bounds := List (Nat × Nat)

def Bnd (bs : Bounds) (s : Store) : Prop := ∀ p ∈ bs, ∀ a b, s.get (p.1, a, b) ≤ p.2

/-- x - C ≤ 0 for every cached cell x of a bounded state. -/
def bfacts (bs : Bounds) (cache : List ((Nat × T × T) × T)) : List Form :=
  cache.flatMap fun x => bs.filterMap fun p => if x.1.1 = p.1 then some (addF (linT x.2) (-(p.2 : Int), [])) else none

/-- The write of tn into state st respects every bound on st. -/
def bwriteOk (bs : Bounds) (st : Nat) (tn : T) (facts : List Form) : Bool :=
  bs.all fun p => p.1 != st || certLe (addF (linT tn) (-(p.2 : Int), [])) facts

def bchk (bs : Bounds) : Nat → List Stmt → Sym → Bool
  | 0, _, _ => false
  | _ + 1, [], _ => true
  | n + 1, .require cs _ :: rest, σ => bchk bs n rest (condSym σ cs)
  | n + 1, .letL i e :: rest, σ =>
    let r := symE σ e
    bchk bs n rest { r.2 with locs := updT r.2.locs i r.1 }
  | n + 1, .assign st k0 k1 aop e :: rest, σ =>
    let r1 := symE σ e
    let r2 := symE r1.2 k0
    let r3 := symE r2.2 k1
    let r4 := readCell r3.2 st r2.1 r3.1
    let tn := newVal aop r4.1 r1.1
    bwriteOk bs st tn (bfacts bs r4.2.cache ++ r4.2.facts) &&
    bchk bs n rest { r4.2 with cache := ((st, r2.1, r3.1), tn) :: r4.2.cache.filter (fun x => x.1.1 != st) }
  | n + 1, .ite cs t f :: rest, σ => bchk bs n (t ++ rest) (condSym σ cs) && bchk bs n (f ++ rest) (elseSym σ cs)
  | _ + 1, .forIn _ _ _ :: _, _ => false
  | _ + 1, .walk _ _ _ _ _ :: _, _ => false

theorem bfacts_ok {L k A s0 σ ρ c} (g : Good L k A s0 σ ρ c) (bs : Bounds) (hb : Bnd bs c.store) :
    ∀ f ∈ bfacts bs σ.cache, formVal ρ c.args f ≤ 0 := by
  intro f hf
  simp only [bfacts, List.mem_flatMap, List.mem_filterMap] at hf
  obtain ⟨x, hx, p, hp, hfp⟩ := hf
  split at hfp
  · rename_i hst
    simp only [Option.some.injEq] at hfp; subst hfp
    obtain ⟨a, b, _, _, hv⟩ := g.cache x hx
    rw [formVal_add, linT_formVal ρ c.args x.2 _ hv]
    have := hb p hp a b
    rw [hst] at hv ⊢
    simp only [formVal, wsum]; omega
  · cases hfp

theorem bchk_sound (bs : Bounds) (u : Nat → Bool) (s0 : Store) :
    ∀ (n : Nat) (ss : List Stmt) (σ : Sym) (ρ : Nat → Nat) (c c' : Ctx),
      Good [] 0 (0, []) s0 σ ρ c → Bnd bs c.store → bchk bs n ss σ = true → execB u ss c = .ok c' →
      Bnd bs c'.store
  | 0, _, _, _, _, _, _, _, h, _ => by simp [bchk] at h
  | n + 1, [], σ, ρ, c, c', g, hb, h, he => by
    simp only [execB, Except.ok.injEq] at he; subst he; exact hb
  | n + 1, .require cs nm :: rest, σ, ρ, c, c', g, hb, h, he => by
    simp only [bchk] at h
    simp only [execB, execS, bind_ok] at he
    obtain ⟨c1, ⟨b, hb0, hb1⟩, he⟩ := he
    cases b <;> simp at hb1
    subst hb1
    obtain ⟨ρ', o⟩ := condSym_ok cs σ ρ g hb0
    exact bchk_sound bs u s0 n rest _ ρ' c c' o.good hb h he
  | n + 1, .letL i e :: rest, σ, ρ, c, c', g, hb, h, he => by
    simp only [bchk] at h
    simp only [execB, execS, bind_ok] at he
    obtain ⟨c1, ⟨v, hv, hc1⟩, he⟩ := he
    simp only [Except.ok.injEq] at hc1; subst hc1
    obtain ⟨ρ', o, ev, lt⟩ := symE_ok e σ v g hv
    have g' := o.good
    refine bchk_sound bs u s0 n rest _ ρ' { c with locs := upd c.locs i v } c' ?_ hb h he
    exact { g' with
      locs := fun j => by
        simp only [updT, upd]; split
        · exact ev
        · exact g'.locs j
      locsB := fun j => by
        simp only [updT]; split
        · exact lt
        · exact g'.locsB j }
  | n + 1, .assign st k0 k1 aop e :: rest, σ, ρ, c, c', g, hb, h, he => by
    simp only [bchk, Bool.and_eq_true] at h
    obtain ⟨hw, h⟩ := h
    simp only [execB, execS, bind_ok] at he
    obtain ⟨c1, hc1, he⟩ := he
    obtain ⟨v, a, b, nv, hv, ha, hb', hnv, _, rfl⟩ := assignStep_ok hc1
    obtain ⟨ρ1, o1, e1, l1⟩ := symE_ok e σ v g hv
    obtain ⟨ρ2, o2, e2, l2⟩ := symE_ok k0 _ a o1.good ha
    obtain ⟨ρ3, o3, e3, l3⟩ := symE_ok k1 _ b o2.good hb'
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
    have la := T.lt_mono (Nat.le_trans n23 n34) _ l2
    have lb := T.lt_mono n34 _ l3
    -- the write respects the bounds
    have hfacts : ∀ f ∈ bfacts bs (readCell (symE (symE (symE σ e).2 k0).2 k1).2 st (symE (symE σ e).2 k0).1
        (symE (symE (symE σ e).2 k0).2 k1).1).2.cache ++
          (readCell (symE (symE (symE σ e).2 k0).2 k1).2 st (symE (symE σ e).2 k0).1
            (symE (symE (symE σ e).2 k0).2 k1).1).2.facts, formVal ρ4 c.args f ≤ 0 := by
      intro f hf
      rcases List.mem_append.mp hf with hf | hf
      · exact bfacts_ok g4 bs hb f hf
      · exact g4.factsV f hf
    have hb2 : Bnd bs (c.store.set (st, a, b) nv) := by
      intro p hp a' b'
      rw [Store.get_set]
      split
      · rename_i heq
        simp only [Prod.mk.injEq] at heq
        obtain ⟨h1, rfl, rfl⟩ := heq
        simp only [bwriteOk, List.all_eq_true, Bool.or_eq_true, bne_iff_ne, ne_eq] at hw
        rcases hw p hp with hne | hok
        · exact absurd h1 hne
        · have := certLe_sound ρ4 c.args _ _ hfacts hok
          rw [formVal_add, linT_formVal ρ4 c.args _ _ hnew] at this
          simp only [formVal, wsum] at this; omega
      · exact hb p hp a' b'
    refine bchk_sound bs u s0 n rest _ ρ4 _ c' ?_ hb2 h he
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
        · exact ⟨la, lb, lnew⟩
        · exact g4.cacheB x hx
      delta := g4.delta }
  | n + 1, .ite cs t f :: rest, σ, ρ, c, c', g, hb, h, he => by
    simp only [bchk, Bool.and_eq_true] at h
    simp only [execB, execS, bind_ok] at he
    obtain ⟨c1, ⟨b, hb0, hb1⟩, he⟩ := he
    cases b
    · simp only [Bool.false_eq_true, ↓reduceIte] at hb1
      obtain ⟨ρ', o⟩ := elseSym_ok cs σ ρ g hb0
      exact bchk_sound bs u s0 n (f ++ rest) _ ρ' c c' o.good hb h.2 (by rw [execB_append, hb1]; exact he)
    · simp only [↓reduceIte] at hb1
      obtain ⟨ρ', o⟩ := condSym_ok cs σ ρ g hb0
      exact bchk_sound bs u s0 n (t ++ rest) _ ρ' c c' o.good hb h.1 (by rw [execB_append, hb1]; exact he)
  | n + 1, .forIn _ _ _ :: _, _, _, _, _, _, _, h, _ => by simp [bchk] at h
  | n + 1, .walk _ _ _ _ _ :: _, _, _, _, _, _, _, h, _ => by simp [bchk] at h

def opBKeeps (bs : Bounds) (o : Op) : Bool := bchk bs chkFuel o.body (symInit [])

def specBKeeps (sp : Spec) (bs : Bounds) : Bool := sp.ops.all (opBKeeps bs)

/-- Every op keeps the bounds, from every state within them, on every argument. -/
theorem kept_bounds (sp : Spec) (bs : Bounds) (h : specBKeeps sp bs = true) :
    ∀ o ∈ sp.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      Bnd bs s → Bnd bs (step sp o args arrs s) := by
  intro o ho args arrs s hb
  unfold step runOp
  split
  · rename_i c hc
    exact bchk_sound bs sp.u128 s chkFuel o.body (symInit []) _ _ c (good_init [] 0 s args arrs) hb
      (List.all_eq_true.mp h o ho) hc
  · exact hb

end Ledger

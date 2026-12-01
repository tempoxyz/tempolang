/-
  Steps for get_order and get_tick_level (stablecoin_dex_node's rollback ops): the ledger run as a
  stack of continuations (Rk), stepped one statement at a time beside the code, and the code
  side's word bookkeeping (ok_W1, ok_W2, ok_W3 and the dx_carry tactic, which moves every known
  word of the old memory across a step's frame).
-/
import Lean
import Gen0.DEX.Journal

set_option linter.unusedSimpArgs false

namespace Gen0.DEX
open Tl0

/-! The ledger side. -/

/-- Run the continuations Ks in order from c, stopping at the first error. -/
def Rk (c : Ledger.Ctx) : List (Ledger.Ctx → Except Ledger.Stop Ledger.Ctx) → Except Ledger.Stop Ledger.Ctx
  | [] => .ok c
  | K :: Ks => match K c with
    | .ok c' => Rk c' Ks
    | .error e => .error e

/-- runOp's last step. -/
def okRes (S : Ledger.Store) : Except Ledger.Stop Ledger.Ctx → Ledger.Outcome × Ledger.Store
  | .ok c => (.ok, c.store)
  | .error e => (.stop e, S)

theorem ok_runOp (sp : Ledger.Spec) (o : Ledger.Op) (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp sp o args arrs S =
      okRes S (Rk { store := S, args, locs := fun _ => 0, arrs, writes := 0 } [Ledger.execB sp.u128 o.body]) := by
  simp only [Ledger.runOp, Rk]
  split <;> simp_all [okRes]

theorem Rk_nil (u : Nat → Bool) (c : Ledger.Ctx) (Ks : List (Ledger.Ctx → Except Ledger.Stop Ledger.Ctx)) :
    Rk c (Ledger.execB u [] :: Ks) = Rk c Ks := by
  simp only [Rk, Ledger.execB]

theorem Rk_cons (u : Nat → Bool) (c : Ledger.Ctx) (s : Ledger.Stmt) (L : List Ledger.Stmt)
    (Ks : List (Ledger.Ctx → Except Ledger.Stop Ledger.Ctx)) :
    Rk c (Ledger.execB u (s :: L) :: Ks) =
      match Ledger.execS u s c with
      | .ok c' => Rk c' (Ledger.execB u L :: Ks)
      | .error e => .error e := by
  simp only [Rk, Ledger.execB, bind, Except.bind]
  cases Ledger.execS u s c <;> rfl

theorem Rk_set {u : Nat → Bool} {c : Ledger.Ctx} {st : Nat} {k0 k1 e : Ledger.Expr} {L : List Ledger.Stmt}
    {Ks : List (Ledger.Ctx → Except Ledger.Stop Ledger.Ctx)} {K0 K1 V : Nat}
    (hu : u st = false) (hk0 : c.eval k0 = .ok K0) (hk1 : c.eval k1 = .ok K1) (he : c.eval e = .ok V) :
    Rk c (Ledger.execB u (.assign st k0 k1 .set e :: L) :: Ks) =
      Rk { c with store := c.store.set (st, K0, K1) V, writes := c.writes + 1 } (Ledger.execB u L :: Ks) := by
  rw [Rk_cons]
  simp only [Ledger.execS, Ledger.assignStep, he, hk0, hk1, Ledger.AOp.apply, hu, Bool.false_and, bind,
    Except.bind, Bool.false_eq_true, ite_false]

theorem Rk_set128 {u : Nat → Bool} {c : Ledger.Ctx} {st : Nat} {k0 k1 e : Ledger.Expr} {L : List Ledger.Stmt}
    {Ks : List (Ledger.Ctx → Except Ledger.Stop Ledger.Ctx)} {K0 K1 V : Nat}
    (hk0 : c.eval k0 = .ok K0) (hk1 : c.eval k1 = .ok K1) (he : c.eval e = .ok V) (hv : V < Ledger.W128) :
    Rk c (Ledger.execB u (.assign st k0 k1 .set e :: L) :: Ks) =
      Rk { c with store := c.store.set (st, K0, K1) V, writes := c.writes + 1 } (Ledger.execB u L :: Ks) := by
  rw [Rk_cons]
  have h2 : (u st && decide (Ledger.W128 ≤ V)) = false := by simp; omega
  simp only [Ledger.execS, Ledger.assignStep, he, hk0, hk1, Ledger.AOp.apply, bind, Except.bind, h2,
    Bool.false_eq_true, ite_false]

theorem Rk_set128_over {u : Nat → Bool} {c : Ledger.Ctx} {st : Nat} {k0 k1 e : Ledger.Expr} {L : List Ledger.Stmt}
    {Ks : List (Ledger.Ctx → Except Ledger.Stop Ledger.Ctx)} {K0 K1 V : Nat} (hu : u st = true)
    (hk0 : c.eval k0 = .ok K0) (hk1 : c.eval k1 = .ok K1) (he : c.eval e = .ok V) (hv : Ledger.W128 ≤ V) :
    Rk c (Ledger.execB u (.assign st k0 k1 .set e :: L) :: Ks) = .error .overflow := by
  rw [Rk_cons]
  have h2 : (u st && decide (Ledger.W128 ≤ V)) = true := by simp [hu, hv]
  simp only [Ledger.execS, Ledger.assignStep, he, hk0, hk1, Ledger.AOp.apply, bind, Except.bind, h2, ite_true]

theorem Rk_letL {u : Nat → Bool} {c : Ledger.Ctx} {i : Nat} {e : Ledger.Expr} {L : List Ledger.Stmt}
    {Ks : List (Ledger.Ctx → Except Ledger.Stop Ledger.Ctx)} {V : Nat} (he : c.eval e = .ok V) :
    Rk c (Ledger.execB u (.letL i e :: L) :: Ks) =
      Rk { c with locs := Ledger.upd c.locs i V } (Ledger.execB u L :: Ks) := by
  rw [Rk_cons]
  simp only [Ledger.execS, he, bind, Except.bind]

theorem Rk_ite {u : Nat → Bool} {c : Ledger.Ctx} {cs : List Ledger.Atom} {t f L : List Ledger.Stmt}
    {Ks : List (Ledger.Ctx → Except Ledger.Stop Ledger.Ctx)} {b : Bool} (hb : Ledger.evalCond c cs = .ok b) :
    Rk c (Ledger.execB u (.ite cs t f :: L) :: Ks) =
      Rk c (Ledger.execB u (if b then t else f) :: Ledger.execB u L :: Ks) := by
  rw [Rk_cons]
  simp only [Ledger.execS, hb, bind, Except.bind]
  cases b <;> simp only [Bool.false_eq_true, ite_false, ite_true] <;> simp only [Rk] <;>
    cases Ledger.execB u _ c <;> rfl

theorem Rk_req_t {u : Nat → Bool} {c : Ledger.Ctx} {cs : List Ledger.Atom} {n : String} {L : List Ledger.Stmt}
    {Ks : List (Ledger.Ctx → Except Ledger.Stop Ledger.Ctx)} (hb : Ledger.evalCond c cs = .ok true) :
    Rk c (Ledger.execB u (.require cs n :: L) :: Ks) = Rk c (Ledger.execB u L :: Ks) := by
  rw [Rk_cons]
  simp only [Ledger.execS, hb, bind, Except.bind, ite_true]

theorem Rk_req_f {u : Nat → Bool} {c : Ledger.Ctx} {cs : List Ledger.Atom} {n : String} {L : List Ledger.Stmt}
    {Ks : List (Ledger.Ctx → Except Ledger.Stop Ledger.Ctx)} (hb : Ledger.evalCond c cs = .ok false) :
    Rk c (Ledger.execB u (.require cs n :: L) :: Ks) = .error (.revert n) := by
  rw [Rk_cons]
  simp only [Ledger.execS, hb, bind, Except.bind, Bool.false_eq_true, ite_false]

theorem Rk_walk {u : Nat → Bool} {c : Ledger.Ctx} {ep next : Nat} {ns : Bool} {hd : Ledger.Expr}
    {body L : List Ledger.Stmt} {Ks : List (Ledger.Ctx → Except Ledger.Stop Ledger.Ctx)} {v : Nat}
    (hv : c.eval hd = .ok v) :
    Rk c (Ledger.execB u (.walk ep hd next ns body :: L) :: Ks) =
      Rk c (Ledger.walkLoop (fun c' => Ledger.execB u body c') ep next ns Ledger.walkFuel v :: Ledger.execB u L :: Ks) := by
  rw [Rk_cons]
  simp only [Ledger.execS, hv, bind, Except.bind]
  simp only [Rk]

/-- A walk's turn: the body from c with the cursor bound, then the rest of the walk. -/
theorem Rk_walk_step {f : Ledger.Ctx → Except Ledger.Stop Ledger.Ctx} {c : Ledger.Ctx} {ep next fuel v : Nat}
    {Ks : List (Ledger.Ctx → Except Ledger.Stop Ledger.Ctx)} (hv : v ≠ 0) (hj : c.writes < Ledger.walkJournal) :
    Rk c (Ledger.walkLoop f ep next true (fuel + 1) v :: Ks) =
      Rk { c with args := Ledger.upd c.args ep v }
        (f :: (fun c' => Ledger.walkLoop f ep next true fuel (c'.store.get (next, 0, 0)) c') :: Ks) := by
  have hj' : ¬ Ledger.walkJournal ≤ c.writes := by omega
  simp only [Rk, Ledger.walkLoop, hv, hj', ite_false, ite_true, bind, Except.bind]
  cases f _ <;> rfl

theorem Rk_walk_stop {f : Ledger.Ctx → Except Ledger.Stop Ledger.Ctx} {c : Ledger.Ctx} {ep next fuel : Nat}
    {Ks : List (Ledger.Ctx → Except Ledger.Stop Ledger.Ctx)} :
    Rk c (Ledger.walkLoop f ep next true fuel 0 :: Ks) = Rk c Ks := by
  cases fuel <;> simp only [Rk, Ledger.walkLoop, ite_true]

/-- A walk that stops early: no fuel, or the journal full, with the cursor not 0. -/
theorem Rk_walk_early {f : Ledger.Ctx → Except Ledger.Stop Ledger.Ctx} {c : Ledger.Ctx} {ep next fuel v : Nat}
    {Ks : List (Ledger.Ctx → Except Ledger.Stop Ledger.Ctx)} (hv : v ≠ 0)
    (h : fuel = 0 ∨ Ledger.walkJournal ≤ c.writes) :
    Rk c (Ledger.walkLoop f ep next true fuel v :: Ks) = .error (.revert "walk") := by
  rcases fuel with _ | fuel
  · simp only [Rk, Ledger.walkLoop, hv, ite_false]
  · rcases h with h | h
    · omega
    · simp only [Rk, Ledger.walkLoop, hv, h, ite_false, ite_true]

theorem Rk_ite_t {u : Nat → Bool} {c : Ledger.Ctx} {cs : List Ledger.Atom} {t f L : List Ledger.Stmt}
    {Ks : List (Ledger.Ctx → Except Ledger.Stop Ledger.Ctx)} (hb : Ledger.evalCond c cs = .ok true) :
    Rk c (Ledger.execB u (.ite cs t f :: L) :: Ks) = Rk c (Ledger.execB u t :: Ledger.execB u L :: Ks) := by
  rw [Rk_ite hb]; rfl

theorem Rk_ite_f {u : Nat → Bool} {c : Ledger.Ctx} {cs : List Ledger.Atom} {t f L : List Ledger.Stmt}
    {Ks : List (Ledger.Ctx → Except Ledger.Stop Ledger.Ctx)} (hb : Ledger.evalCond c cs = .ok false) :
    Rk c (Ledger.execB u (.ite cs t f :: L) :: Ks) = Rk c (Ledger.execB u f :: Ledger.execB u L :: Ks) := by
  rw [Rk_ite hb]; rfl

/-! The outcomes. -/

theorem ok_rev {E : Env} {O : Nat → Prop} {H : Host E O} {r : Ledger.Outcome × Ledger.Store} (n : String)
    {S : Ledger.Store} {ret : Word} {m : Mem} {S' : Ledger.Store}
    (h : r = okRes S (.error (.revert n))) (he : errCode n = some ret) (hR : H.Rel m S') : MatchesRB H r ret m := by
  subst h
  exact ⟨he, S', hR⟩

theorem ok_fault {E : Env} {O : Nat → Prop} {H : Host E O} {r : Ledger.Outcome × Ledger.Store} {S : Ledger.Store}
    {m : Mem} (h : r = okRes S (.error .overflow)) : MatchesRB H r Gen0.LR_FAULT m := by
  subst h
  rfl

theorem ok_done {E : Env} {O : Nat → Prop} {H : Host E O} {r : Ledger.Outcome × Ledger.Store} {S : Ledger.Store}
    {m : Mem} {c : Ledger.Ctx} (h : r = okRes S (Rk c [])) (hR : H.Rel m c.store) : MatchesRB H r 0 m := by
  subst h
  exact ⟨rfl, hR⟩

/-! The code side: a word that a step's frame keeps. -/

/-- A get-style frame (owned bytes outside d). -/
theorem ok_W1 {O : Nat → Prop} {m m' : Mem} {D p : Nat} (hF : ∀ x, O x → (x < D ∨ D + 32 ≤ x) → m' x = m x)
    (hp : ∀ x, p ≤ x → x < p + 32 → O x) (hd : p + 32 ≤ D ∨ D + 32 ≤ p) : W m' p = W m p :=
  W_congr fun x h1 h2 => hF x (hp x h1 h2) (by omega)

/-- A word-out frame (every byte outside d). -/
theorem ok_W2 {m m' : Mem} {D p : Nat} (hF : ∀ x, (x < D ∨ D + 32 ≤ x) → m' x = m x)
    (hd : p + 32 ≤ D ∨ D + 32 ≤ p) : W m' p = W m p :=
  W_congr fun x h1 h2 => hF x (by omega)

/-- A put-style frame (every owned byte). -/
theorem ok_W3 {O : Nat → Prop} {m m' : Mem} {p : Nat} (hF : ∀ x, O x → m' x = m x)
    (hp : ∀ x, p ≤ x → x < p + 32 → O x) : W m' p = W m p :=
  W_congr fun x h1 h2 => hF x (hp x h1 h2)

/-- A host relation across a word-out step into an owned word. -/
theorem ok_rel2 {E : Env} {O : Nat → Prop} (H : Host E O) {m m' : Mem} {S : Ledger.Store} {D : Nat}
    (hR : H.Rel m S) (hF : ∀ x, (x < D ∨ D + 32 ≤ x) → m' x = m x) (hD : ∀ x, D ≤ x → x < D + 32 → O x) :
    H.Rel m' S :=
  H.frame _ _ _ hR fun x hx => hF x (by
    by_cases h1 : x < D
    · exact Or.inl h1
    · by_cases h2 : D + 32 ≤ x
      · exact Or.inr h2
      · exact absurd (hD x (by omega) (by omega)) hx)

/-- The bytes at p are owned. -/
syntax "dx_own" : tactic
macro_rules
  | `(tactic| dx_own) => `(tactic| (intro x hx1 hx2; simp only [Own]; omega))

open Lean Elab Tactic Meta in
/-- Move every fact W m p = v about the frame's old memory m across the frame hF (to the new
memory), dropping those it does not keep. -/
elab "dx_carry " hF:ident : tactic => withMainContext do
  let hFd ← getLocalDeclFromUserName hF.getId
  let ty ← instantiateMVars hFd.type
  let some mOld ← (forallTelescopeReducing ty fun _ body => do
      match body.eq? with
      | some (_, _, rhs) => return (if rhs.isApp then some rhs.appFn! else none)
      | none => return none) | throwError "dx_carry: not a frame"
  let lctx ← getLCtx
  let mut names : Array Name := #[]
  for d in lctx do
    if d.isImplementationDetail then continue
    if d.userName.hasMacroScopes then continue
    let t ← instantiateMVars d.type
    if let some (_, lhs, _) := t.eq? then
      if lhs.isAppOfArity ``Gen0.W 2 && lhs.appFn!.appArg! == mOld then
        names := names.push d.userName
  for n in names do
    let h := mkIdent n
    Term.withoutErrToSorry do
    try
      evalTactic (← `(tactic| replace $h:ident := (ok_W1 $hF (by dx_own) (by omega)).trans $h))
    catch _ =>
      try
        evalTactic (← `(tactic| replace $h:ident := (ok_W2 $hF (by omega)).trans $h))
      catch _ =>
        try
          evalTactic (← `(tactic| replace $h:ident := (ok_W3 $hF (by dx_own)).trans $h))
        catch _ =>
          try evalTactic (← `(tactic| clear $h:ident)) catch _ => pure ()

open Lean Elab Tactic Meta in
/-- Rewrite the goal with every fact W m p = v about memory. -/
elab "dx_rw" : tactic => withMainContext do
  let lctx ← getLCtx
  let mut ids : Array (TSyntax ``Lean.Parser.Tactic.simpLemma) := #[]
  for d in lctx do
    if d.isImplementationDetail then continue
    if d.userName.hasMacroScopes then continue
    let t ← instantiateMVars d.type
    if let some (_, lhs, _) := t.eq? then
      if lhs.isAppOfArity ``Gen0.W 2 then
        ids := ids.push (← `(Lean.Parser.Tactic.simpLemma| $(mkIdent d.userName):ident))
  if ids.isEmpty then return
  evalTactic (← `(tactic| try simp only [$ids,*]))

open Lean Elab Tactic Meta in
/-- Rewrite hypothesis h with every other fact W m p = v about memory. -/
elab "dx_rw_at " h:ident : tactic => withMainContext do
  let lctx ← getLCtx
  let mut ids : Array (TSyntax ``Lean.Parser.Tactic.simpLemma) := #[]
  for d in lctx do
    if d.isImplementationDetail then continue
    if d.userName.hasMacroScopes then continue
    if d.userName == h.getId then continue
    let t ← instantiateMVars d.type
    if let some (_, lhs, _) := t.eq? then
      if lhs.isAppOfArity ``Gen0.W 2 then
        ids := ids.push (← `(Lean.Parser.Tactic.simpLemma| $(mkIdent d.userName):ident))
  if ids.isEmpty then return
  evalTactic (← `(tactic| try simp only [$ids,*] at $h:ident))


/-! Steps that move the ledger run and the host relation together. -/

theorem Rk_put {E : Env} {O : Nat → Prop} {H : Host E O} {r : Ledger.Outcome × Ledger.Store} {S : Ledger.Store}
    {u : Nat → Bool} {c : Ledger.Ctx} {st : Nat} {k0 k1 e : Ledger.Expr} {L : List Ledger.Stmt}
    {Ks : List (Ledger.Ctx → Except Ledger.Stop Ledger.Ctx)} {K0 K1 V : Nat} {m : Mem} {A : Nat → Nat}
    (hrun : r = okRes S (Rk c (Ledger.execB u (.assign st k0 k1 .set e :: L) :: Ks)))
    (hR : H.Rel m (c.store.set (st, K0, K1) V)) (hca : c.args = A)
    (hu : u st = false) (hk0 : c.eval k0 = .ok K0) (hk1 : c.eval k1 = .ok K1) (he : c.eval e = .ok V) :
    ∃ c' : Ledger.Ctx, r = okRes S (Rk c' (Ledger.execB u L :: Ks)) ∧ H.Rel m c'.store ∧ c'.args = A ∧
      c'.store = c.store.set (st, K0, K1) V ∧ c'.locs = c.locs ∧ c'.writes = c.writes + 1 :=
  ⟨{ c with store := c.store.set (st, K0, K1) V, writes := c.writes + 1 }, by rw [hrun, Rk_set hu hk0 hk1 he],
    hR, hca, rfl, rfl, rfl⟩

theorem Rk_put128 {E : Env} {O : Nat → Prop} {H : Host E O} {r : Ledger.Outcome × Ledger.Store} {S : Ledger.Store}
    {u : Nat → Bool} {c : Ledger.Ctx} {st : Nat} {k0 k1 e : Ledger.Expr} {L : List Ledger.Stmt}
    {Ks : List (Ledger.Ctx → Except Ledger.Stop Ledger.Ctx)} {K0 K1 V : Nat} {m : Mem} {A : Nat → Nat}
    (hrun : r = okRes S (Rk c (Ledger.execB u (.assign st k0 k1 .set e :: L) :: Ks)))
    (hR : H.Rel m (c.store.set (st, K0, K1) V)) (hca : c.args = A)
    (hv : V < Ledger.W128) (hk0 : c.eval k0 = .ok K0) (hk1 : c.eval k1 = .ok K1) (he : c.eval e = .ok V) :
    ∃ c' : Ledger.Ctx, r = okRes S (Rk c' (Ledger.execB u L :: Ks)) ∧ H.Rel m c'.store ∧ c'.args = A ∧
      c'.store = c.store.set (st, K0, K1) V ∧ c'.locs = c.locs ∧ c'.writes = c.writes + 1 :=
  ⟨{ c with store := c.store.set (st, K0, K1) V, writes := c.writes + 1 }, by rw [hrun, Rk_set128 hk0 hk1 he hv],
    hR, hca, rfl, rfl, rfl⟩

theorem ok_bind_ok {ε α β : Type} (a : α) (f : α → Except ε β) : (Except.ok a >>= f) = f a := rfl
theorem ok_bind_err {ε α β : Type} (e : ε) (f : α → Except ε β) : (Except.error e >>= f) = .error e := rfl

theorem ok_cmp0 (x y : Nat) : cmpCode x y = 0#64 ↔ x < y := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]

theorem ok_cmp1 (x y : Nat) : cmpCode x y = 1#64 ↔ x = y := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]; omega
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]

theorem ok_cmp2 (x y : Nat) : cmpCode x y = 2#64 ↔ y < x := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]; omega
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]; omega

/-- Evaluate a ledger expression or condition with the facts in context. -/
syntax "dx_ev" : tactic
macro_rules
  | `(tactic| dx_ev) => `(tactic| (simp only [Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, ok_bind_ok, ok_bind_err,
      Ledger.Cmp.holds, Ledger.upd, ite_true, ite_false, reduceIte, Nat.reduceEqDiff, *] <;> try simp_all))

/-- A spec state that is not u128. -/
syntax "dx_u" : tactic
macro_rules
  | `(tactic| dx_u) => `(tactic| (rw [u128_stablecoin_dex_node]; decide))

set_option hygiene false in
/-- The head call get(d, st, k0, k1): the new word as fact v. -/
macro "dx_get " v:ident : tactic => `(tactic| (
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨_, rfl⟩, m, _, rfl, hR2, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  try rw [hw] at hW
  try rw [hw] at hF
  dx_rw_at hW
  dx_carry hF
  clear hF hR
  have hR := hR2
  clear hR2
  replace $v := hW
  clear hW))

set_option hygiene false in
/-- The head call put(st, k0, k1, v), with the ledger's assignment it runs. -/
macro "dx_put" : tactic => `(tactic| (
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨_, rfl⟩, m, _, rfl, hR2, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR2
  g0_norm hF
  try rw [hw] at hR2
  try rw [hw] at hF
  dx_rw_at hR2
  dx_carry hF
  clear hF
  obtain ⟨c', hrun', hR', hca', hst', hlc', -⟩ := Rk_put hrun hR2 hca (by dx_u) (by dx_ev) (by dx_ev) (by dx_ev)
  clear hrun hR hca hR2
  revert c'
  intro c hrun hR hca hst hlc))

set_option hygiene false in
/-- A word-out call's frame and value, as fact v. -/
macro "dx_wo " v:ident : tactic => `(tactic| (
  rintro o τ ⟨rfl, m, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  try rw [hw] at hW
  try rw [hw] at hF
  dx_rw_at hW
  replace hR := ok_rel2 H hR hF (by dx_own)
  dx_carry hF
  clear hF
  replace $v := hW
  clear hW))

set_option hygiene false in
macro "dx_set " v:ident : tactic => `(tactic| (
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  dx_wo $v
  try simp only [BitVec.reduceToNat, Nat.reducePow, Nat.reduceMul, Nat.reduceAdd] at $v:ident))

set_option hygiene false in
macro "dx_copy " v:ident : tactic => `(tactic| (
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  dx_wo $v))

set_option hygiene false in
/-- A call whose result is a value of the memory (lr_cmp, lr_iszero, lr_hi128): the goal with the
known words rewritten. -/
macro "dx_val" : tactic => `(tactic| (
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  try g0_norm_goal
  try rw [hw]
  dx_rw))

set_option hygiene false in
macro "dx_cmp" : tactic => `(tactic| (
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  dx_val))

set_option hygiene false in
macro "dx_iszero" : tactic => `(tactic| (
  refine (lr_iszero_spec M.iszero _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  dx_val))

set_option hygiene false in
macro "dx_hi128" : tactic => `(tactic| (
  refine (lr_hi128_spec M.hi128 _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  dx_val))

/-- A join: run pre to an invariant, then the rest from any state in it. -/
theorem ok_join {E : Env} {pre rest : List Stmt} {σ : State} {Q : Post Flow} (I : State → Prop)
    (h1 : Wp E (.stmts pre) σ (fun fl s => (fl = .ok .normal ∧ I s) ∨ (fl ≠ .ok .normal ∧ Q fl s)))
    (h2 : ∀ s, I s → Wp E (.stmts rest) s Q) : Wp E (.stmts (pre ++ rest)) σ Q := by
  induction pre generalizing σ with
  | nil =>
    rw [wp_nil] at h1
    rcases h1 with ⟨-, h⟩ | ⟨h, -⟩
    · exact h2 _ h
    · exact absurd rfl h
  | cons st pre ih =>
    rw [List.cons_append, wp_seq]
    rw [wp_seq] at h1
    refine h1.mono fun o s ho => ?_
    rcases o with fl | x
    · cases fl with
      | normal => exact ih ho
      | _ =>
        simp only [Post.seq, Post.bind] at ho ⊢
        rcases ho with ⟨h, -⟩ | ⟨-, h⟩
        · exact absurd h (by simp)
        · exact h
    · simp only [Post.seq, Post.bind] at ho ⊢
      rcases ho with ⟨h, -⟩ | ⟨-, h⟩
      · exact absurd h (by simp)
      · exact h

/-- The join with pre the first n statements. -/
theorem ok_joinN {E : Env} (n : Nat) {L : List Stmt} {σ : State} {Q : Post Flow} (I : State → Prop)
    (h1 : Wp E (.stmts (L.take n)) σ (fun fl s => (fl = .ok .normal ∧ I s) ∨ (fl ≠ .ok .normal ∧ Q fl s)))
    (h2 : ∀ s, I s → Wp E (.stmts (L.drop n)) s Q) : Wp E (.stmts L) σ Q := by
  rw [← List.take_append_drop n L]
  exact ok_join I h1 h2

/-- An op body's state with c = cv, memory m and carry cr. -/
def ok_st (σ : State) (w a cv : Word) (m : Mem) (cr : Bool) : State :=
  { mem := m, locals := [("c", cv), ("w", w), ("a", a)], carry := cr, arenaCur := σ.arenaCur,
    depth := σ.depth + 1, events := σ.events }


set_option hygiene false in
/-- lr_div(d, x, y) with the divisor's word known nonzero. -/
macro "dx_div " v:ident : tactic => `(tactic| (
  refine (H.div _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  · (g0_norm_goal; try rw [hw]
     dx_rw
     decide)
  · dx_side
  rintro o τ ⟨rfl, m, _, rfl, hR2, hF, hW⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  try rw [hw] at hW
  try rw [hw] at hF
  dx_rw_at hW
  dx_carry hF
  clear hF hR
  have hR := hR2
  clear hR2
  replace $v := hW
  clear hW))

set_option hygiene false in
macro "dx_divc " v:ident : tactic => `(tactic| (
  refine (H.divc _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · decide
  · dx_side
  rintro o τ ⟨rfl, m, _, rfl, hR2, hF, hW⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  try rw [hw] at hW
  try rw [hw] at hF
  dx_rw_at hW
  dx_carry hF
  clear hF hR
  have hR := hR2
  clear hR2
  replace $v := hW
  clear hW))

/-- Close a return: the op's outcome, under up to two joins' postconditions. -/
syntax "dx_ret " term : tactic
macro_rules
  | `(tactic| dx_ret $t) => `(tactic| first
    | exact $t
    | exact Or.inr ⟨by simp, $t⟩
    | exact Or.inr ⟨by simp, Or.inr ⟨by simp, $t⟩⟩)


/-- Close a join's fall-through with its invariant. -/
syntax "dx_inv " term : tactic
macro_rules
  | `(tactic| dx_inv $t) => `(tactic| first
    | exact $t
    | exact Or.inl $t
    | exact Or.inl ⟨rfl, $t⟩)


set_option hygiene false in
/-- lr_mulc(d, x, k): two goals, the product's case (hW, hmul) and the overflow case (hmul). -/
macro "dx_mulc" : tactic => `(tactic| (
  refine (H.mulc _ _ _ _ _ hR ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨m, _, rfl, hR2, hF, hcase⟩
  g0_norm hF
  g0_norm hcase
  try rw [hw] at hF
  try rw [hw] at hcase
  dx_rw_at hcase
  dx_carry hF
  clear hF hR
  have hR := hR2
  clear hR2
  rcases hcase with ⟨hmul, rfl, hW⟩ | ⟨hmul, rfl⟩))

set_option hygiene false in
/-- lr_sub(d, x, y): the goal's borrow and the fact v rewritten with the known words. -/
macro "dx_sub " v:ident : tactic => `(tactic| (
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  dx_rw
  g0_norm hW
  g0_norm hF
  try rw [hw] at hW
  try rw [hw] at hF
  dx_rw_at hW
  replace hR := ok_rel2 H hR hF (by dx_own)
  dx_carry hF
  clear hF
  replace $v := hW
  clear hW))


set_option hygiene false in
/-- The head call put(st, k0, k1, v) into a u128 state, v < 2^128 known (fact hv). -/
macro "dx_put128" : tactic => `(tactic| (
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨_, rfl⟩, m, _, rfl, hR2, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR2
  g0_norm hF
  try rw [hw] at hR2
  try rw [hw] at hF
  dx_rw_at hR2
  dx_carry hF
  clear hF
  obtain ⟨c', hrun', hR', hca', hst', hlc', -⟩ := Rk_put128 hrun hR2 hca
    (by simp only [Ledger.W128, Nat.reducePow] at *; omega) (by dx_ev) (by dx_ev) (by dx_ev)
  clear hrun hR hca hR2
  revert c'
  intro c hrun hR hca hst hlc))


/-- The state inside get_tick_level's loop: j175 = j, c = cv, memory m and carry cr. -/
def ok_st4 (σ : State) (w a j cv : Word) (m : Mem) (cr : Bool) : State :=
  { mem := m, locals := [("j175", j), ("c", cv), ("w", w), ("a", a)], carry := cr, arenaCur := σ.arenaCur,
    depth := σ.depth + 1, events := σ.events }


theorem Rk_req_err {u : Nat → Bool} {c : Ledger.Ctx} {cs : List Ledger.Atom} {n : String} {L : List Ledger.Stmt}
    {Ks : List (Ledger.Ctx → Except Ledger.Stop Ledger.Ctx)} {e : Ledger.Stop} (hb : Ledger.evalCond c cs = .error e) :
    Rk c (Ledger.execB u (.require cs n :: L) :: Ks) = .error e := by
  rw [Rk_cons]
  simp only [Ledger.execS, hb, bind, Except.bind]

theorem ok_fault_u {E : Env} {O : Nat → Prop} {H : Host E O} {r : Ledger.Outcome × Ledger.Store} {S : Ledger.Store}
    {m : Mem} (h : r = okRes S (.error .underflow)) : MatchesRB H r Gen0.LR_FAULT m := by
  subst h
  rfl


set_option hygiene false in
/-- lr_add(d, x, y): the goal's carry and the fact v rewritten with the known words. -/
macro "dx_add " v:ident : tactic => `(tactic| (
  refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  dx_rw
  g0_norm hW
  g0_norm hF
  try rw [hw] at hW
  try rw [hw] at hF
  dx_rw_at hW
  replace hR := ok_rel2 H hR hF (by dx_own)
  dx_carry hF
  clear hF
  replace $v := hW
  clear hW))

end Gen0.DEX

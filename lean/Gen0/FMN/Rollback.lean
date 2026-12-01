/-
  gen0's fee_manager_node rollback ops (burn and mint) refine their ledger ops in OpPostRB's sense
  (Gen0/FMN/Journal.lean): an ok outcome matches the ledger's store, a fault returns LR_FAULT, and a
  revert returns the error's number with some store in memory (the writes before it are the
  embedder's to roll back).

  The ledger side of each op is a closed form (rb_burn_run, rb_mint_run with the tail rb_mt), proved
  apart from the code, so the code proofs only rewrite it one check at a time (if_pos/if_neg at hrun).
  The ledger is evaluated by rb_run, whose rb_step/rb_req/rb_ite rules never leave execB applied to a
  whole remaining body: simp's match reduction on such a term (runOp's own match, unfolded) evaluates
  the op symbolically and runs out of memory. Where the code's branches join (burn's ru and rv blocks,
  mint's ts block and its two ways of computing out), rb_join carries an invariant (rb_Ibig, rb_Its, or
  an inline one) over the join, so the rest of the op is proved once.
-/
import Gen0.FMN.Journal

set_option linter.unusedSimpArgs false

namespace Gen0.FMN
open Tl0
open Gen0.T20N (lr_copy_spec lr_iszero_spec)

local notation "rbP" => (115792089237316195423570985008687907853269984665640564039457584007913129639936 : Nat)
local notation "rbM" => (115792089237316195423570985008687907853269984665640564039457584007913129639935 : Nat)
local notation "rbU" => (340282366920938463463374607431768211455 : Nat)

/-- A fact kept out of omega's sight. -/
def rb_Opaque (p : Prop) : Prop := p

theorem rb_cmpCode_eq_one (x y : Nat) : cmpCode x y = 1#64 ↔ x = y := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]; omega
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]

theorem rb_cmpCode_eq_two (x y : Nat) : cmpCode x y = 2#64 ↔ y < x := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]; omega
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]; omega

theorem rb_rev {E : Env} {O : Nat → Prop} {H : Host E O} {r : Ledger.Outcome × Ledger.Store} (n : String)
    {ret : Word} {m : Mem} {S' : Ledger.Store}
    (h : r.1 = .stop (.revert n)) (he : errCode n = some ret) (hR : H.Rel m S') : MatchesRB H r ret m := by
  obtain ⟨o, s⟩ := r
  simp only at h
  subst h
  exact ⟨he, S', hR⟩

theorem rb_fault {E : Env} {O : Nat → Prop} {H : Host E O} {r : Ledger.Outcome × Ledger.Store} {m : Mem}
    (h : r.1 = .stop .overflow) : MatchesRB H r Gen0.LR_FAULT m := by
  obtain ⟨o, s⟩ := r
  simp only at h
  subst h
  rfl

theorem rb_ok {E : Env} {O : Nat → Prop} {H : Host E O} {r : Ledger.Outcome × Ledger.Store} {m : Mem}
    {S' : Ledger.Store} (h : r = (.ok, S')) (hR : H.Rel m S') : MatchesRB H r 0 m := by
  subst h
  exact ⟨rfl, hR⟩

/-- A join: run pre to an invariant, then the rest from any state in it. -/
theorem rb_join {E : Env} {pre rest : List Stmt} {σ : State} {Q : Post Flow} (I : State → Prop)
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

/-- runOp's last step, kept out of simp's match reduction. -/
def rb_res (S : Ledger.Store) : Except Ledger.Stop Ledger.Ctx → Ledger.Outcome × Ledger.Store
  | .ok c => (.ok, c.store)
  | .error e => (.stop e, S)

theorem rb_res_ok (S : Ledger.Store) (c : Ledger.Ctx) : rb_res S (.ok c) = (.ok, c.store) := rfl
theorem rb_res_err (S : Ledger.Store) (e : Ledger.Stop) : rb_res S (.error e) = (.stop e, S) := rfl

/-! The ledger's statements as rewrite steps that never leave execB applied to a context, so simp
evaluates an op statement by statement (an applied execB of a whole body makes simp blow up). -/

theorem rb_runOp (sp : Ledger.Spec) (o : Ledger.Op) (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp sp o args arrs S =
      rb_res S (Except.bind (.ok { store := S, args, locs := fun _ => 0, arrs, writes := 0 }) (Ledger.execB sp.u128 o.body)) := by
  simp only [Ledger.runOp]
  split <;> simp_all [rb_res, Except.bind]

theorem rb_step (u : Nat → Bool) (s : Ledger.Stmt) (rest : List Ledger.Stmt) (c : Ledger.Ctx) :
    Except.bind (.ok c) (Ledger.execB u (s :: rest)) = Except.bind (Ledger.execS u s c) (Ledger.execB u rest) := by
  simp only [Except.bind, Ledger.execB]; rfl

theorem rb_stop (u : Nat → Bool) (c : Ledger.Ctx) : Except.bind (.ok c) (Ledger.execB u []) = .ok c := by
  simp only [Except.bind, Ledger.execB]

theorem rb_err (e : Ledger.Stop) (f : Ledger.Ctx → Except Ledger.Stop Ledger.Ctx) :
    Except.bind (.error e) f = .error e := rfl

theorem rb_req (u : Nat → Bool) (cs : List Ledger.Atom) (n : String) (c : Ledger.Ctx) :
    Ledger.execS u (.require cs n) c = (Ledger.evalCond c cs >>= fun ok => if ok then .ok c else .error (.revert n)) := by
  simp only [Ledger.execS]

theorem rb_letL (u : Nat → Bool) (i : Nat) (e : Ledger.Expr) (c : Ledger.Ctx) :
    Ledger.execS u (.letL i e) c = (c.eval e >>= fun v => .ok { c with locs := Ledger.upd c.locs i v }) := by
  simp only [Ledger.execS]

theorem rb_asg (u : Nat → Bool) (st : Nat) (k0 k1 : Ledger.Expr) (aop : Ledger.AOp) (e : Ledger.Expr) (c : Ledger.Ctx) :
    Ledger.execS u (.assign st k0 k1 aop e) c = Ledger.assignStep u st k0 k1 aop e c := by
  simp only [Ledger.execS]

theorem rb_ite (u : Nat → Bool) (cs : List Ledger.Atom) (t f : List Ledger.Stmt) (c : Ledger.Ctx) :
    Ledger.execS u (.ite cs t f) c = (Ledger.evalCond c cs >>= fun ok =>
      if ok then Except.bind (.ok c) (Ledger.execB u t) else Except.bind (.ok c) (Ledger.execB u f)) := by
  simp only [Ledger.execS, Except.bind]

theorem rb_bind_ok' {ε α β : Type} (a : α) (f : α → Except ε β) : (Except.ok a >>= f) = f a := rfl
theorem rb_bind_err' {ε α β : Type} (e : ε) (f : α → Except ε β) : (Except.error e >>= f) = .error e := rfl

/-- The ledger's run, evaluated statement by statement. -/
syntax "rb_run" : tactic
macro_rules
  | `(tactic| rb_run) => `(tactic| simp [rb_runOp, rb_res_ok, rb_res_err, op_burn, op_mint, ↓rb_step, ↓rb_stop, rb_err,
      rb_req, rb_letL, rb_asg, rb_ite, rb_bind_ok', rb_bind_err',
      Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.assignStep, Ledger.AOp.apply, Ledger.Cmp.holds,
      Ledger.upd, u128_fee_manager_node, Ledger.W256, *])




/-- The ledger's burn once its first checks and the ru block passed. -/
theorem rb_burn_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store)
    (A0 A1 A2 A4 A5 BAL RU RV TS AU AV RES RD TS2 TD UD VD : Nat)
    (hx0 : args 0 = A0) (hx1 : args 1 = A1) (hx2 : args 2 = A2) (hx4 : args 4 = A4) (hx5 : args 5 = A5)
    (h1 : A0 ≠ A1) (h2 : A2 ≠ 0) (h3 : S.get (18, A0, 0) = 1) (h4 : S.get (18, A1, 0) = 1)
    (h5 : S.get (19, A0, 0) = 1) (h6 : S.get (19, A1, 0) = 1)
    (hBAL : S.get (6, A5, A4) = BAL) (h7 : A2 ≤ BAL) (hRU : S.get (3, A5, 0) = RU)
    (hRV : S.get (4, A5, 0) = RV) (hTS : S.get (5, A5, 0) = TS) (hU : 0 < RU → A2 ≤ rbM / RU)
    (hAU : A2 * RU / TS = AU) (hAV : A2 * RV / TS = AV) (hRES : S.get (17, A5, 0) = RES) (hRD : BAL - A2 = RD)
    (hTS2 : (S.set (6, A5, A4) RD).get (5, A5, 0) = TS2) (hTD : TS2 - A2 = TD) (hUD : RU - AU = UD)
    (hVD : RV - AV = VD) :
    Ledger.runOp Ledger.Specs.fee_manager_node op_burn args arrs S =
      if 0 < TS then
       if A2 * RU < rbP then
        if 0 < RV ∧ ¬ A2 ≤ rbM / RV then (.stop (.revert "UnderOverflow"), S) else
        if A2 * RV < rbP then
         if AV ≤ rbU then
          if AV ≤ RV then
           if RES ≤ VD then
            if A2 ≤ TS2 then
             if AU ≤ rbU then
              if AU ≤ RU then
                (.ok, (((((S.set (6, A5, A4) RD).set (5, A5, 0) TD).set (3, A5, 0) UD).set (4, A5, 0) VD).set
                  (8, 0, 0) AU).set (9, 0, 0) AV)
              else (.stop (.revert "InsufficientReserves"), S)
             else (.stop (.revert "InvalidAmount"), S)
            else (.stop (.revert "UnderOverflow"), S)
           else (.stop (.revert "InsufficientLiquidity"), S)
          else (.stop (.revert "InsufficientReserves"), S)
         else (.stop (.revert "InvalidAmount"), S)
        else (.stop .overflow, S)
       else (.stop .overflow, S)
      else (.stop (.revert "UnderOverflow"), S) := by
  by_cases hru : 0 < RU
  · have hru' : RU ≠ 0 := by omega
    have hU' := hU hru
    clear hU
    by_cases k1 : 0 < TS
    case neg => rb_run
    have k1' : TS ≠ 0 := by omega
    by_cases k2 : A2 * RU < rbP
    case neg => rb_run
    by_cases hrv : 0 < RV
    · have hrv' : RV ≠ 0 := by omega
      by_cases c2 : A2 ≤ rbM / RV
      case neg => rb_run
      by_cases k3 : A2 * RV < rbP
      case neg => rb_run
      by_cases k4 : AV ≤ rbU
      case neg => rb_run
      by_cases k5 : AV ≤ RV
      case neg => rb_run
      by_cases k6 : RES ≤ VD
      case neg => rb_run
      by_cases k7 : A2 ≤ TS2
      case neg => rb_run
      by_cases k8 : AU ≤ rbU
      case neg => rb_run
      by_cases k9 : AU ≤ RU
      case neg => rb_run
      rb_run
    · by_cases k3 : A2 * RV < rbP
      case neg => rb_run
      by_cases k4 : AV ≤ rbU
      case neg => rb_run
      by_cases k5 : AV ≤ RV
      case neg => rb_run
      by_cases k6 : RES ≤ VD
      case neg => rb_run
      by_cases k7 : A2 ≤ TS2
      case neg => rb_run
      by_cases k8 : AU ≤ rbU
      case neg => rb_run
      by_cases k9 : AU ≤ RU
      case neg => rb_run
      rb_run
  · clear hU
    by_cases k1 : 0 < TS
    case neg => rb_run
    have k1' : TS ≠ 0 := by omega
    by_cases k2 : A2 * RU < rbP
    case neg => rb_run
    by_cases hrv : 0 < RV
    · have hrv' : RV ≠ 0 := by omega
      by_cases c2 : A2 ≤ rbM / RV
      case neg => rb_run
      by_cases k3 : A2 * RV < rbP
      case neg => rb_run
      by_cases k4 : AV ≤ rbU
      case neg => rb_run
      by_cases k5 : AV ≤ RV
      case neg => rb_run
      by_cases k6 : RES ≤ VD
      case neg => rb_run
      by_cases k7 : A2 ≤ TS2
      case neg => rb_run
      by_cases k8 : AU ≤ rbU
      case neg => rb_run
      by_cases k9 : AU ≤ RU
      case neg => rb_run
      rb_run
    · by_cases k3 : A2 * RV < rbP
      case neg => rb_run
      by_cases k4 : AV ≤ rbU
      case neg => rb_run
      by_cases k5 : AV ≤ RV
      case neg => rb_run
      by_cases k6 : RES ≤ VD
      case neg => rb_run
      by_cases k7 : A2 ≤ TS2
      case neg => rb_run
      by_cases k8 : AU ≤ rbU
      case neg => rb_run
      by_cases k9 : AU ≤ RU
      case neg => rb_run
      rb_run

local notation "rbM1" => (115792089237316195423570985008687907853269984665640564039457584007913129638935 : Nat)

/-- The ledger's mint from the store Sb after its branch: the out check, step, the pool's write, the
total supply's and the LP balance's. -/
def rb_mt3 (S Se : Ledger.Store) (A3 A5 : Nat) : Ledger.Outcome × Ledger.Store :=
  if Se.get (8, 0, 0) ≤ rbM then
    if Se.get (6, A5, A3) ≤ rbM - Se.get (8, 0, 0) then
      if Se.get (6, A5, A3) + Se.get (8, 0, 0) < rbP then
        (.ok, Se.set (6, A5, A3) (Se.get (6, A5, A3) + Se.get (8, 0, 0)))
      else (.stop .overflow, S)
    else (.stop (.revert "UnderOverflow"), S)
  else (.stop .underflow, S)

def rb_mt2 (S Sd : Ledger.Store) (A3 A5 : Nat) : Ledger.Outcome × Ledger.Store :=
  if Sd.get (8, 0, 0) ≤ rbM then
    if Sd.get (9, 0, 0) ≤ rbM - Sd.get (8, 0, 0) then
      if Sd.get (9, 0, 0) + Sd.get (8, 0, 0) < rbP then
        rb_mt3 S (Sd.set (5, A5, 0) (Sd.get (9, 0, 0) + Sd.get (8, 0, 0))) A3 A5
      else (.stop .overflow, S)
    else (.stop (.revert "UnderOverflow"), S)
  else (.stop .underflow, S)

def rb_mt (S Sb : Ledger.Store) (A2 A3 A5 RV : Nat) : Ledger.Outcome × Ledger.Store :=
  if Sb.get (8, 0, 0) ≠ 0 then
    if A2 ≤ rbU then
      if RV + A2 < rbP then
        if RV + A2 ≤ rbU then rb_mt2 S ((Sb.set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)) A3 A5
        else (.stop (.revert "InvalidAmount"), S)
      else (.stop .overflow, S)
    else (.stop (.revert "InvalidAmount"), S)
  else (.stop (.revert "InsufficientLiquidity"), S)

/-- The ledger's mint once its first checks passed. -/
theorem rb_mint_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store)
    (A0 A1 A2 A3 A5 RU RV TS D DM Q DEN OUT : Nat)
    (hx0 : args 0 = A0) (hx1 : args 1 = A1) (hx2 : args 2 = A2) (hx3 : args 3 = A3) (hx5 : args 5 = A5)
    (h1 : A0 ≠ A1) (h2 : A2 ≠ 0) (h3 : S.get (18, A0, 0) = 1) (h4 : S.get (18, A1, 0) = 1)
    (h5 : S.get (20, A0, 0) = 1) (h6 : S.get (21, A1, 0) = 1)
    (hRU : S.get (3, A5, 0) = RU) (hRV : S.get (4, A5, 0) = RV) (hTS : S.get (5, A5, 0) = TS)
    (hD : A2 / 2 = D) (hDM : D - 1000 = DM) (hQ : 9985 * RU / 10000 = Q) (hDEN : RV + Q = DEN)
    (hOUT : A2 * TS / DEN = OUT) :
    Ledger.runOp Ledger.Specs.fee_manager_node op_mint args arrs S =
      if RU = 0 ∧ RV = 0 then
        if 1000 < D then
          if TS ≤ rbM1 then
            if TS + 1000 < rbP then
              rb_mt S (((S.set (5, A5, 0) (TS + 1000)).set (9, 0, 0) (TS + 1000)).set (8, 0, 0) DM) A2 A3 A5 RV
            else (.stop .overflow, S)
          else (.stop (.revert "UnderOverflow"), S)
        else (.stop (.revert "InsufficientLiquidity"), S)
      else
        if 9985 * RU < rbP then
          if DEN < rbP then
            if 0 < DEN then
              if 0 < TS ∧ ¬ A2 ≤ rbM / TS then (.stop (.revert "InvalidSwapCalculation"), S) else
              if A2 * TS < rbP then rb_mt S ((S.set (9, 0, 0) TS).set (8, 0, 0) OUT) A2 A3 A5 RV
              else (.stop .overflow, S)
            else (.stop (.revert "DivisionByZero"), S)
          else (.stop .overflow, S)
        else (.stop .overflow, S) := by
  by_cases hu : RU = 0
  · subst hu
    simp only [Nat.mul_zero, Nat.zero_div] at hQ
    subst hQ
    by_cases hv : RV = 0
    · subst hv
      by_cases k1 : 1000 < D
      case neg => rb_run
      have k1' : 1000 ≤ D := by omega
      by_cases k2 : TS ≤ rbM1
      case neg => rb_run
      by_cases k3 : TS + 1000 < rbP
      case neg => rb_run
      simp only [k1, k2, k3, ite_true, and_self]
      simp only [rb_mt, rb_mt2, rb_mt3]
      by_cases t0 : (((S.set (5, A5, 0) (TS + 1000)).set (9, 0, 0) (TS + 1000)).set (8, 0, 0) DM).get (8, 0, 0) = 0
      case pos => rb_run
      by_cases t1 : A2 ≤ rbU
      case neg => rb_run
      by_cases t2 : A2 < rbP
      case neg => rb_run
      by_cases t3 : (((((S.set (5, A5, 0) (TS + 1000)).set (9, 0, 0) (TS + 1000)).set (8, 0, 0) DM).set (7, 0, 0) A2).set (4, A5, 0) (A2)).get (8, 0, 0) ≤ rbM
      case neg => rb_run
      by_cases t4 : (((((S.set (5, A5, 0) (TS + 1000)).set (9, 0, 0) (TS + 1000)).set (8, 0, 0) DM).set (7, 0, 0) A2).set (4, A5, 0) (A2)).get (9, 0, 0) ≤ rbM - (((((S.set (5, A5, 0) (TS + 1000)).set (9, 0, 0) (TS + 1000)).set (8, 0, 0) DM).set (7, 0, 0) A2).set (4, A5, 0) (A2)).get (8, 0, 0)
      case neg => rb_run
      by_cases t5 : (((((S.set (5, A5, 0) (TS + 1000)).set (9, 0, 0) (TS + 1000)).set (8, 0, 0) DM).set (7, 0, 0) A2).set (4, A5, 0) (A2)).get (9, 0, 0) + (((((S.set (5, A5, 0) (TS + 1000)).set (9, 0, 0) (TS + 1000)).set (8, 0, 0) DM).set (7, 0, 0) A2).set (4, A5, 0) (A2)).get (8, 0, 0) < rbP
      case neg => rb_run
      by_cases t6 : ((((((S.set (5, A5, 0) (TS + 1000)).set (9, 0, 0) (TS + 1000)).set (8, 0, 0) DM).set (7, 0, 0) A2).set (4, A5, 0) (A2)).set (5, A5, 0) ((((((S.set (5, A5, 0) (TS + 1000)).set (9, 0, 0) (TS + 1000)).set (8, 0, 0) DM).set (7, 0, 0) A2).set (4, A5, 0) (A2)).get (9, 0, 0) + (((((S.set (5, A5, 0) (TS + 1000)).set (9, 0, 0) (TS + 1000)).set (8, 0, 0) DM).set (7, 0, 0) A2).set (4, A5, 0) (A2)).get (8, 0, 0))).get (8, 0, 0) ≤ rbM
      case neg => rb_run
      by_cases t7 : ((((((S.set (5, A5, 0) (TS + 1000)).set (9, 0, 0) (TS + 1000)).set (8, 0, 0) DM).set (7, 0, 0) A2).set (4, A5, 0) (A2)).set (5, A5, 0) ((((((S.set (5, A5, 0) (TS + 1000)).set (9, 0, 0) (TS + 1000)).set (8, 0, 0) DM).set (7, 0, 0) A2).set (4, A5, 0) (A2)).get (9, 0, 0) + (((((S.set (5, A5, 0) (TS + 1000)).set (9, 0, 0) (TS + 1000)).set (8, 0, 0) DM).set (7, 0, 0) A2).set (4, A5, 0) (A2)).get (8, 0, 0))).get (6, A5, A3) ≤ rbM - ((((((S.set (5, A5, 0) (TS + 1000)).set (9, 0, 0) (TS + 1000)).set (8, 0, 0) DM).set (7, 0, 0) A2).set (4, A5, 0) (A2)).set (5, A5, 0) ((((((S.set (5, A5, 0) (TS + 1000)).set (9, 0, 0) (TS + 1000)).set (8, 0, 0) DM).set (7, 0, 0) A2).set (4, A5, 0) (A2)).get (9, 0, 0) + (((((S.set (5, A5, 0) (TS + 1000)).set (9, 0, 0) (TS + 1000)).set (8, 0, 0) DM).set (7, 0, 0) A2).set (4, A5, 0) (A2)).get (8, 0, 0))).get (8, 0, 0)
      case neg => rb_run
      by_cases t8 : ((((((S.set (5, A5, 0) (TS + 1000)).set (9, 0, 0) (TS + 1000)).set (8, 0, 0) DM).set (7, 0, 0) A2).set (4, A5, 0) (A2)).set (5, A5, 0) ((((((S.set (5, A5, 0) (TS + 1000)).set (9, 0, 0) (TS + 1000)).set (8, 0, 0) DM).set (7, 0, 0) A2).set (4, A5, 0) (A2)).get (9, 0, 0) + (((((S.set (5, A5, 0) (TS + 1000)).set (9, 0, 0) (TS + 1000)).set (8, 0, 0) DM).set (7, 0, 0) A2).set (4, A5, 0) (A2)).get (8, 0, 0))).get (6, A5, A3) + ((((((S.set (5, A5, 0) (TS + 1000)).set (9, 0, 0) (TS + 1000)).set (8, 0, 0) DM).set (7, 0, 0) A2).set (4, A5, 0) (A2)).set (5, A5, 0) ((((((S.set (5, A5, 0) (TS + 1000)).set (9, 0, 0) (TS + 1000)).set (8, 0, 0) DM).set (7, 0, 0) A2).set (4, A5, 0) (A2)).get (9, 0, 0) + (((((S.set (5, A5, 0) (TS + 1000)).set (9, 0, 0) (TS + 1000)).set (8, 0, 0) DM).set (7, 0, 0) A2).set (4, A5, 0) (A2)).get (8, 0, 0))).get (8, 0, 0) < rbP
      case neg => rb_run
      rb_run
    · simp only [Nat.add_zero] at hDEN
      subst hDEN
      by_cases b2 : RV < rbP
      case neg => rb_run
      by_cases b3 : 0 < RV
      case neg => rb_run
      have b3' : RV ≠ 0 := by omega
      by_cases hts : 0 < TS
      · have hts' : TS ≠ 0 := by omega
        by_cases b4 : A2 ≤ rbM / TS
        case neg => rb_run
        by_cases b5 : A2 * TS < rbP
        case neg => rb_run
        simp only [rb_mt, rb_mt2, rb_mt3]
        by_cases t0 : ((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).get (8, 0, 0) = 0
        case pos => rb_run
        by_cases t1 : A2 ≤ rbU
        case neg => rb_run
        by_cases t2 : RV + A2 < rbP
        case neg => rb_run
        by_cases t3 : RV + A2 ≤ rbU
        case neg => rb_run
        by_cases t4 : ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0) ≤ rbM
        case neg => rb_run
        by_cases t5 : ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) ≤ rbM - ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0)
        case neg => rb_run
        by_cases t6 : ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) + ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0) < rbP
        case neg => rb_run
        by_cases t7 : (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).set (5, A5, 0) (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) + ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0))).get (8, 0, 0) ≤ rbM
        case neg => rb_run
        by_cases t8 : (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).set (5, A5, 0) (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) + ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0))).get (6, A5, A3) ≤ rbM - (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).set (5, A5, 0) (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) + ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0))).get (8, 0, 0)
        case neg => rb_run
        by_cases t9 : (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).set (5, A5, 0) (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) + ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0))).get (6, A5, A3) + (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).set (5, A5, 0) (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) + ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0))).get (8, 0, 0) < rbP
        case neg => rb_run
        rb_run
      · by_cases b5 : A2 * TS < rbP
        case neg => rb_run
        simp only [rb_mt, rb_mt2, rb_mt3]
        by_cases t0 : ((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).get (8, 0, 0) = 0
        case pos => rb_run
        by_cases t1 : A2 ≤ rbU
        case neg => rb_run
        by_cases t2 : RV + A2 < rbP
        case neg => rb_run
        by_cases t3 : RV + A2 ≤ rbU
        case neg => rb_run
        by_cases t4 : ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0) ≤ rbM
        case neg => rb_run
        by_cases t5 : ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) ≤ rbM - ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0)
        case neg => rb_run
        by_cases t6 : ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) + ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0) < rbP
        case neg => rb_run
        by_cases t7 : (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).set (5, A5, 0) (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) + ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0))).get (8, 0, 0) ≤ rbM
        case neg => rb_run
        by_cases t8 : (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).set (5, A5, 0) (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) + ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0))).get (6, A5, A3) ≤ rbM - (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).set (5, A5, 0) (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) + ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0))).get (8, 0, 0)
        case neg => rb_run
        by_cases t9 : (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).set (5, A5, 0) (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) + ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0))).get (6, A5, A3) + (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).set (5, A5, 0) (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) + ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0))).get (8, 0, 0) < rbP
        case neg => rb_run
        rb_run
  · have hab : ¬ (RU = 0 ∧ RV = 0) := fun h => hu h.1
    simp only [hab, ite_false]
    by_cases b1 : 9985 * RU < rbP
    case neg => rb_run
    by_cases b2 : DEN < rbP
    case neg => rb_run
    by_cases b3 : 0 < DEN
    case neg => rb_run
    have b3' : DEN ≠ 0 := by omega
    by_cases hts : 0 < TS
    · have hts' : TS ≠ 0 := by omega
      by_cases b4 : A2 ≤ rbM / TS
      case neg => rb_run
      by_cases b5 : A2 * TS < rbP
      case neg => rb_run
      simp only [rb_mt, rb_mt2, rb_mt3]
      by_cases t0 : ((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).get (8, 0, 0) = 0
      case pos => rb_run
      by_cases t1 : A2 ≤ rbU
      case neg => rb_run
      by_cases t2 : RV + A2 < rbP
      case neg => rb_run
      by_cases t3 : RV + A2 ≤ rbU
      case neg => rb_run
      by_cases t4 : ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0) ≤ rbM
      case neg => rb_run
      by_cases t5 : ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) ≤ rbM - ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0)
      case neg => rb_run
      by_cases t6 : ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) + ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0) < rbP
      case neg => rb_run
      by_cases t7 : (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).set (5, A5, 0) (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) + ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0))).get (8, 0, 0) ≤ rbM
      case neg => rb_run
      by_cases t8 : (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).set (5, A5, 0) (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) + ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0))).get (6, A5, A3) ≤ rbM - (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).set (5, A5, 0) (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) + ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0))).get (8, 0, 0)
      case neg => rb_run
      by_cases t9 : (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).set (5, A5, 0) (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) + ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0))).get (6, A5, A3) + (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).set (5, A5, 0) (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) + ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0))).get (8, 0, 0) < rbP
      case neg => rb_run
      rb_run
    · by_cases b5 : A2 * TS < rbP
      case neg => rb_run
      simp only [rb_mt, rb_mt2, rb_mt3]
      by_cases t0 : ((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).get (8, 0, 0) = 0
      case pos => rb_run
      by_cases t1 : A2 ≤ rbU
      case neg => rb_run
      by_cases t2 : RV + A2 < rbP
      case neg => rb_run
      by_cases t3 : RV + A2 ≤ rbU
      case neg => rb_run
      by_cases t4 : ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0) ≤ rbM
      case neg => rb_run
      by_cases t5 : ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) ≤ rbM - ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0)
      case neg => rb_run
      by_cases t6 : ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) + ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0) < rbP
      case neg => rb_run
      by_cases t7 : (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).set (5, A5, 0) (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) + ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0))).get (8, 0, 0) ≤ rbM
      case neg => rb_run
      by_cases t8 : (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).set (5, A5, 0) (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) + ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0))).get (6, A5, A3) ≤ rbM - (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).set (5, A5, 0) (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) + ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0))).get (8, 0, 0)
      case neg => rb_run
      by_cases t9 : (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).set (5, A5, 0) (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) + ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0))).get (6, A5, A3) + (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).set (5, A5, 0) (((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (9, 0, 0) + ((((S.set (9, 0, 0) TS).set (8, 0, 0) OUT).set (7, 0, 0) A2).set (4, A5, 0) (RV + A2)).get (8, 0, 0))).get (8, 0, 0) < rbP
      case neg => rb_run
      rb_run

/-! Word bookkeeping for one step, at workspace offsets given as numbers (no omega in the op proofs). -/

theorem rb_Wo {wb fl an k j : Nat} {m m' : Mem}
    (hF : ∀ x, Own wb fl an x → (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (h : j + 32 ≤ k ∨ k + 32 ≤ j) (hj : j + 32 ≤ 1184) : W m' (wb + j) = W m (wb + j) :=
  W_congr fun x h1 h2 => hF x (Or.inl ⟨by omega, by omega⟩) (by omega)

theorem rb_Wf {wb k j : Nat} {m m' : Mem} (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (h : j + 32 ≤ k ∨ k + 32 ≤ j) : W m' (wb + j) = W m (wb + j) :=
  W_congr fun x h1 h2 => hF x (by omega)

theorem rb_Wk {wb fl an j : Nat} {m m' : Mem} (hF : ∀ x, Own wb fl an x → m' x = m x) (hj : j + 32 ≤ 1184) :
    W m' (wb + j) = W m (wb + j) :=
  W_congr fun x h1 h2 => hF x (Or.inl ⟨by omega, by omega⟩)

theorem rb_rel {E : Env} {wb fl an k : Nat} (H : Host E (Own wb fl an)) {m m' : Mem} {S : Ledger.Store}
    (hR : H.Rel m S) (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x) (hk : k + 32 ≤ 1184) :
    H.Rel m' S :=
  H.frame _ _ _ hR fun x hx => hF x (by simp only [Own] at hx; omega)

theorem rb_ag {wb fl an k : Nat} {m0 m m' : Mem} (hA : Ag (Own wb fl an) wb m0 m)
    (hF : ∀ x, Own wb fl an x → (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (hk : (32 ≤ k ∧ k + 32 ≤ 544) ∨ (1056 ≤ k ∧ k + 32 ≤ 1184)) : Ag (Own wb fl an) wb m0 m' :=
  Ag.word hA hF (by omega)

theorem rb_agf {wb fl an k : Nat} {m0 m m' : Mem} (hA : Ag (Own wb fl an) wb m0 m)
    (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (hk : (32 ≤ k ∧ k + 32 ≤ 544) ∨ (1056 ≤ k ∧ k + 32 ≤ 1184)) : Ag (Own wb fl an) wb m0 m' :=
  Ag.word hA (fun x _ hx => hF x hx) (by omega)

theorem rb_arg {wb fl an : Nat} {m0 m : Mem} (hA : Ag (Own wb fl an) wb m0 m) (hj1 : an + 256 ≤ wb ∨ wb + 1184 ≤ an)
    (j : Nat) (hj : j + 32 ≤ 256) : W m (an + j) = W m0 (an + j) :=
  hA.W fun x h1 h2 => ⟨by simp only [Own]; omega, by simp only [Scr]; omega⟩

theorem rb_arg0 {wb fl an : Nat} {m0 m : Mem} (hA : Ag (Own wb fl an) wb m0 m) (hj1 : an + 256 ≤ wb ∨ wb + 1184 ≤ an) :
    W m an = W m0 an :=
  hA.W fun x h1 h2 => ⟨by simp only [Own]; omega, by simp only [Scr]; omega⟩

theorem rb_z {wb fl an : Nat} {m0 m : Mem} (hA : Ag (Own wb fl an) wb m0 m) : W m wb = W m0 wb :=
  hA.W fun x h1 h2 => ⟨by simp only [Own]; omega, by simp only [Scr]; omega⟩

/-- An op body's state with c = cv, memory m and carry cr (a join's state). -/
def rb_st (σ : State) (w a cv : Word) (m : Mem) (cr : Bool) : State :=
  { mem := m, locals := [("c", cv), ("w", w), ("a", a)], carry := cr, arenaCur := σ.arenaCur,
    depth := σ.depth + 1, events := σ.events }

/-- mint's c after its first test: 1 when both reserves are 0. -/
def rb_cv (x y : Nat) : Word := if x = 0 ∧ y = 0 then 1 else 0

theorem rb_cv_one {x y : Nat} (h1 : x = 0) (h2 : y = 0) : rb_cv x y = 1 := by simp [rb_cv, h1, h2]
theorem rb_cv_zero {x y : Nat} (h : ¬ (x = 0 ∧ y = 0)) : rb_cv x y = 0 := by simp only [rb_cv]; exact if_neg h

theorem rb_add_lt {x y M' : Nat} (hM : rb_Opaque (rbM - y = M')) (h : x ≤ M') (hy : y < rbP) : x + y < rbP := by
  unfold rb_Opaque at hM; omega

theorem rb_le_max {x : Nat} (h : x < 2 ^ 256) : x ≤ rbM := by simp only [Nat.reducePow] at h; omega

/-- Close a return: the op's outcome, under up to two joins' postconditions. -/
syntax "rb_ret " term : tactic
macro_rules
  | `(tactic| rb_ret $t) => `(tactic| first
    | exact $t
    | exact Or.inr ⟨by simp, $t⟩
    | exact Or.inr ⟨by simp, Or.inr ⟨by simp, $t⟩⟩)

/-- Close a join's fall-through with its invariant. -/
syntax "rb_inv " term : tactic
macro_rules
  | `(tactic| rb_inv $t) => `(tactic| first
    | exact Or.inl $t
    | exact Or.inl ⟨rfl, $t⟩)

/-- mint's join after its two ways of computing out: the store Sb in memory, and the ledger's run is
its tail from Sb. -/
def rb_Ibig {E : Env} {O : Nat → Prop} (H : Host E O) (σ : State) (w a : Word) (wb : Nat) (m1 : Mem)
    (r : Ledger.Outcome × Ledger.Store) (S : Ledger.Store) (A2 A3 A5 RV : Nat) (s : State) : Prop :=
  ∃ (m : Mem) (cr : Bool) (Sb : Ledger.Store), s = rb_st σ w a 0 m cr ∧ H.Rel m Sb ∧ Ag O wb m1 m ∧
    W m (wb + 64) = RV ∧ r = rb_mt S Sb A2 A3 A5 RV

/-- mint's join after its ts block. -/
def rb_Its {E : Env} {O : Nat → Prop} (H : Host E O) (σ : State) (w a : Word) (wb : Nat) (m1 : Mem)
    (S : Ledger.Store) (A2 RV TS DEN : Nat) (s : State) : Prop :=
  ∃ (m : Mem) (cr : Bool) (cv : Word), s = rb_st σ w a cv m cr ∧ H.Rel m S ∧ Ag O wb m1 m ∧
    W m (wb + 64) = RV ∧ W m (wb + 96) = TS ∧ W m (wb + 128) = DEN ∧ 0 < DEN ∧ rb_Opaque (0 < TS → A2 ≤ rbM / TS)


set_option maxHeartbeats 4000000 in
theorem burn_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_fee_manager_node_burn" [a]) σ
      (OpPostRB H σ (Ledger.runOp Ledger.Specs.fee_manager_node op_burn (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1184 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1184 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA0 : W σ.mem a.toNat = A0
  generalize hA1 : W σ.mem (a.toNat + 32) = A1
  generalize hA2 : W σ.mem (a.toNat + 64) = A2
  generalize hA4 : W σ.mem (a.toNat + 128) = A4
  generalize hA5 : W σ.mem (a.toNat + 160) = A5
  have hx0 : argv σ.mem a.toNat 0 = A0 := by simp only [argv, Nat.mul_zero, Nat.add_zero]; exact hA0
  have hx1 : argv σ.mem a.toNat 1 = A1 := by simp only [argv]; exact hA1
  have hx2 : argv σ.mem a.toNat 2 = A2 := by simp only [argv]; exact hA2
  have hx4 : argv σ.mem a.toNat 4 = A4 := by simp only [argv]; exact hA4
  have hx5 : argv σ.mem a.toNat 5 = A5 := by simp only [argv]; exact hA5
  apply sx_call F.burn rfl (by omega)
  simp only [g0_tlg_fee_manager_node_burn]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  replace hR : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have a01 : W m1 a.toNat = A0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA0]
  have a11 : W m1 (a.toNat + 32) = A1 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA1]
  have a21 : W m1 (a.toNat + 64) = A2 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA2]
  have a41 : W m1 (a.toNat + 128) = A4 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA4]
  have a51 : W m1 (a.toNat + 160) = A5 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA5]
  clear hX1 hC1 hF1 hA0 hA1 hA2 hA4 hA5 hz hI
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- lr_cmp(a, a + 32) != 1
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [rb_arg0 hG hj1, a01, rb_arg hG hj1 32 (by decide), a11]
  by_cases h1 : A0 = A1
  case pos =>
    simp only [cmpCode_ne_one, h1, ne_eq, not_true_eq_false, ite_false]
    repeat sx_step
    refine ⟨8, _, _, rfl, rfl, ?_⟩
    exact rb_rev "IdenticalAddresses" (by rb_run) rfl hR
  simp only [cmpCode_ne_one, h1, ne_eq, not_false_eq_true, ite_true]
  repeat sx_step
  -- lr_cmp(a + 64, w) != 1
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [rb_arg hG hj1 64 (by decide), a21, rb_z hG, z1, cmpCode_zero]
  by_cases h2 : A2 = 0
  case pos =>
    simp only [h2, ite_true, not_true_eq_false, ite_false]
    repeat sx_step
    refine ⟨4, _, _, rfl, rfl, ?_⟩
    exact rb_rev "InvalidAmount" (by rb_run) rfl hR
  simp only [h2, ite_false, reduceCtorEq, not_false_eq_true, ite_true]
  repeat sx_step
  -- get(w + 1056, 18, a + 0, w); lr_set(w + 1088, 1); lr_cmp == 1
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [rb_arg0 hG hj1, a01, rb_z hG, z1] at hW
  replace hG := rb_ag hG hF (by decide)
  replace v1056 : W m2 (M.wb + 1056) = S.get (18, A0, 0) := hW
  clear hF hW
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m3, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v1056 : W m3 (M.wb + 1056) = S.get (18, A0, 0) := (rb_Wf hF (by decide)).trans v1056
  replace v1088 : W m3 (M.wb + 1088) = 1 := by simpa using hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1056, v1088]
  by_cases h3 : S.get (18, A0, 0) = 1
  case neg =>
    simp only [rb_cmpCode_eq_one, h3, ite_false]
    repeat sx_step
    refine ⟨2, _, _, rfl, rfl, ?_⟩
    exact rb_rev "InvalidCurrency" (by rb_run) rfl hR
  simp only [rb_cmpCode_eq_one, h3, ite_true]
  repeat sx_step
  -- get(w + 1056, 18, a + 32, w); lr_set(w + 1088, 1); lr_cmp == 1
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [rb_arg hG hj1 32 (by decide), a11, rb_z hG, z1] at hW
  replace hG := rb_ag hG hF (by decide)
  replace v1088 : W m4 (M.wb + 1088) = 1 := (rb_Wo hF (by decide) (by decide)).trans v1088
  replace v1056 : W m4 (M.wb + 1056) = S.get (18, A1, 0) := hW
  clear hF hW
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m5, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v1056 : W m5 (M.wb + 1056) = S.get (18, A1, 0) := (rb_Wf hF (by decide)).trans v1056
  replace v1088 : W m5 (M.wb + 1088) = 1 := by simpa using hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1056, v1088]
  by_cases h4 : S.get (18, A1, 0) = 1
  case neg =>
    simp only [rb_cmpCode_eq_one, h4, ite_false]
    repeat sx_step
    refine ⟨2, _, _, rfl, rfl, ?_⟩
    exact rb_rev "InvalidCurrency" (by rb_run) rfl hR
  simp only [rb_cmpCode_eq_one, h4, ite_true]
  repeat sx_step
  -- get(w + 1056, 19, a + 0, w); lr_set(w + 1088, 1); lr_cmp == 1
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m6, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [rb_arg0 hG hj1, a01, rb_z hG, z1] at hW
  replace hG := rb_ag hG hF (by decide)
  replace v1088 : W m6 (M.wb + 1088) = 1 := (rb_Wo hF (by decide) (by decide)).trans v1088
  replace v1056 : W m6 (M.wb + 1056) = S.get (19, A0, 0) := hW
  clear hF hW
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m7, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v1056 : W m7 (M.wb + 1056) = S.get (19, A0, 0) := (rb_Wf hF (by decide)).trans v1056
  replace v1088 : W m7 (M.wb + 1088) = 1 := by simpa using hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1056, v1088]
  by_cases h5 : S.get (19, A0, 0) = 1
  case neg =>
    simp only [rb_cmpCode_eq_one, h5, ite_false]
    repeat sx_step
    refine ⟨9, _, _, rfl, rfl, ?_⟩
    exact rb_rev "Unreachable" (by rb_run) rfl hR
  simp only [rb_cmpCode_eq_one, h5, ite_true]
  repeat sx_step
  -- get(w + 1056, 19, a + 32, w); lr_set(w + 1088, 1); lr_cmp == 1
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m8, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [rb_arg hG hj1 32 (by decide), a11, rb_z hG, z1] at hW
  replace hG := rb_ag hG hF (by decide)
  replace v1088 : W m8 (M.wb + 1088) = 1 := (rb_Wo hF (by decide) (by decide)).trans v1088
  replace v1056 : W m8 (M.wb + 1056) = S.get (19, A1, 0) := hW
  clear hF hW
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m9, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v1056 : W m9 (M.wb + 1056) = S.get (19, A1, 0) := (rb_Wf hF (by decide)).trans v1056
  replace v1088 : W m9 (M.wb + 1088) = 1 := by simpa using hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1056, v1088]
  by_cases h6 : S.get (19, A1, 0) = 1
  case neg =>
    simp only [rb_cmpCode_eq_one, h6, ite_false]
    repeat sx_step
    refine ⟨9, _, _, rfl, rfl, ?_⟩
    exact rb_rev "Unreachable" (by rb_run) rfl hR
  simp only [rb_cmpCode_eq_one, h6, ite_true]
  repeat sx_step
  clear v1056 v1088
  -- bal
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m10, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [rb_arg hG hj1 160 (by decide), a51, rb_arg hG hj1 128 (by decide), a41] at hW
  replace hG := rb_ag hG hF (by decide)
  replace v1056 : W m10 (M.wb + 1056) = S.get (6, A5, A4) := hW
  clear hF hW
  repeat sx_step
  generalize hBAL : S.get (6, A5, A4) = BAL at v1056
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m11, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  have nv : W m11 (M.wb + 32) = BAL := hW.trans v1056
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v1056 : W m11 (M.wb + 1056) = BAL := (rb_Wf hF (by decide)).trans v1056
  replace v32 := nv
  clear hF hW nv
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v32, rb_arg hG hj1 64 (by decide), a21]
  by_cases h7 : A2 ≤ BAL
  case neg =>
    simp only [cmpCode_ne_zero, h7, ite_false]
    repeat sx_step
    refine ⟨7, _, _, rfl, rfl, ?_⟩
    exact rb_rev "InsufficientLiquidity" (by rb_run) rfl hR
  simp only [cmpCode_ne_zero, h7, ite_true]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m12, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [rb_arg hG hj1 160 (by decide), a51, rb_z hG, z1] at hW
  replace hG := rb_ag hG hF (by decide)
  replace v32 : W m12 (M.wb + 32) = BAL := (rb_Wo hF (by decide) (by decide)).trans v32
  replace v1056 : W m12 (M.wb + 1056) = S.get (3, A5, 0) := hW
  clear hF hW
  repeat sx_step
  generalize hRU : S.get (3, A5, 0) = RU at v1056
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m13, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  have nv : W m13 (M.wb + 64) = RU := hW.trans v1056
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v32 : W m13 (M.wb + 32) = BAL := (rb_Wf hF (by decide)).trans v32
  replace v1056 : W m13 (M.wb + 1056) = RU := (rb_Wf hF (by decide)).trans v1056
  replace v64 := nv
  clear hF hW nv
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m14, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [rb_arg hG hj1 160 (by decide), a51, rb_z hG, z1] at hW
  replace hG := rb_ag hG hF (by decide)
  replace v32 : W m14 (M.wb + 32) = BAL := (rb_Wo hF (by decide) (by decide)).trans v32
  replace v64 : W m14 (M.wb + 64) = RU := (rb_Wo hF (by decide) (by decide)).trans v64
  replace v1056 : W m14 (M.wb + 1056) = S.get (4, A5, 0) := hW
  clear hF hW
  repeat sx_step
  generalize hRV : S.get (4, A5, 0) = RV at v1056
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m15, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  have nv : W m15 (M.wb + 96) = RV := hW.trans v1056
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v32 : W m15 (M.wb + 32) = BAL := (rb_Wf hF (by decide)).trans v32
  replace v64 : W m15 (M.wb + 64) = RU := (rb_Wf hF (by decide)).trans v64
  replace v1056 : W m15 (M.wb + 1056) = RV := (rb_Wf hF (by decide)).trans v1056
  replace v96 := nv
  clear hF hW nv
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m16, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [rb_arg hG hj1 160 (by decide), a51, rb_z hG, z1] at hW
  replace hG := rb_ag hG hF (by decide)
  replace v32 : W m16 (M.wb + 32) = BAL := (rb_Wo hF (by decide) (by decide)).trans v32
  replace v64 : W m16 (M.wb + 64) = RU := (rb_Wo hF (by decide) (by decide)).trans v64
  replace v96 : W m16 (M.wb + 96) = RV := (rb_Wo hF (by decide) (by decide)).trans v96
  replace v1056 : W m16 (M.wb + 1056) = S.get (5, A5, 0) := hW
  clear hF hW
  repeat sx_step
  generalize hTS : S.get (5, A5, 0) = TS at v1056
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m17, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  have nv : W m17 (M.wb + 128) = TS := hW.trans v1056
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v32 : W m17 (M.wb + 32) = BAL := (rb_Wf hF (by decide)).trans v32
  replace v64 : W m17 (M.wb + 64) = RU := (rb_Wf hF (by decide)).trans v64
  replace v96 : W m17 (M.wb + 96) = RV := (rb_Wf hF (by decide)).trans v96
  replace v1056 : W m17 (M.wb + 1056) = TS := (rb_Wf hF (by decide)).trans v1056
  replace v128 := nv
  clear hF hW nv
  sx_step
  clear v1056
  -- the ru block, joined
  refine rb_join (pre := [_, _, _]) (fun s => ∃ (m : Mem) (cr : Bool), s = rb_st σ M.w a 0 m cr ∧ H.Rel m S ∧
      Ag (Own M.wb M.fl a.toNat) M.wb m1 m ∧ W m (M.wb + 32) = BAL ∧ W m (M.wb + 64) = RU ∧ W m (M.wb + 96) = RV ∧
      W m (M.wb + 128) = TS ∧ rb_Opaque (0 < RU → A2 ≤ rbM / RU)) ?_ ?_
  · repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · fm_side
    · fm_side
    · fm_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [v64, rb_z hG, z1]
    by_cases hru : 0 < RU
    case neg =>
      simp only [rb_cmpCode_eq_two, hru, ite_false]
      repeat sx_step
      exact Or.inl ⟨_, _, rfl, hR, hG, v32, v64, v96, v128, by simp [rb_Opaque, hru]⟩
    have hru' : RU ≠ 0 := by omega
    simp only [rb_cmpCode_eq_two, hru, ite_true]
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · fm_side
    · fm_side
    rintro o τ ⟨rfl, m101, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := rb_rel H hR hF (by decide)
    replace hG := rb_agf hG hF (by decide)
    replace v32 : W m101 (M.wb + 32) = BAL := (rb_Wf hF (by decide)).trans v32
    replace v64 : W m101 (M.wb + 64) = RU := (rb_Wf hF (by decide)).trans v64
    replace v96 : W m101 (M.wb + 96) = RV := (rb_Wf hF (by decide)).trans v96
    replace v128 : W m101 (M.wb + 128) = TS := (rb_Wf hF (by decide)).trans v128
    replace v1056 : W m101 (M.wb + 1056) = rbM := by simpa using hW
    clear hF hW
    repeat sx_step
    -- lr_iszero(w + 64) != 0
    refine (lr_iszero_spec M.iszero _ _ ?_ ?_).mono ?_
    · fm_side
    · fm_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [hw, v64]
    simp only [hru', decide_false, bool_eq_zero, not_true_eq_false, ite_false]
    repeat sx_step
    -- lr_div(w + 1088, w + 1056, w + 64)
    refine (H.div _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_ ?_).mono ?_
    · fm_side
    · fm_side
    · fm_side
    · fm_side
    · g0_norm_goal; rw [hw, v64]; exact hru'
    · fm_side
    rintro o τ ⟨rfl, m102, _, rfl, hR, hF, hW⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    rw [v1056, v64] at hW
    replace hG := rb_ag hG hF (by decide)
    replace v32 : W m102 (M.wb + 32) = BAL := (rb_Wo hF (by decide) (by decide)).trans v32
    replace v64 : W m102 (M.wb + 64) = RU := (rb_Wo hF (by decide) (by decide)).trans v64
    replace v96 : W m102 (M.wb + 96) = RV := (rb_Wo hF (by decide) (by decide)).trans v96
    replace v128 : W m102 (M.wb + 128) = TS := (rb_Wo hF (by decide) (by decide)).trans v128
    replace v1056 : W m102 (M.wb + 1056) = rbM := (rb_Wo hF (by decide) (by decide)).trans v1056
    generalize hQ1 : rbM / RU = Q1 at hW
    replace hQ1 : rb_Opaque (rbM / RU = Q1) := hQ1
    replace v1088 : W m102 (M.wb + 1088) = Q1 := hW
    clear hF hW
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · fm_side
    · fm_side
    · fm_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [rb_arg hG hj1 64 (by decide), a21, v1088]
    by_cases hq : A2 ≤ Q1
    case neg =>
      simp only [cmpCode_ne_two, hq, ite_false]
      repeat sx_step
      simp only [rb_Opaque] at hQ1
      exact Or.inr ⟨by simp, 5, _, _, rfl, rfl, rb_rev "UnderOverflow" (by rb_run) rfl hR⟩
    simp only [cmpCode_ne_two, hq, ite_true]
    repeat sx_step
    exact Or.inl ⟨_, _, rfl, hR, hG, v32, v64, v96, v128, by simp [rb_Opaque]⟩
  rintro s ⟨m103, _, rfl, hR, hG, v32, v64, v96, v128, hU⟩
  simp only [rb_st]
  repeat sx_step
  have hrun := rb_burn_run (argv σ.mem a.toNat) arrs S A0 A1 A2 A4 A5 BAL RU RV TS (A2 * RU / TS) (A2 * RV / TS)
    (S.get (17, A5, 0)) (BAL - A2) ((S.set (6, A5, A4) (BAL - A2)).get (5, A5, 0))
    ((S.set (6, A5, A4) (BAL - A2)).get (5, A5, 0) - A2) (RU - A2 * RU / TS) (RV - A2 * RV / TS)
    hx0 hx1 hx2 hx4 hx5 h1 h2 h3 h4 h5 h6 hBAL h7 hRU hRV hTS hU rfl rfl rfl rfl rfl rfl rfl rfl
  clear hU
  -- ts > 0
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v128, rb_z hG, z1]
  by_cases hts : 0 < TS
  case neg =>
    simp only [rb_cmpCode_eq_two, hts, ite_false]
    repeat sx_step
    refine ⟨5, _, _, rfl, rfl, ?_⟩
    exact rb_rev "UnderOverflow" (by rw [hrun, if_neg hts]) rfl hR
  have hts' : TS ≠ 0 := by omega
  simp only [rb_cmpCode_eq_two, hts, ite_true]
  repeat sx_step
  rw [if_pos hts] at hrun
  -- lr_mul(w + 1056, a + 64, w + 64)
  refine (H.mul _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨m104, _, rfl, hR, hF, hM⟩
  g0_norm hM
  g0_norm hF
  rw [hw] at hF hM
  rw [rb_arg hG hj1 64 (by decide), a21, v64] at hM
  simp only [Nat.reducePow] at hM
  rcases hM with ⟨k2, rfl, hW⟩ | ⟨k2, rfl⟩
  case inr =>
    simp only [Post.bind_ok']
    rw [if_pos (by decide)]
    repeat sx_step
    refine ⟨LR_FAULT, _, _, rfl, rfl, ?_⟩
    exact rb_fault (by rw [hrun, if_neg (Nat.not_lt.mpr k2)])
  simp only [Post.bind_ok']
  rw [if_neg (by decide)]
  rw [if_pos k2] at hrun
  replace hG := rb_ag hG hF (by decide)
  replace v32 : W m104 (M.wb + 32) = BAL := (rb_Wo hF (by decide) (by decide)).trans v32
  replace v64 : W m104 (M.wb + 64) = RU := (rb_Wo hF (by decide) (by decide)).trans v64
  replace v96 : W m104 (M.wb + 96) = RV := (rb_Wo hF (by decide) (by decide)).trans v96
  replace v128 : W m104 (M.wb + 128) = TS := (rb_Wo hF (by decide) (by decide)).trans v128
  replace v1056 : W m104 (M.wb + 1056) = A2 * RU := hW
  clear hF hW
  repeat sx_step
  -- lr_iszero(w + 128) != 0
  refine (lr_iszero_spec M.iszero _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, v128]
  simp only [hts', decide_false, bool_eq_zero, not_true_eq_false, ite_false]
  repeat sx_step
  -- lr_div(w + 1088, w + 1056, w + 128)
  refine (H.div _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  · fm_side
  · g0_norm_goal; rw [hw, v128]; exact hts'
  · fm_side
  rintro o τ ⟨rfl, m105, _, rfl, hR, hF, hW⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  rw [v1056, v128] at hW
  replace hG := rb_ag hG hF (by decide)
  replace v32 : W m105 (M.wb + 32) = BAL := (rb_Wo hF (by decide) (by decide)).trans v32
  replace v64 : W m105 (M.wb + 64) = RU := (rb_Wo hF (by decide) (by decide)).trans v64
  replace v96 : W m105 (M.wb + 96) = RV := (rb_Wo hF (by decide) (by decide)).trans v96
  replace v128 : W m105 (M.wb + 128) = TS := (rb_Wo hF (by decide) (by decide)).trans v128
  replace v1056 : W m105 (M.wb + 1056) = A2 * RU := (rb_Wo hF (by decide) (by decide)).trans v1056
  generalize hAU : A2 * RU / TS = AU at hW hrun
  replace v1088 : W m105 (M.wb + 1088) = AU := hW
  clear hF hW v1056 hAU
  repeat sx_step
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m106, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  have nv : W m106 (M.wb + 160) = AU := hW.trans v1088
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v32 : W m106 (M.wb + 32) = BAL := (rb_Wf hF (by decide)).trans v32
  replace v64 : W m106 (M.wb + 64) = RU := (rb_Wf hF (by decide)).trans v64
  replace v96 : W m106 (M.wb + 96) = RV := (rb_Wf hF (by decide)).trans v96
  replace v128 : W m106 (M.wb + 128) = TS := (rb_Wf hF (by decide)).trans v128
  replace v1088 : W m106 (M.wb + 1088) = AU := (rb_Wf hF (by decide)).trans v1088
  replace v160 := nv
  clear hF hW nv
  clear v1088
  sx_step
  -- the rv block, joined
  refine rb_join (pre := [_, _]) (fun s => ∃ (m : Mem) (cr : Bool) (cv : Word), s = rb_st σ M.w a cv m cr ∧ H.Rel m S ∧
      Ag (Own M.wb M.fl a.toNat) M.wb m1 m ∧ W m (M.wb + 32) = BAL ∧ W m (M.wb + 64) = RU ∧ W m (M.wb + 96) = RV ∧
      W m (M.wb + 128) = TS ∧ W m (M.wb + 160) = AU ∧ rb_Opaque (0 < RV → A2 ≤ rbM / RV)) ?_ ?_
  · repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · fm_side
    · fm_side
    · fm_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [v96, rb_z hG, z1]
    by_cases hrv : 0 < RV
    case neg =>
      simp only [rb_cmpCode_eq_two, hrv, ite_false]
      repeat sx_step
      exact Or.inl ⟨_, _, _, rfl, hR, hG, v32, v64, v96, v128, v160, by simp [rb_Opaque, hrv]⟩
    have hrv' : RV ≠ 0 := by omega
    simp only [rb_cmpCode_eq_two, hrv, ite_true]
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · fm_side
    · fm_side
    rintro o τ ⟨rfl, m107, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := rb_rel H hR hF (by decide)
    replace hG := rb_agf hG hF (by decide)
    replace v32 : W m107 (M.wb + 32) = BAL := (rb_Wf hF (by decide)).trans v32
    replace v64 : W m107 (M.wb + 64) = RU := (rb_Wf hF (by decide)).trans v64
    replace v96 : W m107 (M.wb + 96) = RV := (rb_Wf hF (by decide)).trans v96
    replace v128 : W m107 (M.wb + 128) = TS := (rb_Wf hF (by decide)).trans v128
    replace v160 : W m107 (M.wb + 160) = AU := (rb_Wf hF (by decide)).trans v160
    replace v1056 : W m107 (M.wb + 1056) = rbM := by simpa using hW
    clear hF hW
    repeat sx_step
    -- lr_iszero(w + 96) != 0
    refine (lr_iszero_spec M.iszero _ _ ?_ ?_).mono ?_
    · fm_side
    · fm_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [hw, v96]
    simp only [hrv', decide_false, bool_eq_zero, not_true_eq_false, ite_false]
    repeat sx_step
    -- lr_div(w + 1088, w + 1056, w + 96)
    refine (H.div _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_ ?_).mono ?_
    · fm_side
    · fm_side
    · fm_side
    · fm_side
    · g0_norm_goal; rw [hw, v96]; exact hrv'
    · fm_side
    rintro o τ ⟨rfl, m108, _, rfl, hR, hF, hW⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    rw [v1056, v96] at hW
    replace hG := rb_ag hG hF (by decide)
    replace v32 : W m108 (M.wb + 32) = BAL := (rb_Wo hF (by decide) (by decide)).trans v32
    replace v64 : W m108 (M.wb + 64) = RU := (rb_Wo hF (by decide) (by decide)).trans v64
    replace v96 : W m108 (M.wb + 96) = RV := (rb_Wo hF (by decide) (by decide)).trans v96
    replace v128 : W m108 (M.wb + 128) = TS := (rb_Wo hF (by decide) (by decide)).trans v128
    replace v160 : W m108 (M.wb + 160) = AU := (rb_Wo hF (by decide) (by decide)).trans v160
    replace v1056 : W m108 (M.wb + 1056) = rbM := (rb_Wo hF (by decide) (by decide)).trans v1056
    generalize hQ2 : rbM / RV = Q2 at hW
    replace hQ2 : rb_Opaque (rbM / RV = Q2) := hQ2
    replace v1088 : W m108 (M.wb + 1088) = Q2 := hW
    clear hF hW
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · fm_side
    · fm_side
    · fm_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [rb_arg hG hj1 64 (by decide), a21, v1088]
    by_cases hq : A2 ≤ Q2
    case neg =>
      simp only [cmpCode_ne_two, hq, ite_false]
      repeat sx_step
      unfold rb_Opaque at hQ2
      exact Or.inr ⟨by simp, 5, _, _, rfl, rfl,
        rb_rev "UnderOverflow" (by rw [hrun, if_pos ⟨hrv, by rw [hQ2]; exact hq⟩]) rfl hR⟩
    simp only [cmpCode_ne_two, hq, ite_true]
    repeat sx_step
    exact Or.inl ⟨_, _, _, rfl, hR, hG, v32, v64, v96, v128, v160, by simp [rb_Opaque]⟩
  rintro s ⟨m109, _, _, rfl, hR, hG, v32, v64, v96, v128, v160, hV⟩
  simp only [rb_st]
  repeat sx_step
  have hVc : ¬ (0 < RV ∧ ¬ A2 ≤ rbM / RV) := fun ⟨p, q⟩ => q (hV p)
  rw [if_neg hVc] at hrun
  clear hV hVc
  -- lr_mul(w + 1056, a + 64, w + 96)
  refine (H.mul _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨m110, _, rfl, hR, hF, hM⟩
  g0_norm hM
  g0_norm hF
  rw [hw] at hF hM
  rw [rb_arg hG hj1 64 (by decide), a21, v96] at hM
  simp only [Nat.reducePow] at hM
  rcases hM with ⟨k3, rfl, hW⟩ | ⟨k3, rfl⟩
  case inr =>
    simp only [Post.bind_ok']
    rw [if_pos (by decide)]
    repeat sx_step
    refine ⟨LR_FAULT, _, _, rfl, rfl, ?_⟩
    exact rb_fault (by rw [hrun, if_neg (Nat.not_lt.mpr k3)])
  simp only [Post.bind_ok']
  rw [if_neg (by decide)]
  rw [if_pos k3] at hrun
  replace hG := rb_ag hG hF (by decide)
  replace v32 : W m110 (M.wb + 32) = BAL := (rb_Wo hF (by decide) (by decide)).trans v32
  replace v64 : W m110 (M.wb + 64) = RU := (rb_Wo hF (by decide) (by decide)).trans v64
  replace v96 : W m110 (M.wb + 96) = RV := (rb_Wo hF (by decide) (by decide)).trans v96
  replace v128 : W m110 (M.wb + 128) = TS := (rb_Wo hF (by decide) (by decide)).trans v128
  replace v160 : W m110 (M.wb + 160) = AU := (rb_Wo hF (by decide) (by decide)).trans v160
  replace v1056 : W m110 (M.wb + 1056) = A2 * RV := hW
  clear hF hW
  repeat sx_step
  -- lr_iszero(w + 128) != 0
  refine (lr_iszero_spec M.iszero _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, v128]
  simp only [hts', decide_false, bool_eq_zero, not_true_eq_false, ite_false]
  repeat sx_step
  -- lr_div(w + 1088, w + 1056, w + 128)
  refine (H.div _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  · fm_side
  · g0_norm_goal; rw [hw, v128]; exact hts'
  · fm_side
  rintro o τ ⟨rfl, m111, _, rfl, hR, hF, hW⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  rw [v1056, v128] at hW
  replace hG := rb_ag hG hF (by decide)
  replace v32 : W m111 (M.wb + 32) = BAL := (rb_Wo hF (by decide) (by decide)).trans v32
  replace v64 : W m111 (M.wb + 64) = RU := (rb_Wo hF (by decide) (by decide)).trans v64
  replace v96 : W m111 (M.wb + 96) = RV := (rb_Wo hF (by decide) (by decide)).trans v96
  replace v128 : W m111 (M.wb + 128) = TS := (rb_Wo hF (by decide) (by decide)).trans v128
  replace v160 : W m111 (M.wb + 160) = AU := (rb_Wo hF (by decide) (by decide)).trans v160
  replace v1056 : W m111 (M.wb + 1056) = A2 * RV := (rb_Wo hF (by decide) (by decide)).trans v1056
  generalize hAV : A2 * RV / TS = AV at hW hrun
  replace v1088 : W m111 (M.wb + 1088) = AV := hW
  clear hF hW v1056 hAV
  repeat sx_step
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m112, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  have nv : W m112 (M.wb + 192) = AV := hW.trans v1088
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v32 : W m112 (M.wb + 32) = BAL := (rb_Wf hF (by decide)).trans v32
  replace v64 : W m112 (M.wb + 64) = RU := (rb_Wf hF (by decide)).trans v64
  replace v96 : W m112 (M.wb + 96) = RV := (rb_Wf hF (by decide)).trans v96
  replace v128 : W m112 (M.wb + 128) = TS := (rb_Wf hF (by decide)).trans v128
  replace v160 : W m112 (M.wb + 160) = AU := (rb_Wf hF (by decide)).trans v160
  replace v1088 : W m112 (M.wb + 1088) = AV := (rb_Wf hF (by decide)).trans v1088
  replace v192 := nv
  clear hF hW nv
  repeat sx_step
  clear v1088
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m113, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v32 : W m113 (M.wb + 32) = BAL := (rb_Wf hF (by decide)).trans v32
  replace v64 : W m113 (M.wb + 64) = RU := (rb_Wf hF (by decide)).trans v64
  replace v96 : W m113 (M.wb + 96) = RV := (rb_Wf hF (by decide)).trans v96
  replace v128 : W m113 (M.wb + 128) = TS := (rb_Wf hF (by decide)).trans v128
  replace v160 : W m113 (M.wb + 160) = AU := (rb_Wf hF (by decide)).trans v160
  replace v192 : W m113 (M.wb + 192) = AV := (rb_Wf hF (by decide)).trans v192
  replace v1056 : W m113 (M.wb + 1056) = rbU := by simpa using hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v192, v1056]
  by_cases k4 : AV ≤ rbU
  case neg =>
    simp only [cmpCode_ne_two, k4, ite_false]
    repeat sx_step
    refine ⟨4, _, _, rfl, rfl, ?_⟩
    exact rb_rev "InvalidAmount" (by rw [hrun, if_neg k4]) rfl hR
  simp only [cmpCode_ne_two, k4, ite_true]
  repeat sx_step
  rw [if_pos k4] at hrun
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v96, v192]
  by_cases k5 : AV ≤ RV
  case neg =>
    simp only [cmpCode_ne_zero, k5, ite_false]
    repeat sx_step
    refine ⟨6, _, _, rfl, rfl, ?_⟩
    exact rb_rev "InsufficientReserves" (by rw [hrun, if_neg k5]) rfl hR
  simp only [cmpCode_ne_zero, k5, ite_true]
  repeat sx_step
  rw [if_pos k5] at hrun
  have hRVlt : RV < 2 ^ 256 := v96 ▸ W_lt _ _
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m114, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  g0_norm_goal
  rw [hw] at hW hF
  try rw [hw]
  rw [v96, v192] at hW
  rw [v96, v192]
  simp only [Nat.not_lt.mpr k5, decide_false]
  rw [sub_mod_of_le hRVlt k5] at hW
  generalize hVD : RV - AV = VD at hW hrun
  replace hVD : rb_Opaque (RV - AV = VD) := hVD
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v32 : W m114 (M.wb + 32) = BAL := (rb_Wf hF (by decide)).trans v32
  replace v64 : W m114 (M.wb + 64) = RU := (rb_Wf hF (by decide)).trans v64
  replace v96 : W m114 (M.wb + 96) = RV := (rb_Wf hF (by decide)).trans v96
  replace v128 : W m114 (M.wb + 128) = TS := (rb_Wf hF (by decide)).trans v128
  replace v160 : W m114 (M.wb + 160) = AU := (rb_Wf hF (by decide)).trans v160
  replace v192 : W m114 (M.wb + 192) = AV := (rb_Wf hF (by decide)).trans v192
  replace v1056 : W m114 (M.wb + 1056) = VD := hW
  clear hF hW
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m115, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [rb_arg hG hj1 160 (by decide), a51, rb_z hG, z1] at hW
  replace hG := rb_ag hG hF (by decide)
  replace v32 : W m115 (M.wb + 32) = BAL := (rb_Wo hF (by decide) (by decide)).trans v32
  replace v64 : W m115 (M.wb + 64) = RU := (rb_Wo hF (by decide) (by decide)).trans v64
  replace v96 : W m115 (M.wb + 96) = RV := (rb_Wo hF (by decide) (by decide)).trans v96
  replace v128 : W m115 (M.wb + 128) = TS := (rb_Wo hF (by decide) (by decide)).trans v128
  replace v160 : W m115 (M.wb + 160) = AU := (rb_Wo hF (by decide) (by decide)).trans v160
  replace v192 : W m115 (M.wb + 192) = AV := (rb_Wo hF (by decide) (by decide)).trans v192
  replace v1056 : W m115 (M.wb + 1056) = VD := (rb_Wo hF (by decide) (by decide)).trans v1056
  replace v1088 : W m115 (M.wb + 1088) = S.get (17, A5, 0) := hW
  clear hF hW
  repeat sx_step
  generalize hRES : S.get (17, A5, 0) = RES at v1088 hrun
  clear hRES
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1056, v1088]
  by_cases k6 : RES ≤ VD
  case neg =>
    simp only [cmpCode_ne_zero, k6, ite_false]
    repeat sx_step
    refine ⟨7, _, _, rfl, rfl, ?_⟩
    exact rb_rev "InsufficientLiquidity" (by rw [hrun, if_neg k6]) rfl hR
  simp only [cmpCode_ne_zero, k6, ite_true]
  repeat sx_step
  rw [if_pos k6] at hrun
  clear v1056 v1088 k6
  have hBALlt : BAL < 2 ^ 256 := v32 ▸ W_lt _ _
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m116, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  g0_norm_goal
  rw [hw] at hW hF
  try rw [hw]
  rw [v32, rb_arg hG hj1 64 (by decide), a21] at hW
  rw [v32, rb_arg hG hj1 64 (by decide), a21]
  simp only [Nat.not_lt.mpr h7, decide_false]
  rw [sub_mod_of_le hBALlt h7] at hW
  generalize hRD : BAL - A2 = RD at hW hrun
  replace hRD : rb_Opaque (BAL - A2 = RD) := hRD
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v32 : W m116 (M.wb + 32) = BAL := (rb_Wf hF (by decide)).trans v32
  replace v64 : W m116 (M.wb + 64) = RU := (rb_Wf hF (by decide)).trans v64
  replace v96 : W m116 (M.wb + 96) = RV := (rb_Wf hF (by decide)).trans v96
  replace v128 : W m116 (M.wb + 128) = TS := (rb_Wf hF (by decide)).trans v128
  replace v160 : W m116 (M.wb + 160) = AU := (rb_Wf hF (by decide)).trans v160
  replace v192 : W m116 (M.wb + 192) = AV := (rb_Wf hF (by decide)).trans v192
  replace v1056 : W m116 (M.wb + 1056) = RD := hW
  clear hF hW
  repeat sx_step
  -- put(6, a + 160, a + 128, w + 1056)
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m117, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, rb_arg hG hj1 160 (by decide), a51, rb_arg hG hj1 128 (by decide), a41, v1056] at hR
  replace hG := Ag.keep hG hF
  replace v32 : W m117 (M.wb + 32) = BAL := (rb_Wk hF (by decide)).trans v32
  replace v64 : W m117 (M.wb + 64) = RU := (rb_Wk hF (by decide)).trans v64
  replace v96 : W m117 (M.wb + 96) = RV := (rb_Wk hF (by decide)).trans v96
  replace v128 : W m117 (M.wb + 128) = TS := (rb_Wk hF (by decide)).trans v128
  replace v160 : W m117 (M.wb + 160) = AU := (rb_Wk hF (by decide)).trans v160
  replace v192 : W m117 (M.wb + 192) = AV := (rb_Wk hF (by decide)).trans v192
  replace v1056 : W m117 (M.wb + 1056) = RD := (rb_Wk hF (by decide)).trans v1056
  clear hF
  repeat sx_step
  clear v1056
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m118, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [rb_arg hG hj1 160 (by decide), a51, rb_z hG, z1] at hW
  replace hG := rb_ag hG hF (by decide)
  replace v32 : W m118 (M.wb + 32) = BAL := (rb_Wo hF (by decide) (by decide)).trans v32
  replace v64 : W m118 (M.wb + 64) = RU := (rb_Wo hF (by decide) (by decide)).trans v64
  replace v96 : W m118 (M.wb + 96) = RV := (rb_Wo hF (by decide) (by decide)).trans v96
  replace v128 : W m118 (M.wb + 128) = TS := (rb_Wo hF (by decide) (by decide)).trans v128
  replace v160 : W m118 (M.wb + 160) = AU := (rb_Wo hF (by decide) (by decide)).trans v160
  replace v192 : W m118 (M.wb + 192) = AV := (rb_Wo hF (by decide) (by decide)).trans v192
  replace v1056 : W m118 (M.wb + 1056) = (S.set (6, A5, A4) RD).get (5, A5, 0) := hW
  clear hF hW
  repeat sx_step
  generalize hTS2 : (S.set (6, A5, A4) RD).get (5, A5, 0) = TS2 at v1056 hrun
  clear hTS2
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m119, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  have nv : W m119 (M.wb + 224) = TS2 := hW.trans v1056
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v32 : W m119 (M.wb + 32) = BAL := (rb_Wf hF (by decide)).trans v32
  replace v64 : W m119 (M.wb + 64) = RU := (rb_Wf hF (by decide)).trans v64
  replace v96 : W m119 (M.wb + 96) = RV := (rb_Wf hF (by decide)).trans v96
  replace v128 : W m119 (M.wb + 128) = TS := (rb_Wf hF (by decide)).trans v128
  replace v160 : W m119 (M.wb + 160) = AU := (rb_Wf hF (by decide)).trans v160
  replace v192 : W m119 (M.wb + 192) = AV := (rb_Wf hF (by decide)).trans v192
  replace v1056 : W m119 (M.wb + 1056) = TS2 := (rb_Wf hF (by decide)).trans v1056
  replace v224 := nv
  clear hF hW nv
  repeat sx_step
  clear v1056
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v224, rb_arg hG hj1 64 (by decide), a21]
  by_cases k7 : A2 ≤ TS2
  case neg =>
    simp only [cmpCode_ne_zero, k7, ite_false]
    repeat sx_step
    refine ⟨5, _, _, rfl, rfl, ?_⟩
    exact rb_rev "UnderOverflow" (by rw [hrun, if_neg k7]) rfl hR
  simp only [cmpCode_ne_zero, k7, ite_true]
  repeat sx_step
  rw [if_pos k7] at hrun
  have hTS2lt : TS2 < 2 ^ 256 := v224 ▸ W_lt _ _
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m120, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  g0_norm_goal
  rw [hw] at hW hF
  try rw [hw]
  rw [v224, rb_arg hG hj1 64 (by decide), a21] at hW
  rw [v224, rb_arg hG hj1 64 (by decide), a21]
  simp only [Nat.not_lt.mpr k7, decide_false]
  rw [sub_mod_of_le hTS2lt k7] at hW
  generalize hTD : TS2 - A2 = TD at hW hrun
  replace hTD : rb_Opaque (TS2 - A2 = TD) := hTD
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v32 : W m120 (M.wb + 32) = BAL := (rb_Wf hF (by decide)).trans v32
  replace v64 : W m120 (M.wb + 64) = RU := (rb_Wf hF (by decide)).trans v64
  replace v96 : W m120 (M.wb + 96) = RV := (rb_Wf hF (by decide)).trans v96
  replace v128 : W m120 (M.wb + 128) = TS := (rb_Wf hF (by decide)).trans v128
  replace v160 : W m120 (M.wb + 160) = AU := (rb_Wf hF (by decide)).trans v160
  replace v192 : W m120 (M.wb + 192) = AV := (rb_Wf hF (by decide)).trans v192
  replace v224 : W m120 (M.wb + 224) = TS2 := (rb_Wf hF (by decide)).trans v224
  replace v1056 : W m120 (M.wb + 1056) = TD := hW
  clear hF hW
  repeat sx_step
  -- put(5, a + 160, w, w + 1056)
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m121, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, rb_arg hG hj1 160 (by decide), a51, rb_z hG, z1, v1056] at hR
  replace hG := Ag.keep hG hF
  replace v32 : W m121 (M.wb + 32) = BAL := (rb_Wk hF (by decide)).trans v32
  replace v64 : W m121 (M.wb + 64) = RU := (rb_Wk hF (by decide)).trans v64
  replace v96 : W m121 (M.wb + 96) = RV := (rb_Wk hF (by decide)).trans v96
  replace v128 : W m121 (M.wb + 128) = TS := (rb_Wk hF (by decide)).trans v128
  replace v160 : W m121 (M.wb + 160) = AU := (rb_Wk hF (by decide)).trans v160
  replace v192 : W m121 (M.wb + 192) = AV := (rb_Wk hF (by decide)).trans v192
  replace v224 : W m121 (M.wb + 224) = TS2 := (rb_Wk hF (by decide)).trans v224
  replace v1056 : W m121 (M.wb + 1056) = TD := (rb_Wk hF (by decide)).trans v1056
  clear hF
  repeat sx_step
  clear v1056
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m122, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v32 : W m122 (M.wb + 32) = BAL := (rb_Wf hF (by decide)).trans v32
  replace v64 : W m122 (M.wb + 64) = RU := (rb_Wf hF (by decide)).trans v64
  replace v96 : W m122 (M.wb + 96) = RV := (rb_Wf hF (by decide)).trans v96
  replace v128 : W m122 (M.wb + 128) = TS := (rb_Wf hF (by decide)).trans v128
  replace v160 : W m122 (M.wb + 160) = AU := (rb_Wf hF (by decide)).trans v160
  replace v192 : W m122 (M.wb + 192) = AV := (rb_Wf hF (by decide)).trans v192
  replace v224 : W m122 (M.wb + 224) = TS2 := (rb_Wf hF (by decide)).trans v224
  replace v1056 : W m122 (M.wb + 1056) = rbU := by simpa using hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v160, v1056]
  by_cases k8 : AU ≤ rbU
  case neg =>
    simp only [cmpCode_ne_two, k8, ite_false]
    repeat sx_step
    refine ⟨4, _, _, rfl, rfl, ?_⟩
    exact rb_rev "InvalidAmount" (by rw [hrun, if_neg k8]) rfl hR
  simp only [cmpCode_ne_two, k8, ite_true]
  repeat sx_step
  rw [if_pos k8] at hrun
  clear v1056
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v64, v160]
  by_cases k9 : AU ≤ RU
  case neg =>
    simp only [cmpCode_ne_zero, k9, ite_false]
    repeat sx_step
    refine ⟨6, _, _, rfl, rfl, ?_⟩
    exact rb_rev "InsufficientReserves" (by rw [hrun, if_neg k9]) rfl hR
  simp only [cmpCode_ne_zero, k9, ite_true]
  repeat sx_step
  rw [if_pos k9] at hrun
  have hRUlt : RU < 2 ^ 256 := v64 ▸ W_lt _ _
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m123, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  g0_norm_goal
  rw [hw] at hW hF
  try rw [hw]
  rw [v64, v160] at hW
  rw [v64, v160]
  simp only [Nat.not_lt.mpr k9, decide_false]
  rw [sub_mod_of_le hRUlt k9] at hW
  generalize hUD : RU - AU = UD at hW hrun
  replace hUD : rb_Opaque (RU - AU = UD) := hUD
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v32 : W m123 (M.wb + 32) = BAL := (rb_Wf hF (by decide)).trans v32
  replace v64 : W m123 (M.wb + 64) = RU := (rb_Wf hF (by decide)).trans v64
  replace v96 : W m123 (M.wb + 96) = RV := (rb_Wf hF (by decide)).trans v96
  replace v128 : W m123 (M.wb + 128) = TS := (rb_Wf hF (by decide)).trans v128
  replace v160 : W m123 (M.wb + 160) = AU := (rb_Wf hF (by decide)).trans v160
  replace v192 : W m123 (M.wb + 192) = AV := (rb_Wf hF (by decide)).trans v192
  replace v224 : W m123 (M.wb + 224) = TS2 := (rb_Wf hF (by decide)).trans v224
  replace v1056 : W m123 (M.wb + 1056) = UD := hW
  clear hF hW
  repeat sx_step
  -- put(3, a + 160, w, w + 1056)
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m124, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, rb_arg hG hj1 160 (by decide), a51, rb_z hG, z1, v1056] at hR
  replace hG := Ag.keep hG hF
  replace v32 : W m124 (M.wb + 32) = BAL := (rb_Wk hF (by decide)).trans v32
  replace v64 : W m124 (M.wb + 64) = RU := (rb_Wk hF (by decide)).trans v64
  replace v96 : W m124 (M.wb + 96) = RV := (rb_Wk hF (by decide)).trans v96
  replace v128 : W m124 (M.wb + 128) = TS := (rb_Wk hF (by decide)).trans v128
  replace v160 : W m124 (M.wb + 160) = AU := (rb_Wk hF (by decide)).trans v160
  replace v192 : W m124 (M.wb + 192) = AV := (rb_Wk hF (by decide)).trans v192
  replace v224 : W m124 (M.wb + 224) = TS2 := (rb_Wk hF (by decide)).trans v224
  replace v1056 : W m124 (M.wb + 1056) = UD := (rb_Wk hF (by decide)).trans v1056
  clear hF
  repeat sx_step
  clear v1056
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m125, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  g0_norm_goal
  rw [hw] at hW hF
  try rw [hw]
  rw [v96, v192] at hW
  rw [v96, v192]
  simp only [Nat.not_lt.mpr k5, decide_false]
  rw [sub_mod_of_le hRVlt k5] at hW
  rw [(hVD : RV - AV = VD)] at hW
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v32 : W m125 (M.wb + 32) = BAL := (rb_Wf hF (by decide)).trans v32
  replace v64 : W m125 (M.wb + 64) = RU := (rb_Wf hF (by decide)).trans v64
  replace v96 : W m125 (M.wb + 96) = RV := (rb_Wf hF (by decide)).trans v96
  replace v128 : W m125 (M.wb + 128) = TS := (rb_Wf hF (by decide)).trans v128
  replace v160 : W m125 (M.wb + 160) = AU := (rb_Wf hF (by decide)).trans v160
  replace v192 : W m125 (M.wb + 192) = AV := (rb_Wf hF (by decide)).trans v192
  replace v224 : W m125 (M.wb + 224) = TS2 := (rb_Wf hF (by decide)).trans v224
  replace v1056 : W m125 (M.wb + 1056) = VD := hW
  clear hF hW
  repeat sx_step
  -- put(4, a + 160, w, w + 1056)
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m126, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, rb_arg hG hj1 160 (by decide), a51, rb_z hG, z1, v1056] at hR
  replace hG := Ag.keep hG hF
  replace v32 : W m126 (M.wb + 32) = BAL := (rb_Wk hF (by decide)).trans v32
  replace v64 : W m126 (M.wb + 64) = RU := (rb_Wk hF (by decide)).trans v64
  replace v96 : W m126 (M.wb + 96) = RV := (rb_Wk hF (by decide)).trans v96
  replace v128 : W m126 (M.wb + 128) = TS := (rb_Wk hF (by decide)).trans v128
  replace v160 : W m126 (M.wb + 160) = AU := (rb_Wk hF (by decide)).trans v160
  replace v192 : W m126 (M.wb + 192) = AV := (rb_Wk hF (by decide)).trans v192
  replace v224 : W m126 (M.wb + 224) = TS2 := (rb_Wk hF (by decide)).trans v224
  replace v1056 : W m126 (M.wb + 1056) = VD := (rb_Wk hF (by decide)).trans v1056
  clear hF
  repeat sx_step
  -- put(8, w, w, w + 160)
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m127, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, rb_z hG, z1, v160] at hR
  replace hG := Ag.keep hG hF
  replace v32 : W m127 (M.wb + 32) = BAL := (rb_Wk hF (by decide)).trans v32
  replace v64 : W m127 (M.wb + 64) = RU := (rb_Wk hF (by decide)).trans v64
  replace v96 : W m127 (M.wb + 96) = RV := (rb_Wk hF (by decide)).trans v96
  replace v128 : W m127 (M.wb + 128) = TS := (rb_Wk hF (by decide)).trans v128
  replace v160 : W m127 (M.wb + 160) = AU := (rb_Wk hF (by decide)).trans v160
  replace v192 : W m127 (M.wb + 192) = AV := (rb_Wk hF (by decide)).trans v192
  replace v224 : W m127 (M.wb + 224) = TS2 := (rb_Wk hF (by decide)).trans v224
  replace v1056 : W m127 (M.wb + 1056) = VD := (rb_Wk hF (by decide)).trans v1056
  clear hF
  repeat sx_step
  -- put(9, w, w, w + 192)
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m128, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, rb_z hG, z1, v192] at hR
  replace hG := Ag.keep hG hF
  replace v32 : W m128 (M.wb + 32) = BAL := (rb_Wk hF (by decide)).trans v32
  replace v64 : W m128 (M.wb + 64) = RU := (rb_Wk hF (by decide)).trans v64
  replace v96 : W m128 (M.wb + 96) = RV := (rb_Wk hF (by decide)).trans v96
  replace v128 : W m128 (M.wb + 128) = TS := (rb_Wk hF (by decide)).trans v128
  replace v160 : W m128 (M.wb + 160) = AU := (rb_Wk hF (by decide)).trans v160
  replace v192 : W m128 (M.wb + 192) = AV := (rb_Wk hF (by decide)).trans v192
  replace v224 : W m128 (M.wb + 224) = TS2 := (rb_Wk hF (by decide)).trans v224
  replace v1056 : W m128 (M.wb + 1056) = VD := (rb_Wk hF (by decide)).trans v1056
  clear hF
  repeat sx_step
  refine ⟨0, _, _, rfl, rfl, ?_⟩
  exact rb_ok hrun hR


set_option maxHeartbeats 4000000 in
theorem mint_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_fee_manager_node_mint" [a]) σ
      (OpPostRB H σ (Ledger.runOp Ledger.Specs.fee_manager_node op_mint (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1184 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1184 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA0 : W σ.mem a.toNat = A0
  generalize hA1 : W σ.mem (a.toNat + 32) = A1
  generalize hA2 : W σ.mem (a.toNat + 64) = A2
  generalize hA3 : W σ.mem (a.toNat + 96) = A3
  generalize hA5 : W σ.mem (a.toNat + 160) = A5
  have hx0 : argv σ.mem a.toNat 0 = A0 := by simp only [argv, Nat.mul_zero, Nat.add_zero]; exact hA0
  have hx1 : argv σ.mem a.toNat 1 = A1 := by simp only [argv]; exact hA1
  have hx2 : argv σ.mem a.toNat 2 = A2 := by simp only [argv]; exact hA2
  have hx3 : argv σ.mem a.toNat 3 = A3 := by simp only [argv]; exact hA3
  have hx5 : argv σ.mem a.toNat 5 = A5 := by simp only [argv]; exact hA5
  apply sx_call F.mint rfl (by omega)
  simp only [g0_tlg_fee_manager_node_mint]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  replace hR : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have a01 : W m1 a.toNat = A0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA0]
  have a11 : W m1 (a.toNat + 32) = A1 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA1]
  have a21 : W m1 (a.toNat + 64) = A2 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA2]
  have a31 : W m1 (a.toNat + 96) = A3 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA3]
  have a51 : W m1 (a.toNat + 160) = A5 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA5]
  clear hX1 hC1 hF1 hA0 hA1 hA2 hA3 hA5 hz hI
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- lr_cmp(a, a + 32) != 1
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [rb_arg0 hG hj1, a01, rb_arg hG hj1 32 (by decide), a11]
  by_cases h1 : A0 = A1
  case pos =>
    simp only [cmpCode_ne_one, h1, ne_eq, not_true_eq_false, ite_false]
    repeat sx_step
    refine ⟨8, _, _, rfl, rfl, ?_⟩
    exact rb_rev "IdenticalAddresses" (by rb_run) rfl hR
  simp only [cmpCode_ne_one, h1, ne_eq, not_false_eq_true, ite_true]
  repeat sx_step
  -- lr_cmp(a + 64, w) != 1
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [rb_arg hG hj1 64 (by decide), a21, rb_z hG, z1, cmpCode_zero]
  by_cases h2 : A2 = 0
  case pos =>
    simp only [h2, ite_true, not_true_eq_false, ite_false]
    repeat sx_step
    refine ⟨4, _, _, rfl, rfl, ?_⟩
    exact rb_rev "InvalidAmount" (by rb_run) rfl hR
  simp only [h2, ite_false, reduceCtorEq, not_false_eq_true, ite_true]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [rb_arg0 hG hj1, a01, rb_z hG, z1] at hW
  replace hG := rb_ag hG hF (by decide)
  replace v1056 : W m2 (M.wb + 1056) = S.get (18, A0, 0) := hW
  clear hF hW
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m3, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v1056 : W m3 (M.wb + 1056) = S.get (18, A0, 0) := (rb_Wf hF (by decide)).trans v1056
  replace v1088 : W m3 (M.wb + 1088) = 1 := by simpa using hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1056, v1088]
  by_cases h3 : S.get (18, A0, 0) = 1
  case neg =>
    simp only [rb_cmpCode_eq_one, h3, ite_false]
    repeat sx_step
    refine ⟨2, _, _, rfl, rfl, ?_⟩
    exact rb_rev "InvalidCurrency" (by rb_run) rfl hR
  simp only [rb_cmpCode_eq_one, h3, ite_true]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [rb_arg hG hj1 32 (by decide), a11, rb_z hG, z1] at hW
  replace hG := rb_ag hG hF (by decide)
  replace v1088 : W m4 (M.wb + 1088) = 1 := (rb_Wo hF (by decide) (by decide)).trans v1088
  replace v1056 : W m4 (M.wb + 1056) = S.get (18, A1, 0) := hW
  clear hF hW
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m5, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v1056 : W m5 (M.wb + 1056) = S.get (18, A1, 0) := (rb_Wf hF (by decide)).trans v1056
  replace v1088 : W m5 (M.wb + 1088) = 1 := by simpa using hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1056, v1088]
  by_cases h4 : S.get (18, A1, 0) = 1
  case neg =>
    simp only [rb_cmpCode_eq_one, h4, ite_false]
    repeat sx_step
    refine ⟨2, _, _, rfl, rfl, ?_⟩
    exact rb_rev "InvalidCurrency" (by rb_run) rfl hR
  simp only [rb_cmpCode_eq_one, h4, ite_true]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m6, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [rb_arg0 hG hj1, a01, rb_z hG, z1] at hW
  replace hG := rb_ag hG hF (by decide)
  replace v1088 : W m6 (M.wb + 1088) = 1 := (rb_Wo hF (by decide) (by decide)).trans v1088
  replace v1056 : W m6 (M.wb + 1056) = S.get (20, A0, 0) := hW
  clear hF hW
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m7, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v1056 : W m7 (M.wb + 1056) = S.get (20, A0, 0) := (rb_Wf hF (by decide)).trans v1056
  replace v1088 : W m7 (M.wb + 1088) = 1 := by simpa using hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1056, v1088]
  by_cases h5 : S.get (20, A0, 0) = 1
  case neg =>
    simp only [rb_cmpCode_eq_one, h5, ite_false]
    repeat sx_step
    refine ⟨9, _, _, rfl, rfl, ?_⟩
    exact rb_rev "Unreachable" (by rb_run) rfl hR
  simp only [rb_cmpCode_eq_one, h5, ite_true]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m8, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [rb_arg hG hj1 32 (by decide), a11, rb_z hG, z1] at hW
  replace hG := rb_ag hG hF (by decide)
  replace v1088 : W m8 (M.wb + 1088) = 1 := (rb_Wo hF (by decide) (by decide)).trans v1088
  replace v1056 : W m8 (M.wb + 1056) = S.get (21, A1, 0) := hW
  clear hF hW
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m9, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v1056 : W m9 (M.wb + 1056) = S.get (21, A1, 0) := (rb_Wf hF (by decide)).trans v1056
  replace v1088 : W m9 (M.wb + 1088) = 1 := by simpa using hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1056, v1088]
  by_cases h6 : S.get (21, A1, 0) = 1
  case neg =>
    simp only [rb_cmpCode_eq_one, h6, ite_false]
    repeat sx_step
    refine ⟨9, _, _, rfl, rfl, ?_⟩
    exact rb_rev "Unreachable" (by rb_run) rfl hR
  simp only [rb_cmpCode_eq_one, h6, ite_true]
  repeat sx_step
  clear v1056 v1088
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m10, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [rb_arg hG hj1 160 (by decide), a51, rb_z hG, z1] at hW
  replace hG := rb_ag hG hF (by decide)
  replace v1056 : W m10 (M.wb + 1056) = S.get (3, A5, 0) := hW
  clear hF hW
  repeat sx_step
  generalize hRU : S.get (3, A5, 0) = RU at v1056
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m11, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  have nv : W m11 (M.wb + 32) = RU := hW.trans v1056
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v1056 : W m11 (M.wb + 1056) = RU := (rb_Wf hF (by decide)).trans v1056
  replace v32 := nv
  clear hF hW nv
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m12, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [rb_arg hG hj1 160 (by decide), a51, rb_z hG, z1] at hW
  replace hG := rb_ag hG hF (by decide)
  replace v32 : W m12 (M.wb + 32) = RU := (rb_Wo hF (by decide) (by decide)).trans v32
  replace v1056 : W m12 (M.wb + 1056) = S.get (4, A5, 0) := hW
  clear hF hW
  repeat sx_step
  generalize hRV : S.get (4, A5, 0) = RV at v1056
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m13, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  have nv : W m13 (M.wb + 64) = RV := hW.trans v1056
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v32 : W m13 (M.wb + 32) = RU := (rb_Wf hF (by decide)).trans v32
  replace v1056 : W m13 (M.wb + 1056) = RV := (rb_Wf hF (by decide)).trans v1056
  replace v64 := nv
  clear hF hW nv
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m14, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [rb_arg hG hj1 160 (by decide), a51, rb_z hG, z1] at hW
  replace hG := rb_ag hG hF (by decide)
  replace v32 : W m14 (M.wb + 32) = RU := (rb_Wo hF (by decide) (by decide)).trans v32
  replace v64 : W m14 (M.wb + 64) = RV := (rb_Wo hF (by decide) (by decide)).trans v64
  replace v1056 : W m14 (M.wb + 1056) = S.get (5, A5, 0) := hW
  clear hF hW
  repeat sx_step
  generalize hTS : S.get (5, A5, 0) = TS at v1056
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m15, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  have nv : W m15 (M.wb + 96) = TS := hW.trans v1056
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v32 : W m15 (M.wb + 32) = RU := (rb_Wf hF (by decide)).trans v32
  replace v64 : W m15 (M.wb + 64) = RV := (rb_Wf hF (by decide)).trans v64
  replace v1056 : W m15 (M.wb + 1056) = TS := (rb_Wf hF (by decide)).trans v1056
  replace v96 := nv
  clear hF hW nv
  clear v1056
  sx_step
  have hrun := rb_mint_run (argv σ.mem a.toNat) arrs S A0 A1 A2 A3 A5 RU RV TS (A2 / 2) (A2 / 2 - 1000)
    (9985 * RU / 10000) (RV + 9985 * RU / 10000) (A2 * TS / (RV + 9985 * RU / 10000))
    hx0 hx1 hx2 hx3 hx5 h1 h2 h3 h4 h5 h6 hRU hRV hTS rfl rfl rfl rfl rfl
  -- c = 1 iff both reserves are 0
  refine rb_join (pre := [_]) (fun s => ∃ cr, s = rb_st σ M.w a (rb_cv RU RV) m15 cr) ?_ ?_
  · repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · fm_side
    · fm_side
    · fm_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [v32, rb_z hG, z1]
    by_cases hu : RU = 0
    case neg =>
      rw [if_neg (fun h => hu ((rb_cmpCode_eq_one _ _).mp h))]
      repeat sx_step
      exact Or.inl ⟨_, by rw [rb_cv_zero (fun h => hu h.1)]; rfl⟩
    rw [if_pos ((rb_cmpCode_eq_one _ _).mpr hu)]
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · fm_side
    · fm_side
    · fm_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [v64, rb_z hG, z1]
    by_cases hv : RV = 0
    case neg =>
      rw [if_neg (fun h => hv ((rb_cmpCode_eq_one _ _).mp h))]
      repeat sx_step
      exact Or.inl ⟨_, by rw [rb_cv_zero (fun h => hv h.2)]; rfl⟩
    rw [if_pos ((rb_cmpCode_eq_one _ _).mpr hv)]
    repeat sx_step
    exact Or.inl ⟨_, by rw [rb_cv_one hu hv]; rfl⟩
  rintro s ⟨_, rfl⟩
  -- the two ways of computing out, joined
  refine rb_join (pre := [_, _]) (rb_Ibig H σ M.w a M.wb m1
      (Ledger.runOp Ledger.Specs.fee_manager_node op_mint (argv σ.mem a.toNat) arrs S) S A2 A3 A5 RV) ?_ ?_
  · by_cases hab : RU = 0 ∧ RV = 0
    · rw [rb_cv_one hab.1 hab.2]
      rw [if_pos hab] at hrun
      simp only [rb_st]
      repeat sx_step
      -- lr_divc(w + 1056, a + 64, 2)
      refine (H.divc _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_).mono ?_
      · fm_side
      · fm_side
      · fm_side
      · decide
      · fm_side
      rintro o τ ⟨rfl, m16, _, rfl, hR, hF, hW⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      rw [hw] at hW hF
      rw [rb_arg hG hj1 64 (by decide), a21] at hW
      replace hG := rb_ag hG hF (by decide)
      replace v32 : W m16 (M.wb + 32) = RU := (rb_Wo hF (by decide) (by decide)).trans v32
      replace v64 : W m16 (M.wb + 64) = RV := (rb_Wo hF (by decide) (by decide)).trans v64
      replace v96 : W m16 (M.wb + 96) = TS := (rb_Wo hF (by decide) (by decide)).trans v96
      generalize hD : A2 / 2 = D at hW hrun
      replace hD : rb_Opaque (A2 / 2 = D) := hD
      replace v1056 : W m16 (M.wb + 1056) = D := hW
      clear hF hW
      repeat sx_step
      refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
      · fm_side
      · fm_side
      rintro o τ ⟨rfl, m17, _, rfl, hW, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      rw [hw] at hW hF
      replace hR := rb_rel H hR hF (by decide)
      replace hG := rb_agf hG hF (by decide)
      replace v32 : W m17 (M.wb + 32) = RU := (rb_Wf hF (by decide)).trans v32
      replace v64 : W m17 (M.wb + 64) = RV := (rb_Wf hF (by decide)).trans v64
      replace v96 : W m17 (M.wb + 96) = TS := (rb_Wf hF (by decide)).trans v96
      replace v1056 : W m17 (M.wb + 1056) = D := (rb_Wf hF (by decide)).trans v1056
      replace v1088 : W m17 (M.wb + 1088) = 1000 := by simpa using hW
      clear hF hW
      repeat sx_step
      refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
      · fm_side
      · fm_side
      · fm_side
      rintro o τ ⟨rfl, rfl⟩
      simp only [Post.bind_ok']
      g0_norm_goal
      try rw [hw]
      rw [v1056, v1088]
      by_cases k1 : 1000 < D
      case neg =>
        simp only [rb_cmpCode_eq_two, k1, ite_false]
        repeat sx_step
        rb_ret ⟨7, _, _, rfl, rfl, rb_rev "InsufficientLiquidity" (by rw [hrun, if_neg k1]) rfl hR⟩
      simp only [rb_cmpCode_eq_two, k1, ite_true]
      repeat sx_step
      rw [if_pos k1] at hrun
      have k1' : 1000 ≤ D := by omega
      refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
      · fm_side
      · fm_side
      rintro o τ ⟨rfl, m18, _, rfl, hW, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      rw [hw] at hW hF
      replace hR := rb_rel H hR hF (by decide)
      replace hG := rb_agf hG hF (by decide)
      replace v32 : W m18 (M.wb + 32) = RU := (rb_Wf hF (by decide)).trans v32
      replace v64 : W m18 (M.wb + 64) = RV := (rb_Wf hF (by decide)).trans v64
      replace v96 : W m18 (M.wb + 96) = TS := (rb_Wf hF (by decide)).trans v96
      replace v1088 : W m18 (M.wb + 1088) = 1000 := (rb_Wf hF (by decide)).trans v1088
      replace v1056 : W m18 (M.wb + 1056) = rbM := by simpa using hW
      clear hF hW
      repeat sx_step
      refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
      · fm_side
      · fm_side
      rintro o τ ⟨rfl, m19, _, rfl, hW, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      rw [hw] at hW hF
      replace hR := rb_rel H hR hF (by decide)
      replace hG := rb_agf hG hF (by decide)
      replace v32 : W m19 (M.wb + 32) = RU := (rb_Wf hF (by decide)).trans v32
      replace v64 : W m19 (M.wb + 64) = RV := (rb_Wf hF (by decide)).trans v64
      replace v96 : W m19 (M.wb + 96) = TS := (rb_Wf hF (by decide)).trans v96
      replace v1056 : W m19 (M.wb + 1056) = rbM := (rb_Wf hF (by decide)).trans v1056
      replace v1088 : W m19 (M.wb + 1088) = 1000 := by simpa using hW
      clear hF hW
      repeat sx_step
      refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
      · fm_side
      · fm_side
      · fm_side
      · fm_side
      rintro o τ ⟨rfl, m20, _, rfl, hW, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      g0_norm_goal
      rw [hw] at hW hF
      rw [hw, v1056, v1088]
      rw [v1056, v1088] at hW
      simp only [Nat.not_lt.mpr (by decide : 1000 ≤ rbM), decide_false]
      replace hW : W m20 (M.wb + 1120) = rbM1 := hW.trans (by decide)
      replace hR := rb_rel H hR hF (by decide)
      replace hG := rb_agf hG hF (by decide)
      replace v32 : W m20 (M.wb + 32) = RU := (rb_Wf hF (by decide)).trans v32
      replace v64 : W m20 (M.wb + 64) = RV := (rb_Wf hF (by decide)).trans v64
      replace v96 : W m20 (M.wb + 96) = TS := (rb_Wf hF (by decide)).trans v96
      replace v1056 : W m20 (M.wb + 1056) = rbM := (rb_Wf hF (by decide)).trans v1056
      replace v1088 : W m20 (M.wb + 1088) = 1000 := (rb_Wf hF (by decide)).trans v1088
      replace v1120 : W m20 (M.wb + 1120) = rbM1 := hW
      clear hF hW
      repeat sx_step
      refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
      · fm_side
      · fm_side
      · fm_side
      rintro o τ ⟨rfl, rfl⟩
      simp only [Post.bind_ok']
      g0_norm_goal
      try rw [hw]
      rw [v96, v1120]
      by_cases k2 : TS ≤ rbM1
      case neg =>
        simp only [cmpCode_ne_two, k2, ite_false]
        repeat sx_step
        rb_ret ⟨5, _, _, rfl, rfl, rb_rev "UnderOverflow" (by rw [hrun, if_neg k2]) rfl hR⟩
      simp only [cmpCode_ne_two, k2, ite_true]
      repeat sx_step
      rw [if_pos k2] at hrun
      have k3 : TS + 1000 < rbP := by omega
      rw [if_pos k3] at hrun
      have k3' : TS + 1000 < 2 ^ 256 := k3
      clear v1056 v1088 v1120
      refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
      · fm_side
      · fm_side
      rintro o τ ⟨rfl, m21, _, rfl, hW, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      rw [hw] at hW hF
      replace hR := rb_rel H hR hF (by decide)
      replace hG := rb_agf hG hF (by decide)
      replace v32 : W m21 (M.wb + 32) = RU := (rb_Wf hF (by decide)).trans v32
      replace v64 : W m21 (M.wb + 64) = RV := (rb_Wf hF (by decide)).trans v64
      replace v96 : W m21 (M.wb + 96) = TS := (rb_Wf hF (by decide)).trans v96
      replace v1056 : W m21 (M.wb + 1056) = 1000 := by simpa using hW
      clear hF hW
      repeat sx_step
      refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
      · fm_side
      · fm_side
      · fm_side
      · fm_side
      rintro o τ ⟨rfl, m22, _, rfl, hW, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      g0_norm_goal
      rw [hw] at hW hF
      try rw [hw]
      rw [v96, v1056] at hW
      rw [v96, v1056]
      simp only [Nat.not_le.mpr k3', decide_false]
      rw [Nat.mod_eq_of_lt k3'] at hW
      replace hR := rb_rel H hR hF (by decide)
      replace hG := rb_agf hG hF (by decide)
      replace v32 : W m22 (M.wb + 32) = RU := (rb_Wf hF (by decide)).trans v32
      replace v64 : W m22 (M.wb + 64) = RV := (rb_Wf hF (by decide)).trans v64
      replace v96 : W m22 (M.wb + 96) = TS := (rb_Wf hF (by decide)).trans v96
      replace v1056 : W m22 (M.wb + 1056) = 1000 := (rb_Wf hF (by decide)).trans v1056
      replace v1088 : W m22 (M.wb + 1088) = TS + 1000 := hW
      clear hF hW
      repeat sx_step
      -- put(5)
      refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
      · fm_side
      rintro o τ ⟨⟨r, rfl⟩, m23, _, rfl, hR, hF⟩
      simp only [Post.bind_ok']
      g0_norm hR
      rw [hw, rb_arg hG hj1 160 (by decide), a51, rb_z hG, z1, v1088] at hR
      replace hG := Ag.keep hG hF
      replace v32 : W m23 (M.wb + 32) = RU := (rb_Wk hF (by decide)).trans v32
      replace v64 : W m23 (M.wb + 64) = RV := (rb_Wk hF (by decide)).trans v64
      replace v96 : W m23 (M.wb + 96) = TS := (rb_Wk hF (by decide)).trans v96
      replace v1056 : W m23 (M.wb + 1056) = 1000 := (rb_Wk hF (by decide)).trans v1056
      replace v1088 : W m23 (M.wb + 1088) = TS + 1000 := (rb_Wk hF (by decide)).trans v1088
      clear hF
      repeat sx_step
      refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
      · fm_side
      · fm_side
      rintro o τ ⟨rfl, m24, _, rfl, hW, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      rw [hw] at hW hF
      replace hR := rb_rel H hR hF (by decide)
      replace hG := rb_agf hG hF (by decide)
      replace v32 : W m24 (M.wb + 32) = RU := (rb_Wf hF (by decide)).trans v32
      replace v64 : W m24 (M.wb + 64) = RV := (rb_Wf hF (by decide)).trans v64
      replace v96 : W m24 (M.wb + 96) = TS := (rb_Wf hF (by decide)).trans v96
      replace v1088 : W m24 (M.wb + 1088) = TS + 1000 := (rb_Wf hF (by decide)).trans v1088
      replace v1056 : W m24 (M.wb + 1056) = 1000 := by simpa using hW
      clear hF hW
      repeat sx_step
      refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
      · fm_side
      · fm_side
      · fm_side
      · fm_side
      rintro o τ ⟨rfl, m25, _, rfl, hW, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      g0_norm_goal
      rw [hw] at hW hF
      try rw [hw]
      rw [v96, v1056] at hW
      rw [v96, v1056]
      simp only [Nat.not_le.mpr k3', decide_false]
      rw [Nat.mod_eq_of_lt k3'] at hW
      replace hR := rb_rel H hR hF (by decide)
      replace hG := rb_agf hG hF (by decide)
      replace v32 : W m25 (M.wb + 32) = RU := (rb_Wf hF (by decide)).trans v32
      replace v64 : W m25 (M.wb + 64) = RV := (rb_Wf hF (by decide)).trans v64
      replace v96 : W m25 (M.wb + 96) = TS := (rb_Wf hF (by decide)).trans v96
      replace v1056 : W m25 (M.wb + 1056) = 1000 := (rb_Wf hF (by decide)).trans v1056
      replace v1088 : W m25 (M.wb + 1088) = TS + 1000 := hW
      clear hF hW
      repeat sx_step
      -- put(9)
      refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
      · fm_side
      rintro o τ ⟨⟨r, rfl⟩, m26, _, rfl, hR, hF⟩
      simp only [Post.bind_ok']
      g0_norm hR
      rw [hw, rb_z hG, z1, v1088] at hR
      replace hG := Ag.keep hG hF
      replace v32 : W m26 (M.wb + 32) = RU := (rb_Wk hF (by decide)).trans v32
      replace v64 : W m26 (M.wb + 64) = RV := (rb_Wk hF (by decide)).trans v64
      replace v96 : W m26 (M.wb + 96) = TS := (rb_Wk hF (by decide)).trans v96
      replace v1056 : W m26 (M.wb + 1056) = 1000 := (rb_Wk hF (by decide)).trans v1056
      replace v1088 : W m26 (M.wb + 1088) = TS + 1000 := (rb_Wk hF (by decide)).trans v1088
      clear hF
      repeat sx_step
      clear v1056 v1088
      refine (H.divc _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_).mono ?_
      · fm_side
      · fm_side
      · fm_side
      · decide
      · fm_side
      rintro o τ ⟨rfl, m27, _, rfl, hR, hF, hW⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      rw [hw] at hW hF
      rw [rb_arg hG hj1 64 (by decide), a21] at hW
      replace hG := rb_ag hG hF (by decide)
      replace v32 : W m27 (M.wb + 32) = RU := (rb_Wo hF (by decide) (by decide)).trans v32
      replace v64 : W m27 (M.wb + 64) = RV := (rb_Wo hF (by decide) (by decide)).trans v64
      replace v96 : W m27 (M.wb + 96) = TS := (rb_Wo hF (by decide) (by decide)).trans v96
      rw [(hD : A2 / 2 = D)] at hW
      replace v1056 : W m27 (M.wb + 1056) = D := hW
      clear hF hW
      repeat sx_step
      refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
      · fm_side
      · fm_side
      rintro o τ ⟨rfl, m28, _, rfl, hW, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      rw [hw] at hW hF
      replace hR := rb_rel H hR hF (by decide)
      replace hG := rb_agf hG hF (by decide)
      replace v32 : W m28 (M.wb + 32) = RU := (rb_Wf hF (by decide)).trans v32
      replace v64 : W m28 (M.wb + 64) = RV := (rb_Wf hF (by decide)).trans v64
      replace v96 : W m28 (M.wb + 96) = TS := (rb_Wf hF (by decide)).trans v96
      replace v1056 : W m28 (M.wb + 1056) = D := (rb_Wf hF (by decide)).trans v1056
      replace v1088 : W m28 (M.wb + 1088) = 1000 := by simpa using hW
      clear hF hW
      repeat sx_step
      have hDlt : D < 2 ^ 256 := v1056 ▸ W_lt _ _
      refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
      · fm_side
      · fm_side
      · fm_side
      · fm_side
      rintro o τ ⟨rfl, m29, _, rfl, hW, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      g0_norm_goal
      rw [hw] at hW hF
      try rw [hw]
      rw [v1056, v1088] at hW
      rw [v1056, v1088]
      simp only [Nat.not_lt.mpr k1', decide_false]
      rw [sub_mod_of_le hDlt k1'] at hW
      generalize hDM : D - 1000 = DM at hW hrun
      replace hDM : rb_Opaque (D - 1000 = DM) := hDM
      replace hR := rb_rel H hR hF (by decide)
      replace hG := rb_agf hG hF (by decide)
      replace v32 : W m29 (M.wb + 32) = RU := (rb_Wf hF (by decide)).trans v32
      replace v64 : W m29 (M.wb + 64) = RV := (rb_Wf hF (by decide)).trans v64
      replace v96 : W m29 (M.wb + 96) = TS := (rb_Wf hF (by decide)).trans v96
      replace v1056 : W m29 (M.wb + 1056) = D := (rb_Wf hF (by decide)).trans v1056
      replace v1088 : W m29 (M.wb + 1088) = 1000 := (rb_Wf hF (by decide)).trans v1088
      replace v1120 : W m29 (M.wb + 1120) = DM := hW
      clear hF hW
      repeat sx_step
      -- put(8)
      refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
      · fm_side
      rintro o τ ⟨⟨r, rfl⟩, m30, _, rfl, hR, hF⟩
      simp only [Post.bind_ok']
      g0_norm hR
      rw [hw, rb_z hG, z1, v1120] at hR
      replace hG := Ag.keep hG hF
      replace v32 : W m30 (M.wb + 32) = RU := (rb_Wk hF (by decide)).trans v32
      replace v64 : W m30 (M.wb + 64) = RV := (rb_Wk hF (by decide)).trans v64
      replace v96 : W m30 (M.wb + 96) = TS := (rb_Wk hF (by decide)).trans v96
      replace v1056 : W m30 (M.wb + 1056) = D := (rb_Wk hF (by decide)).trans v1056
      replace v1088 : W m30 (M.wb + 1088) = 1000 := (rb_Wk hF (by decide)).trans v1088
      replace v1120 : W m30 (M.wb + 1120) = DM := (rb_Wk hF (by decide)).trans v1120
      clear hF
      repeat sx_step
      rb_inv (by unfold rb_Ibig; exact ⟨_, _, _, rfl, hR, hG, v64, hrun⟩)
    · rw [rb_cv_zero hab]
      rw [if_neg hab] at hrun
      simp only [rb_st]
      repeat sx_step
      refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
      · fm_side
      · fm_side
      rintro o τ ⟨rfl, m301, _, rfl, hW, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      rw [hw] at hW hF
      replace hR := rb_rel H hR hF (by decide)
      replace hG := rb_agf hG hF (by decide)
      replace v32 : W m301 (M.wb + 32) = RU := (rb_Wf hF (by decide)).trans v32
      replace v64 : W m301 (M.wb + 64) = RV := (rb_Wf hF (by decide)).trans v64
      replace v96 : W m301 (M.wb + 96) = TS := (rb_Wf hF (by decide)).trans v96
      replace v1056 : W m301 (M.wb + 1056) = 9985 := by simpa using hW
      clear hF hW
      repeat sx_step
      refine (H.mul _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_).mono ?_
      · fm_side
      · fm_side
      · fm_side
      · fm_side
      · fm_side
      rintro o τ ⟨m302, _, rfl, hR, hF, hM⟩
      g0_norm hM
      g0_norm hF
      rw [hw] at hF hM
      rw [v1056, v32] at hM
      simp only [Nat.reducePow] at hM
      rcases hM with ⟨b1, rfl, hW⟩ | ⟨b1, rfl⟩
      case inr =>
        simp only [Post.bind_ok']
        rw [if_pos (by decide)]
        repeat sx_step
        rb_ret ⟨LR_FAULT, _, _, rfl, rfl, rb_fault (by rw [hrun, if_neg (Nat.not_lt.mpr b1)])⟩
      simp only [Post.bind_ok']
      rw [if_neg (by decide)]
      rw [if_pos b1] at hrun
      replace hG := rb_ag hG hF (by decide)
      replace v32 : W m302 (M.wb + 32) = RU := (rb_Wo hF (by decide) (by decide)).trans v32
      replace v64 : W m302 (M.wb + 64) = RV := (rb_Wo hF (by decide) (by decide)).trans v64
      replace v96 : W m302 (M.wb + 96) = TS := (rb_Wo hF (by decide) (by decide)).trans v96
      replace v1056 : W m302 (M.wb + 1056) = 9985 := (rb_Wo hF (by decide) (by decide)).trans v1056
      replace v1088 : W m302 (M.wb + 1088) = 9985 * RU := hW
      clear hF hW
      repeat sx_step
      refine (H.divc _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_).mono ?_
      · fm_side
      · fm_side
      · fm_side
      · decide
      · fm_side
      rintro o τ ⟨rfl, m303, _, rfl, hR, hF, hW⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      rw [hw] at hW hF
      rw [v1088] at hW
      replace hG := rb_ag hG hF (by decide)
      replace v32 : W m303 (M.wb + 32) = RU := (rb_Wo hF (by decide) (by decide)).trans v32
      replace v64 : W m303 (M.wb + 64) = RV := (rb_Wo hF (by decide) (by decide)).trans v64
      replace v96 : W m303 (M.wb + 96) = TS := (rb_Wo hF (by decide) (by decide)).trans v96
      replace v1056 : W m303 (M.wb + 1056) = 9985 := (rb_Wo hF (by decide) (by decide)).trans v1056
      replace v1088 : W m303 (M.wb + 1088) = 9985 * RU := (rb_Wo hF (by decide) (by decide)).trans v1088
      generalize hQ : 9985 * RU / 10000 = Q at hW hrun
      clear hQ
      replace v1120 : W m303 (M.wb + 1120) = Q := hW
      clear hF hW
      repeat sx_step
      clear v1056 v1088
      refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
      · fm_side
      · fm_side
      · fm_side
      · fm_side
      rintro o τ ⟨rfl, m304, _, rfl, hW, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      g0_norm_goal
      rw [hw] at hW hF
      try rw [hw]
      rw [v64, v1120] at hW
      rw [v64, v1120]
      by_cases b2 : RV + Q < 2 ^ 256
      case neg =>
        simp only [Nat.not_lt.mp b2, decide_true, bool_ne_zero, ite_true]
        repeat sx_step
        simp only [Nat.reducePow] at b2
        rb_ret ⟨LR_FAULT, _, _, rfl, rfl, rb_fault (by rw [hrun, if_neg b2])⟩
      simp only [Nat.not_le.mpr b2, decide_false]
      rw [Nat.mod_eq_of_lt b2] at hW
      rw [if_pos (show RV + Q < rbP from b2)] at hrun
      generalize hDEN : RV + Q = DEN at hW hrun
      clear hDEN
      replace hR := rb_rel H hR hF (by decide)
      replace hG := rb_agf hG hF (by decide)
      replace v32 : W m304 (M.wb + 32) = RU := (rb_Wf hF (by decide)).trans v32
      replace v64 : W m304 (M.wb + 64) = RV := (rb_Wf hF (by decide)).trans v64
      replace v96 : W m304 (M.wb + 96) = TS := (rb_Wf hF (by decide)).trans v96
      replace v1120 : W m304 (M.wb + 1120) = Q := (rb_Wf hF (by decide)).trans v1120
      replace v1152 : W m304 (M.wb + 1152) = DEN := hW
      clear hF hW
      repeat sx_step
      clear v1120
      refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
      · fm_side
      · fm_side
      · fm_side
      rintro o τ ⟨rfl, m305, _, rfl, hW, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      rw [hw] at hW hF
      have nv : W m305 (M.wb + 128) = DEN := hW.trans v1152
      replace hR := rb_rel H hR hF (by decide)
      replace hG := rb_agf hG hF (by decide)
      replace v32 : W m305 (M.wb + 32) = RU := (rb_Wf hF (by decide)).trans v32
      replace v64 : W m305 (M.wb + 64) = RV := (rb_Wf hF (by decide)).trans v64
      replace v96 : W m305 (M.wb + 96) = TS := (rb_Wf hF (by decide)).trans v96
      replace v1152 : W m305 (M.wb + 1152) = DEN := (rb_Wf hF (by decide)).trans v1152
      replace v128 := nv
      clear hF hW nv
      clear v1152
      sx_step
      refine rb_join (pre := [_, _, _, _, _]) (rb_Its H σ M.w a M.wb m1 S A2 RV TS DEN) ?_ ?_
      · repeat sx_step
        refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
        · fm_side
        · fm_side
        · fm_side
        rintro o τ ⟨rfl, rfl⟩
        simp only [Post.bind_ok']
        g0_norm_goal
        try rw [hw]
        rw [v128, rb_z hG, z1]
        by_cases b3 : 0 < DEN
        case neg =>
          simp only [rb_cmpCode_eq_two, b3, ite_false]
          repeat sx_step
          rb_ret ⟨10, _, _, rfl, rfl, rb_rev "DivisionByZero" (by rw [hrun, if_neg b3]) rfl hR⟩
        simp only [rb_cmpCode_eq_two, b3, ite_true]
        repeat sx_step
        refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
        · fm_side
        · fm_side
        · fm_side
        rintro o τ ⟨rfl, rfl⟩
        simp only [Post.bind_ok']
        g0_norm_goal
        try rw [hw]
        rw [v96, rb_z hG, z1]
        by_cases hts : 0 < TS
        case neg =>
          simp only [rb_cmpCode_eq_two, hts, ite_false]
          repeat sx_step
          rb_inv (by unfold rb_Its; exact ⟨_, _, _, rfl, hR, hG, v64, v96, v128, b3, fun h => absurd h hts⟩)
        have hts' : TS ≠ 0 := by omega
        simp only [rb_cmpCode_eq_two, hts, ite_true]
        repeat sx_step
        refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
        · fm_side
        · fm_side
        rintro o τ ⟨rfl, m306, _, rfl, hW, hF⟩
        simp only [Post.bind_ok']
        g0_norm hW
        g0_norm hF
        rw [hw] at hW hF
        replace hR := rb_rel H hR hF (by decide)
        replace hG := rb_agf hG hF (by decide)
        replace v32 : W m306 (M.wb + 32) = RU := (rb_Wf hF (by decide)).trans v32
        replace v64 : W m306 (M.wb + 64) = RV := (rb_Wf hF (by decide)).trans v64
        replace v96 : W m306 (M.wb + 96) = TS := (rb_Wf hF (by decide)).trans v96
        replace v128 : W m306 (M.wb + 128) = DEN := (rb_Wf hF (by decide)).trans v128
        replace v1056 : W m306 (M.wb + 1056) = rbM := by simpa using hW
        clear hF hW
        repeat sx_step
        refine (lr_iszero_spec M.iszero _ _ ?_ ?_).mono ?_
        · fm_side
        · fm_side
        rintro o τ ⟨rfl, rfl⟩
        simp only [Post.bind_ok']
        g0_norm_goal
        rw [hw, v96]
        simp only [hts', decide_false, bool_eq_zero, not_true_eq_false, ite_false]
        repeat sx_step
        refine (H.div _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_ ?_).mono ?_
        · fm_side
        · fm_side
        · fm_side
        · fm_side
        · g0_norm_goal; rw [hw, v96]; exact hts'
        · fm_side
        rintro o τ ⟨rfl, m307, _, rfl, hR, hF, hW⟩
        simp only [Post.bind_ok']
        g0_norm hW
        g0_norm hF
        rw [hw] at hW hF
        rw [v1056, v96] at hW
        replace hG := rb_ag hG hF (by decide)
        replace v32 : W m307 (M.wb + 32) = RU := (rb_Wo hF (by decide) (by decide)).trans v32
        replace v64 : W m307 (M.wb + 64) = RV := (rb_Wo hF (by decide) (by decide)).trans v64
        replace v96 : W m307 (M.wb + 96) = TS := (rb_Wo hF (by decide) (by decide)).trans v96
        replace v128 : W m307 (M.wb + 128) = DEN := (rb_Wo hF (by decide) (by decide)).trans v128
        replace v1056 : W m307 (M.wb + 1056) = rbM := (rb_Wo hF (by decide) (by decide)).trans v1056
        generalize hQ3 : rbM / TS = Q3 at hW
        replace hQ3 : rb_Opaque (rbM / TS = Q3) := hQ3
        replace v1088 : W m307 (M.wb + 1088) = Q3 := hW
        clear hF hW
        repeat sx_step
        refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
        · fm_side
        · fm_side
        · fm_side
        rintro o τ ⟨rfl, rfl⟩
        simp only [Post.bind_ok']
        g0_norm_goal
        try rw [hw]
        rw [rb_arg hG hj1 64 (by decide), a21, v1088]
        by_cases hq : A2 ≤ Q3
        case neg =>
          simp only [cmpCode_ne_two, hq, ite_false]
          repeat sx_step
          unfold rb_Opaque at hQ3
          rb_ret ⟨11, _, _, rfl, rfl, rb_rev "InvalidSwapCalculation" (by rw [hrun, if_pos b3, if_pos ⟨hts, by rw [hQ3]; exact hq⟩]) rfl hR⟩
        simp only [cmpCode_ne_two, hq, ite_true]
        repeat sx_step
        rb_inv (by unfold rb_Its; exact ⟨_, _, _, rfl, hR, hG, v64, v96, v128, b3, fun _ => by unfold rb_Opaque at hQ3; rw [hQ3]; exact hq⟩)
      rintro s ⟨m308, _, _, rfl, hR, hG, v64, v96, v128, b3, hT⟩
      simp only [rb_st]
      repeat sx_step
      rw [if_pos b3] at hrun
      have b3' : DEN ≠ 0 := by omega
      rw [if_neg (fun ⟨p, q⟩ => q (hT p))] at hrun
      clear hT
      -- put(9, w, w, w + 96)
      refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
      · fm_side
      rintro o τ ⟨⟨r, rfl⟩, m309, _, rfl, hR, hF⟩
      simp only [Post.bind_ok']
      g0_norm hR
      rw [hw, rb_z hG, z1, v96] at hR
      replace hG := Ag.keep hG hF
      replace v64 : W m309 (M.wb + 64) = RV := (rb_Wk hF (by decide)).trans v64
      replace v96 : W m309 (M.wb + 96) = TS := (rb_Wk hF (by decide)).trans v96
      replace v128 : W m309 (M.wb + 128) = DEN := (rb_Wk hF (by decide)).trans v128
      clear hF
      repeat sx_step
      refine (H.mul _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_).mono ?_
      · fm_side
      · fm_side
      · fm_side
      · fm_side
      · fm_side
      rintro o τ ⟨m310, _, rfl, hR, hF, hM⟩
      g0_norm hM
      g0_norm hF
      rw [hw] at hF hM
      rw [rb_arg hG hj1 64 (by decide), a21, v96] at hM
      simp only [Nat.reducePow] at hM
      rcases hM with ⟨b5, rfl, hW⟩ | ⟨b5, rfl⟩
      case inr =>
        simp only [Post.bind_ok']
        rw [if_pos (by decide)]
        repeat sx_step
        rb_ret ⟨LR_FAULT, _, _, rfl, rfl, rb_fault (by rw [hrun, if_neg (Nat.not_lt.mpr b5)])⟩
      simp only [Post.bind_ok']
      rw [if_neg (by decide)]
      rw [if_pos b5] at hrun
      replace hG := rb_ag hG hF (by decide)
      replace v64 : W m310 (M.wb + 64) = RV := (rb_Wo hF (by decide) (by decide)).trans v64
      replace v96 : W m310 (M.wb + 96) = TS := (rb_Wo hF (by decide) (by decide)).trans v96
      replace v128 : W m310 (M.wb + 128) = DEN := (rb_Wo hF (by decide) (by decide)).trans v128
      replace v1056 : W m310 (M.wb + 1056) = A2 * TS := hW
      clear hF hW
      repeat sx_step
      refine (lr_iszero_spec M.iszero _ _ ?_ ?_).mono ?_
      · fm_side
      · fm_side
      rintro o τ ⟨rfl, rfl⟩
      simp only [Post.bind_ok']
      g0_norm_goal
      rw [hw, v128]
      simp only [b3', decide_false, bool_eq_zero, not_true_eq_false, ite_false]
      repeat sx_step
      refine (H.div _ _ _ _ _ hR ?_ ?_ ?_ ?_ ?_ ?_).mono ?_
      · fm_side
      · fm_side
      · fm_side
      · fm_side
      · g0_norm_goal; rw [hw, v128]; exact b3'
      · fm_side
      rintro o τ ⟨rfl, m311, _, rfl, hR, hF, hW⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      rw [hw] at hW hF
      rw [v1056, v128] at hW
      replace hG := rb_ag hG hF (by decide)
      replace v64 : W m311 (M.wb + 64) = RV := (rb_Wo hF (by decide) (by decide)).trans v64
      replace v96 : W m311 (M.wb + 96) = TS := (rb_Wo hF (by decide) (by decide)).trans v96
      replace v128 : W m311 (M.wb + 128) = DEN := (rb_Wo hF (by decide) (by decide)).trans v128
      replace v1056 : W m311 (M.wb + 1056) = A2 * TS := (rb_Wo hF (by decide) (by decide)).trans v1056
      generalize hOUT : A2 * TS / DEN = OUT at hW hrun
      clear hOUT
      replace v1088 : W m311 (M.wb + 1088) = OUT := hW
      clear hF hW
      repeat sx_step
      -- put(8, w, w, w + 1088)
      refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
      · fm_side
      rintro o τ ⟨⟨r, rfl⟩, m312, _, rfl, hR, hF⟩
      simp only [Post.bind_ok']
      g0_norm hR
      rw [hw, rb_z hG, z1, v1088] at hR
      replace hG := Ag.keep hG hF
      replace v64 : W m312 (M.wb + 64) = RV := (rb_Wk hF (by decide)).trans v64
      replace v96 : W m312 (M.wb + 96) = TS := (rb_Wk hF (by decide)).trans v96
      replace v128 : W m312 (M.wb + 128) = DEN := (rb_Wk hF (by decide)).trans v128
      replace v1056 : W m312 (M.wb + 1056) = A2 * TS := (rb_Wk hF (by decide)).trans v1056
      replace v1088 : W m312 (M.wb + 1088) = OUT := (rb_Wk hF (by decide)).trans v1088
      clear hF
      repeat sx_step
      rb_inv (by unfold rb_Ibig; exact ⟨_, _, _, rfl, hR, hG, v64, hrun⟩)
  rintro s ⟨m313, _, Sb, rfl, hR, hG, v64, hL⟩
  simp only [rb_st]
  repeat sx_step
  clear hrun
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m314, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [rb_z hG, z1] at hW
  replace hG := rb_ag hG hF (by decide)
  replace v64 : W m314 (M.wb + 64) = RV := (rb_Wo hF (by decide) (by decide)).trans v64
  replace v1056 : W m314 (M.wb + 1056) = Sb.get (8, 0, 0) := hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1056, rb_z hG, z1]
  by_cases t0 : Sb.get (8, 0, 0) = 0
  case pos =>
    simp only [cmpCode_ne_one, t0, ne_eq, not_true_eq_false, ite_false]
    repeat sx_step
    refine ⟨7, _, _, rfl, rfl, ?_⟩
    exact rb_rev "InsufficientLiquidity" (by rw [hL]; unfold rb_mt; rw [if_neg (not_not_intro t0)]) rfl hR
  simp only [cmpCode_ne_one, t0, ne_eq, not_false_eq_true, ite_true]
  repeat sx_step
  unfold rb_mt at hL
  rw [if_pos t0] at hL
  clear v1056
  -- put(7, w, w, a + 64)
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m315, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, rb_z hG, z1, rb_arg hG hj1 64 (by decide), a21] at hR
  replace hG := Ag.keep hG hF
  replace v64 : W m315 (M.wb + 64) = RV := (rb_Wk hF (by decide)).trans v64
  clear hF
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m316, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v64 : W m316 (M.wb + 64) = RV := (rb_Wf hF (by decide)).trans v64
  replace v1056 : W m316 (M.wb + 1056) = rbU := by simpa using hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [rb_arg hG hj1 64 (by decide), a21, v1056]
  by_cases t2 : A2 ≤ rbU
  case neg =>
    simp only [cmpCode_ne_two, t2, ite_false]
    repeat sx_step
    refine ⟨4, _, _, rfl, rfl, ?_⟩
    exact rb_rev "InvalidAmount" (by rw [hL, if_neg t2]) rfl hR
  simp only [cmpCode_ne_two, t2, ite_true]
  repeat sx_step
  rw [if_pos t2] at hL
  refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m317, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  g0_norm_goal
  rw [hw] at hW hF
  try rw [hw]
  rw [v64, rb_arg hG hj1 64 (by decide), a21] at hW
  rw [v64, rb_arg hG hj1 64 (by decide), a21]
  by_cases t3 : RV + A2 < 2 ^ 256
  case neg =>
    simp only [Nat.not_lt.mp t3, decide_true, bool_ne_zero, ite_true]
    repeat sx_step
    simp only [Nat.reducePow] at t3
    rb_ret ⟨LR_FAULT, _, _, rfl, rfl, rb_fault (by rw [hL, if_neg t3])⟩
  simp only [Nat.not_le.mpr t3, decide_false]
  rw [Nat.mod_eq_of_lt t3] at hW
  rw [if_pos (show RV + A2 < rbP from t3)] at hL
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v64 : W m317 (M.wb + 64) = RV := (rb_Wf hF (by decide)).trans v64
  replace v1056 : W m317 (M.wb + 1056) = RV + A2 := hW
  clear hF hW
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m318, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v64 : W m318 (M.wb + 64) = RV := (rb_Wf hF (by decide)).trans v64
  replace v1056 : W m318 (M.wb + 1056) = RV + A2 := (rb_Wf hF (by decide)).trans v1056
  replace v1088 : W m318 (M.wb + 1088) = rbU := by simpa using hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1056, v1088]
  by_cases t4 : RV + A2 ≤ rbU
  case neg =>
    simp only [cmpCode_ne_two, t4, ite_false]
    repeat sx_step
    refine ⟨4, _, _, rfl, rfl, ?_⟩
    exact rb_rev "InvalidAmount" (by rw [hL, if_neg t4]) rfl hR
  simp only [cmpCode_ne_two, t4, ite_true]
  repeat sx_step
  rw [if_pos t4] at hL
  refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m319, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  g0_norm_goal
  rw [hw] at hW hF
  try rw [hw]
  rw [v64, rb_arg hG hj1 64 (by decide), a21] at hW
  rw [v64, rb_arg hG hj1 64 (by decide), a21]
  simp only [Nat.not_le.mpr t3, decide_false]
  rw [Nat.mod_eq_of_lt t3] at hW
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v64 : W m319 (M.wb + 64) = RV := (rb_Wf hF (by decide)).trans v64
  replace v1088 : W m319 (M.wb + 1088) = rbU := (rb_Wf hF (by decide)).trans v1088
  replace v1056 : W m319 (M.wb + 1056) = RV + A2 := hW
  clear hF hW
  repeat sx_step
  -- put(4, a + 160, w, w + 1056)
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m320, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, rb_arg hG hj1 160 (by decide), a51, rb_z hG, z1, v1056] at hR
  replace hG := Ag.keep hG hF
  replace v64 : W m320 (M.wb + 64) = RV := (rb_Wk hF (by decide)).trans v64
  replace v1056 : W m320 (M.wb + 1056) = RV + A2 := (rb_Wk hF (by decide)).trans v1056
  replace v1088 : W m320 (M.wb + 1088) = rbU := (rb_Wk hF (by decide)).trans v1088
  clear hF
  repeat sx_step
  generalize hSd : (Sb.set (7, 0, 0) A2).set (4, A5, 0) (RV + A2) = Sd at hR hL
  clear hSd v1056 v1088
  unfold rb_mt2 at hL
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m321, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [rb_z hG, z1] at hW
  replace hG := rb_ag hG hF (by decide)
  replace v64 : W m321 (M.wb + 64) = RV := (rb_Wo hF (by decide) (by decide)).trans v64
  replace v1056 : W m321 (M.wb + 1056) = Sd.get (9, 0, 0) := hW
  clear hF hW
  repeat sx_step
  generalize hX9 : Sd.get (9, 0, 0) = X9 at v1056 hL
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m322, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v64 : W m322 (M.wb + 64) = RV := (rb_Wf hF (by decide)).trans v64
  replace v1056 : W m322 (M.wb + 1056) = X9 := (rb_Wf hF (by decide)).trans v1056
  replace v1088 : W m322 (M.wb + 1088) = rbM := by simpa using hW
  clear hF hW
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m323, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [rb_z hG, z1] at hW
  replace hG := rb_ag hG hF (by decide)
  replace v64 : W m323 (M.wb + 64) = RV := (rb_Wo hF (by decide) (by decide)).trans v64
  replace v1056 : W m323 (M.wb + 1056) = X9 := (rb_Wo hF (by decide) (by decide)).trans v1056
  replace v1088 : W m323 (M.wb + 1088) = rbM := (rb_Wo hF (by decide) (by decide)).trans v1088
  replace v1120 : W m323 (M.wb + 1120) = Sd.get (8, 0, 0) := hW
  clear hF hW
  repeat sx_step
  generalize hX8 : Sd.get (8, 0, 0) = X8 at v1120 hL
  have hX8' : X8 ≤ rbM := rb_le_max (v1120 ▸ W_lt _ _)
  have hX8l : X8 < rbP := v1120 ▸ W_lt _ _
  rw [if_pos hX8'] at hL
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m324, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  g0_norm_goal
  rw [hw] at hW hF
  try rw [hw]
  rw [v1088, v1120] at hW
  rw [v1088, v1120]
  simp only [Nat.not_lt.mpr hX8', decide_false]
  rw [sub_mod_of_le (by decide) hX8'] at hW
  generalize hMX8 : rbM - X8 = MX8 at hW hL
  replace hMX8 : rb_Opaque (rbM - X8 = MX8) := hMX8
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v64 : W m324 (M.wb + 64) = RV := (rb_Wf hF (by decide)).trans v64
  replace v1056 : W m324 (M.wb + 1056) = X9 := (rb_Wf hF (by decide)).trans v1056
  replace v1088 : W m324 (M.wb + 1088) = rbM := (rb_Wf hF (by decide)).trans v1088
  replace v1120 : W m324 (M.wb + 1120) = X8 := (rb_Wf hF (by decide)).trans v1120
  replace v1152 : W m324 (M.wb + 1152) = MX8 := hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1056, v1152]
  by_cases t6 : X9 ≤ MX8
  case neg =>
    simp only [cmpCode_ne_two, t6, ite_false]
    repeat sx_step
    refine ⟨5, _, _, rfl, rfl, ?_⟩
    exact rb_rev "UnderOverflow" (by rw [hL, if_neg t6]) rfl hR
  simp only [cmpCode_ne_two, t6, ite_true]
  repeat sx_step
  rw [if_pos t6] at hL
  have t7 : X9 + X8 < rbP := rb_add_lt hMX8 t6 hX8l
  rw [if_pos t7] at hL
  have t7' : X9 + X8 < 2 ^ 256 := t7
  clear v1056 v1088 v1120 v1152
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m325, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [rb_z hG, z1] at hW
  replace hG := rb_ag hG hF (by decide)
  replace v64 : W m325 (M.wb + 64) = RV := (rb_Wo hF (by decide) (by decide)).trans v64
  replace v1056 : W m325 (M.wb + 1056) = Sd.get (9, 0, 0) := hW
  clear hF hW
  repeat sx_step
  rw [hX9] at v1056
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m326, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [rb_z hG, z1] at hW
  replace hG := rb_ag hG hF (by decide)
  replace v64 : W m326 (M.wb + 64) = RV := (rb_Wo hF (by decide) (by decide)).trans v64
  replace v1056 : W m326 (M.wb + 1056) = X9 := (rb_Wo hF (by decide) (by decide)).trans v1056
  replace v1088 : W m326 (M.wb + 1088) = Sd.get (8, 0, 0) := hW
  clear hF hW
  repeat sx_step
  rw [hX8] at v1088
  refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m327, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  g0_norm_goal
  rw [hw] at hW hF
  try rw [hw]
  rw [v1056, v1088] at hW
  rw [v1056, v1088]
  simp only [Nat.not_le.mpr t7', decide_false]
  rw [Nat.mod_eq_of_lt t7'] at hW
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v64 : W m327 (M.wb + 64) = RV := (rb_Wf hF (by decide)).trans v64
  replace v1056 : W m327 (M.wb + 1056) = X9 := (rb_Wf hF (by decide)).trans v1056
  replace v1088 : W m327 (M.wb + 1088) = X8 := (rb_Wf hF (by decide)).trans v1088
  replace v1120 : W m327 (M.wb + 1120) = X9 + X8 := hW
  clear hF hW
  repeat sx_step
  -- put(5, a + 160, w, w + 1120)
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m328, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, rb_arg hG hj1 160 (by decide), a51, rb_z hG, z1, v1120] at hR
  replace hG := Ag.keep hG hF
  replace v64 : W m328 (M.wb + 64) = RV := (rb_Wk hF (by decide)).trans v64
  replace v1056 : W m328 (M.wb + 1056) = X9 := (rb_Wk hF (by decide)).trans v1056
  replace v1088 : W m328 (M.wb + 1088) = X8 := (rb_Wk hF (by decide)).trans v1088
  replace v1120 : W m328 (M.wb + 1120) = X9 + X8 := (rb_Wk hF (by decide)).trans v1120
  clear hF
  repeat sx_step
  generalize hSe : Sd.set (5, A5, 0) (X9 + X8) = Se at hR hL
  clear hSe v1056 v1088 v1120
  unfold rb_mt3 at hL
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m329, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [rb_arg hG hj1 160 (by decide), a51, rb_arg hG hj1 96 (by decide), a31] at hW
  replace hG := rb_ag hG hF (by decide)
  replace v64 : W m329 (M.wb + 64) = RV := (rb_Wo hF (by decide) (by decide)).trans v64
  replace v1056 : W m329 (M.wb + 1056) = Se.get (6, A5, A3) := hW
  clear hF hW
  repeat sx_step
  generalize hLB : Se.get (6, A5, A3) = LB at v1056 hL
  clear hLB
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m330, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  have nv : W m330 (M.wb + 160) = LB := hW.trans v1056
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v64 : W m330 (M.wb + 64) = RV := (rb_Wf hF (by decide)).trans v64
  replace v1056 : W m330 (M.wb + 1056) = LB := (rb_Wf hF (by decide)).trans v1056
  replace v160 := nv
  clear hF hW nv
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m331, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v64 : W m331 (M.wb + 64) = RV := (rb_Wf hF (by decide)).trans v64
  replace v160 : W m331 (M.wb + 160) = LB := (rb_Wf hF (by decide)).trans v160
  replace v1056 : W m331 (M.wb + 1056) = rbM := by simpa using hW
  clear hF hW
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m332, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [rb_z hG, z1] at hW
  replace hG := rb_ag hG hF (by decide)
  replace v64 : W m332 (M.wb + 64) = RV := (rb_Wo hF (by decide) (by decide)).trans v64
  replace v160 : W m332 (M.wb + 160) = LB := (rb_Wo hF (by decide) (by decide)).trans v160
  replace v1056 : W m332 (M.wb + 1056) = rbM := (rb_Wo hF (by decide) (by decide)).trans v1056
  replace v1088 : W m332 (M.wb + 1088) = Se.get (8, 0, 0) := hW
  clear hF hW
  repeat sx_step
  generalize hY8 : Se.get (8, 0, 0) = Y8 at v1088 hL
  have hY8' : Y8 ≤ rbM := rb_le_max (v1088 ▸ W_lt _ _)
  have hY8l : Y8 < rbP := v1088 ▸ W_lt _ _
  rw [if_pos hY8'] at hL
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m333, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  g0_norm_goal
  rw [hw] at hW hF
  try rw [hw]
  rw [v1056, v1088] at hW
  rw [v1056, v1088]
  simp only [Nat.not_lt.mpr hY8', decide_false]
  rw [sub_mod_of_le (by decide) hY8'] at hW
  generalize hMY8 : rbM - Y8 = MY8 at hW hL
  replace hMY8 : rb_Opaque (rbM - Y8 = MY8) := hMY8
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v64 : W m333 (M.wb + 64) = RV := (rb_Wf hF (by decide)).trans v64
  replace v160 : W m333 (M.wb + 160) = LB := (rb_Wf hF (by decide)).trans v160
  replace v1056 : W m333 (M.wb + 1056) = rbM := (rb_Wf hF (by decide)).trans v1056
  replace v1088 : W m333 (M.wb + 1088) = Y8 := (rb_Wf hF (by decide)).trans v1088
  replace v1120 : W m333 (M.wb + 1120) = MY8 := hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v160, v1120]
  by_cases t9 : LB ≤ MY8
  case neg =>
    simp only [cmpCode_ne_two, t9, ite_false]
    repeat sx_step
    refine ⟨5, _, _, rfl, rfl, ?_⟩
    exact rb_rev "UnderOverflow" (by rw [hL, if_neg t9]) rfl hR
  simp only [cmpCode_ne_two, t9, ite_true]
  repeat sx_step
  rw [if_pos t9] at hL
  have t10 : LB + Y8 < rbP := rb_add_lt hMY8 t9 hY8l
  rw [if_pos t10] at hL
  have t10' : LB + Y8 < 2 ^ 256 := t10
  clear v1056 v1088 v1120
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m334, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [rb_z hG, z1] at hW
  replace hG := rb_ag hG hF (by decide)
  replace v64 : W m334 (M.wb + 64) = RV := (rb_Wo hF (by decide) (by decide)).trans v64
  replace v160 : W m334 (M.wb + 160) = LB := (rb_Wo hF (by decide) (by decide)).trans v160
  replace v1056 : W m334 (M.wb + 1056) = Se.get (8, 0, 0) := hW
  clear hF hW
  repeat sx_step
  rw [hY8] at v1056
  refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m335, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  g0_norm_goal
  rw [hw] at hW hF
  try rw [hw]
  rw [v160, v1056] at hW
  rw [v160, v1056]
  simp only [Nat.not_le.mpr t10', decide_false]
  rw [Nat.mod_eq_of_lt t10'] at hW
  replace hR := rb_rel H hR hF (by decide)
  replace hG := rb_agf hG hF (by decide)
  replace v64 : W m335 (M.wb + 64) = RV := (rb_Wf hF (by decide)).trans v64
  replace v160 : W m335 (M.wb + 160) = LB := (rb_Wf hF (by decide)).trans v160
  replace v1056 : W m335 (M.wb + 1056) = Y8 := (rb_Wf hF (by decide)).trans v1056
  replace v1088 : W m335 (M.wb + 1088) = LB + Y8 := hW
  clear hF hW
  repeat sx_step
  -- put(6, a + 160, a + 96, w + 1088)
  refine (H.put _ _ _ _ _ _ hR ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m336, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  rw [hw, rb_arg hG hj1 160 (by decide), a51, rb_arg hG hj1 96 (by decide), a31, v1088] at hR
  replace hG := Ag.keep hG hF
  replace v64 : W m336 (M.wb + 64) = RV := (rb_Wk hF (by decide)).trans v64
  replace v160 : W m336 (M.wb + 160) = LB := (rb_Wk hF (by decide)).trans v160
  replace v1056 : W m336 (M.wb + 1056) = Y8 := (rb_Wk hF (by decide)).trans v1056
  replace v1088 : W m336 (M.wb + 1088) = LB + Y8 := (rb_Wk hF (by decide)).trans v1088
  clear hF
  repeat sx_step
  refine ⟨0, _, _, rfl, rfl, ?_⟩
  exact rb_ok hL hR

end Gen0.FMN

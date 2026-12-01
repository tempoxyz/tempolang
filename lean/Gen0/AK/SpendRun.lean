/-
  The ledger side of account_keychain's spending ops (authorize_transfer, authorize_approve,
  refund_spending_limit) as closed forms over the cells they read, proved apart from the code with
  Gen0/FMN/Rollback.lean's statement-by-statement rules, and the word bookkeeping the code proofs in
  Gen0/AK/Spend.lean share.
-/
import Gen0.FMN.Rollback
import Gen0.AK.Base

set_option linter.unusedSimpArgs false

namespace Gen0.AK
open Tl0

local notation "spM" => (115792089237316195423570985008687907853269984665640564039457584007913129639935 : Nat)

/-- The ledger's run, evaluated statement by statement (never execB applied to a whole body). -/
syntax "sp_run" : tactic
macro_rules
  | `(tactic| sp_run) => `(tactic| simp [Gen0.FMN.rb_runOp, Gen0.FMN.rb_res_ok, Gen0.FMN.rb_res_err,
      op_authorize_transfer, op_authorize_approve, op_refund_spending_limit, ↓Gen0.FMN.rb_step,
      ↓Gen0.FMN.rb_stop, Gen0.FMN.rb_err, Gen0.FMN.rb_req, Gen0.FMN.rb_letL, Gen0.FMN.rb_asg, Gen0.FMN.rb_ite,
      Gen0.FMN.rb_bind_ok', Gen0.FMN.rb_bind_err',
      Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.assignStep, Ledger.AOp.apply, Ledger.Cmp.holds,
      Ledger.upd, u128_account_keychain, Ledger.W256, *])

/-! Word bookkeeping for one step, at workspace offsets given as numbers. -/

theorem sp_Wo {wb fl an k j : Nat} {m m' : Mem}
    (hF : ∀ x, Own wb fl an x → (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (h : j + 32 ≤ k ∨ k + 32 ≤ j) (hj : j + 32 ≤ 1344) : W m' (wb + j) = W m (wb + j) :=
  W_congr fun x h1 h2 => hF x (Or.inl ⟨by omega, by omega⟩) (by omega)

theorem sp_Wf {wb k j : Nat} {m m' : Mem} (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (h : j + 32 ≤ k ∨ k + 32 ≤ j) : W m' (wb + j) = W m (wb + j) :=
  W_congr fun x h1 h2 => hF x (by omega)

theorem sp_Wk {wb fl an j : Nat} {m m' : Mem} (hF : ∀ x, Own wb fl an x → m' x = m x) (hj : j + 32 ≤ 1344) :
    W m' (wb + j) = W m (wb + j) :=
  W_congr fun x h1 h2 => hF x (Or.inl ⟨by omega, by omega⟩)

theorem sp_rel {E : Env} {wb fl an k : Nat} (H : Host E (Own wb fl an)) {m m' : Mem} {S : Ledger.Store}
    (hR : H.Rel m S) (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x) (hk : k + 32 ≤ 1344) :
    H.Rel m' S :=
  H.frame _ _ _ hR fun x hx => hF x (by simp only [Own] at hx; omega)

theorem sp_ag {wb fl an k : Nat} {m0 m m' : Mem} (hA : Ag (Own wb fl an) wb m0 m)
    (hF : ∀ x, Own wb fl an x → (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (hk : (32 ≤ k ∧ k + 32 ≤ 544) ∨ (1056 ≤ k ∧ k + 32 ≤ 1344)) : Ag (Own wb fl an) wb m0 m' :=
  Ag.word hA hF (by omega)

theorem sp_agf {wb fl an k : Nat} {m0 m m' : Mem} (hA : Ag (Own wb fl an) wb m0 m)
    (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (hk : (32 ≤ k ∧ k + 32 ≤ 544) ∨ (1056 ≤ k ∧ k + 32 ≤ 1344)) : Ag (Own wb fl an) wb m0 m' :=
  Ag.word hA (fun x _ hx => hF x hx) (by omega)

theorem sp_arg {wb fl an : Nat} {m0 m : Mem} (hA : Ag (Own wb fl an) wb m0 m) (hj1 : an + 256 ≤ wb ∨ wb + 1344 ≤ an)
    (j : Nat) (hj : j + 32 ≤ 256) : W m (an + j) = W m0 (an + j) :=
  hA.W fun x h1 h2 => ⟨by simp only [Own]; omega, by simp only [Scr]; omega⟩

theorem sp_arg0 {wb fl an : Nat} {m0 m : Mem} (hA : Ag (Own wb fl an) wb m0 m) (hj1 : an + 256 ≤ wb ∨ wb + 1344 ≤ an) :
    W m an = W m0 an :=
  hA.W fun x h1 h2 => ⟨by simp only [Own]; omega, by simp only [Scr]; omega⟩

theorem sp_z {wb fl an : Nat} {m0 m : Mem} (hA : Ag (Own wb fl an) wb m0 m) : W m wb = W m0 wb :=
  hA.W fun x h1 h2 => ⟨by simp only [Own]; omega, by simp only [Scr]; omega⟩

theorem sp_cmpCode_eq_zero (x y : Nat) : cmpCode x y = 0#64 ↔ x < y := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]

/-- lr_bool's word compared with 0 or 1. -/
theorem sp_bool0 (v : Nat) : cmpCode (if v = 0 then 0 else 1) 0 = if v = 0 then 1#64 else 2#64 := by
  by_cases h : v = 0 <;> simp [h, cmpCode]

theorem sp_bool1 (v : Nat) : cmpCode (if v = 0 then 0 else 1) 1 = if v = 0 then 0#64 else 1#64 := by
  by_cases h : v = 0 <;> simp [h, cmpCode]

theorem sp_w01 : ((0#64 : Word) = 1#64) = False := by decide
theorem sp_w02 : ((0#64 : Word) = 2#64) = False := by decide
theorem sp_w10 : ((1#64 : Word) = 0#64) = False := by decide
theorem sp_w12 : ((1#64 : Word) = 2#64) = False := by decide
theorem sp_w20 : ((2#64 : Word) = 0#64) = False := by decide
theorem sp_w21 : ((2#64 : Word) = 1#64) = False := by decide

/-- The op's outcome: a revert with the store as it was. -/
theorem sp_rev {E : Env} {O : Nat → Prop} {H : Host E O} {S : Ledger.Store} {r : Ledger.Outcome × Ledger.Store}
    (n : String) {ret : Word} {m : Mem} (h : r = (.stop (.revert n), S)) (he : errCode n = some ret)
    (hR : H.Rel m S) : Matches H S r ret m := by
  subst h; exact ⟨he, hR⟩

/-- The op's outcome: completed with the store S' in memory. -/
theorem sp_ok {E : Env} {O : Nat → Prop} {H : Host E O} {S S' : Ledger.Store} {r : Ledger.Outcome × Ledger.Store}
    {m : Mem} (h : r = (.ok, S')) (hR : H.Rel m S') : Matches H S r 0 m := by
  subst h; exact ⟨rfl, hR⟩

/-- The rollover of a periodic row (the period ended), spending x. -/
def sp_roll (S : Ledger.Store) (A1 A2 A4 x BT PER MX : Nat) : Ledger.Outcome × Ledger.Store :=
  if BT < A4 then
    if A4 - BT ≤ PER then
      if x ≤ MX then
        (.ok, (S.set (10, A1, A2) (if MX - x = 0 then spM else MX - x)).set (13, A1, A2) A4)
      else (.stop (.revert "SpendingLimitExceeded"), S)
    else (.stop (.revert "WitnessMismatch"), S)
  else (.stop (.revert "WitnessMismatch"), S)

/-- A spend of x from a current period's row. -/
def sp_cur (S : Ledger.Store) (A1 A2 x REM : Nat) : Ledger.Outcome × Ledger.Store :=
  if REM = spM then
    if x = 0 then (.ok, S) else (.stop (.revert "SpendingLimitExceeded"), S)
  else if x ≤ REM then (.ok, S.set (10, A1, A2) (if REM - x = 0 then spM else REM - x))
  else (.stop (.revert "SpendingLimitExceeded"), S)

/-- A spend of x from a non-periodic row. -/
def sp_flat (S : Ledger.Store) (A1 A2 x REM : Nat) : Ledger.Outcome × Ledger.Store :=
  if x ≤ REM then (.ok, S.set (10, A1, A2) (REM - x)) else (.stop (.revert "SpendingLimitExceeded"), S)

/-- The spend of x by an active key: the checks, then the row's update. -/
def sp_spend (S : Ledger.Store) (A1 A2 A4 x REV EXP BT ENF PER PEND REM MX : Nat) :
    Ledger.Outcome × Ledger.Store :=
  if REV = 0 then
    if EXP ≠ 0 then
      if BT < EXP then
        if ENF = 1 then
          if PER ≠ 0 then
            if PEND ≤ BT then sp_roll S A1 A2 A4 x BT PER MX
            else sp_cur S A1 A2 x REM
          else sp_flat S A1 A2 x REM
        else (.ok, S)
      else (.stop (.revert "KeyExpired"), S)
    else (.stop (.revert "KeyNotFound"), S)
  else (.stop (.revert "KeyAlreadyRevoked"), S)

theorem tr_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store)
    (A0 A1 A2 A3 A4 TK TO REV EXP BT ENF PER PEND REM MX : Nat)
    (hx0 : args 0 = A0) (hx1 : args 1 = A1) (hx2 : args 2 = A2) (hx3 : args 3 = A3) (hx4 : args 4 = A4)
    (hTK : S.get (17, 0, 0) = TK) (hTO : S.get (18, 0, 0) = TO) (hREV : S.get (8, A0, TK) = REV)
    (hEXP : S.get (6, A0, TK) = EXP) (hBT : S.get (25, 0, 0) = BT) (hENF : S.get (7, A0, TK) = ENF)
    (hPER : S.get (12, A1, A2) = PER) (hPEND : S.get (13, A1, A2) = PEND) (hREM : S.get (10, A1, A2) = REM)
    (hMX : S.get (11, A1, A2) = MX) :
    Ledger.runOp Ledger.Specs.account_keychain op_authorize_transfer args arrs S =
      if TK ≠ 0 then
        if A0 = TO then sp_spend S A1 A2 A4 A3 REV EXP BT ENF PER PEND REM MX
        else (.ok, S)
      else (.ok, S) := by
  by_cases k1 : TK = 0
  · subst k1; sp_run
  by_cases k2 : A0 = TO
  case neg => sp_run
  subst k2
  simp only [sp_spend]
  by_cases k3 : REV = 0
  case neg => sp_run
  by_cases k4 : EXP = 0
  · subst k4; sp_run
  by_cases k5 : BT < EXP
  case neg => sp_run
  by_cases k6 : ENF = 1
  case neg => sp_run
  by_cases k7 : PER = 0
  · subst k7
    simp only [sp_flat]
    by_cases k8 : A3 ≤ REM
    case neg => sp_run
    sp_run
  by_cases k8 : PEND ≤ BT
  · simp only [sp_roll]
    by_cases k9 : BT < A4
    case neg => sp_run
    have k9' : BT ≤ A4 := Nat.le_of_lt k9
    by_cases k10 : A4 - BT ≤ PER
    case neg => sp_run
    by_cases k11 : A3 ≤ MX
    case neg => sp_run
    by_cases k12 : MX - A3 = 0
    · sp_run
    · sp_run
  · simp only [sp_cur]
    by_cases k9 : REM = spM
    · by_cases k10 : A3 = 0
      · sp_run
      · sp_run
    by_cases k10 : A3 ≤ REM
    case neg => sp_run
    by_cases k12 : REM - A3 = 0
    · sp_run
    · sp_run

theorem ap_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store)
    (A0 A1 A2 A3 A4 A5 TK TO REV EXP BT ENF PER PEND REM MX : Nat)
    (hx0 : args 0 = A0) (hx1 : args 1 = A1) (hx2 : args 2 = A2) (hx3 : args 3 = A3) (hx4 : args 4 = A4)
    (hx5 : args 5 = A5)
    (hTK : S.get (17, 0, 0) = TK) (hTO : S.get (18, 0, 0) = TO) (hREV : S.get (8, A0, TK) = REV)
    (hEXP : S.get (6, A0, TK) = EXP) (hBT : S.get (25, 0, 0) = BT) (hENF : S.get (7, A0, TK) = ENF)
    (hPER : S.get (12, A1, A2) = PER) (hPEND : S.get (13, A1, A2) = PEND) (hREM : S.get (10, A1, A2) = REM)
    (hMX : S.get (11, A1, A2) = MX) :
    Ledger.runOp Ledger.Specs.account_keychain op_authorize_approve args arrs S =
      if TK ≠ 0 then
        if A0 = TO then
          if A3 < A4 then sp_spend S A1 A2 A5 (A4 - A3) REV EXP BT ENF PER PEND REM MX
          else (.ok, S)
        else (.ok, S)
      else (.ok, S) := by
  by_cases k1 : TK = 0
  · subst k1; sp_run
  by_cases k2 : A0 = TO
  case neg => sp_run
  subst k2
  by_cases k2' : A3 < A4
  case neg => sp_run
  have k2'' : A3 ≤ A4 := Nat.le_of_lt k2'
  generalize hX : A4 - A3 = X
  simp only [sp_spend]
  by_cases k3 : REV = 0
  case neg => sp_run
  by_cases k4 : EXP = 0
  · subst k4; sp_run
  by_cases k5 : BT < EXP
  case neg => sp_run
  by_cases k6 : ENF = 1
  case neg => sp_run
  by_cases k7 : PER = 0
  · subst k7
    simp only [sp_flat]
    by_cases k8 : X ≤ REM
    case neg => sp_run
    sp_run
  by_cases k8 : PEND ≤ BT
  · simp only [sp_roll]
    by_cases k9 : BT < A5
    case neg => sp_run
    have k9' : BT ≤ A5 := Nat.le_of_lt k9
    by_cases k10 : A5 - BT ≤ PER
    case neg => sp_run
    by_cases k11 : X ≤ MX
    case neg => sp_run
    by_cases k12 : MX - X = 0
    · sp_run
    · sp_run
  · simp only [sp_cur]
    by_cases k9 : REM = spM
    · by_cases k10 : X = 0
      · sp_run
      · sp_run
    by_cases k10 : X ≤ REM
    case neg => sp_run
    by_cases k12 : REM - X = 0
    · sp_run
    · sp_run

/-- A refund of x to a key's row. -/
def sp_refund (S : Ledger.Store) (A1 A2 x PER REM MX : Nat) : Ledger.Outcome × Ledger.Store :=
  if PER ≠ 0 ∧ REM = spM then
    if MX = 0 then (.ok, S.set (10, A1, A2) x)
    else if x ≤ MX then (.ok, S.set (10, A1, A2) x)
    else (.ok, S.set (10, A1, A2) MX)
  else if REM ≤ spM then
    if x ≤ spM - REM then
      if MX = 0 then (.ok, S.set (10, A1, A2) (REM + x))
      else if REM + x ≤ MX then (.ok, S.set (10, A1, A2) (REM + x))
      else (.ok, S.set (10, A1, A2) MX)
    else if MX = 0 then (.ok, S.set (10, A1, A2) spM)
    else if spM ≤ MX then (.ok, S.set (10, A1, A2) spM)
    else (.ok, S.set (10, A1, A2) MX)
  else (.stop .underflow, S)

theorem rf_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store)
    (A0 A1 A2 A3 TK TO REV EXP BT ENF PER REM MX : Nat)
    (hx0 : args 0 = A0) (hx1 : args 1 = A1) (hx2 : args 2 = A2) (hx3 : args 3 = A3)
    (hTK : S.get (17, 0, 0) = TK) (hTO : S.get (18, 0, 0) = TO) (hREV : S.get (8, A0, TK) = REV)
    (hEXP : S.get (6, A0, TK) = EXP) (hBT : S.get (25, 0, 0) = BT) (hENF : S.get (7, A0, TK) = ENF)
    (hPER : S.get (12, A1, A2) = PER) (hREM : S.get (10, A1, A2) = REM)
    (hMX : S.get (11, A1, A2) = MX) :
    Ledger.runOp Ledger.Specs.account_keychain op_refund_spending_limit args arrs S =
      if TK ≠ 0 then
        if A0 = TO then
          if REV = 0 ∧ EXP ≠ 0 ∧ BT < EXP ∧ ENF = 1 then sp_refund S A1 A2 A3 PER REM MX
          else (.ok, S)
        else (.ok, S)
      else (.ok, S) := by
  by_cases k1 : TK = 0
  · subst k1; sp_run
  by_cases k2 : A0 = TO
  case neg => sp_run
  subst k2
  by_cases k3 : REV = 0 ∧ EXP ≠ 0 ∧ BT < EXP ∧ ENF = 1
  case neg =>
    by_cases k4 : REV = 0
    case neg => sp_run
    by_cases k5 : EXP = 0
    · subst k5; sp_run
    by_cases k6 : BT < EXP
    case neg => sp_run
    have k7 : ENF ≠ 1 := fun h => k3 ⟨k4, k5, k6, h⟩
    sp_run
  obtain ⟨k4, k5, k6, k7⟩ := k3
  simp only [sp_refund]
  by_cases k8 : PER ≠ 0 ∧ REM = spM
  · obtain ⟨k8, k9⟩ := k8
    subst k9
    by_cases k10 : MX = 0
    · sp_run
    by_cases k11 : A3 ≤ MX
    · sp_run
    · sp_run
  rcases (show PER = 0 ∨ REM ≠ spM by omega) with k8' | k8' <;>
  · by_cases hREM' : REM ≤ spM
    case neg => sp_run
    by_cases k9 : A3 ≤ spM - REM
    · have k9' : REM + A3 < 115792089237316195423570985008687907853269984665640564039457584007913129639936 := by
        omega
      by_cases k10 : MX = 0
      · sp_run
      by_cases k11 : REM + A3 ≤ MX
      · sp_run
      · sp_run
    · by_cases k10 : MX = 0
      · sp_run
      by_cases k11 : spM ≤ MX
      · sp_run
      · sp_run

end Gen0.AK

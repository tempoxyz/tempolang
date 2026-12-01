/-
  The admin check seven of gen0's account_keychain ops start with (authorize_key,
  authorize_key_with_witness, burn_key_authorization_witness, revoke_key, update_spending_limit:
  code adminA; set_allowed_calls, remove_allowed_calls: code adminB, the same with a pforget of
  key_revoked before its first read). On the ledger side it is the ops' first two statements
  (adminL), which pass exactly when AdminOK holds and otherwise revert with UnauthorizedCaller; on
  the code side it is the nine statements after the two decls (adminA_spec, adminB_spec).
-/
import Gen0.AK.Base

set_option linter.unusedSimpArgs false

namespace Gen0.AK
open Tl0

/-! The ledger side. -/

/-- tk is an active admin access key of snd before T14 (the ledger's require). -/
def KeyOK (S : Ledger.Store) (snd tk : Nat) : Prop :=
  S.get (8, snd, tk) = 0 ∧ S.get (6, snd, tk) ≠ 0 ∧ S.get (25, 0, 0) < S.get (6, snd, tk) ∧
    S.get (32, 0, 0) = 1 ∧ S.get (9, snd, tk) = 1

/-- The admin check passes for sender snd. -/
def AdminOK (S : Ledger.Store) (snd : Nat) : Prop :=
  (S.get (17, 0, 0) ≠ 0 → S.get (30, 0, 0) = 0 ∧
      (S.get (17, 0, 0) ≠ snd ∨ S.get (21, snd, 0) = 1 → KeyOK S snd (S.get (17, 0, 0)))) ∧
    (S.get (28, 0, 0) ≠ 1 → S.get (18, 0, 0) ≠ 0 ∧ S.get (18, 0, 0) = snd)

/-- The ledger's admin check: the first two statements of each of the seven ops. -/
def adminL : List Ledger.Stmt := op_revoke_key.body.take 2

theorem opbody_authorize_key : op_authorize_key.body = adminL ++ op_authorize_key.body.drop 2 := rfl
theorem opbody_authorize_key_with_witness :
    op_authorize_key_with_witness.body = adminL ++ op_authorize_key_with_witness.body.drop 2 := rfl
theorem opbody_burn_key_authorization_witness :
    op_burn_key_authorization_witness.body = adminL ++ op_burn_key_authorization_witness.body.drop 2 := rfl
theorem opbody_revoke_key : op_revoke_key.body = adminL ++ op_revoke_key.body.drop 2 := rfl
theorem opbody_update_spending_limit :
    op_update_spending_limit.body = adminL ++ op_update_spending_limit.body.drop 2 := rfl
theorem opbody_set_allowed_calls : op_set_allowed_calls.body = adminL ++ op_set_allowed_calls.body.drop 2 := rfl
theorem opbody_remove_allowed_calls :
    op_remove_allowed_calls.body = adminL ++ op_remove_allowed_calls.body.drop 2 := rfl

theorem execB_append (u : Nat → Bool) (l1 l2 : List Ledger.Stmt) (c : Ledger.Ctx) :
    Ledger.execB u (l1 ++ l2) c = Ledger.execB u l1 c >>= Ledger.execB u l2 := by
  induction l1 generalizing c with
  | nil => simp only [List.nil_append, Ledger.execB]; rfl
  | cons s l ih =>
    simp only [List.cons_append, Ledger.execB]
    cases h : Ledger.execS u s c with
    | error e => rfl
    | ok c' => exact ih c'

def adm1 : Ledger.Stmt := op_revoke_key.body.headD (.letL 0 (.lit 0))
def adm2 : Ledger.Stmt := (op_revoke_key.body.drop 1).headD (.letL 0 (.lit 0))
theorem adminL_eq : adminL = [adm1, adm2] := rfl

theorem adm2_ok (u : Nat → Bool) (c : Ledger.Ctx)
    (h : c.store.get (28, 0, 0) ≠ 1 → c.store.get (18, 0, 0) ≠ 0 ∧ c.store.get (18, 0, 0) = c.args 0) :
    Ledger.execS u adm2 c = .ok c := by
  simp only [adm2, op_revoke_key, List.drop, List.headD]
  simp only [Ledger.execB, Ledger.execS, Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.Cmp.holds, bind, Except.bind]
  by_cases t28 : c.store.get (28, 0, 0) = 1
  · simp [t28]
  · obtain ⟨k1, k2⟩ := h t28
    rw [k2] at k1
    simp [t28, k1, k2]

theorem adm2_rev (u : Nat → Bool) (c : Ledger.Ctx)
    (h : ¬ (c.store.get (28, 0, 0) ≠ 1 → c.store.get (18, 0, 0) ≠ 0 ∧ c.store.get (18, 0, 0) = c.args 0)) :
    Ledger.execS u adm2 c = .error (.revert "UnauthorizedCaller") := by
  simp only [adm2, op_revoke_key, List.drop, List.headD]
  simp only [Ledger.execB, Ledger.execS, Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.Cmp.holds, bind, Except.bind]
  by_cases t28 : c.store.get (28, 0, 0) = 1
  · exact absurd (fun h' => absurd t28 h') h
  · by_cases k1 : c.store.get (18, 0, 0) = 0
    · simp [t28, k1]
    · by_cases k2 : c.store.get (18, 0, 0) = c.args 0
      · exact absurd (fun _ => ⟨k1, k2⟩) h
      · simp [t28, k1, k2]

theorem adm1_ok (u : Nat → Bool) (c : Ledger.Ctx)
    (h : c.store.get (17, 0, 0) ≠ 0 → c.store.get (30, 0, 0) = 0 ∧
      (c.store.get (17, 0, 0) ≠ c.args 0 ∨ c.store.get (21, c.args 0, 0) = 1 →
        KeyOK c.store (c.args 0) (c.store.get (17, 0, 0)))) :
    Ledger.execS u adm1 c = .ok c := by
  simp only [adm1, op_revoke_key, List.headD]
  simp only [Ledger.execB, Ledger.execS, Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.Cmp.holds, bind, Except.bind]
  by_cases t17 : c.store.get (17, 0, 0) = 0
  · simp [t17]
  · obtain ⟨h30, hk⟩ := h t17
    by_cases ts : c.store.get (17, 0, 0) = c.args 0
    · by_cases t21 : c.store.get (21, c.args 0, 0) = 1
      · obtain ⟨k1, k2, k3, k4, k5⟩ := hk (Or.inr t21)
        rw [ts] at k1 k2 k3 k5 t17
        simp [ts, t17, t21, h30, k1, k2, k3, k4, k5]
      · rw [ts] at t17
        simp [ts, t17, t21, h30]
    · obtain ⟨k1, k2, k3, k4, k5⟩ := hk (Or.inl ts)
      simp [ts, t17, h30, k1, k2, k3, k4, k5]

theorem adm1_rev (u : Nat → Bool) (c : Ledger.Ctx)
    (h : ¬ (c.store.get (17, 0, 0) ≠ 0 → c.store.get (30, 0, 0) = 0 ∧
      (c.store.get (17, 0, 0) ≠ c.args 0 ∨ c.store.get (21, c.args 0, 0) = 1 →
        KeyOK c.store (c.args 0) (c.store.get (17, 0, 0))))) :
    Ledger.execS u adm1 c = .error (.revert "UnauthorizedCaller") := by
  simp only [adm1, op_revoke_key, List.headD]
  simp only [Ledger.execB, Ledger.execS, Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.Cmp.holds, bind, Except.bind]
  have t17 : c.store.get (17, 0, 0) ≠ 0 := fun e => h (fun h' => absurd e h')
  by_cases h30 : c.store.get (30, 0, 0) = 0
  · have hk : ¬ (c.store.get (17, 0, 0) ≠ c.args 0 ∨ c.store.get (21, c.args 0, 0) = 1 →
        KeyOK c.store (c.args 0) (c.store.get (17, 0, 0))) := fun hk => h (fun _ => ⟨h30, hk⟩)
    have hkn : ¬ KeyOK c.store (c.args 0) (c.store.get (17, 0, 0)) := fun k => hk (fun _ => k)
    have hor : c.store.get (17, 0, 0) ≠ c.args 0 ∨ c.store.get (21, c.args 0, 0) = 1 :=
      Classical.byContradiction fun n => hk (fun o => absurd o n)
    simp only [KeyOK] at hkn
    by_cases ts : c.store.get (17, 0, 0) = c.args 0
    · have t21 : c.store.get (21, c.args 0, 0) = 1 := hor.resolve_left (fun n => n ts)
      rw [ts] at hkn t17
      by_cases k1 : c.store.get (8, c.args 0, c.args 0) = 0
      · by_cases k2 : c.store.get (6, c.args 0, c.args 0) = 0
        · simp [ts, t17, t21, h30, k1, k2]
        · by_cases k3 : c.store.get (25, 0, 0) < c.store.get (6, c.args 0, c.args 0)
          · by_cases k4 : c.store.get (32, 0, 0) = 1
            · by_cases k5 : c.store.get (9, c.args 0, c.args 0) = 1
              · exact absurd ⟨k1, k2, k3, k4, k5⟩ hkn
              · simp [ts, t17, t21, h30, k1, k2, k3, k4, k5]
            · simp [ts, t17, t21, h30, k1, k2, k3, k4]
          · simp [ts, t17, t21, h30, k1, k2, k3]
      · simp [ts, t17, t21, h30, k1]
    · by_cases k1 : c.store.get (8, c.args 0, c.store.get (17, 0, 0)) = 0
      · by_cases k2 : c.store.get (6, c.args 0, c.store.get (17, 0, 0)) = 0
        · simp [ts, t17, h30, k1, k2]
        · by_cases k3 : c.store.get (25, 0, 0) < c.store.get (6, c.args 0, c.store.get (17, 0, 0))
          · by_cases k4 : c.store.get (32, 0, 0) = 1
            · by_cases k5 : c.store.get (9, c.args 0, c.store.get (17, 0, 0)) = 1
              · exact absurd ⟨k1, k2, k3, k4, k5⟩ hkn
              · simp [ts, t17, h30, k1, k2, k3, k4, k5]
            · simp [ts, t17, h30, k1, k2, k3, k4]
          · simp [ts, t17, h30, k1, k2, k3]
      · simp [ts, t17, h30, k1]
  · simp [t17, h30]

theorem adm_bind_ok {ε α β : Type} (a : α) (f : α → Except ε β) : (Except.ok a >>= f) = f a := rfl
theorem adm_bind_err {ε α β : Type} (e : ε) (f : α → Except ε β) : (Except.error e >>= f) = .error e := rfl

theorem adminL_ok (u : Nat → Bool) (c : Ledger.Ctx) (h : AdminOK c.store (c.args 0)) :
    Ledger.execB u adminL c = .ok c := by
  rw [adminL_eq]
  simp only [Ledger.execB, adm1_ok u c h.1, adm_bind_ok, adm2_ok u c h.2]

theorem adminL_rev (u : Nat → Bool) (c : Ledger.Ctx) (h : ¬ AdminOK c.store (c.args 0)) :
    Ledger.execB u adminL c = .error (.revert "UnauthorizedCaller") := by
  rw [adminL_eq]
  by_cases h1 : c.store.get (17, 0, 0) ≠ 0 → c.store.get (30, 0, 0) = 0 ∧
      (c.store.get (17, 0, 0) ≠ c.args 0 ∨ c.store.get (21, c.args 0, 0) = 1 →
        KeyOK c.store (c.args 0) (c.store.get (17, 0, 0)))
  · have h2 := fun h2 => h ⟨h1, h2⟩
    simp only [Ledger.execB, adm1_ok u c h1, adm_bind_ok, adm2_rev u c h2, adm_bind_err]
  · simp only [Ledger.execB, adm1_rev u c h1, adm_bind_err]

theorem runOp_admin_ok {o : Ledger.Op} {rest : List Ledger.Stmt} (hb : o.body = adminL ++ rest)
    (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) (h : AdminOK S (args 0)) :
    Ledger.runOp Ledger.Specs.account_keychain o args arrs S =
      Ledger.runOp Ledger.Specs.account_keychain { o with body := rest } args arrs S := by
  simp only [Ledger.runOp, hb, execB_append]
  rw [adminL_ok _ { store := S, args, locs := fun _ => 0, arrs, writes := 0 } h, adm_bind_ok]

theorem runOp_admin_rev {o : Ledger.Op} {rest : List Ledger.Stmt} (hb : o.body = adminL ++ rest)
    (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) (h : ¬ AdminOK S (args 0)) :
    Ledger.runOp Ledger.Specs.account_keychain o args arrs S = (.stop (.revert "UnauthorizedCaller"), S) := by
  simp only [Ledger.runOp, hb, execB_append]
  rw [adminL_rev _ { store := S, args, locs := fun _ => 0, arrs, writes := 0 } h, adm_bind_err]

/-! The code side. -/

/-- The admin block of authorize_key, authorize_key_with_witness, burn_key_authorization_witness,
revoke_key and update_spending_limit. -/
def adminA : List Stmt := (g0_tlg_account_keychain_authorize_key.body.drop 2).take 9
/-- The admin block of set_allowed_calls and remove_allowed_calls. -/
def adminB : List Stmt := (g0_tlg_account_keychain_set_allowed_calls.body.drop 2).take 9

def restA_authorize_key : List Stmt := g0_tlg_account_keychain_authorize_key.body.drop 11
def restA_authorize_key_with_witness : List Stmt := g0_tlg_account_keychain_authorize_key_with_witness.body.drop 11
def restA_burn_key_authorization_witness : List Stmt :=
  g0_tlg_account_keychain_burn_key_authorization_witness.body.drop 11
def restA_revoke_key : List Stmt := g0_tlg_account_keychain_revoke_key.body.drop 11
def restA_update_spending_limit : List Stmt := g0_tlg_account_keychain_update_spending_limit.body.drop 11
def restB_set_allowed_calls : List Stmt := g0_tlg_account_keychain_set_allowed_calls.body.drop 11
def restB_remove_allowed_calls : List Stmt := g0_tlg_account_keychain_remove_allowed_calls.body.drop 11

theorem body_authorize_key : g0_tlg_account_keychain_authorize_key.body =
    .decl "w" (.call "tlg_account_keychain_ws" []) :: .decl "c" (.num 0#64) :: (adminA ++ restA_authorize_key) := rfl
theorem body_authorize_key_with_witness : g0_tlg_account_keychain_authorize_key_with_witness.body =
    .decl "w" (.call "tlg_account_keychain_ws" []) :: .decl "c" (.num 0#64) ::
      (adminA ++ restA_authorize_key_with_witness) := rfl
theorem body_burn_key_authorization_witness : g0_tlg_account_keychain_burn_key_authorization_witness.body =
    .decl "w" (.call "tlg_account_keychain_ws" []) :: .decl "c" (.num 0#64) ::
      (adminA ++ restA_burn_key_authorization_witness) := rfl
theorem body_revoke_key : g0_tlg_account_keychain_revoke_key.body =
    .decl "w" (.call "tlg_account_keychain_ws" []) :: .decl "c" (.num 0#64) :: (adminA ++ restA_revoke_key) := rfl
theorem body_update_spending_limit : g0_tlg_account_keychain_update_spending_limit.body =
    .decl "w" (.call "tlg_account_keychain_ws" []) :: .decl "c" (.num 0#64) ::
      (adminA ++ restA_update_spending_limit) := rfl
theorem body_set_allowed_calls : g0_tlg_account_keychain_set_allowed_calls.body =
    .decl "w" (.call "tlg_account_keychain_ws" []) :: .decl "c" (.num 0#64) :: (adminB ++ restB_set_allowed_calls) := rfl
theorem body_remove_allowed_calls : g0_tlg_account_keychain_remove_allowed_calls.body =
    .decl "w" (.call "tlg_account_keychain_ws" []) :: .decl "c" (.num 0#64) ::
      (adminB ++ restB_remove_allowed_calls) := rfl

/-- An op body's state: c = cv, memory m, carry cr (locals c, w, a). -/
def bst (σ : State) (w a cv : Word) (m : Mem) (cr : Bool) : State :=
  { mem := m, locals := [("c", cv), ("w", w), ("a", a)], carry := cr, arenaCur := σ.arenaCur,
    depth := σ.depth + 1, events := σ.events }

/-- The zero word and the arguments read as at the base m0 of the frame. -/
theorem ag_z {wb fl an : Nat} {m0 m : Mem} (hA : Ag (Own wb fl an) wb m0 m) : W m wb = W m0 wb :=
  hA.W fun x h1 h2 => ⟨by simp only [Own]; omega, by simp only [Scr]; omega⟩

theorem ag_arg {wb fl an : Nat} {m0 m : Mem} (hA : Ag (Own wb fl an) wb m0 m) (hj1 : an + 256 ≤ wb ∨ wb + 1344 ≤ an)
    (j : Nat) (hj : j + 32 ≤ 256) : W m (an + j) = W m0 (an + j) :=
  hA.W fun x h1 h2 => ⟨by simp only [Own]; omega, by simp only [Scr]; omega⟩

theorem ag_arg0 {wb fl an : Nat} {m0 m : Mem} (hA : Ag (Own wb fl an) wb m0 m) (hj1 : an + 256 ≤ wb ∨ wb + 1344 ≤ an) :
    W m an = W m0 an :=
  hA.W fun x h1 h2 => ⟨by simp only [Own]; omega, by simp only [Scr]; omega⟩

/-! The key check, admin2 and the two halves. -/

def iteT : Stmt → List Stmt | .ite _ t _ => t | _ => []
def iteE : Stmt → List Stmt | .ite _ _ f => f | _ => []
def nthS (l : List Stmt) (i : Nat) : Stmt := (l.drop i).headD (.ret none)
def T4A : List Stmt := iteT (nthS adminA 3)
def chA : List Stmt := iteT (nthS T4A 6)
def coreA : List Stmt := chA.drop 1

theorem adm_cmp_one (x y : Nat) : cmpCode x y = 1#64 ↔ x = y := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]; omega
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]

theorem adm_cmp_zero (x y : Nat) : cmpCode x y = 0#64 ↔ x < y := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]

theorem adm_Wo {wb fl an k j : Nat} {m m' : Mem}
    (hF : ∀ x, Own wb fl an x → (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (h : j + 32 ≤ k ∨ k + 32 ≤ j) (hj : j + 32 ≤ 1344) : W m' (wb + j) = W m (wb + j) :=
  W_congr fun x h1 h2 => hF x (Or.inl ⟨by omega, by omega⟩) (by omega)

theorem adm_Wf {wb k j : Nat} {m m' : Mem} (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (h : j + 32 ≤ k ∨ k + 32 ≤ j) : W m' (wb + j) = W m (wb + j) :=
  W_congr fun x h1 h2 => hF x (by omega)

theorem adm_rel {E : Env} {wb fl an k : Nat} (H : Host E (Own wb fl an)) {m m' : Mem} {S : Ledger.Store}
    (hR : H.Rel m S) (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x) (hk : k + 32 ≤ 1344) :
    H.Rel m' S :=
  H.frame _ _ _ hR fun x hx => hF x (by simp only [Own] at hx; omega)

theorem adm_ag {wb fl an k : Nat} {m0 m m' : Mem} (hA : Ag (Own wb fl an) wb m0 m)
    (hF : ∀ x, Own wb fl an x → (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (hk : (32 ≤ k ∧ k + 32 ≤ 544) ∨ (1056 ≤ k ∧ k + 32 ≤ 1344)) : Ag (Own wb fl an) wb m0 m' :=
  Ag.word hA hF (by omega)

theorem adm_agf {wb fl an k : Nat} {m0 m m' : Mem} (hA : Ag (Own wb fl an) wb m0 m)
    (hF : ∀ x, (x < wb + k ∨ wb + k + 32 ≤ x) → m' x = m x)
    (hk : (32 ≤ k ∧ k + 32 ≤ 544) ∨ (1056 ≤ k ∧ k + 32 ≤ 1344)) : Ag (Own wb fl an) wb m0 m' :=
  Ag.word hA (fun x _ hx => hF x hx) (by omega)

set_option maxHeartbeats 4000000 in
theorem core_spec {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) (hA : Args M a.toNat)
    (σ : State) (S : Ledger.Store) (m0 m : Mem) (cr : Bool) (snd tk : Nat)
    (hR : H.Rel m S) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m0 m) (hz : W m0 M.wb = 0) (hsnd : W m0 a.toNat = snd)
    (htk : W m (M.wb + 1056) = tk) (hdep : σ.depth + 6 ≤ maxDepth) (Q : Post Flow)
    (hret : ∀ m' cr cv, H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m0 m' → ¬ KeyOK S snd tk →
      Q (.ok (.ret 1)) (bst σ M.w a cv m' cr))
    (hok : ∀ m' cr cv, H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m0 m' → KeyOK S snd tk →
      Q (.ok .normal) (bst σ M.w a cv m' cr)) :
    Wp E (.stmts coreA) (bst σ M.w a 0 m cr) Q := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1344 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  simp only [coreA, chA, T4A, nthS, iteT, adminA, g0_tlg_account_keychain_authorize_key, List.drop, List.take,
    List.headD, bst]
  -- get(w + 1088, 8, a, w + 1056)
  sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_arg0 hG hj1, hsnd, htk] at hW
  replace hG := adm_ag hG hF (by decide)
  replace htk : W m2 (M.wb + 1056) = tk := (adm_Wo hF (by decide) (by decide)).trans htk
  replace v1088 : W m2 (M.wb + 1088) = S.get (8, snd, tk) := hW
  clear hF hW
  -- lr_bool(w + 1088)
  sx_step
  refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m3, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  rw [v1088] at hW
  replace hR := adm_rel H hR hF (by decide)
  replace hG := adm_agf hG hF (by decide)
  replace htk : W m3 (M.wb + 1056) = tk := (adm_Wf hF (by decide)).trans htk
  replace v1088 := hW
  clear hF hW
  -- if lr_cmp(w + 1088, w) == 1
  sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1088, ag_z hG, hz]
  by_cases k1 : S.get (8, snd, tk) = 0
  case neg =>
    simp only [k1, ite_false, adm_cmp_one]
    repeat sx_step
    exact hret _ _ _ hR hG (fun h => k1 h.1)
  simp only [k1, ite_true, adm_cmp_one]
  repeat sx_step
  -- get(w + 1120, 6, a, w + 1056)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_arg0 hG hj1, hsnd, htk] at hW
  replace hG := adm_ag hG hF (by decide)
  replace htk : W m4 (M.wb + 1056) = tk := (adm_Wo hF (by decide) (by decide)).trans htk
  replace v1120 : W m4 (M.wb + 1120) = S.get (6, snd, tk) := hW
  clear hF hW v1088
  -- if lr_cmp(w + 1120, w) != 1
  sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1120, ag_z hG, hz]
  by_cases k2 : S.get (6, snd, tk) = 0
  case pos =>
    simp only [k2, adm_cmp_one, ne_eq, not_true_eq_false, ite_false]
    repeat sx_step
    exact hret _ _ _ hR hG (fun h => h.2.1 k2)
  simp only [k2, adm_cmp_one, ne_eq, not_false_eq_true, ite_true]
  repeat sx_step
  -- get(w + 1152, 25, w, w)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m5, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_z hG, hz] at hW
  replace hG := adm_ag hG hF (by decide)
  replace htk : W m5 (M.wb + 1056) = tk := (adm_Wo hF (by decide) (by decide)).trans htk
  replace v1152 : W m5 (M.wb + 1152) = S.get (25, 0, 0) := hW
  clear hF hW v1120
  sx_step
  -- get(w + 1184, 6, a, w + 1056)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m6, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_arg0 hG hj1, hsnd, htk] at hW
  replace hG := adm_ag hG hF (by decide)
  replace htk : W m6 (M.wb + 1056) = tk := (adm_Wo hF (by decide) (by decide)).trans htk
  replace v1152 : W m6 (M.wb + 1152) = S.get (25, 0, 0) := (adm_Wo hF (by decide) (by decide)).trans v1152
  replace v1184 : W m6 (M.wb + 1184) = S.get (6, snd, tk) := hW
  clear hF hW
  -- if lr_cmp(w + 1152, w + 1184) == 0
  sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1152, v1184]
  by_cases k3 : S.get (25, 0, 0) < S.get (6, snd, tk)
  case neg =>
    simp only [k3, adm_cmp_zero, ite_false]
    repeat sx_step
    exact hret _ _ _ hR hG (fun h => k3 h.2.2.1)
  simp only [k3, adm_cmp_zero, ite_true]
  repeat sx_step
  -- get(w + 1216, 32, w, w)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m7, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_z hG, hz] at hW
  replace hG := adm_ag hG hF (by decide)
  replace htk : W m7 (M.wb + 1056) = tk := (adm_Wo hF (by decide) (by decide)).trans htk
  replace v1216 : W m7 (M.wb + 1216) = S.get (32, 0, 0) := hW
  clear hF hW v1152 v1184
  sx_step
  -- lr_set(w + 1248, 1, 0, 0, 0)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m8, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := adm_rel H hR hF (by decide)
  replace hG := adm_agf hG hF (by decide)
  replace htk : W m8 (M.wb + 1056) = tk := (adm_Wf hF (by decide)).trans htk
  replace v1216 : W m8 (M.wb + 1216) = S.get (32, 0, 0) := (adm_Wf hF (by decide)).trans v1216
  replace v1248 : W m8 (M.wb + 1248) = 1 := by simpa using hW
  clear hF hW
  -- if lr_cmp(w + 1216, w + 1248) == 1
  sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1216, v1248]
  by_cases k4 : S.get (32, 0, 0) = 1
  case neg =>
    simp only [k4, adm_cmp_one, ite_false]
    repeat sx_step
    exact hret _ _ _ hR hG (fun h => k4 h.2.2.2.1)
  simp only [k4, adm_cmp_one, ite_true]
  repeat sx_step
  -- get(w + 1280, 9, a, w + 1056)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m9, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_arg0 hG hj1, hsnd, htk] at hW
  replace hG := adm_ag hG hF (by decide)
  replace v1280 : W m9 (M.wb + 1280) = S.get (9, snd, tk) := hW
  clear hF hW v1216 v1248
  have hb9 : S.get (9, snd, tk) ≤ 1 := H.bools _ _ hR 9 snd tk (by simp [BoolSt])
  sx_step
  -- lr_bool(w + 1280)
  refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m10, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  rw [v1280] at hW
  replace hR := adm_rel H hR hF (by decide)
  replace hG := adm_agf hG hF (by decide)
  replace v1280 := hW
  clear hF hW
  sx_step
  -- lr_set(w + 1312, 1, 0, 0, 0)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m11, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := adm_rel H hR hF (by decide)
  replace hG := adm_agf hG hF (by decide)
  replace v1280 := (adm_Wf hF (by decide)).trans v1280
  replace v1312 : W m11 (M.wb + 1312) = 1 := by simpa using hW
  clear hF hW
  -- if lr_cmp(w + 1280, w + 1312) == 1
  sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1280, v1312]
  by_cases k5 : S.get (9, snd, tk) = 1
  case neg =>
    have k5' : S.get (9, snd, tk) = 0 := by omega
    simp only [k5', ite_true, adm_cmp_one, Nat.zero_ne_one, ite_false]
    repeat sx_step
    exact hret _ _ _ hR hG (fun h => k5 h.2.2.2.2)
  have k5' : S.get (9, snd, tk) ≠ 0 := by omega
  simp only [k5', ite_false, adm_cmp_one, ite_true]
  repeat sx_step
  exact sx_nil (hok _ _ _ hR hG ⟨k1, k2, k3, k4, k5⟩)

theorem adm_Wk {wb fl an j : Nat} {m m' : Mem} (hF : ∀ x, Own wb fl an x → m' x = m x) (hj : j + 32 ≤ 1344) :
    W m' (wb + j) = W m (wb + j) :=
  W_congr fun x h1 h2 => hF x (Or.inl ⟨by omega, by omega⟩)

def chB : List Stmt := iteT (nthS (iteT (nthS adminB 3)) 6)
def E1A : List Stmt := iteE (nthS T4A 6)
def E1B : List Stmt := iteE (nthS (iteT (nthS adminB 3)) 6)

theorem chA_eq : chA = Stmt.assign "c" (.num 0#64) :: coreA := rfl
theorem chB_eq : chB = Stmt.assign "c" (.num 0#64) ::
    Stmt.expr (.call "tlg_account_keychain_pforget" [.num 8#64, .var "a", .bin .add (.var "w") (.num 1056#64)]) :: coreA := rfl
theorem chA_E : iteT (nthS E1A 4) = chA := rfl
theorem chB_E : iteT (nthS E1B 4) = chA := rfl

/-- The block's two halves: the transaction key check, then the tx_origin check. -/
def adminA1 : List Stmt := adminA.take 4
def adminB1 : List Stmt := adminB.take 4
def admin2 : List Stmt := adminA.drop 4
theorem adminA_split : adminA = adminA1 ++ admin2 := rfl
theorem adminB_split : adminB = adminB1 ++ admin2 := rfl

/-- The ledger's first statement passes. -/
def AdminOK1 (S : Ledger.Store) (snd : Nat) : Prop :=
  S.get (17, 0, 0) ≠ 0 → S.get (30, 0, 0) = 0 ∧
    (S.get (17, 0, 0) ≠ snd ∨ S.get (21, snd, 0) = 1 → KeyOK S snd (S.get (17, 0, 0)))

/-- The ledger's second statement passes. -/
def AdminOK2 (S : Ledger.Store) (snd : Nat) : Prop :=
  S.get (28, 0, 0) ≠ 1 → S.get (18, 0, 0) ≠ 0 ∧ S.get (18, 0, 0) = snd

theorem chainA_spec {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) (hA : Args M a.toNat)
    (σ : State) (S : Ledger.Store) (m0 m : Mem) (cv : Word) (cr : Bool) (snd tk : Nat)
    (hR : H.Rel m S) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m0 m) (hz : W m0 M.wb = 0) (hsnd : W m0 a.toNat = snd)
    (htk : W m (M.wb + 1056) = tk) (hdep : σ.depth + 6 ≤ maxDepth) (Q : Post Flow)
    (hret : ∀ m' cr cv, H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m0 m' → ¬ KeyOK S snd tk →
      Q (.ok (.ret 1)) (bst σ M.w a cv m' cr))
    (hok : ∀ m' cr cv, H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m0 m' → KeyOK S snd tk →
      Q (.ok .normal) (bst σ M.w a cv m' cr)) :
    Wp E (.stmts chA) (bst σ M.w a cv m cr) Q := by
  rw [chA_eq]
  apply sx_assign'
  simp only [bst]
  sx_red
  exact core_spec M H hA σ S m0 m cr snd tk hR hG hz hsnd htk hdep Q hret hok

theorem chainB_spec {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) (hA : Args M a.toNat)
    (σ : State) (S : Ledger.Store) (m0 m : Mem) (cv : Word) (cr : Bool) (snd tk : Nat)
    (hR : H.Rel m S) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m0 m) (hz : W m0 M.wb = 0) (hsnd : W m0 a.toNat = snd)
    (htk : W m (M.wb + 1056) = tk) (hdep : σ.depth + 6 ≤ maxDepth) (Q : Post Flow)
    (hret : ∀ m' cr cv, H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m0 m' → ¬ KeyOK S snd tk →
      Q (.ok (.ret 1)) (bst σ M.w a cv m' cr))
    (hok : ∀ m' cr cv, H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m0 m' → KeyOK S snd tk →
      Q (.ok .normal) (bst σ M.w a cv m' cr)) :
    Wp E (.stmts chB) (bst σ M.w a cv m cr) Q := by
  have hw := M.w_toNat
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1344 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  rw [chB_eq]
  apply sx_assign'
  simp only [bst]
  sx_red
  apply sx_expr_call'
  sx_red
  refine (H.pforget _ _ _ _ _ hR ?_).mono ?_
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  exact core_spec M H hA σ S m0 m2 _ snd tk hR (Ag.keep hG hF) hz hsnd ((adm_Wk hF (by decide)).trans htk) hdep Q
    hret hok

set_option maxHeartbeats 4000000 in
theorem admin2_spec {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) (hA : Args M a.toNat)
    (σ : State) (S : Ledger.Store) (m0 m : Mem) (cv0 : Word) (cr0 : Bool) (snd : Nat)
    (hR : H.Rel m S) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m0 m) (hz : W m0 M.wb = 0) (hsnd : W m0 a.toNat = snd)
    (hdep : σ.depth + 6 ≤ maxDepth) (rest : List Stmt) (Q : Post Flow)
    (hret : ∀ m' cr cv, H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m0 m' → ¬ AdminOK2 S snd →
      Q (.ok (.ret 1)) (bst σ M.w a cv m' cr))
    (hok : ∀ m' cr cv, H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m0 m' → AdminOK2 S snd →
      Wp E (.stmts rest) (bst σ M.w a cv m' cr) Q) :
    Wp E (.stmts (admin2 ++ rest)) (bst σ M.w a cv0 m cr0) Q := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1344 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  simp only [admin2, adminA, g0_tlg_account_keychain_authorize_key, List.drop, List.take, List.cons_append,
    List.nil_append, bst]
  repeat sx_step
  -- get(w + 1056, 28, w, w)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_z hG, hz] at hW
  replace hG := adm_ag hG hF (by decide)
  replace v1056 : W m2 (M.wb + 1056) = S.get (28, 0, 0) := hW
  clear hF hW
  sx_step
  -- lr_set(w + 1088, 1, 0, 0, 0)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m3, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := adm_rel H hR hF (by decide)
  replace hG := adm_agf hG hF (by decide)
  replace v1056 : W m3 (M.wb + 1056) = S.get (28, 0, 0) := (adm_Wf hF (by decide)).trans v1056
  replace v1088 : W m3 (M.wb + 1088) = 1 := by simpa using hW
  clear hF hW
  -- if lr_cmp(w + 1056, w + 1088) == 1
  sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1056, v1088]
  by_cases t28 : S.get (28, 0, 0) = 1
  case pos =>
    simp only [t28, adm_cmp_one, ite_true]
    repeat sx_step
    exact hok _ _ _ hR hG (fun h => absurd t28 h)
  simp only [t28, adm_cmp_one, ite_false]
  repeat sx_step
  -- get(w + 1056, 18, w, w)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_z hG, hz] at hW
  replace hG := adm_ag hG hF (by decide)
  replace v1056 : W m4 (M.wb + 1056) = S.get (18, 0, 0) := hW
  clear hF hW v1088
  -- if lr_cmp(w + 1056, w) != 1
  sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1056, ag_z hG, hz]
  by_cases t18 : S.get (18, 0, 0) = 0
  case pos =>
    simp only [t18, adm_cmp_one, ne_eq, not_true_eq_false, ite_false]
    repeat sx_step
    exact hret _ _ _ hR hG (fun h => (h t28).1 t18)
  simp only [t18, adm_cmp_one, ne_eq, not_false_eq_true, ite_true]
  repeat sx_step
  -- get(w + 1088, 18, w, w)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m5, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_z hG, hz] at hW
  replace hG := adm_ag hG hF (by decide)
  replace v1088 : W m5 (M.wb + 1088) = S.get (18, 0, 0) := hW
  clear hF hW v1056
  -- if lr_cmp(w + 1088, a) == 1
  sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1088, ag_arg0 hG hj1, hsnd]
  by_cases ts : S.get (18, 0, 0) = snd
  case neg =>
    simp only [ts, adm_cmp_one, ite_false]
    repeat sx_step
    exact hret _ _ _ hR hG (fun h => ts (h t28).2)
  simp only [ts, adm_cmp_one, ite_true]
  repeat sx_step
  exact hok _ _ _ hR hG (fun _ => ⟨t18, ts⟩)

set_option maxHeartbeats 4000000 in
theorem adminA1_spec {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) (hA : Args M a.toNat)
    (σ : State) (S : Ledger.Store) (m0 m : Mem) (cv0 : Word) (cr0 : Bool) (snd : Nat)
    (hR : H.Rel m S) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m0 m) (hz : W m0 M.wb = 0) (hsnd : W m0 a.toNat = snd)
    (hdep : σ.depth + 6 ≤ maxDepth) (rest : List Stmt) (Q : Post Flow)
    (hret : ∀ m' cr cv, H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m0 m' → ¬ AdminOK1 S snd →
      Q (.ok (.ret 1)) (bst σ M.w a cv m' cr))
    (hok : ∀ m' cr cv, H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m0 m' → AdminOK1 S snd →
      Wp E (.stmts rest) (bst σ M.w a cv m' cr) Q) :
    Wp E (.stmts (adminA1 ++ rest)) (bst σ M.w a cv0 m cr0) Q := by
  have hw := M.w_toNat
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1344 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  simp only [adminA1, adminA, g0_tlg_account_keychain_authorize_key, List.drop, List.take, List.cons_append,
    List.nil_append, bst]
  repeat sx_step
  -- get(w + 1056, 17, w, w)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_z hG, hz] at hW
  replace hG := adm_ag hG hF (by decide)
  replace v1056 : W m2 (M.wb + 1056) = S.get (17, 0, 0) := hW
  clear hF hW
  -- if lr_cmp(w + 1056, w) != 1
  sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1056, ag_z hG, hz]
  by_cases t17 : S.get (17, 0, 0) = 0
  case pos =>
    simp only [t17, adm_cmp_one, ne_eq, not_true_eq_false, ite_false]
    repeat sx_step
    exact hok _ _ _ hR hG (fun h => absurd t17 h)
  simp only [t17, adm_cmp_one, ne_eq, not_false_eq_true, ite_true]
  repeat sx_step
  -- get(w + 1088, 30, w, w)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_z hG, hz] at hW
  replace hG := adm_ag hG hF (by decide)
  replace v1056 : W m3 (M.wb + 1056) = S.get (17, 0, 0) := (adm_Wo hF (by decide) (by decide)).trans v1056
  replace v1088 : W m3 (M.wb + 1088) = S.get (30, 0, 0) := hW
  clear hF hW
  -- if lr_cmp(w + 1088, w) == 1
  sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1088, ag_z hG, hz]
  by_cases t30 : S.get (30, 0, 0) = 0
  case neg =>
    simp only [t30, adm_cmp_one, ite_false]
    repeat sx_step
    exact hret _ _ _ hR hG (fun h => t30 (h t17).1)
  simp only [t30, adm_cmp_one, ite_true]
  repeat sx_step
  -- if lr_cmp(w + 1056, a) != 1
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1056, ag_arg0 hG hj1, hsnd]
  by_cases ts : S.get (17, 0, 0) = snd
  case neg =>
    simp only [ts, adm_cmp_one, ne_eq, not_false_eq_true, ite_true]
    sx_step
    sx_step
    sx_step
    refine chainA_spec M H hA σ S m0 m3 _ _ snd _ hR hG hz hsnd v1056 hdep _ ?_ ?_
    · intro m' cr cv hR hG hK
      simp only [bst]
      sx_red
      exact hret _ _ _ hR hG (fun h => hK ((h t17).2 (Or.inl ts)))
    · intro m' cr cv hR hG hK
      simp only [bst]
      sx_red
      repeat sx_step
      exact hok _ _ _ hR hG (fun _ => ⟨t30, fun _ => hK⟩)
  simp only [ts, adm_cmp_one, ne_eq, not_true_eq_false, ite_false]
  repeat sx_step
  -- get(w + 1088, 21, a, w)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_arg0 hG hj1, hsnd, ag_z hG, hz] at hW
  replace hG := adm_ag hG hF (by decide)
  replace v1056 : W m4 (M.wb + 1056) = S.get (17, 0, 0) := (adm_Wo hF (by decide) (by decide)).trans v1056
  replace v1088 : W m4 (M.wb + 1088) = S.get (21, snd, 0) := hW
  clear hF hW
  sx_step
  -- lr_set(w + 1120, 1, 0, 0, 0)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m5, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := adm_rel H hR hF (by decide)
  replace hG := adm_agf hG hF (by decide)
  replace v1056 : W m5 (M.wb + 1056) = S.get (17, 0, 0) := (adm_Wf hF (by decide)).trans v1056
  replace v1088 : W m5 (M.wb + 1088) = S.get (21, snd, 0) := (adm_Wf hF (by decide)).trans v1088
  replace v1120 : W m5 (M.wb + 1120) = 1 := by simpa using hW
  clear hF hW
  -- if lr_cmp(w + 1088, w + 1120) == 1
  sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1088, v1120]
  by_cases t21 : S.get (21, snd, 0) = 1
  case neg =>
    simp only [t21, adm_cmp_one, ite_false]
    repeat sx_step
    exact hok _ _ _ hR hG (fun _ => ⟨t30, fun h => absurd (h.resolve_left (fun n => n ts)) t21⟩)
  simp only [t21, adm_cmp_one, ite_true]
  sx_step
  sx_step
  sx_step
  refine chainA_spec M H hA σ S m0 m5 _ _ snd _ hR hG hz hsnd v1056 hdep _ ?_ ?_
  · intro m' cr cv hR hG hK
    simp only [bst]
    sx_red
    exact hret _ _ _ hR hG (fun h => hK ((h t17).2 (Or.inr t21)))
  · intro m' cr cv hR hG hK
    simp only [bst]
    sx_red
    repeat sx_step
    exact hok _ _ _ hR hG (fun _ => ⟨t30, fun _ => hK⟩)

set_option maxHeartbeats 4000000 in
theorem adminB1_spec {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) (hA : Args M a.toNat)
    (σ : State) (S : Ledger.Store) (m0 m : Mem) (cv0 : Word) (cr0 : Bool) (snd : Nat)
    (hR : H.Rel m S) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m0 m) (hz : W m0 M.wb = 0) (hsnd : W m0 a.toNat = snd)
    (hdep : σ.depth + 6 ≤ maxDepth) (rest : List Stmt) (Q : Post Flow)
    (hret : ∀ m' cr cv, H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m0 m' → ¬ AdminOK1 S snd →
      Q (.ok (.ret 1)) (bst σ M.w a cv m' cr))
    (hok : ∀ m' cr cv, H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m0 m' → AdminOK1 S snd →
      Wp E (.stmts rest) (bst σ M.w a cv m' cr) Q) :
    Wp E (.stmts (adminB1 ++ rest)) (bst σ M.w a cv0 m cr0) Q := by
  have hw := M.w_toNat
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1344 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  simp only [adminB1, adminB, g0_tlg_account_keychain_set_allowed_calls, List.drop, List.take, List.cons_append,
    List.nil_append, bst]
  repeat sx_step
  -- get(w + 1056, 17, w, w)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_z hG, hz] at hW
  replace hG := adm_ag hG hF (by decide)
  replace v1056 : W m2 (M.wb + 1056) = S.get (17, 0, 0) := hW
  clear hF hW
  -- if lr_cmp(w + 1056, w) != 1
  sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1056, ag_z hG, hz]
  by_cases t17 : S.get (17, 0, 0) = 0
  case pos =>
    simp only [t17, adm_cmp_one, ne_eq, not_true_eq_false, ite_false]
    repeat sx_step
    exact hok _ _ _ hR hG (fun h => absurd t17 h)
  simp only [t17, adm_cmp_one, ne_eq, not_false_eq_true, ite_true]
  repeat sx_step
  -- get(w + 1088, 30, w, w)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_z hG, hz] at hW
  replace hG := adm_ag hG hF (by decide)
  replace v1056 : W m3 (M.wb + 1056) = S.get (17, 0, 0) := (adm_Wo hF (by decide) (by decide)).trans v1056
  replace v1088 : W m3 (M.wb + 1088) = S.get (30, 0, 0) := hW
  clear hF hW
  -- if lr_cmp(w + 1088, w) == 1
  sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1088, ag_z hG, hz]
  by_cases t30 : S.get (30, 0, 0) = 0
  case neg =>
    simp only [t30, adm_cmp_one, ite_false]
    repeat sx_step
    exact hret _ _ _ hR hG (fun h => t30 (h t17).1)
  simp only [t30, adm_cmp_one, ite_true]
  repeat sx_step
  -- if lr_cmp(w + 1056, a) != 1
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1056, ag_arg0 hG hj1, hsnd]
  by_cases ts : S.get (17, 0, 0) = snd
  case neg =>
    simp only [ts, adm_cmp_one, ne_eq, not_false_eq_true, ite_true]
    sx_step
    sx_step
    sx_step
    refine chainB_spec M H hA σ S m0 m3 _ _ snd _ hR hG hz hsnd v1056 hdep _ ?_ ?_
    · intro m' cr cv hR hG hK
      simp only [bst]
      sx_red
      exact hret _ _ _ hR hG (fun h => hK ((h t17).2 (Or.inl ts)))
    · intro m' cr cv hR hG hK
      simp only [bst]
      sx_red
      repeat sx_step
      exact hok _ _ _ hR hG (fun _ => ⟨t30, fun _ => hK⟩)
  simp only [ts, adm_cmp_one, ne_eq, not_true_eq_false, ite_false]
  repeat sx_step
  -- get(w + 1088, 21, a, w)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_arg0 hG hj1, hsnd, ag_z hG, hz] at hW
  replace hG := adm_ag hG hF (by decide)
  replace v1056 : W m4 (M.wb + 1056) = S.get (17, 0, 0) := (adm_Wo hF (by decide) (by decide)).trans v1056
  replace v1088 : W m4 (M.wb + 1088) = S.get (21, snd, 0) := hW
  clear hF hW
  sx_step
  -- lr_set(w + 1120, 1, 0, 0, 0)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m5, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := adm_rel H hR hF (by decide)
  replace hG := adm_agf hG hF (by decide)
  replace v1056 : W m5 (M.wb + 1056) = S.get (17, 0, 0) := (adm_Wf hF (by decide)).trans v1056
  replace v1088 : W m5 (M.wb + 1088) = S.get (21, snd, 0) := (adm_Wf hF (by decide)).trans v1088
  replace v1120 : W m5 (M.wb + 1120) = 1 := by simpa using hW
  clear hF hW
  -- if lr_cmp(w + 1088, w + 1120) == 1
  sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1088, v1120]
  by_cases t21 : S.get (21, snd, 0) = 1
  case neg =>
    simp only [t21, adm_cmp_one, ite_false]
    repeat sx_step
    exact hok _ _ _ hR hG (fun _ => ⟨t30, fun h => absurd (h.resolve_left (fun n => n ts)) t21⟩)
  simp only [t21, adm_cmp_one, ite_true]
  sx_step
  sx_step
  sx_step
  refine chainA_spec M H hA σ S m0 m5 _ _ snd _ hR hG hz hsnd v1056 hdep _ ?_ ?_
  · intro m' cr cv hR hG hK
    simp only [bst]
    sx_red
    exact hret _ _ _ hR hG (fun h => hK ((h t17).2 (Or.inr t21)))
  · intro m' cr cv hR hG hK
    simp only [bst]
    sx_red
    repeat sx_step
    exact hok _ _ _ hR hG (fun _ => ⟨t30, fun _ => hK⟩)

/-- The admin block of variant A: from a state related to S, it returns 1 when the check fails
and otherwise runs the rest; the continuations get a memory related to S and agreeing with m0
outside the let-locals and scratch. -/
theorem adminA_spec {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) (hA : Args M a.toNat)
    (σ : State) (S : Ledger.Store) (m0 m : Mem) (cv0 : Word) (cr0 : Bool) (snd : Nat)
    (hR : H.Rel m S) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m0 m) (hz : W m0 M.wb = 0) (hsnd : W m0 a.toNat = snd)
    (hdep : σ.depth + 6 ≤ maxDepth) (rest : List Stmt) (Q : Post Flow)
    (hret : ∀ m' cr cv, H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m0 m' → ¬ AdminOK S snd →
      Q (.ok (.ret 1)) (bst σ M.w a cv m' cr))
    (hok : ∀ m' cr cv, H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m0 m' → AdminOK S snd →
      Wp E (.stmts rest) (bst σ M.w a cv m' cr) Q) :
    Wp E (.stmts (adminA ++ rest)) (bst σ M.w a cv0 m cr0) Q := by
  rw [adminA_split, List.append_assoc]
  refine adminA1_spec M H hA σ S m0 m cv0 cr0 snd hR hG hz hsnd hdep _ Q
    (fun m' cr cv hR' hG' h1 => hret m' cr cv hR' hG' (fun h => h1 h.1)) ?_
  intro m1 cr1 cv1 hR1 hG1 h1
  exact admin2_spec M H hA σ S m0 m1 cv1 cr1 snd hR1 hG1 hz hsnd hdep rest Q
    (fun m' cr cv hR' hG' h2 => hret m' cr cv hR' hG' (fun h => h2 h.2))
    (fun m' cr cv hR' hG' h2 => hok m' cr cv hR' hG' ⟨h1, h2⟩)

/-- The same for variant B. -/
theorem adminB_spec {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) (hA : Args M a.toNat)
    (σ : State) (S : Ledger.Store) (m0 m : Mem) (cv0 : Word) (cr0 : Bool) (snd : Nat)
    (hR : H.Rel m S) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m0 m) (hz : W m0 M.wb = 0) (hsnd : W m0 a.toNat = snd)
    (hdep : σ.depth + 6 ≤ maxDepth) (rest : List Stmt) (Q : Post Flow)
    (hret : ∀ m' cr cv, H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m0 m' → ¬ AdminOK S snd →
      Q (.ok (.ret 1)) (bst σ M.w a cv m' cr))
    (hok : ∀ m' cr cv, H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m0 m' → AdminOK S snd →
      Wp E (.stmts rest) (bst σ M.w a cv m' cr) Q) :
    Wp E (.stmts (adminB ++ rest)) (bst σ M.w a cv0 m cr0) Q := by
  rw [adminB_split, List.append_assoc]
  refine adminB1_spec M H hA σ S m0 m cv0 cr0 snd hR hG hz hsnd hdep _ Q
    (fun m' cr cv hR' hG' h1 => hret m' cr cv hR' hG' (fun h => h1 h.1)) ?_
  intro m1 cr1 cv1 hR1 hG1 h1
  exact admin2_spec M H hA σ S m0 m1 cv1 cr1 snd hR1 hG1 hz hsnd hdep rest Q
    (fun m' cr cv hR' hG' h2 => hret m' cr cv hR' hG' (fun h => h2 h.2))
    (fun m' cr cv hR' hG' h2 => hok m' cr cv hR' hG' ⟨h1, h2⟩)

theorem admin_ret {E : Env} {O : Nat → Prop} {H : Host E O} {σ : State} {S : Ledger.Store} {o : Ledger.Op}
    {rest : List Ledger.Stmt} (hb : o.body = adminL ++ rest) {args : Nat → Nat} {arrs : Nat → List Nat}
    {w a cv : Word} {m : Mem} {cr : Bool} (hR : H.Rel m S) (hn : ¬ AdminOK S (args 0)) :
    Post.leave σ (OpPost H σ S (Ledger.runOp Ledger.Specs.account_keychain o args arrs S)) (.ok (.ret 1))
      (bst σ w a cv m cr) := by
  rw [Post.leave_ok, runOp_admin_rev hb _ _ _ hn]
  exact ⟨1, m, cr, rfl, rfl, rfl, hR⟩

end Gen0.AK

/-
  np_t20_consume(tok, owner20, spender20, amount), transferFrom's allowance
  spend, proved from source against the host contracts (Glue/Host.lean):
  with A the allowance cell's value and AMT the word at amount, it returns
  Ok only when AMT <= A, and then the store is A's cell spent by AMT unless
  A is 2^256 - 1; when AMT > A it returns a status other than Ok.
-/
import Glue.Host

set_option linter.unusedSimpArgs false
set_option linter.unusedVariables false

namespace Glue
open Tl0 Gen0

/-- The words np_t20_consume relies on: the amount's and its scratch words aw (np_tw(0)), k (np_tb(5)) and v (np_tb(6)). -/
def Cw {E : Env} (C : Cx E) (amt : Nat) (x : Nat) : Prop :=
  (amt ≤ x ∧ x < amt + 32) ∨ (C.tw' 0 ≤ x ∧ x < C.tw' 0 + 32) ∨ (C.tb' 5 ≤ x ∧ x < C.tb' 5 + 32) ∨
    (C.tb' 6 ≤ x ∧ x < C.tb' 6 + 32)

theorem beN_congr {m m' : Mem} {p : Nat} : ∀ n, (∀ x, p ≤ x → x < p + n → m' x = m x) → beN m' p n = beN m p n
  | 0, _ => rfl
  | n + 1, h => by
    rw [beN, beN, beN_congr n (fun x h1 h2 => h x h1 (by omega)), h (p + n) (by omega) (by omega)]

theorem bool_dec_ne {p : Prop} [Decidable p] (h : p) : ¬ Tl0.bool (decide p) = 0 := by
  rw [decide_eq_true h]; decide
theorem bool_dec_eq {p : Prop} [Decidable p] (h : ¬ p) : Tl0.bool (decide p) = 0 := by
  rw [decide_eq_false h]; decide

/-- The store after the spend: the cell less amt, unless it holds 2^256 - 1. -/
def spent (S : Ledger.Store) (c : Ledger.Cell) (amt : Nat) : Ledger.Store :=
  if S.get c = 2 ^ 256 - 1 then S else S.set c (S.get c - amt)

set_option maxHeartbeats 8000000 in
/-- np_t20_consume(tok, owner20, spender20, amount), for every host meeting the contracts: it returns a
status r; with A the store's allowance[owner][spender] (owner, spender the 20-byte addresses at owner20,
spender20) and AMT the word at amount, r is Ok only when AMT <= A, and then the store is `spent` (A less
AMT, or unchanged when A = 2^256 - 1); r is not Ok when AMT > A. -/
theorem consume_spec {E : Env} (C : Cx E) {amount : Word} (H : Hosts E (Cw C amount.toNat)) (s : State)
    (S : Ledger.Store) (tok o20 sp20 : Word) (hR : H.Rel tok s.mem S) (ha : InData E amount.toNat 32)
    (h0 : amount.toNat + 32 ≤ C.tw' 0 ∨ C.tw' 0 + 32 ≤ amount.toNat)
    (h5 : amount.toNat + 32 ≤ C.tb' 5 ∨ C.tb' 5 + 32 ≤ amount.toNat)
    (h6 : amount.toNat + 32 ≤ C.tb' 6 ∨ C.tb' 6 + 32 ≤ amount.toNat)
    (hdep : s.depth + 5 ≤ maxDepth) :
    Wp E (.call "np_t20_consume" [tok, o20, sp20, amount]) s (fun out τ => ∃ r, out = .ok r ∧
      ∃ m, τ = { s with mem := m } ∧
      (r = 0 → W s.mem amount.toNat ≤ S.get (allowCell (beN s.mem o20.toNat 20) (beN s.mem sp20.toNat 20)) ∧
        H.Rel tok m (spent S (allowCell (beN s.mem o20.toNat 20) (beN s.mem sp20.toNat 20)) (W s.mem amount.toNat))) ∧
      (S.get (allowCell (beN s.mem o20.toNat 20) (beN s.mem sp20.toNat 20)) < W s.mem amount.toNat → r ≠ 0)) := by
  have hw := C.wD
  have hb := C.bD
  have iK : InData E (C.tb' 5) 32 := by simp only [InData, Cx.tb'] at *; omega
  have iV : InData E (C.tb' 6) 32 := by simp only [InData, Cx.tb'] at *; omega
  have iW : InData E (C.tw' 0) 32 := by simp only [InData, Cx.tw'] at *; omega
  have ha' := ha
  obtain ⟨ha1, ha2, ha3⟩ := ha'
  have hwb := C.wbDisj
  have ew : C.tw' 0 = C.wI.addr := by simp [Cx.tw']
  have e5 : C.tb' 5 = C.bI.addr + 2048 + 160 := by simp [Cx.tb']
  have e6 : C.tb' 6 = C.bI.addr + 2048 + 192 := by simp [Cx.tb']
  have hbI := C.bD
  have hwI := C.wD
  obtain ⟨hb1, hb2, hb3⟩ := hbI
  obtain ⟨hw1, hw2, hw3⟩ := hwI
  apply sx_call C.consume rfl (by omega)
  simp only [gl_np_t20_consume]
  -- k = np_tb(5)
  apply sx_decl_call'; gx_red
  refine (tb_spec C _ 5#64 (by decide) (by first | omega | (dsimp only; omega) | (simp only [State.enter, gl_np_t20_consume, List.length_cons, List.length_nil] at *; omega))).mono ?_
  rintro o τ ⟨kv, rfl, hkv, rfl⟩
  gx_red
  -- np_allow_slot(k, owner20, spender20)
  apply sx_expr_call'; gx_red
  refine (H.allowSlot _ tok S kv o20 sp20 (by exact hR) (by rw [hkv]; exact iK) (by first | omega | (dsimp only; omega) | (simp only [State.enter, gl_np_t20_consume, List.length_cons, List.length_nil] at *; omega))).mono ?_
  rintro o τ ⟨⟨r1, rfl⟩, m1, rfl, hR1, hK1, hF1⟩
  gx_red
  simp only [BitVec.reduceToNat] at hkv
  dsimp only at hK1 hF1
  -- v = np_tb(6)
  apply sx_decl_call'; gx_red
  refine (tb_spec C _ 6#64 (by decide) (by first | omega | (dsimp only; omega) | (simp only [State.enter, gl_np_t20_consume, List.length_cons, List.length_nil] at *; omega))).mono ?_
  rintro o τ ⟨vv, rfl, hvv, rfl⟩
  gx_red
  simp only [BitVec.reduceToNat] at hvv
  -- r = np_sload(tok, k, v)
  apply sx_decl_call'; gx_red
  refine (H.sload _ S tok kv vv _ _ (by exact hR1) (by exact hK1) (by rw [hvv]; exact iV) (by first | omega | (dsimp only; omega) | (simp only [State.enter, gl_np_t20_consume, List.length_cons, List.length_nil] at *; omega))).mono ?_
  rintro o τ ⟨r, rfl, m2, rfl, h2⟩
  gx_red
  -- if r != Ok
  apply sx_ite'; gx_red
  by_cases hr : r = 0
  case neg =>
    have hr' : ¬ Tl0.bool (r != 0#64) = 0 := by rw [bool_eq_zero]; simpa using hr
    rw [ite_cond_eq_true _ _ (eq_true hr')]
    gx_step
    exact ⟨r, rfl, _, rfl, fun h => absurd h hr, fun _ => hr⟩
  subst hr
  obtain ⟨hR2, hv2, hF2⟩ := h2 rfl
  rw [if_neg (by decide)]
  apply sx_nil; gx_red
  -- aw = np_tw(0)
  apply sx_decl_call'; gx_red
  refine (tw_spec C _ 0#64 (by decide) (by first | omega | (dsimp only; omega) | (simp only [State.enter, gl_np_t20_consume, List.length_cons, List.length_nil] at *; omega))).mono ?_
  rintro o τ ⟨awv, rfl, hawv, rfl⟩
  gx_red
  simp only [BitVec.reduceToNat] at hawv
  -- w_from_be(aw, v, 0, 32)
  apply sx_expr_call'; gx_red
  refine (from_be32_spec C _ awv vv (by rw [hawv]; exact iW) (by rw [hvv]; exact iV) (by first | omega | (dsimp only; omega) | (simp only [State.enter, gl_np_t20_consume, List.length_cons, List.length_nil] at *; omega))).mono ?_
  rintro o τ ⟨rfl, m3, rfl, hW3, hF3⟩
  gx_red
  -- if w_gt(amount, aw)
  apply sx_ite_cv'; gx_red
  refine (gt_spec C _ amount awv ha (by rw [hawv]; exact iW) (by first | omega | (dsimp only; omega) | (simp only [State.enter, gl_np_t20_consume, List.length_cons, List.length_nil] at *; omega))).mono ?_
  rintro o τ ⟨rfl, rfl⟩
  gx_red
  dsimp only at hW3 hF3 hF2 hv2
  have iW' : InData E awv.toNat 32 := by rw [hawv]; exact iW
  have iV' : InData E vv.toNat 32 := by rw [hvv]; exact iV
  have cA : ∀ x, amount.toNat ≤ x → x < amount.toNat + 32 → Cw C amount.toNat x := fun x h1 h2 => Or.inl ⟨h1, h2⟩
  have cK : ∀ x, kv.toNat ≤ x → x < kv.toNat + 32 → Cw C amount.toNat x :=
    fun x h1 h2 => Or.inr (Or.inr (Or.inl ⟨by omega, by omega⟩))
  have hA : W m3 awv.toNat = S.get (allowCell (beN s.mem o20.toNat 20) (beN s.mem sp20.toNat 20)) := by
    rw [hW3]; exact hv2
  have hM : W m3 amount.toNat = W s.mem amount.toNat := W_congr fun x h1 h2 => by
    rw [hF3 x (by omega), hF2 x (cA x h1 h2) (by omega), hF1 x (cA x h1 h2) (by omega)]
  have hAlt := W_lt m3 awv.toNat
  rw [hA] at hAlt
  rw [hA, hM]
  by_cases hg : S.get (allowCell (beN s.mem o20.toNat 20) (beN s.mem sp20.toNat 20)) < W s.mem amount.toNat
  · rw [decide_eq_true hg, if_pos (by decide)]
    apply sx_ret_call'; gx_red
    refine (H.rev _ _ (by first | omega | (dsimp only; omega) | (simp only [State.enter, gl_np_t20_consume, List.length_cons, List.length_nil] at *; omega))).mono ?_
    rintro o τ ⟨r, rfl, hr, m, rfl⟩
    gx_red
    exact ⟨r, rfl, _, rfl, fun h => absurd h hr, fun _ => hr⟩
  rw [decide_eq_false hg, if_neg (by decide)]
  apply sx_nil; gx_red
  -- if hd_is_max32(v)
  apply sx_ite_cv'; gx_red
  refine (max32_spec C _ vv iV' (by first | omega | (dsimp only; omega) | (simp only [State.enter, gl_np_t20_consume, List.length_cons, List.length_nil] at *; omega))).mono ?_
  rintro o τ ⟨rfl, rfl⟩
  gx_red
  have hV3 : beN m3 vv.toNat 32 = S.get (allowCell (beN s.mem o20.toNat 20) (beN s.mem sp20.toNat 20)) := by
    rw [beN_congr 32 (fun x h1 h2 => hF3 x (by omega))]; exact hv2
  rw [hV3]
  by_cases hmx : S.get (allowCell (beN s.mem o20.toNat 20) (beN s.mem sp20.toNat 20)) = 2 ^ 256 - 1
  · rw [decide_eq_true hmx, if_pos (by decide)]
    gx_step
    exact ⟨0, rfl, _, rfl, fun _ => ⟨by omega, by
      rw [spent, if_pos hmx]
      exact H.frame _ _ _ _ hR2 (fun x hx => hF3 x (by simp only [Cw] at hx; omega))⟩, fun h => absurd h hg⟩
  rw [decide_eq_false hmx, if_neg (by decide)]
  apply sx_nil; gx_red
  -- w_sub(aw, aw, amount)
  apply sx_expr_call'; gx_red
  refine (sub_spec C _ awv awv amount iW' iW' ha (by first | omega | (dsimp only; omega) | (simp only [State.enter, gl_np_t20_consume, List.length_cons, List.length_nil] at *; omega))).mono ?_
  rintro o τ ⟨rfl, m4, rfl, hW4, hF4⟩
  gx_red
  -- w_to_be(v, 0, aw)
  apply sx_expr_call'; gx_red
  refine (to_be_spec C _ vv 0#64 awv (by rw [BitVec.add_zero]; exact iV') iW' (by first | omega | (dsimp only; omega) | (simp only [State.enter, gl_np_t20_consume, List.length_cons, List.length_nil] at *; omega))).mono ?_
  rintro o τ ⟨rfl, m5, rfl, hB5, hF5⟩
  gx_red
  dsimp only at hW4 hF4 hB5 hF5
  rw [BitVec.add_zero] at hB5 hF5
  have hR5 : H.Rel tok m5 S :=
    H.frame _ _ _ _ (H.frame _ _ _ _ (H.frame _ _ _ _ hR2 (fun x hx => hF3 x (by simp only [Cw] at hx; omega)))
      (fun x hx => hF4 x (by simp only [Cw] at hx; omega))) (fun x hx => hF5 x (by simp only [Cw] at hx; omega))
  have hK5 : H.Key m5 kv.toNat (beN s.mem o20.toNat 20) (beN s.mem sp20.toNat 20) :=
    H.key_frame _ _ _ _ _ hK1 (fun x h1 h2 => by
      rw [hF5 x (by omega), hF4 x (by omega), hF3 x (by omega), hF2 x (cK x h1 h2) (by omega)])
  have hV5 : beN m5 vv.toNat 32 = S.get (allowCell (beN s.mem o20.toNat 20) (beN s.mem sp20.toNat 20)) - W s.mem amount.toNat := by
    rw [hB5, hW4, hA, hM]; omega
  -- return np_sstore(tok, k, v)
  apply sx_ret_call'; gx_red
  refine (H.sstore _ S tok kv vv _ _ (by exact hR5) (by exact hK5) (by first | omega | (dsimp only; omega) | (simp only [State.enter, gl_np_t20_consume, List.length_cons, List.length_nil] at *; omega))).mono ?_
  rintro o τ ⟨r, rfl, m6, rfl, h6'⟩
  gx_red
  refine ⟨r, rfl, _, rfl, fun hr => ⟨by omega, ?_⟩, fun h => absurd h hg⟩
  rw [spent, if_neg hmx]
  have := h6' hr
  dsimp only at this
  rwa [hV5] at this

end Glue

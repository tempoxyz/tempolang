/-
  gen0's account_keychain authorize_key and authorize_key_with_witness refine their ledger ops.
  After the admin check (Gen0/AK/Admin.lean) each op is the key checks (midC, both
  signature-type branches, then postC), for the witness op the witness check (wC), and the five
  writes (tailC); the ledger side is AuthorizeRun.lean's closed forms. The check blocks are
  AuthorizeBlk.lean's.
-/
import Gen0.AK.AuthorizeBlk
import Gen0.AK.AuthorizeRun

set_option linter.unusedSimpArgs false

namespace Gen0.AK
open Tl0

/-- a + k -/
def ea (k : Nat) : Expr := .bin .add (.var "a") (.num (BitVec.ofNat 64 k))

/-- The checks when the signature type is CONFIGURABLE_ACCOUNT. -/
def tT : List Stmt :=
  bNe (ea 32) (.var "a") 2#64 ++ (bGet1 20 (ea 32) (.var "w") 2#64 ++ (bGt 25 (.var "w") (.var "w") (ea 96) 4#64 ++
    (bGet0p 6 (.var "a") (ea 32) 5#64 ++ (bGetB0 8 (.var "a") (ea 32) 6#64 ++ []))))

/-- The checks otherwise. -/
def tF : List Stmt :=
  bGt 25 (.var "w") (.var "w") (ea 96) 4#64 ++ (bGet0 6 (.var "a") (ea 32) 5#64 ++
    (bGetB0 8 (.var "a") (ea 32) 6#64 ++ (bGet0 21 (ea 32) (.var "w") 7#64 ++ (bLe3 (ea 64) 7#64 ++ []))))

/-- The key checks after the admin block. -/
def midC (rest : List Stmt) : List Stmt :=
  bGet0 19 (.var "a") (.var "w") 2#64 ++ (bNe (ea 32) (.var "w") 3#64 ++ (bSig (ea 64) tT tF ++ rest))

/-- The whole-array verdicts. -/
def postC (rest : List Stmt) : List Stmt :=
  bGet0 22 (.var "w") (.var "w") 8#64 ++ (bGet0 23 (.var "w") (.var "w") 9#64 ++ rest)

/-- The witness check. -/
def wC (rest : List Stmt) : List Stmt := bGetB0 16 (.var "a") (ea 160) 10#64 ++ rest

/-- The five writes and the return. -/
def tailC : List Stmt :=
  [.expr (.call "tlg_account_keychain_put" [.num 5#64, .var "a", ea 32, ea 64]),
   .expr (.call "tlg_account_keychain_put" [.num 6#64, .var "a", ea 32, ea 96]),
   .assign "c" (.num 0#64),
   .ite (.bin .ne (.call "lr_cmp" [ea 128, .var "w"]) (.num 1#64)) [.assign "c" (.num 1#64)] [],
   .ite (.bin .eq (.var "c") (.num 1#64))
     [.expr (.call "lr_set" [eW 1056, .num 1#64, .num 0#64, .num 0#64, .num 0#64]),
      .expr (.call "tlg_account_keychain_put" [.num 7#64, .var "a", ea 32, eW 1056])]
     [.expr (.call "tlg_account_keychain_put" [.num 7#64, .var "a", ea 32, .var "w"])],
   .expr (.call "tlg_account_keychain_put" [.num 8#64, .var "a", ea 32, .var "w"]),
   .expr (.call "tlg_account_keychain_put" [.num 9#64, .var "a", ea 32, .var "w"]),
   .ret (some (.num 0#64))]

theorem restA_authorize_key_eq : restA_authorize_key = midC (postC tailC) := rfl
theorem restA_authorize_key_with_witness_eq : restA_authorize_key_with_witness = midC (postC (wC tailC)) := rfl

theorem nne {x y : Nat} (h : x = y) : ¬ x ≠ y := fun h' => h' h

theorem ak_if_pos {c : Prop} [Decidable c] (h : c) {α : Sort _} (x y : α) : (if c then x else y) = x := by
  simp only [h, ite_true]
theorem ak_if_neg {c : Prop} [Decidable c] (h : ¬ c) {α : Sort _} (x y : α) : (if c then x else y) = y := by
  simp only [h, ite_false]

/-- A revert's return, as the op's OpPost sees it. -/
theorem leave_rev {E : Env} {O : Nat → Prop} {H : Host E O} {σ : State} {S : Ledger.Store}
    {r : Ledger.Outcome × Ledger.Store} (nm : String) {n : Word} {w a cv : Word} {m : Mem} {cr : Bool}
    (hr : r = rv nm S) (he : errCode nm = some n) (hR : H.Rel m S) :
    Post.leave σ (OpPost H σ S r) (.ok (.ret n)) (bst σ w a cv m cr) := by
  subst hr
  exact ⟨n, m, cr, rfl, rfl, he, hR⟩

theorem post_spec {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State}
    {S : Ledger.Store} {m1 m : Mem} {cv : Word} {cr : Bool}
    (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth)
    (hR : H.Rel m S) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    {rest : List Stmt} {K r : Ledger.Outcome × Ledger.Store} (hr : r = postRun S K)
    (hK : ∀ m' cr', H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' → r = K →
      Wp E (.stmts rest) (bst σ M.w a 1 m' cr') (Post.leave σ (OpPost H σ S r))) :
    Wp E (.stmts (postC rest)) (bst σ M.w a cv m cr) (Post.leave σ (OpPost H σ S r)) := by
  have kw := keyW_w M a m1 hA z1
  have ew := keyE_w E σ M.w a
  unfold postC
  refine blk_get0 M H hA z1 hdep hR hG 22 (by decide) 8#64 ew ew kw kw ?_ ?_
  · intro h m' cr' hR' _
    exact leave_rev "InvalidSpendingLimit" (by rw [hr, postRun, ak_if_pos h]) rfl hR'
  intro h m2 cr2 hR2 hG2
  refine blk_get0 M H hA z1 hdep hR2 hG2 23 (by decide) 9#64 ew ew kw kw ?_ ?_
  · intro h2 m' cr' hR' _
    exact leave_rev "InvalidCallScope" (by rw [hr, postRun, ak_if_neg (nne h), ak_if_pos h2]) rfl hR'
  intro h2 m' cr' hR' hG'
  exact hK m' cr' hR' hG' (by rw [hr, postRun, ak_if_neg (nne h), ak_if_neg (nne h2)])

theorem w_spec {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State}
    {S : Ledger.Store} {m1 m : Mem} {cv : Word} {cr : Bool}
    (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth)
    (hR : H.Rel m S) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) {args : Nat → Nat}
    (hx0 : W m1 a.toNat = args 0) (hx5 : W m1 (a.toNat + 160) = args 5)
    {rest : List Stmt} {K r : Ledger.Outcome × Ledger.Store} (hr : r = wRun S args K)
    (hK : ∀ m' cr', H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' → r = K →
      Wp E (.stmts rest) (bst σ M.w a 1 m' cr') (Post.leave σ (OpPost H σ S r))) :
    Wp E (.stmts (wC rest)) (bst σ M.w a cv m cr) (Post.leave σ (OpPost H σ S r)) := by
  obtain ⟨⟨ha1, ha2, ha3⟩, _, _⟩ := id hA
  have ka : KeyW M a m1 a (args 0) := hx0 ▸ keyW_a M a m1 hA
  have k160 : KeyW M a m1 (a + BitVec.ofNat 64 160) (args 5) := hx5 ▸ keyW_ao M a m1 hA 160 (by decide)
  have eA := keyE_a E σ M.w a
  have e160 := keyE_ao E σ M.w a 160 (by omega) (by decide)
  unfold wC
  refine blk_getB0 M H hA z1 hdep hR hG 16 (by decide) 10#64 eA e160 ka k160 ?_ ?_
  · intro h m' cr' hR' _
    exact leave_rev "KeyAuthorizationWitnessAlreadyBurned" (by rw [hr, wRun, ak_if_pos h]) rfl hR'
  intro h m' cr' hR' hG'
  exact hK m' cr' hR' hG' (by rw [hr, wRun, ak_if_neg (nne h)])

set_option maxHeartbeats 2000000 in
theorem mid_spec {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State}
    {S : Ledger.Store} {m1 m : Mem} {cv : Word} {cr : Bool}
    (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth)
    (hR : H.Rel m S) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) {args : Nat → Nat}
    (hx0 : W m1 a.toNat = args 0) (hx1 : W m1 (a.toNat + 32) = args 1) (hx2 : W m1 (a.toNat + 64) = args 2)
    (hx3 : W m1 (a.toNat + 96) = args 3)
    {rest : List Stmt} {K r : Ledger.Outcome × Ledger.Store} (hr : r = midRun S args K)
    (hK : ∀ m' cr', H.Rel m' S → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' → r = K →
      Wp E (.stmts rest) (bst σ M.w a 1 m' cr') (Post.leave σ (OpPost H σ S r))) :
    Wp E (.stmts (midC (postC rest))) (bst σ M.w a cv m cr) (Post.leave σ (OpPost H σ S r)) := by
  obtain ⟨⟨ha1, ha2, ha3⟩, _, _⟩ := id hA
  have kw := keyW_w M a m1 hA z1
  have ka : KeyW M a m1 a (args 0) := hx0 ▸ keyW_a M a m1 hA
  have k32 : KeyW M a m1 (a + BitVec.ofNat 64 32) (args 1) := hx1 ▸ keyW_ao M a m1 hA 32 (by decide)
  have k64 : KeyW M a m1 (a + BitVec.ofNat 64 64) (args 2) := hx2 ▸ keyW_ao M a m1 hA 64 (by decide)
  have k96 : KeyW M a m1 (a + BitVec.ofNat 64 96) (args 3) := hx3 ▸ keyW_ao M a m1 hA 96 (by decide)
  have ew := keyE_w E σ M.w a
  have eA := keyE_a E σ M.w a
  have e32 := keyE_ao E σ M.w a 32 (by omega) (by decide)
  have e64 := keyE_ao E σ M.w a 64 (by omega) (by decide)
  have e96 := keyE_ao E σ M.w a 96 (by omega) (by decide)
  unfold midC
  refine blk_get0 M H hA z1 hdep hR hG 19 (by decide) 2#64 eA ew ka kw ?_ ?_
  · intro h m' cr' hR' _
    exact leave_rev "InvalidKeyId" (by rw [hr, midRun, ak_if_pos h]) rfl hR'
  intro h1 m2 cr2 hR2 hG2
  refine blk_ne M H hA hdep hR2 hG2 3#64 e32 ew k32 kw ?_ ?_
  · intro h m' cr' hR' _
    exact leave_rev "ZeroPublicKey" (by rw [hr, midRun, ak_if_neg (nne h1), ak_if_pos h]) rfl hR'
  intro h2 m3 cr3 hR3 hG3
  refine blk_sig M H hA hdep hR3 hG3 e64 k64 ?_ ?_
  · intro h3 m4 cr4 hR4 hG4
    unfold tT
    refine blk_ne M H hA hdep hR4 hG4 2#64 e32 eA k32 ka ?_ ?_
    · intro h m' cr' hR' _
      exact scope_ret (leave_rev "InvalidKeyId" (by rw [hr, midRun, ak_if_neg (nne h1), ak_if_neg h2, ak_if_pos h3, ak_if_pos h]) rfl hR')
    intro h4 m5 cr5 hR5 hG5
    refine blk_get1 M H hA z1 hdep hR5 hG5 20 (by decide) 2#64 e32 ew k32 kw ?_ ?_
    · intro h m' cr' hR' _
      exact scope_ret (leave_rev "InvalidKeyId" (by rw [hr, midRun, ak_if_neg (nne h1), ak_if_neg h2, ak_if_pos h3, ak_if_neg h4, ak_if_pos h]) rfl hR')
    intro h5 m6 cr6 hR6 hG6
    refine blk_gt M H hA z1 hdep hR6 hG6 25 (by decide) 4#64 ew ew kw kw e96 k96 ?_ ?_
    · intro h m' cr' hR' _
      exact scope_ret (leave_rev "ExpiryInPast" (by rw [hr, midRun, ak_if_neg (nne h1), ak_if_neg h2, ak_if_pos h3, ak_if_neg h4, ak_if_neg (nne h5), ak_if_pos h]) rfl hR')
    intro h6 m7 cr7 hR7 hG7
    refine blk_get0p M H hA z1 hdep hR7 hG7 6 (by decide) 5#64 eA e32 ka k32 ?_ ?_
    · intro h m' cr' hR' _
      exact scope_ret (leave_rev "KeyAlreadyExists" (by rw [hr, midRun, ak_if_neg (nne h1), ak_if_neg h2, ak_if_pos h3, ak_if_neg h4, ak_if_neg (nne h5), ak_if_neg (not_not_intro h6), ak_if_pos h]) rfl hR')
    intro h7 m8 cr8 hR8 hG8
    refine blk_getB0 M H hA z1 hdep hR8 hG8 8 (by decide) 6#64 eA e32 ka k32 ?_ ?_
    · intro h m' cr' hR' _
      exact scope_ret (leave_rev "KeyAlreadyRevoked" (by rw [hr, midRun, ak_if_neg (nne h1), ak_if_neg h2, ak_if_pos h3, ak_if_neg h4, ak_if_neg (nne h5), ak_if_neg (not_not_intro h6), ak_if_neg (nne h7), ak_if_pos h]) rfl hR')
    intro h8 m' cr' hR' hG'
    exact scope_nil (post_spec M H hA z1 hdep hR' hG' (by rw [hr, midRun, ak_if_neg (nne h1), ak_if_neg h2, ak_if_pos h3, ak_if_neg h4, ak_if_neg (nne h5), ak_if_neg (not_not_intro h6), ak_if_neg (nne h7), ak_if_neg (nne h8)]) hK)
  · intro h3 m4 cr4 hR4 hG4
    unfold tF
    refine blk_gt M H hA z1 hdep hR4 hG4 25 (by decide) 4#64 ew ew kw kw e96 k96 ?_ ?_
    · intro h m' cr' hR' _
      exact scope_ret (leave_rev "ExpiryInPast" (by rw [hr, midRun, ak_if_neg (nne h1), ak_if_neg h2, ak_if_neg h3, ak_if_pos h]) rfl hR')
    intro h4 m5 cr5 hR5 hG5
    refine blk_get0 M H hA z1 hdep hR5 hG5 6 (by decide) 5#64 eA e32 ka k32 ?_ ?_
    · intro h m' cr' hR' _
      exact scope_ret (leave_rev "KeyAlreadyExists" (by rw [hr, midRun, ak_if_neg (nne h1), ak_if_neg h2, ak_if_neg h3, ak_if_neg (not_not_intro h4), ak_if_pos h]) rfl hR')
    intro h5 m6 cr6 hR6 hG6
    refine blk_getB0 M H hA z1 hdep hR6 hG6 8 (by decide) 6#64 eA e32 ka k32 ?_ ?_
    · intro h m' cr' hR' _
      exact scope_ret (leave_rev "KeyAlreadyRevoked" (by rw [hr, midRun, ak_if_neg (nne h1), ak_if_neg h2, ak_if_neg h3, ak_if_neg (not_not_intro h4), ak_if_neg (nne h5), ak_if_pos h]) rfl hR')
    intro h6 m7 cr7 hR7 hG7
    refine blk_get0 M H hA z1 hdep hR7 hG7 21 (by decide) 7#64 e32 ew k32 kw ?_ ?_
    · intro h m' cr' hR' _
      exact scope_ret (leave_rev "InvalidSignatureType" (by rw [hr, midRun, ak_if_neg (nne h1), ak_if_neg h2, ak_if_neg h3, ak_if_neg (not_not_intro h4), ak_if_neg (nne h5), ak_if_neg (nne h6), ak_if_pos h]) rfl hR')
    intro h7 m8 cr8 hR8 hG8
    refine blk_le3 M H hA hdep hR8 hG8 7#64 e64 k64 ?_ ?_
    · intro h m' cr' hR' _
      exact scope_ret (leave_rev "InvalidSignatureType" (by rw [hr, midRun, ak_if_neg (nne h1), ak_if_neg h2, ak_if_neg h3, ak_if_neg (not_not_intro h4), ak_if_neg (nne h5), ak_if_neg (nne h6), ak_if_neg (nne h7), ak_if_pos h]) rfl hR')
    intro h8 m' cr' hR' hG'
    exact scope_nil (post_spec M H hA z1 hdep hR' hG' (by rw [hr, midRun, ak_if_neg (nne h1), ak_if_neg h2, ak_if_neg h3, ak_if_neg (not_not_intro h4), ak_if_neg (nne h5), ak_if_neg (nne h6), ak_if_neg (nne h7), ak_if_neg (not_not_intro h8)]) hK)

set_option maxHeartbeats 2000000 in
theorem tail_spec {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State}
    {S : Ledger.Store} {m1 m : Mem} {cv : Word} {cr : Bool}
    (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth)
    (hR : H.Rel m S) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) {args : Nat → Nat}
    (hx0 : W m1 a.toNat = args 0) (hx1 : W m1 (a.toNat + 32) = args 1) (hx2 : W m1 (a.toNat + 64) = args 2)
    (hx3 : W m1 (a.toNat + 96) = args 3) (hx4 : W m1 (a.toNat + 128) = args 4)
    {r : Ledger.Outcome × Ledger.Store} (hr : r = (.ok, tailS S args)) :
    Wp E (.stmts tailC) (bst σ M.w a cv m cr) (Post.leave σ (OpPost H σ S r)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := id hA
  have hwd : InData E M.wb 1344 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1344 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  have x00 : W m a.toNat = args 0 := by rw [ag_arg0 hG hj1, hx0]
  have x10 : W m (a.toNat + 32) = args 1 := by rw [ag_arg hG hj1 32 (by decide), hx1]
  have x20 : W m (a.toNat + 64) = args 2 := by rw [ag_arg hG hj1 64 (by decide), hx2]
  simp only [bst, tailC, ea, eW]
  sx_step
  refine (H.put _ _ _ _ _ _ hR (by dsimp only; omega) ?_).mono ?_
  · intro hb; simp [BoolSt] at hb
  rintro o τ ⟨⟨_, rfl⟩, m2, c2, rfl, hR2, hF2⟩
  simp only [Post.bind_ok']
  g0_norm hR2
  rw [x00, x10, x20] at hR2
  have hG2 := Ag.keep hG hF2
  have x02 : W m2 a.toNat = args 0 := by rw [ag_arg0 hG2 hj1, hx0]
  have x12 : W m2 (a.toNat + 32) = args 1 := by rw [ag_arg hG2 hj1 32 (by decide), hx1]
  have xz2 : W m2 M.wb = 0 := by rw [ag_z hG2, z1]
  have x32 : W m2 (a.toNat + 96) = args 3 := by rw [ag_arg hG2 hj1 96 (by decide), hx3]
  sx_step
  refine (H.put _ _ _ _ _ _ hR2 (by dsimp only; omega) ?_).mono ?_
  · intro hb; simp [BoolSt] at hb
  rintro o τ ⟨⟨_, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [x02, x12, x32] at hR3
  have hG3 := Ag.keep hG2 hF3
  have x03 : W m3 a.toNat = args 0 := by rw [ag_arg0 hG3 hj1, hx0]
  have x13 : W m3 (a.toNat + 32) = args 1 := by rw [ag_arg hG3 hj1 32 (by decide), hx1]
  have xz3 : W m3 M.wb = 0 := by rw [ag_z hG3, z1]
  have x43 : W m3 (a.toNat + 128) = args 4 := by rw [ag_arg hG3 hj1 128 (by decide), hx4]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, x43, xz3, cmpCode_zero]
  by_cases h4 : args 4 = 0
  · simp only [h4, ite_true]
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR3 (by dsimp only; omega) ?_).mono ?_
    · intro _; dsimp only; rw [hw, xz3]; decide
    rintro o τ ⟨⟨_, rfl⟩, m4, c4, rfl, hR4, hF4⟩
    simp only [Post.bind_ok']
    g0_norm hR4
    rw [hw, x03, x13, xz3] at hR4
    have hG4 := Ag.keep hG3 hF4
    have x04 : W m4 a.toNat = args 0 := by rw [ag_arg0 hG4 hj1, hx0]
    have x14 : W m4 (a.toNat + 32) = args 1 := by rw [ag_arg hG4 hj1 32 (by decide), hx1]
    have xz4 : W m4 M.wb = 0 := by rw [ag_z hG4, z1]
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR4 (by dsimp only; omega) ?_).mono ?_
    · intro _; dsimp only; rw [hw, xz4]; decide
    rintro o τ ⟨⟨_, rfl⟩, m5, c5, rfl, hR5, hF5⟩
    simp only [Post.bind_ok']
    g0_norm hR5
    rw [hw, x04, x14, xz4] at hR5
    have hG5 := Ag.keep hG4 hF5
    have x05 : W m5 a.toNat = args 0 := by rw [ag_arg0 hG5 hj1, hx0]
    have x15 : W m5 (a.toNat + 32) = args 1 := by rw [ag_arg hG5 hj1 32 (by decide), hx1]
    have xz5 : W m5 M.wb = 0 := by rw [ag_z hG5, z1]
    sx_step
    refine (H.put _ _ _ _ _ _ hR5 (by dsimp only; omega) ?_).mono ?_
    · intro _; dsimp only; rw [hw, xz5]; decide
    rintro o τ ⟨⟨_, rfl⟩, m6, c6, rfl, hR6, hF6⟩
    simp only [Post.bind_ok']
    g0_norm hR6
    rw [hw, x05, x15, xz5] at hR6
    repeat sx_step
    refine ⟨0, _, _, rfl, rfl, ?_⟩
    rw [hr]
    refine ⟨rfl, ?_⟩
    simpa [tailS, h4] using hR6
  · simp only [h4, ite_false]
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, m7, c7, rfl, hW7, hF7⟩
    simp only [Post.bind_ok']
    g0_norm hW7
    g0_norm hF7
    rw [hw] at hW7 hF7
    have hR7 := H.frame _ _ _ hR3 (fun x hx => hF7 x (by simp only [Own] at hx; omega))
    have hG7 := Ag.word hG3 (fun x _ hx => hF7 x hx) (by omega)
    replace hW7 : W m7 (M.wb + 1056) = 1 := by simpa using hW7
    have x07 : W m7 a.toNat = args 0 := by rw [ag_arg0 hG7 hj1, hx0]
    have x17 : W m7 (a.toNat + 32) = args 1 := by rw [ag_arg hG7 hj1 32 (by decide), hx1]
    have xz7 : W m7 M.wb = 0 := by rw [ag_z hG7, z1]
    sx_step
    refine (H.put _ _ _ _ _ _ hR7 (by dsimp only; omega) ?_).mono ?_
    · intro _; dsimp only; g0_norm_goal; rw [hw, hW7]; decide
    rintro o τ ⟨⟨_, rfl⟩, m4, c4, rfl, hR4, hF4⟩
    simp only [Post.bind_ok']
    g0_norm hR4
    rw [hw, x07, x17, hW7] at hR4
    have hG4 := Ag.keep hG7 hF4
    have x04 : W m4 a.toNat = args 0 := by rw [ag_arg0 hG4 hj1, hx0]
    have x14 : W m4 (a.toNat + 32) = args 1 := by rw [ag_arg hG4 hj1 32 (by decide), hx1]
    have xz4 : W m4 M.wb = 0 := by rw [ag_z hG4, z1]
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR4 (by dsimp only; omega) ?_).mono ?_
    · intro _; dsimp only; rw [hw, xz4]; decide
    rintro o τ ⟨⟨_, rfl⟩, m5, c5, rfl, hR5, hF5⟩
    simp only [Post.bind_ok']
    g0_norm hR5
    rw [hw, x04, x14, xz4] at hR5
    have hG5 := Ag.keep hG4 hF5
    have x05 : W m5 a.toNat = args 0 := by rw [ag_arg0 hG5 hj1, hx0]
    have x15 : W m5 (a.toNat + 32) = args 1 := by rw [ag_arg hG5 hj1 32 (by decide), hx1]
    have xz5 : W m5 M.wb = 0 := by rw [ag_z hG5, z1]
    sx_step
    refine (H.put _ _ _ _ _ _ hR5 (by dsimp only; omega) ?_).mono ?_
    · intro _; dsimp only; rw [hw, xz5]; decide
    rintro o τ ⟨⟨_, rfl⟩, m6, c6, rfl, hR6, hF6⟩
    simp only [Post.bind_ok']
    g0_norm hR6
    rw [hw, x05, x15, xz5] at hR6
    repeat sx_step
    refine ⟨0, _, _, rfl, rfl, ?_⟩
    rw [hr]
    refine ⟨rfl, ?_⟩
    simpa [tailS, h4] using hR6

set_option maxHeartbeats 2000000 in
theorem authorize_key_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_account_keychain_authorize_key" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.account_keychain op_authorize_key (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := id hA
  have hwd : InData E M.wb 1344 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1344 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  apply sx_call F.authorize_key rfl (by omega)
  rw [body_authorize_key]
  simp only [g0_tlg_account_keychain_authorize_key]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have hx0 : W m1 a.toNat = argv σ.mem a.toNat 0 := by
    rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega)]; simp only [argv, Nat.mul_zero, Nat.add_zero]
  have hx1 : W m1 (a.toNat + 32) = argv σ.mem a.toNat 1 := by
    rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega)]; simp only [argv, Nat.mul_one]
  have hx2 : W m1 (a.toNat + 64) = argv σ.mem a.toNat 2 := by
    rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega)]; simp only [argv, Nat.reduceMul]
  have hx3 : W m1 (a.toNat + 96) = argv σ.mem a.toNat 3 := by
    rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega)]; simp only [argv, Nat.reduceMul]
  have hx4 : W m1 (a.toNat + 128) = argv σ.mem a.toNat 4 := by
    rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega)]; simp only [argv, Nat.reduceMul]
  sx_step
  refine adminA_spec M H hA σ S m1 m1 0 _ (W m1 a.toNat) hR1 (Ag.refl _ _ _) z1 rfl hdep _ _ ?_ ?_
  · intro m' cr cv hR' _ hn
    exact admin_ret opbody_authorize_key hR' (by rw [← hx0]; exact hn)
  · intro m' cr cv hR' hG' hok
    rw [runOp_admin_ok opbody_authorize_key _ _ _ (by rw [← hx0]; exact hok), run_authorize_key, restA_authorize_key_eq]
    exact mid_spec M H hA z1 hdep hR' hG' hx0 hx1 hx2 hx3 rfl (fun m2 cr2 hR2 hG2 hK => tail_spec M H hA z1 hdep hR2 hG2 hx0 hx1 hx2 hx3 hx4 hK)

set_option maxHeartbeats 2000000 in
theorem authorize_key_with_witness_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_account_keychain_authorize_key_with_witness" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.account_keychain op_authorize_key_with_witness (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := id hA
  have hwd : InData E M.wb 1344 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1344 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  apply sx_call F.authorize_key_with_witness rfl (by omega)
  rw [body_authorize_key_with_witness]
  simp only [g0_tlg_account_keychain_authorize_key_with_witness]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have hx0 : W m1 a.toNat = argv σ.mem a.toNat 0 := by
    rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega)]; simp only [argv, Nat.mul_zero, Nat.add_zero]
  have hx1 : W m1 (a.toNat + 32) = argv σ.mem a.toNat 1 := by
    rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega)]; simp only [argv, Nat.mul_one]
  have hx2 : W m1 (a.toNat + 64) = argv σ.mem a.toNat 2 := by
    rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega)]; simp only [argv, Nat.reduceMul]
  have hx3 : W m1 (a.toNat + 96) = argv σ.mem a.toNat 3 := by
    rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega)]; simp only [argv, Nat.reduceMul]
  have hx4 : W m1 (a.toNat + 128) = argv σ.mem a.toNat 4 := by
    rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega)]; simp only [argv, Nat.reduceMul]
  have hx5 : W m1 (a.toNat + 160) = argv σ.mem a.toNat 5 := by
    rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega)]; simp only [argv, Nat.reduceMul]
  sx_step
  refine adminA_spec M H hA σ S m1 m1 0 _ (W m1 a.toNat) hR1 (Ag.refl _ _ _) z1 rfl hdep _ _ ?_ ?_
  · intro m' cr cv hR' _ hn
    exact admin_ret opbody_authorize_key_with_witness hR' (by rw [← hx0]; exact hn)
  · intro m' cr cv hR' hG' hok
    rw [runOp_admin_ok opbody_authorize_key_with_witness _ _ _ (by rw [← hx0]; exact hok), run_authorize_key_with_witness, restA_authorize_key_with_witness_eq]
    exact mid_spec M H hA z1 hdep hR' hG' hx0 hx1 hx2 hx3 rfl (fun m2 cr2 hR2 hG2 hK => w_spec M H hA z1 hdep hR2 hG2 hx0 hx5 hK
      (fun m3 cr3 hR3 hG3 hK' => tail_spec M H hA z1 hdep hR3 hG3 hx0 hx1 hx2 hx3 hx4 hK'))

end Gen0.AK

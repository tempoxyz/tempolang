/-
  gen0's tip403_registry check_receive_policy refines its ledger op: the body is ReceiveBlk.lean's
  blocks (rcTop), composed here against ReceiveRun.lean's closed form (rcRes). RcK carries what the
  statements after a block need from the outcome the block reaches.
-/
import Gen0.T403.ReceiveRun

set_option linter.unusedSimpArgs false

namespace Gen0.T403
open Tl0

/-- After a block with outcome X from store T: a completion goes on to rest, a revert returns its
error number with T in memory. -/
def RcK {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) (σ : State) (m1 : Mem)
    (T : Ledger.Store) (rest : List Stmt) (Q : Post Flow) (X : Ledger.Outcome × Ledger.Store) : Prop :=
  (∀ S' m' cr' cv', X = (.ok, S') → H.Rel m' S' → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts rest) (bst σ M.w a cv' m' cr') Q) ∧
  (∀ n ret m' cr' cv', X = rcRv n T → errCode n = some ret → H.Rel m' T →
      Q (.ok (.ret ret)) (bst σ M.w a cv' m' cr'))

theorem RcK.cast {E : Env} {M : Mod E} {a : Word} {H : Host E (Own M.wb M.fl a.toNat)} {σ : State} {m1 : Mem}
    {T : Ledger.Store} {rest : List Stmt} {Q : Post Flow} {X Y : Ledger.Outcome × Ledger.Store}
    (hC : RcK M H σ m1 T rest Q X) (h : X = Y) : RcK M H σ m1 T rest Q Y := h ▸ hC

/-- Into a branch: the branch's end goes on to rest. -/
theorem RcK.scope {E : Env} {M : Mod E} {a : Word} {H : Host E (Own M.wb M.fl a.toNat)} {σ : State} {m1 : Mem}
    {T : Ledger.Store} {rest : List Stmt} {Q : Post Flow} {X : Ledger.Outcome × Ledger.Store}
    (hC : RcK M H σ m1 T rest Q X) : RcK M H σ m1 T [] (RcB E rest Q) X :=
  ⟨fun S' m' cr' cv' hx hR hG => sx_nil (hC.1 S' m' cr' cv' hx hR hG),
   fun n ret m' cr' cv' hx he hR => hC.2 n ret m' cr' cv' hx he hR⟩

theorem rc_cP {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State}
    {T : Ledger.Store} {m1 m : Mem} {cv : Word} {cr : Bool}
    (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth)
    (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) {rest : List Stmt} {Q : Post Flow}
    (hC : RcK M H σ m1 T rest Q (rcPass T)) : Wp E (.stmts (rcP ++ rest)) (bst σ M.w a cv m cr) Q :=
  rc_P M H hA z1 hdep hR hG fun m' cr' hR' hG' => hC.1 _ m' cr' cv rfl hR' hG'

theorem rc_cF {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State}
    {T : Ledger.Store} {m1 m : Mem} {cv : Word} {cr : Bool}
    (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth)
    (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) (v : Nat) (hv : v < 2 ^ 64)
    {A2 : Nat} (hx2 : W m1 (a.toNat + 64) = A2) {rest : List Stmt} {Q : Post Flow}
    (hC : RcK M H σ m1 T rest Q (rcFail T v A2)) : Wp E (.stmts (rcF v ++ rest)) (bst σ M.w a cv m cr) Q :=
  rc_F M H hA z1 hdep hR hG v hv hx2 fun m' cr' cv' hR' hG' => hC.1 _ m' cr' cv' rfl hR' hG'

set_option maxHeartbeats 1000000 in
theorem rc_cTC {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State}
    {T : Ledger.Store} {m1 m : Mem} {cv : Word} {cr : Bool}
    (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth)
    (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) (st : Nat) (hst : st < 2 ^ 64)
    {A2 : Nat} (hx2 : W m1 (a.toNat + 64) = A2) {L : List Stmt} {Q : Post Flow} {X : Ledger.Outcome × Ledger.Store}
    (hE : ∀ n ret m' cr', rcTc T (T.get (st, A2, 0)) X = rcRv n T → errCode n = some ret → H.Rel m' T →
      Q (.ok (.ret ret)) (bst σ M.w a 0 m' cr'))
    (hL : rcTc T (T.get (st, A2, 0)) X = X → ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts L) (bst σ M.w a 1 m' cr') Q) :
    Wp E (.stmts (rcTC st ++ L)) (bst σ M.w a cv m cr) Q := by
  obtain ⟨⟨ha1, ha2, ha3⟩, _, _⟩ := id hA
  have kw := rcW_w M a m1 hA z1
  have ew := rcE_w E σ M.w a
  have k64 : RcKeyW M a m1 (a + BitVec.ofNat 64 64) A2 := hx2 ▸ rcW_ao M a m1 hA 64 (by decide)
  have e64 := rcE_ao E σ M.w a 64 (by omega) (by decide)
  unfold rcTC
  refine rc_E M H hA hdep hR hG 25 (by decide) ew ew kw kw 1 (by decide) ?_ ?_
  · intro h25 m' cr' hR' hG'
    refine rc_nil (rc_C M H hA hdep hR' hG' st hst e64 ew k64 kw 1 2 2 (by decide) _ (t4_cmp_ne_two _ _) ?_ ?_)
    · intro h m'' cr'' hR''
      exact hE "UnderOverflow" _ m'' cr'' (by simp [rcTc, h25, h]) rfl hR''
    · intro h m'' cr'' hR'' hG''
      exact sx_nil (hL (by simp [rcTc, h25, h]) m'' cr'' hR'' hG'')
  · intro h25 m' cr' hR' hG'
    refine rc_C M H hA hdep hR' hG' st hst e64 ew k64 kw 2 1 1 (by decide) _ (t4_cmp_ne_one _ _) ?_ ?_
    · intro h m'' cr'' hR''
      exact hE "IncompatiblePolicyType" _ m'' cr'' (by simp [rcTc, h25, h]) rfl hR''
    · intro h m'' cr'' hR'' hG''
      refine rc_nil (rc_C M H hA hdep hR'' hG'' st hst e64 ew k64 kw 1 2 7 (by decide) _ (t4_cmp_ne_two _ _) ?_ ?_)
      · intro h' m3 cr3 hR3
        exact hE "InvalidPolicyType" _ m3 cr3 (by simp [rcTc, h25, h, h']) rfl hR3
      · intro h' m3 cr3 hR3 hG3
        exact sx_nil (hL (by simp [rcTc, h25, h, h']) m3 cr3 hR3 hG3)


/-- A policy_set read: a bool cell, so nonzero is 1. -/
theorem rc_mem1 {E : Env} {O : Nat → Prop} (H : Host E O) {m : Mem} {T : Ledger.Store} (hR : H.Rel m T) {k0 k1 : Nat}
    (h : T.get (3, k0, k1) ≠ 0) : T.get (3, k0, k1) = 1 := by
  have := H.bools _ _ hR 3 k0 k1 (Or.inl rfl)
  omega

theorem rc_mem0 {T : Ledger.Store} {k0 k1 : Nat} (h : T.get (3, k0, k1) = 0) : ¬ T.get (3, k0, k1) = 1 := by
  omega

set_option maxHeartbeats 2000000 in
theorem rc_cSnd {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State}
    {T : Ledger.Store} {m1 m : Mem} {cv : Word} {cr : Bool}
    (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth)
    (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    {A1 A2 : Nat} (hx1 : W m1 (a.toNat + 32) = A1) (hx2 : W m1 (a.toNat + 64) = A2) {rest : List Stmt} {Q : Post Flow}
    (hC : RcK M H σ m1 T rest Q (rcSndRes T A1 A2)) : Wp E (.stmts (rcSnd ++ rest)) (bst σ M.w a cv m cr) Q := by
  obtain ⟨⟨ha1, ha2, ha3⟩, _, _⟩ := id hA
  have kw := rcW_w M a m1 hA z1
  have ew := rcE_w E σ M.w a
  have k64 : RcKeyW M a m1 (a + BitVec.ofNat 64 64) A2 := hx2 ▸ rcW_ao M a m1 hA 64 (by decide)
  have e64 := rcE_ao E σ M.w a 64 (by omega) (by decide)
  have k32 : RcKeyW M a m1 (a + BitVec.ofNat 64 32) A1 := hx1 ▸ rcW_ao M a m1 hA 32 (by decide)
  have e32 := rcE_ao E σ M.w a 32 (by omega) (by decide)
  unfold rcSnd
  refine rc_Z M H hA z1 hdep hR hG 8 (by decide) e64 ew k64 kw ?_ ?_
  · intro h1 m' cr' hR' hG'
    exact rc_nil (rc_cF M H hA z1 hdep hR' hG' 2 (by decide) hx2
      (RcK.scope (hC.cast (by rw [rcSndRes, rc_if_pos h1]))))
  intro h1 m2 cr2 hR2 hG2
  have hC2 := RcK.scope (hC.cast (show rcSndRes T A1 A2 = _ by rw [rcSndRes, rc_if_neg h1]))
  refine rc_nil (rc_E M H hA hdep hR2 hG2 8 (by decide) e64 ew k64 kw 1 (by decide) ?_ ?_)
  · intro h2 m' cr' hR' hG'
    exact rc_nil (rc_cP M H hA z1 hdep hR' hG' (RcK.scope (hC2.cast (by rw [rc_if_pos h2]))))
  intro h2 m3 cr3 hR3 hG3
  have hC3 := RcK.scope (hC2.cast (show (if T.get (8, A2, 0) = 1 then _ else _) = _ from rc_if_neg h2 _ _))
  refine rc_nil (rc_M M H hA hdep hR3 hG3 8 (by decide) e64 ew e32 k64 kw k32 ?_ ?_)
  · intro h3 m4 cr4 hR4 hG4
    have hC4 := RcK.scope (hC3.cast (show (if T.get (3, T.get (8, A2, 0), A1) = 1 then _ else _) = _ from
      rc_if_pos (rc_mem1 H hR4 h3) _ _))
    refine rc_nil (rc_Z M H hA z1 hdep hR4 hG4 9 (by decide) e64 ew k64 kw ?_ ?_)
    · intro h4 m' cr' hR' hG'
      exact rc_nil (rc_cP M H hA z1 hdep hR' hG' (RcK.scope (hC4.cast (rc_if_pos h4 _ _))))
    · intro h4 m' cr' hR' hG'
      have hC5 := RcK.scope (hC4.cast (rc_if_neg h4 _ _))
      refine rc_cTC M H hA z1 hdep hR' hG' 9 (by decide) hx2 (fun n ret m'' cr'' hx he hR'' => hC5.2 n ret m'' cr'' 0 hx he hR'') ?_
      intro hp m'' cr'' hR'' hG''
      exact rc_nil (rc_cF M H hA z1 hdep hR'' hG'' 2 (by decide) hx2 (hC5.cast hp))
  · intro h3 m4 cr4 hR4 hG4
    have hC4 := RcK.scope (hC3.cast (show (if T.get (3, T.get (8, A2, 0), A1) = 1 then _ else _) = _ from
      rc_if_neg (rc_mem0 h3) _ _))
    refine rc_nil (rc_Z M H hA z1 hdep hR4 hG4 9 (by decide) e64 ew k64 kw ?_ ?_)
    · intro h4 m' cr' hR' hG'
      exact rc_nil (rc_cF M H hA z1 hdep hR' hG' 2 (by decide) hx2 (RcK.scope (hC4.cast (rc_if_pos h4 _ _))))
    · intro h4 m' cr' hR' hG'
      have hC5 := RcK.scope (hC4.cast (rc_if_neg h4 _ _))
      refine rc_cTC M H hA z1 hdep hR' hG' 9 (by decide) hx2 (fun n ret m'' cr'' hx he hR'' => hC5.2 n ret m'' cr'' 0 hx he hR'') ?_
      intro hp m'' cr'' hR'' hG''
      exact rc_nil (rc_cP M H hA z1 hdep hR'' hG'' (hC5.cast hp))


set_option maxHeartbeats 2000000 in
theorem rc_cTop {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State}
    {T : Ledger.Store} {m1 m : Mem} {cv : Word} {cr : Bool}
    (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth)
    (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) {A0 A1 A2 : Nat}
    (hx0 : W m1 a.toNat = A0) (hx1 : W m1 (a.toNat + 32) = A1) (hx2 : W m1 (a.toNat + 64) = A2)
    {rest : List Stmt} {Q : Post Flow}
    (hC : RcK M H σ m1 T rest Q (rcRes T A0 A1 A2)) : Wp E (.stmts (rcTop ++ rest)) (bst σ M.w a cv m cr) Q := by
  obtain ⟨⟨ha1, ha2, ha3⟩, _, _⟩ := id hA
  have kw := rcW_w M a m1 hA z1
  have ew := rcE_w E σ M.w a
  have k64 : RcKeyW M a m1 (a + BitVec.ofNat 64 64) A2 := hx2 ▸ rcW_ao M a m1 hA 64 (by decide)
  have e64 := rcE_ao E σ M.w a 64 (by omega) (by decide)
  have ka : RcKeyW M a m1 a A0 := hx0 ▸ rcW_a M a m1 hA
  have ea := rcE_a E σ M.w a
  unfold rcTop
  refine rc_ZB M H hA z1 hdep hR hG 7 (by decide) e64 ew k64 kw ?_ ?_
  · intro h0 m' cr' hR' hG'
    exact rc_nil (rc_cP M H hA z1 hdep hR' hG' (RcK.scope (hC.cast (by rw [rcRes, rc_if_pos h0]))))
  intro h0 m2 cr2 hR2 hG2
  have hC2 := RcK.scope (hC.cast (show rcRes T A0 A1 A2 = _ by rw [rcRes, rc_if_neg h0]))
  refine rc_nil (rc_Z M H hA z1 hdep hR2 hG2 10 (by decide) e64 ew k64 kw ?_ ?_)
  · intro h1 m' cr' hR' hG'
    exact rc_nil (rc_cF M H hA z1 hdep hR' hG' 1 (by decide) hx2 (RcK.scope (hC2.cast (rc_if_pos h1 _ _))))
  intro h1 m3 cr3 hR3 hG3
  have hC3 := RcK.scope (hC2.cast (rc_if_neg h1 _ _))
  refine rc_nil (rc_E M H hA hdep hR3 hG3 10 (by decide) e64 ew k64 kw 1 (by decide) ?_ ?_)
  · intro h2 m' cr' hR' hG'
    exact rc_nil (rc_cSnd M H hA z1 hdep hR' hG' hx1 hx2 (RcK.scope (hC3.cast (rc_if_pos h2 _ _))))
  intro h2 m4 cr4 hR4 hG4
  have hC4 := RcK.scope (hC3.cast (rc_if_neg h2 _ _))
  refine rc_nil (rc_M M H hA hdep hR4 hG4 10 (by decide) e64 ew ea k64 kw ka ?_ ?_)
  · intro h3 m5 cr5 hR5 hG5
    have hC5 := RcK.scope (hC4.cast (show (if T.get (3, T.get (10, A2, 0), A0) = 1 then _ else _) = _ from
      rc_if_pos (rc_mem1 H hR5 h3) _ _))
    refine rc_nil (rc_Z M H hA z1 hdep hR5 hG5 11 (by decide) e64 ew k64 kw ?_ ?_)
    · intro h4 m' cr' hR' hG'
      exact rc_nil (rc_cSnd M H hA z1 hdep hR' hG' hx1 hx2 (RcK.scope (hC5.cast (rc_if_pos h4 _ _))))
    · intro h4 m' cr' hR' hG'
      have hC6 := RcK.scope (hC5.cast (rc_if_neg h4 _ _))
      refine rc_cTC M H hA z1 hdep hR' hG' 11 (by decide) hx2 (fun n ret m'' cr'' hx he hR'' => hC6.2 n ret m'' cr'' 0 hx he hR'') ?_
      intro hp m'' cr'' hR'' hG''
      exact rc_nil (rc_cF M H hA z1 hdep hR'' hG'' 1 (by decide) hx2 (hC6.cast hp))
  · intro h3 m5 cr5 hR5 hG5
    have hC5 := RcK.scope (hC4.cast (show (if T.get (3, T.get (10, A2, 0), A0) = 1 then _ else _) = _ from
      rc_if_neg (rc_mem0 h3) _ _))
    refine rc_nil (rc_Z M H hA z1 hdep hR5 hG5 11 (by decide) e64 ew k64 kw ?_ ?_)
    · intro h4 m' cr' hR' hG'
      exact rc_nil (rc_cF M H hA z1 hdep hR' hG' 1 (by decide) hx2 (RcK.scope (hC5.cast (rc_if_pos h4 _ _))))
    · intro h4 m' cr' hR' hG'
      have hC6 := RcK.scope (hC5.cast (rc_if_neg h4 _ _))
      refine rc_cTC M H hA z1 hdep hR' hG' 11 (by decide) hx2 (fun n ret m'' cr'' hx he hR'' => hC6.2 n ret m'' cr'' 0 hx he hR'') ?_
      intro hp m'' cr'' hR'' hG''
      exact rc_nil (rc_cSnd M H hA z1 hdep hR'' hG'' hx1 hx2 (hC6.cast hp))

/-- The final return 0, or a revert's error number, as OpPost sees it. -/
theorem rc_fin {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) (σ : State) (m1 : Mem)
    (S : Ledger.Store) (r : Ledger.Outcome × Ledger.Store) :
    RcK M H σ m1 S [.ret (some (.num 0#64))] (Post.leave σ (OpPost H σ S r)) r := by
  refine ⟨fun S' m' cr' cv' hx hR' _ => ?_, fun n ret m' cr' cv' hx he hR' => ?_⟩
  · simp only [bst]
    repeat sx_step
    exact ⟨0, m', cr', rfl, rfl, by rw [hx]; exact ⟨rfl, hR'⟩⟩
  · subst hx
    exact ⟨ret, m', cr', rfl, rfl, he, hR'⟩

theorem check_receive_policy_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip403_registry_check_receive_policy" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip403_registry op_check_receive_policy (argv σ.mem a.toNat) arrs S)) := by
  refine t4_entry M H F.check_receive_policy rfl _ rc_body σ S hA hz hI hR hdep _ ?_
  intro m1 hR1 hz1 ha _
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  have hx0 : W m1 a.toNat = argv σ.mem a.toNat 0 := by simpa [argv] using ha 0 (by decide)
  have hx1 : W m1 (a.toNat + 32) = argv σ.mem a.toNat 1 := by simpa [argv] using ha 32 (by decide)
  have hx2 : W m1 (a.toNat + 64) = argv σ.mem a.toNat 2 := by simpa [argv] using ha 64 (by decide)
  exact rc_cTop M H hA hz1 hdep hR1 hG hx0 hx1 hx2
    ((rc_fin M H σ m1 S _).cast (check_receive_policy_run (argv σ.mem a.toNat) arrs S))

end Gen0.T403

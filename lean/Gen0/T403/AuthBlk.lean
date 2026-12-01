/-
  gen0's is_authorized_as, in blocks: each test (a cell is 0 or v, a sub-policy's type, a user's
  membership) sets c and branches on it; the sub-policy check (iaXB, iaXL), the pre-T2 recipient
  read (iaYB), the existence check (iaGd, iaGL with the return iaR4) are repeated with their keys.
  ia_cbody: the function's body is these blocks, by rfl.
-/
import Gen0.T403.AuthRun

set_option linter.unusedSimpArgs false

namespace Gen0.T403
open Tl0

/-- w + k -/
def iaW (k : Nat) : Expr := .bin .add (.var "w") (.num (BitVec.ofNat 64 k))
/-- a + k -/
def iaA (k : Nat) : Expr := .bin .add (.var "a") (.num (BitVec.ofNat 64 k))
def iaVw : Expr := .var "w"
def iaVa : Expr := .var "a"

def iaGet (d st : Nat) (e0 e1 : Expr) : Stmt :=
  .expr (.call "tlg_tip403_registry_get" [iaW d, .num (BitVec.ofNat 64 st), e0, e1])
def iaSet (d v : Nat) : Stmt :=
  .expr (.call "lr_set" [iaW d, .num (BitVec.ofNat 64 v), .num 0#64, .num 0#64, .num 0#64])
def iaPf (e : Expr) : Stmt := .expr (.call "tlg_tip403_registry_pforget" [.num 1#64, e, .var "w"])
def iaC (v : Nat) : Stmt := .assign "c" (.num (BitVec.ofNat 64 v))
def iaIfC (v : Nat) (t f : List Stmt) : Stmt := .ite (.bin .eq (.var "c") (.num (BitVec.ofNat 64 v))) t f
def iaCmp (op : BinOp) (e0 e1 : Expr) (k : Nat) (t f : List Stmt) : Stmt :=
  .ite (.bin op (.call "lr_cmp" [e0, e1]) (.num (BitVec.ofNat 64 k))) t f
def iaRet (n : Nat) : Stmt := .ret (some (.num (BitVec.ofNat 64 n)))

/-- auth_out = 1 -/
def iaP1 : List Stmt :=
  [iaSet 1056 1, .expr (.call "tlg_tip403_registry_put" [.num 17#64, .var "w", .var "w", iaW 1056])]
/-- auth_out = 0 -/
def iaP0 : Stmt := .expr (.call "tlg_tip403_registry_put" [.num 17#64, .var "w", .var "w", .var "w"])

/-- The cell st at (e0, e1) is v. -/
def iaE (st : Nat) (e0 e1 : Expr) (v : Nat) (t f : List Stmt) : List Stmt :=
  [iaC 0, iaGet 1056 st e0 e1, iaSet 1088 v, iaCmp .eq (iaW 1056) (iaW 1088) 1 [iaC 1] [], iaIfC 1 t f]
/-- The cell st at (e0, e1) is 0. -/
def iaZ (st : Nat) (e0 e1 : Expr) (t f : List Stmt) : List Stmt :=
  [iaC 0, iaGet 1056 st e0 e1, iaCmp .eq (iaW 1056) iaVw 1 [iaC 1] [], iaIfC 1 t f]
/-- The sub-policy at cell k is a whitelist. -/
def iaTy (k : Nat) (t f : List Stmt) : List Stmt :=
  [iaC 0, iaGet 1056 k iaVa iaVw, iaGet 1088 1 (iaW 1056) iaVw, iaCmp .eq (iaW 1088) iaVw 1 [iaC 1] [], iaIfC 1 t f]
/-- The user is in the sub-policy at cell k. -/
def iaMem (k : Nat) (t f : List Stmt) : List Stmt :=
  [iaC 0, iaGet 1056 k iaVa iaVw, iaGet 1088 3 (iaW 1056) (iaA 32), .expr (.call "lr_bool" [iaW 1088]),
   iaSet 1120 1, iaCmp .eq (iaW 1088) (iaW 1120) 1 [iaC 1] [], iaIfC 1 t f]
/-- The argument at a + 64 (the role) is v. -/
def iaV (v : Nat) (t f : List Stmt) : List Stmt :=
  [iaC 0, iaSet 1056 v, iaCmp .eq (iaA 64) (iaW 1056) 1 [iaC 1] [], iaIfC 1 t f]

/-- The existence check's condition, after the sub-policy's read into w + 1088. -/
def iaGdIn (k : Nat) : List Stmt :=
  [iaGet 1120 1 (iaW 1088) iaVw,
   iaCmp .eq (iaW 1120) iaVw 1
     [iaGet 1152 k iaVa iaVw, iaGet 1184 2 (iaW 1152) iaVw, iaCmp .eq (iaW 1184) iaVw 1 [iaC 1] []] []]
/-- The existence check's condition for the sub-policy at cell k (pforget before the type read when pf). -/
def iaGd (k : Nat) (pf : Bool) : List Stmt :=
  [iaC 0, iaGet 1056 25 iaVw iaVw,
   iaCmp .eq (iaW 1056) iaVw 1 ((iaGet 1088 k iaVa iaVw :: (if pf then [iaPf (iaW 1088)] else [])) ++ iaGdIn k) []]
/-- The same, with the type read into the let-local at w + L first. -/
def iaGL (L : Nat) : List Stmt :=
  [iaGet 1056 5 iaVa iaVw, iaPf (iaW 1056), iaGet 1088 1 (iaW 1056) iaVw,
   .expr (.call "lr_copy" [iaW L, iaW 1088]), iaC 0, iaGet 1056 25 iaVw iaVw,
   iaCmp .eq (iaW 1056) iaVw 1
     [iaCmp .eq (iaW L) iaVw 1
       [iaGet 1088 5 iaVa iaVw, iaGet 1120 2 (iaW 1088) iaVw, iaCmp .eq (iaW 1120) iaVw 1 [iaC 1] []] []] []]
/-- When the condition held: PolicyNotFound unless the sub-policy is below the counter. -/
def iaR4 (k : Nat) : List Stmt :=
  [iaIfC 1 [iaC 0, iaGet 1056 k iaVa iaVw, iaGet 1088 0 iaVw iaVw, iaCmp .eq (iaW 1056) (iaW 1088) 0 [iaC 1] [],
    iaIfC 0 [iaRet 4] []] []]

/-- Membership in the sub-policy at cell k. -/
def iaSC (k : Nat) : List Stmt := iaMem k (iaTy k iaP1 [iaP0]) (iaTy k [iaP0] iaP1)
/-- The sub-policy check of cell k. -/
def iaXB (k : Nat) (pf : Bool) : List Stmt :=
  iaE k iaVa iaVw 1 iaP1 (iaZ k iaVa iaVw [iaP0] (iaGd k pf ++ iaR4 k ++ iaSC k))
/-- The recipient check with its type in the let-local at w + L. -/
def iaXL (L : Nat) : List Stmt :=
  iaE 5 iaVa iaVw 1 iaP1 (iaZ 5 iaVa iaVw [iaP0] (iaGL L ++ iaR4 5 ++ iaSC 5))
/-- The pre-T2 recipient read's writes. -/
def iaYT : List Stmt := iaP0 :: (iaTy 5 [iaP0] [] ++ iaMem 5 [iaP0] [])
/-- The pre-T2 recipient read after a failed sender. -/
def iaYB : List Stmt :=
  iaE 25 iaVw iaVw 1 (iaE 5 iaVa iaVw 1 [iaP0] (iaZ 5 iaVa iaVw [iaP0] (iaGd 5 false ++ iaR4 5 ++ iaYT))) [iaP0]
/-- The transfer's sender passed its existence check. -/
def iaTS : List Stmt := iaMem 4 (iaTy 4 (iaXL 32) iaYB) (iaTy 4 iaYB (iaXL 64))
/-- A compound policy asked as Transfer. -/
def iaTr : List Stmt :=
  iaE 4 iaVa iaVw 1 (iaXB 5 false) (iaZ 4 iaVa iaVw iaYB (iaGd 4 false ++ iaR4 4 ++ iaTS))
/-- A compound policy asked for another role from T2. -/
def iaRoles : List Stmt := iaV 2 (iaXB 5 true) (iaV 3 (iaXB 6 true) (iaXB 4 true))
/-- A compound policy. -/
def iaComp : List Stmt :=
  [iaC 0, iaSet 1056 4,
   iaCmp .ne (iaA 64) (iaW 1056) 1 [iaGet 1088 25 iaVw iaVw, iaCmp .eq (iaW 1088) iaVw 1 [iaC 1] []] [],
   iaIfC 1 iaRoles iaTr]
/-- A simple policy's type check: return n unless the type is at most 1. -/
def iaK (n : Nat) : List Stmt :=
  [iaC 0, iaGet 1056 1 iaVa iaVw, iaSet 1088 1, iaCmp .ne (iaW 1056) (iaW 1088) 2 [iaC 1] [], iaIfC 0 [iaRet n] []]
/-- The type check by fork. -/
def iaRg : List Stmt := iaE 25 iaVw iaVw 1 (iaK 2) (iaK 7)
/-- A simple policy's existence check. -/
def iaSG : List Stmt :=
  [iaC 0, iaGet 1056 25 iaVw iaVw,
   iaCmp .eq (iaW 1056) iaVw 1
     [iaGet 1088 1 iaVa iaVw, iaCmp .eq (iaW 1088) iaVw 1
       [iaGet 1120 2 iaVa iaVw, iaCmp .eq (iaW 1120) iaVw 1 [iaC 1] []] []] [],
   iaIfC 1 [iaC 0, iaGet 1056 0 iaVw iaVw, iaCmp .eq iaVa (iaW 1056) 0 [iaC 1] [], iaIfC 0 [iaRet 4] []] []]
/-- A simple policy's membership. -/
def iaSM : List Stmt :=
  [iaC 0, iaGet 1056 3 iaVa (iaA 32), .expr (.call "lr_bool" [iaW 1056]), iaSet 1088 1,
   iaCmp .eq (iaW 1056) (iaW 1088) 1 [iaC 1] [],
   iaIfC 1 (iaZ 1 iaVa iaVw iaP1 (iaRg ++ [iaP0])) (iaZ 1 iaVa iaVw [iaP0] (iaRg ++ iaP1))]
/-- A simple policy. -/
def iaSimple : List Stmt := iaSG ++ iaSM
/-- The body after the receive-policy guard: built-ins 1 and 0, then the policy's type. -/
def iaTopE : List Stmt :=
  [iaC 0, iaSet 1056 1, iaCmp .eq iaVa (iaW 1056) 1 [iaC 1] [],
   iaIfC 1 iaP1
     [iaC 0, iaCmp .eq iaVa iaVw 1 [iaC 1] [],
      iaIfC 1 [iaP0]
        [iaC 0, iaPf iaVa, iaGet 1056 1 iaVa iaVw, iaSet 1088 2, iaCmp .eq (iaW 1056) (iaW 1088) 1 [iaC 1] [],
         iaIfC 1 iaComp iaSimple]]]
/-- The body after the decls, before the final return. -/
def iaTop : List Stmt :=
  [iaC 0, iaGet 1056 26 iaVw iaVw,
   iaCmp .eq (iaW 1056) iaVw 1
     [.expr (.call "lr_set" [iaW 1088, .num 0#64, .num 0#64, .num 0xb10c0000#64, .num 0#64]),
      iaCmp .eq (iaA 32) (iaW 1088) 1 [iaC 1] []] [],
   iaIfC 1 iaP1 iaTopE]

theorem ia_cbody : g0_tlg_tip403_registry_is_authorized_as.body =
    .decl "w" (.call "tlg_tip403_registry_ws" []) :: .decl "c" (.num 0#64) :: (iaTop ++ [.ret (some (.num 0#64))]) := rfl

-- The statements the step lemmas below take; sx_step leaves them alone.
attribute [irreducible] iaGet iaSet iaPf iaCmp iaP0 iaP1 iaR4 iaE iaZ iaTy iaMem iaV iaGdIn iaGd iaGL iaSC iaXB
  iaXL iaYT iaYB iaTS iaTr iaRoles iaComp iaK iaRg iaSG iaSM iaSimple iaTopE iaTop

/-! Steps: each statement kind once, over any store T and continuation. -/

/-- What a branch goes on to: its statements, then rest. -/
abbrev IaB (E : Env) (rest : List Stmt) (Q : Post Flow) : Post Flow :=
  Post.scope 3 (Post.seq (fun s => Wp E (.stmts rest) s Q) Q)

/-- A pointer expression: it reads p in every op-body state. -/
def iaKE (E : Env) (σ : State) (w a : Word) (e : Expr) (p : Word) : Prop :=
  ∀ cv m cr, pe E e (bst σ w a cv m cr) = some (p, bst σ w a cv m cr)

theorem iaKE_w (E : Env) (σ : State) (w a : Word) : iaKE E σ w a iaVw w := by
  intro cv m cr; simp only [bst, iaVw]; sx_red

theorem iaKE_a (E : Env) (σ : State) (w a : Word) : iaKE E σ w a iaVa a := by
  intro cv m cr; simp only [bst, iaVa]; sx_red

theorem iaKE_A (E : Env) (σ : State) (w a : Word) (k : Nat) (hk : a.toNat + k < 2 ^ 64) (hk' : k < 2 ^ 64) :
    iaKE E σ w a (iaA k) (a + BitVec.ofNat 64 k) := by
  intro cv m cr
  have h : a.toNat + (BitVec.ofNat 64 k).toNat < 2 ^ 64 := by
    rw [BitVec.toNat_ofNat, Nat.mod_eq_of_lt hk']; exact hk
  simp only [iaA, bst, pe, lookupLocal, beq_iff_eq, String.reduceEq, ite_true, ite_false, reduceCtorEq, or_self,
    binop_add_ok h]

theorem iaKE_W (E : Env) (σ : State) (w a : Word) (k : Nat) (hk : w.toNat + k < 2 ^ 64) (hk' : k < 2 ^ 64) :
    iaKE E σ w a (iaW k) (w + BitVec.ofNat 64 k) := by
  intro cv m cr
  have h : w.toNat + (BitVec.ofNat 64 k).toNat < 2 ^ 64 := by
    rw [BitVec.toNat_ofNat, Nat.mod_eq_of_lt hk']; exact hk
  simp only [iaW, bst, pe, lookupLocal, beq_iff_eq, String.reduceEq, ite_true, ite_false, reduceCtorEq, or_self,
    binop_add_ok h]

section
variable {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) {σ : State} {m1 : Mem}
  (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth)

theorem ia_wtoNat (k : Nat) (hk : k ≤ 1216) : (M.w + BitVec.ofNat 64 k).toNat = M.wb + k :=
  wb_add_toNat M k hk

theorem ia_atoNat (hA : Args M a.toNat) (k : Nat) (hk : k ≤ 256) : (a + BitVec.ofNat 64 k).toNat = a.toNat + k := by
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  exact toNat_add_lit _ _ (by omega)

theorem iaKE_Wm (k : Nat) (hk : k ≤ 1216) : iaKE E σ M.w a (iaW k) (M.w + BitVec.ofNat 64 k) := by
  have hwd := M.data
  have hwb : M.wb = M.wbI.addr := rfl
  simp only [InData] at hwd
  exact iaKE_W E σ M.w a k (by rw [M.w_toNat]; omega) (by omega)

theorem iaKE_Am (hA : Args M a.toNat) (k : Nat) (hk : k ≤ 256) : iaKE E σ M.w a (iaA k) (a + BitVec.ofNat 64 k) := by
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  exact iaKE_A E σ M.w a k (by omega) (by omega)

/-- get(w + d, st, e0, e1) into a scratch word. -/
theorem ia_sget (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store} {m : Mem} {cv : Word} {cr : Bool}
    (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    (d : Nat) (hd : 1056 ≤ d ∧ d + 32 ≤ 1216) (st : Nat) (hst : st < 2 ^ 64) {e0 e1 : Expr} {p0 p1 : Word}
    (he0 : iaKE E σ M.w a e0 p0) (he1 : iaKE E σ M.w a e1 p1) {K0 K1 : Nat}
    (hv0 : W m p0.toNat = K0) (hv1 : W m p1.toNat = K1) {rest : List Stmt} {Q : Post Flow}
    (h : ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' → W m' (M.wb + d) = T.get (st, K0, K1) →
      (∀ j, j + 32 ≤ 1216 → (j + 32 ≤ d ∨ d + 32 ≤ j) → W m' (M.wb + j) = W m (M.wb + j)) →
      Wp E (.stmts rest) (bst σ M.w a cv m' cr') Q) :
    Wp E (.stmts (iaGet d st e0 e1 :: rest)) (bst σ M.w a cv m cr) Q := by
  have hw := M.w_toNat
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  have hdt := ia_wtoNat M d (by omega)
  have hwe := iaKE_Wm (σ := σ) (a := a) M d (by omega)
  unfold iaKE at he0 he1 hwe
  simp only [bst] at he0 he1 hwe h ⊢
  simp only [iaGet]
  apply sx_expr_call'
  simp only [pes]
  rw [hwe cv m cr]
  sx_red
  rw [he0 cv m cr]
  sx_red
  rw [he1 cv m cr]
  sx_red
  refine (H.get _ T _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · intro x hx1 hx2; rw [hdt] at hx1 hx2; simp only [Own]; omega
  · simp only [InData]; rw [hdt]; omega
  · dsimp only; omega
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  rw [hdt, hv0, hv1, BitVec.toNat_ofNat, Nat.mod_eq_of_lt hst] at hW2
  rw [hdt] at hF2
  simp only [Post.bind_ok']
  refine h m2 c2 hR2 (Ag.word hG hF2 (by omega)) hW2 ?_
  intro j hj1 hj2
  exact W_congr fun x h1 h2 => hF2 x (Or.inl ⟨by omega, by omega⟩) (by omega)


/-- if lr_cmp(e0, e1) == k (op eq) or != k (op ne). -/
theorem ia_scmp (hdep : σ.depth + 6 ≤ maxDepth) {m : Mem} {cv : Word} {cr : Bool} (op : BinOp) (hop : op = .eq ∨ op = .ne)
    {e0 e1 : Expr} {p0 p1 : Word} (he0 : iaKE E σ M.w a e0 p0) (he1 : iaKE E σ M.w a e1 p1)
    (hd0 : InData E p0.toNat 32) (hd1 : InData E p1.toNat 32) {X Y : Nat}
    (hv0 : W m p0.toNat = X) (hv1 : W m p1.toNat = Y) (k : Nat) {t f rest : List Stmt} {Q : Post Flow}
    (ht : (if op = .eq then cmpCode X Y = BitVec.ofNat 64 k else cmpCode X Y ≠ BitVec.ofNat 64 k) →
      Wp E (.stmts t) (bst σ M.w a cv m cr) (IaB E rest Q))
    (hf : ¬ (if op = .eq then cmpCode X Y = BitVec.ofNat 64 k else cmpCode X Y ≠ BitVec.ofNat 64 k) →
      Wp E (.stmts f) (bst σ M.w a cv m cr) (IaB E rest Q)) :
    Wp E (.stmts (iaCmp op e0 e1 k t f :: rest)) (bst σ M.w a cv m cr) Q := by
  unfold iaKE at he0 he1
  simp only [bst] at he0 he1 ht hf ⊢
  simp only [iaCmp]
  apply sx_ite_call' hop
  simp only [pes]
  rw [he0 cv m cr]
  sx_red
  rw [he1 cv m cr]
  sx_red
  refine (lr_cmp_spec M.cmp _ _ _ hd0 hd1 (by dsimp only; omega)).mono ?_
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  rw [hv0, hv1]
  by_cases hc : (if op = .eq then cmpCode X Y = BitVec.ofNat 64 k else cmpCode X Y ≠ BitVec.ofNat 64 k)
  · simp only [hc, ↓reduceIte]; exact ht hc
  · simp only [hc, ↓reduceIte]; exact hf hc

/-- lr_set(w + d, v, 0, 0, 0) into a let-local or scratch word. -/
theorem ia_sset (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store} {m : Mem} {cv : Word} {cr : Bool}
    (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    (d : Nat) (hd : (32 ≤ d ∧ d + 32 ≤ 544) ∨ (1056 ≤ d ∧ d + 32 ≤ 1216)) (v : Nat) (hv : v < 2 ^ 64)
    {rest : List Stmt} {Q : Post Flow}
    (h : ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' → W m' (M.wb + d) = v →
      (∀ j, j + 32 ≤ 1216 → (j + 32 ≤ d ∨ d + 32 ≤ j) → W m' (M.wb + j) = W m (M.wb + j)) →
      Wp E (.stmts rest) (bst σ M.w a cv m' cr') Q) :
    Wp E (.stmts (iaSet d v :: rest)) (bst σ M.w a cv m cr) Q := by
  have hw := M.w_toNat
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  have hdt := ia_wtoNat M d (by omega)
  have hwe := iaKE_Wm (σ := σ) (a := a) M d (by omega)
  unfold iaKE at hwe
  simp only [bst] at hwe h ⊢
  simp only [iaSet]
  apply sx_expr_call'
  simp only [pes]
  rw [hwe cv m cr]
  sx_red
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ (by dsimp only; omega)).mono ?_
  · simp only [InData]; rw [hdt]; omega
  rintro o τ ⟨rfl, m2, c2, rfl, hW2, hF2⟩
  rw [hdt] at hW2 hF2
  simp only [Post.bind_ok']
  have hR2 : H.Rel m2 T := H.frame _ _ _ hR fun x hx => hF2 x (by simp only [Own] at hx; omega)
  refine h m2 c2 hR2 (Ag.word hG (fun x _ hx => hF2 x hx) (by omega)) ?_ ?_
  · rw [hW2]; simp [Nat.mod_eq_of_lt hv]
  · intro j hj1 hj2
    exact W_congr fun x h1 h2 => hF2 x (by omega)

/-- put(17, w, w, w): auth_out = 0. -/
theorem ia_sp0 (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store} {m : Mem} {cv : Word} {cr : Bool}
    (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) {rest : List Stmt} {Q : Post Flow}
    (h : ∀ m' cr', H.Rel m' (T.set (17, 0, 0) 0) → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      (∀ j, j + 32 ≤ 1216 → W m' (M.wb + j) = W m (M.wb + j)) →
      Wp E (.stmts rest) (bst σ M.w a cv m' cr') Q) :
    Wp E (.stmts (iaP0 :: rest)) (bst σ M.w a cv m cr) Q := by
  have hw := M.w_toNat
  have hz : W m M.wb = 0 := by rw [t4_z hG, z1]
  simp only [bst] at h ⊢
  simp only [iaP0]
  apply sx_expr_call'
  sx_red
  refine (H.put _ T _ _ _ _ hR (by dsimp only; omega) ?_).mono ?_
  · intro _; dsimp only; rw [hw, hz]; exact Nat.zero_le 1
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hF2⟩
  dsimp only at hR2
  rw [hw, hz] at hR2
  simp only [Post.bind_ok']
  refine h m2 c2 hR2 (Ag.keep hG hF2) ?_
  intro j hj
  exact W_congr fun x h1 h2 => hF2 x (Or.inl ⟨by omega, by omega⟩)

/-- lr_set(w + 1056, 1); put(17, w, w, w + 1056): auth_out = 1. -/
theorem ia_sp1 (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store} {m : Mem} {cv : Word} {cr : Bool}
    (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) {Q : Post Flow}
    (h : ∀ m' cr', H.Rel m' (T.set (17, 0, 0) 1) → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts []) (bst σ M.w a cv m' cr') Q) :
    Wp E (.stmts iaP1) (bst σ M.w a cv m cr) Q := by
  have hw := M.w_toNat
  simp only [iaP1, iaW]
  refine ia_sset M H hdep hR hG 1056 (by omega) 1 (by decide) ?_
  intro m2 c2 hR2 hG2 hW2 _
  have hz : W m2 M.wb = 0 := by rw [t4_z hG2, z1]
  have hdt := ia_wtoNat M 1056 (by omega)
  simp only [bst] at h ⊢
  apply sx_expr_call'
  sx_red
  refine (H.put _ T _ _ _ _ hR2 (by dsimp only; omega) ?_).mono ?_
  · intro _; dsimp only; rw [hdt, hW2]; exact Nat.le_refl 1
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  dsimp only at hR3
  rw [hw, hz, hdt, hW2] at hR3
  simp only [Post.bind_ok']
  exact h m3 c3 hR3 (Ag.keep hG2 hF3)

/-- pforget(1, e, w). -/
theorem ia_spf (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store} {m : Mem} {cv : Word} {cr : Bool}
    (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) {e : Expr} {p : Word} (he : iaKE E σ M.w a e p)
    {rest : List Stmt} {Q : Post Flow}
    (h : ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      (∀ j, j + 32 ≤ 1216 → W m' (M.wb + j) = W m (M.wb + j)) →
      Wp E (.stmts rest) (bst σ M.w a cv m' cr') Q) :
    Wp E (.stmts (iaPf e :: rest)) (bst σ M.w a cv m cr) Q := by
  unfold iaKE at he
  simp only [bst] at he h ⊢
  simp only [iaPf]
  apply sx_expr_call'
  simp only [pes]
  sx_red
  rw [he cv m cr]
  sx_red
  refine (H.pforget _ T _ _ _ hR (by dsimp only; omega)).mono ?_
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hF2⟩
  simp only [Post.bind_ok']
  refine h m2 c2 hR2 (Ag.keep hG hF2) ?_
  intro j hj
  exact W_congr fun x h1 h2 => hF2 x (Or.inl ⟨by omega, by omega⟩)

/-- lr_bool(w + d). -/
theorem ia_sbool (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store} {m : Mem} {cv : Word} {cr : Bool}
    (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    (d : Nat) (hd : 1056 ≤ d ∧ d + 32 ≤ 1216) {rest : List Stmt} {Q : Post Flow}
    (h : ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      W m' (M.wb + d) = (if W m (M.wb + d) = 0 then 0 else 1) →
      (∀ j, j + 32 ≤ 1216 → (j + 32 ≤ d ∨ d + 32 ≤ j) → W m' (M.wb + j) = W m (M.wb + j)) →
      Wp E (.stmts rest) (bst σ M.w a cv m' cr') Q) :
    Wp E (.stmts (.expr (.call "lr_bool" [iaW d]) :: rest)) (bst σ M.w a cv m cr) Q := by
  have hw := M.w_toNat
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  have hdt := ia_wtoNat M d (by omega)
  have hwe := iaKE_Wm (σ := σ) (a := a) M d (by omega)
  unfold iaKE at hwe
  simp only [bst] at hwe h ⊢
  apply sx_expr_call'
  simp only [pes]
  rw [hwe cv m cr]
  sx_red
  refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ (by dsimp only; omega)).mono ?_
  · simp only [InData]; rw [hdt]; omega
  rintro o τ ⟨rfl, m2, c2, rfl, hW2, hF2⟩
  rw [hdt] at hW2 hF2
  simp only [Post.bind_ok']
  have hR2 : H.Rel m2 T := H.frame _ _ _ hR fun x hx => hF2 x (by simp only [Own] at hx; omega)
  refine h m2 c2 hR2 (Ag.word hG (fun x _ hx => hF2 x hx) (by omega)) hW2 ?_
  intro j hj1 hj2
  exact W_congr fun x h1 h2 => hF2 x (by omega)

/-- lr_copy(w + d, w + s0). -/
theorem ia_scopy (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store} {m : Mem} {cv : Word} {cr : Bool}
    (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m)
    (d : Nat) (hd : 32 ≤ d ∧ d + 32 ≤ 544) (s0 : Nat) (hs : s0 + 32 ≤ 1216) {rest : List Stmt} {Q : Post Flow}
    (h : ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' → W m' (M.wb + d) = W m (M.wb + s0) →
      (∀ j, j + 32 ≤ 1216 → (j + 32 ≤ d ∨ d + 32 ≤ j) → W m' (M.wb + j) = W m (M.wb + j)) →
      Wp E (.stmts rest) (bst σ M.w a cv m' cr') Q) :
    Wp E (.stmts (.expr (.call "lr_copy" [iaW d, iaW s0]) :: rest)) (bst σ M.w a cv m cr) Q := by
  have hw := M.w_toNat
  have hwd : InData E M.wb 1216 := M.data
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  have hdt := ia_wtoNat M d (by omega)
  have hst := ia_wtoNat M s0 (by omega)
  have hwe := iaKE_Wm (σ := σ) (a := a) M d (by omega)
  have hws := iaKE_Wm (σ := σ) (a := a) M s0 (by omega)
  unfold iaKE at hwe hws
  simp only [bst] at hwe hws h ⊢
  apply sx_expr_call'
  simp only [pes]
  rw [hwe cv m cr]
  sx_red
  rw [hws cv m cr]
  sx_red
  refine (Gen0.T20N.lr_copy_spec M.copy M.set _ _ _ ?_ ?_ (by dsimp only; omega)).mono ?_
  · simp only [InData]; rw [hdt]; omega
  · simp only [InData]; rw [hst]; omega
  rintro o τ ⟨rfl, m2, c2, rfl, hW2, hF2⟩
  rw [hdt, hst] at hW2
  rw [hdt] at hF2
  simp only [Post.bind_ok']
  have hR2 : H.Rel m2 T := H.frame _ _ _ hR fun x hx => hF2 x (by simp only [Own] at hx; omega)
  refine h m2 c2 hR2 (Ag.word hG (fun x _ hx => hF2 x hx) (by omega)) hW2 ?_
  intro j hj1 hj2
  exact W_congr fun x h1 h2 => hF2 x (by omega)


/-! Values and ranges of the pointers. -/

theorem ia_vw (z1 : W m1 M.wb = 0) {m : Mem} (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) : W m M.w.toNat = 0 := by
  rw [M.w_toNat, t4_z hG, z1]

theorem ia_va (hA : Args M a.toNat) {m : Mem} (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) : W m a.toNat = W m1 a.toNat :=
  t4_arg0 hG hA.2.1

theorem ia_vA (hA : Args M a.toNat) {m : Mem} (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) (k : Nat) (hk : k + 32 ≤ 256) :
    W m (a + BitVec.ofNat 64 k).toNat = W m1 (a.toNat + k) := by
  rw [ia_atoNat M hA k (by omega)]; exact t4_arg hG hA.2.1 k hk

theorem ia_vW {m : Mem} (k : Nat) (hk : k ≤ 1216) : W m (M.w + BitVec.ofNat 64 k).toNat = W m (M.wb + k) := by
  rw [ia_wtoNat M k hk]

theorem ia_dw : InData E M.w.toNat 32 := by
  have hwd := M.data; simp only [InData] at *; rw [M.w_toNat]; simp only [Mod.wb]; omega

theorem ia_da (hA : Args M a.toNat) : InData E a.toNat 32 := by
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA; simp only [InData]; omega

theorem ia_dA (hA : Args M a.toNat) (k : Nat) (hk : k + 32 ≤ 256) : InData E (a + BitVec.ofNat 64 k).toNat 32 := by
  have := ia_atoNat M hA k (by omega)
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA; simp only [InData]; omega

theorem ia_dW (k : Nat) (hk : k + 32 ≤ 1216) : InData E (M.w + BitVec.ofNat 64 k).toNat 32 := by
  have := ia_wtoNat M k (by omega)
  have hwd := M.data; simp only [InData] at *; simp only [Mod.wb] at *; omega

/-! Tests: each sets c and branches on it. -/

set_option maxHeartbeats 1000000 in
/-- The cell st at (e0, e1) is v. -/
theorem ia_E (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store} {m : Mem} {cv : Word} {cr : Bool}
    (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) (st : Nat) (hst : st < 2 ^ 64)
    {e0 e1 : Expr} {p0 p1 : Word} (he0 : iaKE E σ M.w a e0 p0) (he1 : iaKE E σ M.w a e1 p1) {K0 K1 : Nat}
    (hv0 : W m p0.toNat = K0) (hv1 : W m p1.toNat = K1) (v : Nat) (hv : v < 2 ^ 64)
    {t f rest : List Stmt} {Q : Post Flow}
    (ht : T.get (st, K0, K1) = v → ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts t) (bst σ M.w a 1 m' cr') (IaB E rest Q))
    (hf : T.get (st, K0, K1) ≠ v → ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts f) (bst σ M.w a 0 m' cr') (IaB E rest Q)) :
    Wp E (.stmts (iaE st e0 e1 v t f ++ rest)) (bst σ M.w a cv m cr) Q := by
  simp only [iaE, iaC, iaIfC, List.cons_append, List.nil_append]
  simp only [bst] at ht hf he0 he1 ⊢
  sx_step
  refine ia_sget M H hdep hR hG 1056 (by omega) st hst he0 he1 hv0 hv1 ?_
  intro m2 c2 hR2 hG2 hW2 _
  refine ia_sset M H hdep hR2 hG2 1088 (by omega) v hv ?_
  intro m3 c3 hR3 hG3 hW3 hF3
  refine ia_scmp M hdep .eq (Or.inl rfl) (iaKE_Wm M 1056 (by omega)) (iaKE_Wm M 1088 (by omega))
    (ia_dW M 1056 (by omega)) (ia_dW M 1088 (by omega))
    (by rw [ia_vW M 1056 (by omega), hF3 1056 (by omega) (by omega), hW2])
    (by rw [ia_vW M 1088 (by omega), hW3]) 1 ?_ ?_
  · intro hc
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc
    repeat sx_step
    exact ht hc m3 c3 hR3 hG3
  · intro hc
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc
    repeat sx_step
    exact hf hc m3 c3 hR3 hG3

set_option maxHeartbeats 1000000 in
/-- The cell st at (e0, e1) is 0. -/
theorem ia_Z (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store} {m : Mem} {cv : Word} {cr : Bool}
    (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) (st : Nat) (hst : st < 2 ^ 64)
    {e0 e1 : Expr} {p0 p1 : Word} (he0 : iaKE E σ M.w a e0 p0) (he1 : iaKE E σ M.w a e1 p1) {K0 K1 : Nat}
    (hv0 : W m p0.toNat = K0) (hv1 : W m p1.toNat = K1)
    {t f rest : List Stmt} {Q : Post Flow}
    (ht : T.get (st, K0, K1) = 0 → ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts t) (bst σ M.w a 1 m' cr') (IaB E rest Q))
    (hf : T.get (st, K0, K1) ≠ 0 → ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts f) (bst σ M.w a 0 m' cr') (IaB E rest Q)) :
    Wp E (.stmts (iaZ st e0 e1 t f ++ rest)) (bst σ M.w a cv m cr) Q := by
  simp only [iaZ, iaC, iaIfC, List.cons_append, List.nil_append]
  simp only [bst] at ht hf he0 he1 ⊢
  sx_step
  refine ia_sget M H hdep hR hG 1056 (by omega) st hst he0 he1 hv0 hv1 ?_
  intro m2 c2 hR2 hG2 hW2 _
  refine ia_scmp M hdep .eq (Or.inl rfl) (iaKE_Wm M 1056 (by omega)) (iaKE_w E σ M.w a)
    (ia_dW M 1056 (by omega)) (ia_dw M)
    (by rw [ia_vW M 1056 (by omega), hW2]) (ia_vw M z1 hG2) 1 ?_ ?_
  · intro hc
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc
    repeat sx_step
    exact ht hc m2 c2 hR2 hG2
  · intro hc
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc
    repeat sx_step
    exact hf hc m2 c2 hR2 hG2

set_option maxHeartbeats 1000000 in
/-- The sub-policy at cell k is a whitelist. -/
theorem ia_Ty (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store} {m : Mem}
    {cv : Word} {cr : Bool} (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) (k : Nat) (hk : k < 2 ^ 64)
    {t f rest : List Stmt} {Q : Post Flow}
    (ht : T.get (1, T.get (k, W m1 a.toNat, 0), 0) = 0 → ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts t) (bst σ M.w a 1 m' cr') (IaB E rest Q))
    (hf : T.get (1, T.get (k, W m1 a.toNat, 0), 0) ≠ 0 → ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts f) (bst σ M.w a 0 m' cr') (IaB E rest Q)) :
    Wp E (.stmts (iaTy k t f ++ rest)) (bst σ M.w a cv m cr) Q := by
  simp only [iaTy, iaC, iaIfC, List.cons_append, List.nil_append]
  simp only [bst] at ht hf ⊢
  sx_step
  refine ia_sget M H hdep hR hG 1056 (by omega) k hk (iaKE_a E σ M.w a) (iaKE_w E σ M.w a)
    (ia_va M hA hG) (ia_vw M z1 hG) ?_
  intro m2 c2 hR2 hG2 hW2 _
  refine ia_sget M H hdep hR2 hG2 1088 (by omega) 1 (by decide) (iaKE_Wm M 1056 (by omega)) (iaKE_w E σ M.w a)
    (by rw [ia_vW M 1056 (by omega), hW2]) (ia_vw M z1 hG2) ?_
  intro m3 c3 hR3 hG3 hW3 _
  refine ia_scmp M hdep .eq (Or.inl rfl) (iaKE_Wm M 1088 (by omega)) (iaKE_w E σ M.w a)
    (ia_dW M 1088 (by omega)) (ia_dw M)
    (by rw [ia_vW M 1088 (by omega), hW3]) (ia_vw M z1 hG3) 1 ?_ ?_
  · intro hc
    simp only [ite_true, BitVec.reduceOfNat, cmpCode_zero] at hc
    have hc' : T.get (1, T.get (k, W m1 a.toNat, 0), 0) = 0 := by
      by_cases hn : T.get (1, T.get (k, W m1 a.toNat, 0), 0) = 0
      · exact hn
      · simp [hn] at hc
    repeat sx_step
    exact ht hc' m3 c3 hR3 hG3
  · intro hc
    simp only [ite_true, BitVec.reduceOfNat, cmpCode_zero] at hc
    have hc' : T.get (1, T.get (k, W m1 a.toNat, 0), 0) ≠ 0 := by
      intro hn; simp [hn] at hc
    repeat sx_step
    exact hf hc' m3 c3 hR3 hG3

set_option maxHeartbeats 1000000 in
/-- The user (at a + 32) is in the sub-policy at cell k. -/
theorem ia_Mem (hA : Args M a.toNat) (z1 : W m1 M.wb = 0) (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store} {m : Mem}
    {cv : Word} {cr : Bool} (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) (k : Nat) (hk : k < 2 ^ 64)
    {t f rest : List Stmt} {Q : Post Flow}
    (ht : T.get (3, T.get (k, W m1 a.toNat, 0), W m1 (a.toNat + 32)) = 1 → ∀ m' cr', H.Rel m' T →
      Ag (Own M.wb M.fl a.toNat) M.wb m1 m' → Wp E (.stmts t) (bst σ M.w a 1 m' cr') (IaB E rest Q))
    (hf : T.get (3, T.get (k, W m1 a.toNat, 0), W m1 (a.toNat + 32)) ≠ 1 → ∀ m' cr', H.Rel m' T →
      Ag (Own M.wb M.fl a.toNat) M.wb m1 m' → Wp E (.stmts f) (bst σ M.w a 0 m' cr') (IaB E rest Q)) :
    Wp E (.stmts (iaMem k t f ++ rest)) (bst σ M.w a cv m cr) Q := by
  have hb := H.bools m T hR 3 (T.get (k, W m1 a.toNat, 0)) (W m1 (a.toNat + 32)) (Or.inl rfl)
  simp only [iaMem, iaC, iaIfC, List.cons_append, List.nil_append]
  simp only [bst] at ht hf ⊢
  sx_step
  refine ia_sget M H hdep hR hG 1056 (by omega) k hk (iaKE_a E σ M.w a) (iaKE_w E σ M.w a)
    (ia_va M hA hG) (ia_vw M z1 hG) ?_
  intro m2 c2 hR2 hG2 hW2 _
  refine ia_sget M H hdep hR2 hG2 1088 (by omega) 3 (by decide) (iaKE_Wm M 1056 (by omega)) (iaKE_Am M hA 32 (by omega))
    (by rw [ia_vW M 1056 (by omega), hW2]) (ia_vA M hA hG2 32 (by omega)) ?_
  intro m3 c3 hR3 hG3 hW3 _
  refine ia_sbool M H hdep hR3 hG3 1088 (by omega) ?_
  intro m4 c4 hR4 hG4 hW4 _
  rw [hW3] at hW4
  refine ia_sset M H hdep hR4 hG4 1120 (by omega) 1 (by decide) ?_
  intro m5 c5 hR5 hG5 hW5 hF5
  refine ia_scmp M hdep .eq (Or.inl rfl) (iaKE_Wm M 1088 (by omega)) (iaKE_Wm M 1120 (by omega))
    (ia_dW M 1088 (by omega)) (ia_dW M 1120 (by omega))
    (by rw [ia_vW M 1088 (by omega), hF5 1088 (by omega) (by omega), hW4])
    (by rw [ia_vW M 1120 (by omega), hW5]) 1 ?_ ?_
  · intro hc
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc
    have hc' : T.get (3, T.get (k, W m1 a.toNat, 0), W m1 (a.toNat + 32)) = 1 := by
      by_cases hn : T.get (3, T.get (k, W m1 a.toNat, 0), W m1 (a.toNat + 32)) = 0
      · simp [hn] at hc
      · omega
    repeat sx_step
    exact ht hc' m5 c5 hR5 hG5
  · intro hc
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc
    have hc' : T.get (3, T.get (k, W m1 a.toNat, 0), W m1 (a.toNat + 32)) ≠ 1 := by
      intro hn; simp [hn] at hc
    repeat sx_step
    exact hf hc' m5 c5 hR5 hG5

set_option maxHeartbeats 1000000 in
/-- The role (at a + 64) is v. -/
theorem ia_V (hA : Args M a.toNat) (hdep : σ.depth + 6 ≤ maxDepth) {T : Ledger.Store} {m : Mem}
    {cv : Word} {cr : Bool} (hR : H.Rel m T) (hG : Ag (Own M.wb M.fl a.toNat) M.wb m1 m) (v : Nat) (hv : v < 2 ^ 64)
    {t f rest : List Stmt} {Q : Post Flow}
    (ht : W m1 (a.toNat + 64) = v → ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts t) (bst σ M.w a 1 m' cr') (IaB E rest Q))
    (hf : W m1 (a.toNat + 64) ≠ v → ∀ m' cr', H.Rel m' T → Ag (Own M.wb M.fl a.toNat) M.wb m1 m' →
      Wp E (.stmts f) (bst σ M.w a 0 m' cr') (IaB E rest Q)) :
    Wp E (.stmts (iaV v t f ++ rest)) (bst σ M.w a cv m cr) Q := by
  simp only [iaV, iaC, iaIfC, List.cons_append, List.nil_append]
  simp only [bst] at ht hf ⊢
  sx_step
  refine ia_sset M H hdep hR hG 1056 (by omega) v hv ?_
  intro m2 c2 hR2 hG2 hW2 _
  refine ia_scmp M hdep .eq (Or.inl rfl) (iaKE_Am M hA 64 (by omega)) (iaKE_Wm M 1056 (by omega))
    (ia_dA M hA 64 (by omega)) (ia_dW M 1056 (by omega))
    (ia_vA M hA hG2 64 (by omega)) (by rw [ia_vW M 1056 (by omega), hW2]) 1 ?_ ?_
  · intro hc
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc
    repeat sx_step
    exact ht hc m2 c2 hR2 hG2
  · intro hc
    simp only [ite_true, BitVec.reduceOfNat, t4_cmp_eq_one] at hc
    repeat sx_step
    exact hf hc m2 c2 hR2 hG2

end

end Gen0.T403


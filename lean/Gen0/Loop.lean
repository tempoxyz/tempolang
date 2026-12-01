/-
  A loop rule for the wp judgement: a while loop with fuel n runs to its
  postcondition when an invariant I k (k the fuel left) holds at its start
  and every turn of the loop keeps it. The forward rules of Gen0/Sx.lean
  unroll a loop one turn at a time (sx_while), which only fits small fuel;
  gen0's loops over array arguments and the DEX's tick walk carry fuel in the
  millions, so their proofs go through an invariant instead. The condition is
  any expression (a call included: Wp of .expr), and I may say anything about
  the state, the fuel left and what the loop has done so far.
-/
import Gen0.Sx

namespace Gen0
open Tl0

/-- The loop code itself: from any state where I k holds, the loop with k fuel left meets Q, when
each turn (the condition, then the body or the exit) leads back to I with one less fuel. -/
theorem wp_loop_inv (E : Env) (c : Expr) (body : List Stmt) (Q : Post Flow) (I : Nat → State → Prop)
    (hI : ∀ k s, I k s → Wp E (.expr c) s (Post.bind (fun cv s1 =>
        if cv = 0 then Q (.ok .normal) s1
        else match k with
          | 0 => Q (.stop (.trap .fuel)) s1
          | k + 1 => Wp E (.stmts body) s1 (Post.loop s1.locals.length (fun s' => I k s') Q)) Q)) :
    ∀ k s, I k s → Wp E (.loop c k body) s Q := by
  intro k
  induction k with
  | zero =>
    intro s hs
    rw [wp_loop]
    exact hI 0 s hs
  | succ k ih =>
    intro s hs
    rw [wp_loop]
    refine (hI (k + 1) s hs).mono fun o s1 ho => ?_
    cases o with
    | ok cv =>
      simp only [Post.bind] at ho ⊢
      split
      · rename_i h0; simpa only [h0, ite_true] using ho
      · rename_i h0
        simp only [h0, ite_false] at ho
        refine ho.mono fun o' s' ho' => ?_
        cases o' with
        | ok fl =>
          simp only [Post.loop, Post.bind] at ho' ⊢
          cases fl with
          | normal => exact ih _ ho'
          | cont => exact ih _ ho'
          | brk => exact ho'
          | ret v => exact ho'
        | stop x => exact ho'
    | stop x => exact ho

/-- while c fuel n { body }; rest, from an invariant: at the loop's normal exit the rest runs, a
break or return passes to the block's postcondition, and spent fuel traps. -/
theorem sx_while_inv {E : Env} {c : Expr} {n : Nat} {body rest : List Stmt} {σ : State} {Q : Post Flow}
    (I : Nat → State → Prop) (h0 : I n σ)
    (hI : ∀ k s, I k s → Wp E (.expr c) s (Post.bind (fun cv s1 =>
        if cv = 0 then Wp E (.stmts rest) s1 Q
        else match k with
          | 0 => Q (.stop (.trap .fuel)) s1
          | k + 1 => Wp E (.stmts body) s1
              (Post.loop s1.locals.length (fun s' => I k s') (Post.seq (fun s => Wp E (.stmts rest) s Q) Q)))
        (Post.seq (fun s => Wp E (.stmts rest) s Q) Q))) :
    Wp E (.stmts (.while c n body :: rest)) σ Q := by
  rw [wp_seq, wp_while]
  refine wp_loop_inv E c body _ I (fun k s hs => (hI k s hs).mono fun o s1 ho => ?_) n σ h0
  cases o with
  | ok cv =>
    simp only [Post.bind] at ho ⊢
    split
    · rename_i hc; simpa only [hc, ite_true, Post.seq, Post.bind] using ho
    · rename_i hc
      simp only [hc, ite_false] at ho
      cases k with
      | zero => exact ho
      | succ k => exact ho
  | stop x => exact ho

end Gen0

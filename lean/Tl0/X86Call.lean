/-
  Calls in the x86-64 model (Tl0/X86.lean): a run of a function's code
  that calls another is the caller's instructions up to the call, the
  callee's run, and the caller's instructions after it. Three facts make
  that composition:

  * exec_add: n + m steps are n steps, then m from where they stopped
    (a run that left the code stays where it stopped);
  * exec_mono: a run over code c1 is a run over any code c that has c1's
    instructions at c1's addresses (a callee's run, proved over the
    callee's code alone, is a run inside the whole program's code);
  * agrees_append_left, agrees_two: the code of several segments
    (decodeAll) agrees with each segment's own.
-/
import Tl0.X86

namespace Tl0.X86
open Tl0

/-- Code c has c1's instruction at every address c1 has one. -/
def Agrees (c c1 : Code) : Prop := ∀ pc x, fetch c1 pc = some x → fetch c pc = some x

theorem Agrees.refl (c : Code) : Agrees c c := fun _ _ h => h

/-- A state whose rip is outside the code is where every run from it stops. -/
theorem exec_stop (c : Code) (s : MState) (h : fetch c s.rip = none) : ∀ n, exec c n s = some s
  | 0 => rfl
  | _ + 1 => by simp only [exec, h]

/-- n + m steps are n, then m. -/
theorem exec_add (c : Code) : ∀ (n m : Nat) (s : MState), exec c (n + m) s = (exec c n s).bind (exec c m)
  | 0, m, s => by simp only [Nat.zero_add, exec, Option.bind_some]
  | n + 1, m, s => by
    rw [Nat.add_right_comm]
    simp only [exec]
    cases hf : fetch c s.rip with
    | none => simp only [Option.bind_some, exec_stop c s hf]
    | some p =>
      obtain ⟨i, len⟩ := p
      simp only
      cases step i (s.rip + len) s with
      | none => rfl
      | some s' => exact exec_add c n m s'

/-- Running n steps and then m from the state reached. -/
theorem exec_seq {c : Code} {n m : Nat} {s s1 s2 : MState} (h1 : exec c n s = some s1)
    (h2 : exec c m s1 = some s2) : exec c (n + m) s = some s2 := by
  rw [exec_add, h1, Option.bind_some, h2]

/-- A run over c1 is a run over any code that agrees with c1 (it may take
fewer steps there: c1's run stops where c1 ends, c's continues). -/
theorem exec_mono {c c1 : Code} (hag : Agrees c c1) :
    ∀ (n : Nat) (s s' : MState), exec c1 n s = some s' → ∃ k, exec c k s = some s'
  | 0, s, s', h => ⟨0, h⟩
  | n + 1, s, s', h => by
    simp only [exec] at h
    cases hf : fetch c1 s.rip with
    | none =>
      rw [hf] at h
      exact ⟨0, h⟩
    | some p =>
      rw [hf] at h
      obtain ⟨i, len⟩ := p
      simp only at h
      cases hs : step i (s.rip + len) s with
      | none => rw [hs] at h; exact absurd h (by simp)
      | some s1 =>
        rw [hs] at h
        obtain ⟨k, hk⟩ := exec_mono hag n s1 s' h
        refine ⟨k + 1, ?_⟩
        simp only [exec, hag _ _ hf, hs, hk]

/-- A goal about a run's end, met by a run over code that agrees. -/
theorem exec_mono_goal {c c1 : Code} {s : MState} {Q : MState → Prop} (hag : Agrees c c1)
    (h : ∃ n s', exec c1 n s = some s' ∧ Q s') : ∃ n s', exec c n s = some s' ∧ Q s' := by
  obtain ⟨n, s', h1, hq⟩ := h
  obtain ⟨k, hk⟩ := exec_mono hag n s s' h1
  exact ⟨k, s', hk, hq⟩

/-- A run to s1, then a run from s1 toward the goal. -/
theorem exec_then {c : Code} {n : Nat} {s s1 : MState} {Q : MState → Prop} (h1 : exec c n s = some s1)
    (h : ∃ m s', exec c m s1 = some s' ∧ Q s') : ∃ m s', exec c m s = some s' ∧ Q s' := by
  obtain ⟨m, s', h2, hq⟩ := h
  exact ⟨n + m, s', exec_seq h1 h2, hq⟩

/-! ## The code of several segments -/

theorem lookup_append_left (l1 l2 : Code) (pc : Nat) (x : Insn × Nat) (h : l1.lookup pc = some x) :
    (l1 ++ l2).lookup pc = some x := by
  induction l1 with
  | nil => simp at h
  | cons hd tl ih =>
    obtain ⟨a, y⟩ := hd
    simp only [List.cons_append, List.lookup] at h ⊢
    split <;> simp_all

theorem lookup_append_right (l1 l2 : Code) (pc : Nat) (h : l1.lookup pc = none) :
    (l1 ++ l2).lookup pc = l2.lookup pc := by
  induction l1 with
  | nil => rfl
  | cons hd tl ih =>
    obtain ⟨a, y⟩ := hd
    simp only [List.cons_append, List.lookup] at h ⊢
    cases hpa : (pc == a) with
    | true => simp only [hpa] at h; exact absurd h (by simp)
    | false => simp only [hpa] at h ⊢; exact ih h

theorem agrees_append_left (l1 l2 : Code) : Agrees (l1 ++ l2) l1 :=
  fun pc x h => lookup_append_left l1 l2 pc x h

/-- Code whose addresses lie in [lo, hi). -/
def InRange (c : Code) (lo hi : Nat) : Prop := ∀ pc x, c.lookup pc = some x → lo ≤ pc ∧ pc < hi

theorem lookup_none_of_range (c : Code) (lo hi pc : Nat) (h : InRange c lo hi) (hpc : pc < lo ∨ hi ≤ pc) :
    c.lookup pc = none := by
  cases hc : c.lookup pc with
  | none => rfl
  | some x => have := h pc x hc; omega

theorem inRange_of_all (c : Code) (lo hi : Nat) (h : c.all (fun e => decide (lo ≤ e.1 ∧ e.1 < hi)) = true) :
    InRange c lo hi := by
  intro pc x hx
  induction c with
  | nil => simp at hx
  | cons hd tl ih =>
    obtain ⟨a, y⟩ := hd
    simp only [List.all_cons, Bool.and_eq_true, decide_eq_true_eq] at h
    simp only [List.lookup] at hx
    split at hx
    · rename_i heq
      have : pc = a := by simpa using heq
      subst this; exact h.1
    · exact ih h.2 hx

/-- The later of two codes agrees with the two side by side when its
addresses are outside the earlier one's range. -/
theorem agrees_two (l1 l2 : Code) (lo hi : Nat) (h1 : InRange l1 lo hi)
    (h2 : InRange l2 0 lo ∨ InRange l2 hi (2 ^ 64)) : Agrees (l1 ++ l2) l2 := by
  intro pc x hx
  show (l1 ++ l2).lookup pc = some x
  have hx' : l2.lookup pc = some x := hx
  rw [lookup_append_right l1 l2 pc (lookup_none_of_range l1 lo hi pc h1 (by
    rcases h2 with h2 | h2
    · have := h2 pc x hx'; omega
    · have := h2 pc x hx'; omega))]
  exact hx'

theorem Agrees.trans {c c1 c2 : Code} (h1 : Agrees c c1) (h2 : Agrees c1 c2) : Agrees c c2 :=
  fun pc x h => h1 pc x (h2 pc x h)

end Tl0.X86

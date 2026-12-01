/-
  No replay, over whole runs of nonce.tl (Ledger.Run.Reach: any ops, any
  arguments, the host setting the block timestamp and the fork between
  them, the clock never going back).

  - 2D nonces: once increment_nonce takes nonces[a][k] from n to n + 1,
    nonces[a][k] stays above n for ever: the transaction that used nonce n
    can never find it current again.
  - Expiring nonces: once check_and_mark_expiring_nonce records hash h at
    valid_before vb, no later mark of (h, vb) ever completes: while the
    clock is below vb the hash is live (ExpiringNonceReplay), and from vb on
    the window is closed (InvalidExpiringNonceExpiry). The transaction hash
    covers valid_before, so a replay is the same (h, vb).
-/
import Invariants.Nonce.Ops
import Invariants.Nonce.Run
import Invariants.nonce

open Ledger Ledger.Specs Ledger.Sym Ledger.Run

namespace Invariants.Nonce

/-- The host writes only the externs: block_timestamp (5) and pre_t11 (6). -/
theorem host_ext {st a b v : Nat} {s : Store} (h : HostOk nonce 5 st a b v s) : 5 ≤ st := by
  obtain ⟨h, _⟩ := h
  rcases st with _ | _ | _ | _ | _ | st <;> simp [nonce] at h ⊢

/-- Along every run, no 2D nonce goes down. -/
theorem nonces_reach_mono {s t : Store} (h : Reach nonce 5 s t) (a k : Nat) :
    s.get (0, a, k) ≤ t.get (0, a, k) := by
  refine reach_inv (sp := nonce) (ts := 5) (fun u => s.get (0, a, k) ≤ u.get (0, a, k)) ?_ ?_ h (Nat.le_refl _)
  · intro o ho args arrs u hu
    exact Nat.le_trans hu (nonce_nonce_mono.2 o ho args arrs u a k)
  · intro st a' b' v u hh hu
    have := host_ext hh
    rw [Store.get_set]
    split
    · rename_i he; simp only [Prod.mk.injEq] at he; omega
    · exact hu

/-- No replay of a 2D nonce: after a completed increment of nonces[a][k]
from n, every later state of every run has nonces[a][k] > n. -/
theorem nonce_no_replay (args : Nat → Nat) (arrs : Nat → List Nat) (s t : Store)
    (hok : (runOp nonce incr args arrs s).1 = .ok) (h : Reach nonce 5 (step nonce incr args arrs s) t) :
    s.get (0, args 0, args 1) < t.get (0, args 0, args 1) := by
  obtain ⟨_, _, hs⟩ := incr_ok args arrs s hok
  have := nonces_reach_mono h (args 0) (args 1)
  rw [hs, Store.get_set] at this
  simp at this
  omega

/-- What a run keeps about a hash recorded at vb: it is still recorded at
vb, or the clock has reached vb. -/
def Recorded (h vb : Nat) (u : Store) : Prop := u.get (1, h, 0) = vb ∨ vb ≤ u.get (5, 0, 0)

theorem recorded_reach {h vb : Nat} {s t : Store} (hr : Reach nonce 5 s t) (hs : Recorded h vb s) :
    Recorded h vb t := by
  refine reach_inv (sp := nonce) (ts := 5) (Recorded h vb) ?_ ?_ hr hs
  · intro o ho args arrs u hu
    have hts := externs_kept o ho args arrs u 5 0 0 (Nat.le_refl _)
    unfold Recorded at hu ⊢
    rw [hts]
    rcases hu with hu | hu
    · by_cases hl : u.get (5, 0, 0) < vb
      · left; rw [live_untouched o ho args arrs u h (by omega)]; exact hu
      · right; omega
    · right; exact hu
  · intro st a b v u hh hu
    have h5 := host_ext hh
    unfold Recorded at hu ⊢
    rw [Store.get_set, Store.get_set]
    have hne : ¬ (1, h, 0) = (st, a, b) := by simp only [Prod.mk.injEq]; omega
    simp only [hne, ↓reduceIte]
    split
    · rename_i he
      have := hh.2 he.symm
      rcases hu with hu | hu
      · left; exact hu
      · right; omega
    · exact hu

/-- No replay of an expiring nonce: after a completed mark of hash h at
valid_before vb, no mark of (h, vb) completes in any later state of any
run, whatever its slot argument. -/
theorem expiring_no_replay (args : Nat → Nat) (arrs : Nat → List Nat) (s t : Store)
    (hok : (runOp nonce mark args arrs s).1 = .ok) (h : Reach nonce 5 (step nonce mark args arrs s) t)
    (args' : Nat → Nat) (arrs' : Nat → List Nat) (h0 : args' 0 = args 0) (h1 : args' 1 = args 1) :
    (runOp nonce mark args' arrs' t).1 ≠ .ok := by
  obtain ⟨hseen, _⟩ := mark_ok args arrs s hok
  have hr := recorded_reach (h := args 0) (vb := args 1) h (Or.inl hseen)
  rcases hr with hr | hr
  · by_cases hl : t.get (5, 0, 0) < args 1
    · exact (mark_live_reverts args' arrs' t (by rw [h0]; omega)).1
    · exact (mark_expired_reverts args' arrs' t (by omega)).1
  · exact (mark_expired_reverts args' arrs' t (by omega)).1

/-- While the clock is below a live hash's expiry, every run leaves it
recorded: it cannot be evicted early. -/
theorem live_reach {h : Nat} {s t : Store} (hr : Reach nonce 5 s t) (_hl : s.get (5, 0, 0) < s.get (1, h, 0))
    (ht : t.get (5, 0, 0) < s.get (1, h, 0)) : t.get (1, h, 0) = s.get (1, h, 0) := by
  rcases recorded_reach (h := h) (vb := s.get (1, h, 0)) hr (Or.inl rfl) with h' | h'
  · exact h'
  · omega

end Invariants.Nonce

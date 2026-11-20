#!/usr/bin/env python3
"""Pure source/counter model ONLY. Does not compile TL, spawn children, or open sockets."""
from pathlib import Path
import hashlib, json, unittest
from refill_layer import reverse_refill_layer, OLD_SHA256, NEW_SHA256
R = Path(__file__).resolve().parents[3]
RAW = (R / 'src-tl/drivers/loadgen.tl').read_text()

class FuelTrap(Exception):
    pass

class Model:
    def __init__(self, depth, nb=160, initial=0):
        self.depth, self.nb = depth, nb
        self.q = initial
        self.live = initial
        self.next = 0
        self.sent = 0
        self.lost = 0
        self.answered = 0
        self.polls = 0
        self.trace = []
    def invariant(self):
        assert self.live == self.q
        assert 0 <= self.q <= self.depth <= 64
        assert self.sent == self.next
        assert self.sent + self.initial == self.lost + self.answered + self.live
    @property
    def initial(self):
        return getattr(self, '_initial', 0)
    def fill(self, bounded, losses=(), repeated=False):
        attempts = 0
        fuel = 64
        while self.q < self.depth and self.next < self.nb and (not bounded or attempts < 64):
            if fuel == 0:
                raise FuelTrap((attempts, self.next, self.q))
            fuel -= 1
            before = self.q
            # Mock lg_write: lose the whole queue, reconnect/retry, then enqueue
            # the CURRENT request exactly once and return prior queue length.
            lost = before if repeated or self.next in losses else 0
            self.q = before - lost + 1
            self.live = self.live + 1 - lost
            self.lost += lost
            self.next += 1
            self.sent += 1
            attempts += 1
            self.trace.append((self.next, before, lost, self.q, self.live))
            self.invariant()
        return attempts
    def poll(self):
        self.polls += 1
        self.answered += self.q
        self.live -= self.q
        self.q = 0
        self.invariant()

class Refill(unittest.TestCase):
    def test_exact_reversal(self):
        old = reverse_refill_layer(RAW)
        self.assertEqual(hashlib.sha256(old.encode()).hexdigest(), OLD_SHA256)
        self.assertEqual(hashlib.sha256(RAW.encode()).hexdigest(), NEW_SHA256)
        self.assertIn('while issued < LG_QD && lg_q[c] < depth && next < nb fuel LG_QD {', RAW)
        self.assertEqual(RAW.count('let issued = 0;'), 1)
        self.assertEqual(RAW.count('issued = issued + 1;'), 1)
    def test_no_loss_path_identical_for_every_initial_occupancy(self):
        for depth in (1, 3, 64):
            for occupancy in range(depth + 1):
                old, new = Model(depth, initial=occupancy), Model(depth, initial=occupancy)
                old._initial = new._initial = occupancy
                self.assertEqual(old.fill(False), new.fill(True))
                self.assertEqual(old.trace, new.trace)
    def test_depth64_old_trap_after_one_loss(self):
        old = Model(64)
        with self.assertRaises(FuelTrap):
            old.fill(False, losses={8})
        self.assertEqual((old.next, old.q, old.lost), (64, 56, 8))
        new = Model(64)
        self.assertEqual(new.fill(True, losses={8}), 64)
        self.assertEqual((new.next, new.q, new.lost), (64, 56, 8))
        new.poll()
        self.assertEqual(new.fill(True, losses={8}), 64)
        self.assertEqual(new.next, 128)
    def test_loss_and_progress_all_depths(self):
        for depth in (1, 3, 64):
            for repeated in (False, True):
                new = Model(depth)
                while new.next < new.nb:
                    before = new.next
                    attempts = new.fill(True, losses={1, 8, 70}, repeated=repeated)
                    self.assertGreater(attempts, 0)
                    self.assertLessEqual(attempts, 64)
                    self.assertGreater(new.next, before)
                    new.poll()
                self.assertEqual(new.next, 160)
                self.assertEqual(new.live, 0)
                self.assertEqual(new.lost + new.answered, 160)
    def test_old_depth3_recurring_losses_trap_but_depth1_safe(self):
        with self.assertRaises(FuelTrap):
            Model(3).fill(False, repeated=True)
        one = Model(1)
        self.assertEqual(one.fill(False, repeated=True), 1)
        self.assertEqual(one.q, 1)

if __name__ == '__main__':
    unittest.main()

#!/usr/bin/env python3
"""Lightweight pure controls only: NOT a TL compiler or execution claim."""
from collections import OrderedDict
import json
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[3]


def final_rows(rows, finalized):
    rows = sorted(rows, key=lambda r: r[0])
    last = max((h for h, cert in rows if cert is not None), default=-1)
    upto = rows[-1][0] if finalized >= rows[-1][0] else last
    return [(h, cert if cert is not None else '-') for h, cert in rows if h <= upto]


def want(old, new, keep):
    seen = set()
    recent = []
    for line in reversed(old + new):
        if line not in seen:
            seen.add(line)
            recent.append(line)
    return list(reversed(recent[:keep]))


class Controls(unittest.TestCase):
    def test_descendant_and_sort(self):
        self.assertEqual(final_rows([(3, None), (1, None), (2, 'c2')], 0), [(1, '-'), (2, 'c2')])
        self.assertEqual(final_rows([(3, None), (1, None), (2, None)], 3), [(1, '-'), (2, '-'), (3, '-')])
        self.assertEqual(final_rows([(1, None)], 0), [])

    def test_lru_not_sorted_unique(self):
        self.assertEqual(want(['a', 'b'], ['a', 'c', 'a'], 2), ['c', 'a'])
        self.assertEqual(want(['a'], ['b'], 0), [])

    def test_hash_cache_matches_shell_delete_on_replay(self):
        shell = {}
        slots = [None] * 1101
        for h in list(range(1, 2400)) + list(range(2320, 2450)):
            val = 'h' + str(h)
            shell[h] = val
            shell.pop(h - 1100, None)
            slots[h % 1101] = (h, val)
            if h >= 1100 and slots[(h - 1100) % 1101] is not None and slots[(h - 1100) % 1101][0] == h - 1100:
                slots[(h - 1100) % 1101] = None
            actual = dict(x for x in slots if x is not None)
            # Replaying old heights leaves shell's future-height files: cache
            # must retain those too until overwritten by a colliding residue.
            self.assertEqual(actual, shell)

    def test_build_launcher_preserves_explicit_compiler_contracts(self):
        code = (ROOT / 'src-tl/fetch_live/live.tl').read_text()
        build = code.split('fn fl_build_state(grind: u64) -> u64 {', 1)[1].split('\nfn fl_fetch', 1)[0]
        expected = [
            'fl_args(bufaddr(fls_env));',
            'fl_arg(fl_cat(bufaddr(fls_TL0C_eq), fl_tlc));',
            'fl_arg(bufaddr(fls_sh));',
            'fl_arg(fl_cat(fl_root, bufaddr(fls_buildpath)));',
            'fl_arg(bufaddr(fls_o));',
            'fl_arg(fl_cat(fl_source, bufaddr(fls_rt)));',
        ]
        offsets = [build.index(item) for item in expected]
        self.assertEqual(offsets, sorted(offsets))
        self.assertEqual(build.count('fl_arg(bufaddr(fls_o));'), 2)
        self.assertIn('if fl_build_stdin == 1 {', build)
        self.assertIn('fl_args(fl_tlc); fl_arg(bufaddr(fls_build0));', build)
        self.assertIn('if fl_build_stdin == 0 {', build)
        self.assertIn('fl_run(0, bufaddr(fls_nullpath), 0, 3600000)', build)

    def test_static_symbol_and_delimiter_controls(self):
        files = list((ROOT / 'src-tl/fetch_live').glob('*.tl')) + [ROOT / 'src-tl/drivers/fetch_live.tl']
        code = '\n'.join(p.read_text() for p in files)
        # Comments/string contents are not source identifiers/braces.
        clean = re.sub(r'"(?:\\.|[^"\\])*"|//[^\n]*', ' ', code)
        declarations = re.findall(r'\b(?:fn|var|const)\s+(fl\w*)', clean)
        self.assertEqual(len(declarations), len(set(declarations)), 'duplicate declaration')
        self.assertEqual(set(re.findall(r'\bfl\w*', clean)) - set(declarations), set(), 'undefined local name')
        stack = []
        for c in clean:
            if c in '([{':
                stack.append(c)
            elif c in ')]}':
                self.assertTrue(stack and stack.pop() == {')': '(', ']': '[', '}': '{'}[c])
        self.assertEqual(stack, [])
        self.assertNotIn('sh -c', code.replace('// Commands are argv arrays, never evaluated command strings.', ''))


if __name__ == '__main__':
    unittest.main()

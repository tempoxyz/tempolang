#!/usr/bin/env python3
"""Python arithmetic/protocol controls ONLY: no TL compiler or native process."""
import ast
import io
import hashlib
import json
from pathlib import Path
import unittest
import tempfile
from unittest.mock import patch

import fixtures as f
import run as gate


class Controls(unittest.TestCase):
    def test_python_syntax(self):
        for path in Path(__file__).parent.glob('*.py'):
            ast.parse(path.read_text(), filename=str(path))

    def test_model_and_input_only_encoding(self):
        count = 0
        cases = set()
        for count, row in enumerate(f.requests(), 1):
            self.assertEqual(set(row), {'tick', 'q2b', 'up_raw', 'out_offset', 'input_offset', 'before'})
            record = f.pack_request(row)
            self.assertEqual(len(record), f.INPUT_BYTES)
            self.assertEqual(f.unpack_request(record), row)
            arena = bytes.fromhex(row['before'])
            pos = row['input_offset']
            amount = int.from_bytes(arena[pos:pos + 32], 'little')
            if f.outcome(row) == 'SIGILL':
                for model in (f.split, f.reference):
                    with self.assertRaises(f.TickOverflow):
                        model(amount, row['tick'], row['q2b'], row['up_raw'])
                with self.assertRaises(f.TickOverflow):
                    f.expected(row)
            else:
                self.assertEqual(f.split(amount, row['tick'], row['q2b'], row['up_raw']),
                                 f.reference(amount, row['tick'], row['q2b'], row['up_raw']))
                want = f.expected(row)
                self.assertEqual(len(want), f.OUTPUT_BYTES)
                cases.add((row['q2b'], row['up_raw'], want[0]))
        self.assertEqual(count, 42364)
        self.assertEqual(sum(1 for _ in f.indexed_requests('return')), 34340)
        self.assertEqual(sum(1 for _ in f.indexed_requests('SIGILL')), 8024)
        self.assertLessEqual(count, f.MAX_CASES)
        self.assertLess(count * f.INPUT_BYTES, 16777216)
        self.assertEqual(cases, {(d, up, fits) for d in (False, True) for up in (0, 7) for fits in (0, 1)})
        print(f'Python-only fixture/model controls: {count} cases, {count * f.INPUT_BYTES} input bytes')

    def test_directed_semantics_and_mutants(self):
        # Raw helpers TRAP, never wrap the tick addition into a price.
        for tick in (f.WRAP + 1, f.WRAP + 2, f.U64):
            for direction in (False, True):
                for amount in (0, 1, f.U128 + 1, f.U256):
                    for up in (0, 7):
                        for model in (f.reference, f.split):
                            with self.assertRaises(f.TickOverflow):
                                model(amount, tick, direction, up)
        self.assertEqual(f.checked_price(f.WRAP), f.U64)
        # The independent PRICE core is total at zero; this is NOT a raw
        # tick-wrapper result (checked 67232+tick can never yield zero).
        for amount in (0, 1, f.U128 + 1, f.U256):
            for up in (0, 7):
                self.assertEqual(f.price_reference(amount, 0, True, up), (0, 1))
                self.assertEqual(f.split_price(amount, 0, True, up), (0, 1))
        self.assertNotEqual(f.reference(1, 0, False, 7), f.reference(1, 0, False, 0))
        out, _ = f.reference(f.U256, 0, False, 0)
        self.assertNotEqual(out, f.U256 * 67232 // 100000)
        # Core amount arithmetic still wraps, independently of tick overflow.
        self.assertEqual(f.price_reference(f.U256, 1, False, 7), (0, 1))
        self.assertEqual(f.split_price(f.U256, 1, False, 7), (0, 1))
        self.assertNotEqual((f.U256 + 99999) // 100000, 0)
        out, fits = f.reference(f.U256, 30768, False, 0)
        self.assertEqual(fits, 0)
        self.assertGreater(out, f.U128)

    def test_byte_mutants_and_aliases(self):
        killed = set()
        offsets = set()
        for _, row in f.indexed_requests('return'):
            before = bytes.fromhex(row['before'])
            record = f.expected(row)
            fits, arena = record[0], record[1:]
            pos, inp = row['out_offset'], row['input_offset']
            word = arena[pos:pos + 32]
            # Check guards AND output over whole arena, not numeric returns.
            self.assertEqual(arena[:pos], before[:pos])
            self.assertEqual(arena[pos + 32:], before[pos + 32:])
            offsets.add((pos < inp, pos == inp, pos > inp))
            mutants = {}
            for size in (8, 16):
                wrong = bytearray(before)
                wrong[pos:pos + size] = word[:size]
                mutants[f'copy-low{size * 8}'] = bytes([fits]) + wrong
            wrong = bytearray(before)
            wrong[pos:pos + 32] = word[::-1]
            mutants['big-endian'] = bytes([fits]) + wrong
            if fits == 0:
                mutants['skip-write-on-false'] = bytes([fits]) + before
            # Reading the source after starting output writes corrupts overlap.
            if inp < pos < inp + 32:
                wrong = bytearray(before)
                for i in range(32):
                    wrong[pos + i] = wrong[inp + i]
                snapshot = bytearray(before)
                snapshot[pos:pos + 32] = before[inp:inp + 32]
                if wrong != snapshot:
                    killed.add('forward-overlap-copy')
            killed.update(name for name, wrong in mutants.items() if wrong != record)
        self.assertEqual(offsets, {(True, False, False), (False, True, False), (False, False, True)})
        self.assertEqual(killed, {'copy-low64', 'copy-low128', 'big-endian',
                                 'skip-write-on-false', 'forward-overlap-copy'})

    def test_capture_checker_rejects_bad_stream(self):
        row = next(f.requests())
        good = f.expected(row)
        # Reduce ONLY the external verifier's enumeration to one fixed case.
        with patch.object(f, 'requests', return_value=iter([row])):
            self.assertEqual(f.verify(io.BytesIO(good)), 1)
        for wrong in (b'', good[:-1], bytes([1 - good[0]]) + good[1:], good + b'x', good[:-1] + bytes([good[-1] ^ 1])):
            with patch.object(f, 'requests', return_value=iter([row])):
                with self.assertRaises(ValueError):
                    f.verify(io.BytesIO(wrong))

    def test_bad_request_headers(self):
        record = bytearray(f.pack_request(next(f.requests())))
        for index, value in ((8, 2), (9, 1), (10, 97), (11, 31), (12, 1)):
            wrong = bytearray(record)
            wrong[index] = value
            with self.assertRaises(ValueError):
                f.unpack_request(wrong)

    def test_static_adapter_contract(self):
        here = Path(__file__).parent
        adapter = gate.production_binding((gate.ROOT / gate.BINDING).read_bytes()).decode()
        model = (gate.ROOT / gate.MODEL).read_text()
        # Source-shape guards, explicitly NOT TL proof/behavior evidence.
        self.assertIn('lr_copy(a, amount);', adapter)
        self.assertIn('up != 0', adapter)
        self.assertIn('let price = 67232 + tick;', adapter)
        self.assertIn('lr_set(a + 32, price, 0, 0, 0);', adapter)
        self.assertLess(adapter.index('let price = 67232 + tick;'), adapter.index('lr_copy(a, amount);'))
        self.assertIn('price_arg: u64', model)
        self.assertIn('price = price_arg;', model)
        self.assertNotIn('TICK_WRAP', model)
        self.assertIn('if tlg_dex_price_kernel_convert(a) != 0 { exit(95); }', adapter)
        write = 'lr_copy(out, b + 32 * tlg_dex_price_kernel_S_output);'
        ret = 'return load64(b + 32 * tlg_dex_price_kernel_S_fits);'
        self.assertLess(adapter.index(write), adapter.index(ret))
        self.assertNotIn('P_rd', adapter.replace('// Full 32-byte LE write, including fits=false. Not numeric P_rd / BE ABI.', ''))
        for source in (adapter, model):
            # Strip comments before matching prohibited proof-weakening code.
            code = '\n'.join(line.split('//')[0] for line in source.splitlines())
            for banned in ('extern ', 'witness ', 'require ', '@pre(', '@trusted('):
                self.assertNotIn(banned, code)
        self.assertNotIn('node ', '\n'.join(line.split('//')[0] for line in model.splitlines()))

    def test_prepare_never_executes(self):
        with tempfile.TemporaryDirectory(prefix='dex-price-static-') as tmp:
            out = Path(tmp)
            # Preparing artifacts must never execute even a compiler probe.
            with patch.object(gate.subprocess, 'run', side_effect=AssertionError('subprocess forbidden')):
                manifest = gate.prepare(out)
            self.assertEqual(manifest['total_cases'], 42364)
            self.assertEqual(manifest['normal_return_cases'], 34340)
            self.assertEqual(manifest['expected_sigill_cases'], 8024)
            self.assertTrue(manifest['trap_execution'].startswith('NOT_RUN'))
            self.assertEqual((out / 'normal-requests.bin').stat().st_size, 34340 * f.INPUT_BYTES)
            self.assertEqual((out / 'trap-requests.bin').stat().st_size, 8024 * f.INPUT_BYTES)
            self.assertEqual(hashlib.sha256((out / 'requests.bin').read_bytes()).hexdigest(),
                             '5196b1da33378bd7b40fb9c80e004cdc355856821ec6e67a837b0fd48b965abd')
            expectations = [json.loads(line) for line in (out / 'expectations.jsonl').read_text().splitlines()]
            self.assertEqual([row['case_id'] for row in expectations], list(range(42364)))
            self.assertEqual(sum(row['expected'] == 'SIGILL' for row in expectations), 8024)
            self.assertEqual(expectations[34340], dict(case_id=34340, expected='SIGILL'))
            self.assertFalse((out / 'generated.src.tl').exists())
            self.assertFalse((out / 'result.json').exists())
            self.assertEqual((out / 'requests.bin').stat().st_size,
                             42364 * f.INPUT_BYTES)
            with (out / 'requests.bin').open('rb') as source:
                self.assertEqual(f.unpack_request(source.read(f.INPUT_BYTES)), next(f.requests()))
            self.assertEqual((out / 'inputs' / gate.MODEL).read_bytes(),
                             (gate.ROOT / gate.MODEL).read_bytes())
            old = (out / 'old_helpers.tl').read_bytes()
            production = (gate.ROOT / gate.LEGACY).read_bytes()
            self.assertIn(gate.extract(production, 'dx_b2q'), old)
            self.assertIn(gate.extract(production, 'dx_q2b'), old)
            self.assertNotIn(b'dxk_convert', old)

    def test_actual_signal_arm_protocol_with_mocked_processes(self):
        # Harness controls ONLY. Mocked results are never native evidence.
        rows = list(f.indexed_requests('SIGILL'))[:2]
        binaries = {name: Path('/not-executed') / name for name in ('old', 'generated')}
        completed = gate.subprocess.CompletedProcess([], -gate.signal.SIGILL, b'', b'')
        with tempfile.TemporaryDirectory(prefix='dex-trap-control-') as tmp:
            out = Path(tmp)
            with patch.object(f, 'indexed_requests', return_value=iter(rows)), \
                    patch.object(gate.subprocess, 'run', return_value=completed) as run:
                report = gate.execute_traps(binaries, out, dict(expected_sigill_cases=2))
            self.assertEqual(report['status'], 'PASS')
            self.assertEqual(report['core_dump_limit_bytes'], 0)
            self.assertEqual(report['budget_seconds'], 180)
            self.assertEqual(run.call_count, 4)
            for call in run.call_args_list:
                self.assertEqual(len(call.kwargs['input']), 144)
                self.assertIs(call.kwargs['preexec_fn'], gate.no_core_dumps)
                self.assertLessEqual(call.kwargs['timeout'], 1)
                self.assertGreater(call.kwargs['timeout'], 0)
                self.assertNotIn('env', call.kwargs)
            for name in binaries:
                self.assertEqual(report['arms'][name], dict(attempted=2, sigill_passed=2))
                receipts = [json.loads(line) for line in (out / f'{name}-trap-receipts.jsonl').read_text().splitlines()]
                self.assertEqual([row['case_id'] for row in receipts], [case_id for case_id, _ in rows])
                for receipt, (_, row) in zip(receipts, rows):
                    self.assertEqual(set(receipt), {'case_id', 'input_sha256', 'returncode', 'output_len'})
                    self.assertEqual(receipt['input_sha256'], hashlib.sha256(f.pack_request(row)).hexdigest())
                    self.assertEqual(receipt['returncode'], -gate.signal.SIGILL)
                    self.assertEqual(receipt['output_len'], 0)

    def test_signal_arm_fails_immediately_with_mocked_wrong_results(self):
        row = next(f.indexed_requests('SIGILL'))
        for rc, stdout, stderr in ((0, b'', b''), (-gate.signal.SIGILL, b'x', b''),
                                   (-gate.signal.SIGILL, b'', b'x')):
            with self.subTest(rc=rc, stdout=stdout, stderr=stderr), \
                    tempfile.TemporaryDirectory(prefix='dex-trap-reject-') as tmp:
                out = Path(tmp)
                completed = gate.subprocess.CompletedProcess([], rc, stdout, stderr)
                with patch.object(f, 'indexed_requests', return_value=iter([row])), \
                        patch.object(gate.subprocess, 'run', return_value=completed) as run:
                    with self.assertRaises(ValueError):
                        gate.execute_traps({'old': Path('/not-executed/old'),
                                            'generated': Path('/not-executed/generated')},
                                           out, dict(expected_sigill_cases=1))
                self.assertEqual(run.call_count, 1)
                report = json.loads((out / 'trap-result.json').read_text())
                self.assertEqual(report['status'], 'FAIL')
                self.assertEqual(report['arms']['old'], dict(attempted=1, sigill_passed=0))
                self.assertEqual(report['arms']['generated'], dict(attempted=0, sigill_passed=0))

    def test_signal_arm_timeout_with_mocked_process(self):
        row = next(f.indexed_requests('SIGILL'))
        with tempfile.TemporaryDirectory(prefix='dex-trap-timeout-') as tmp:
            out = Path(tmp)
            with patch.object(f, 'indexed_requests', return_value=iter([row])), \
                    patch.object(gate.subprocess, 'run', side_effect=gate.subprocess.TimeoutExpired('mock', 1)) as run:
                with self.assertRaises(TimeoutError):
                    gate.execute_traps({'old': Path('/not-executed')}, out,
                                       dict(expected_sigill_cases=1))
            self.assertEqual(run.call_count, 1)
            report = json.loads((out / 'trap-result.json').read_text())
            self.assertEqual(report['status'], 'FAIL')
            receipt = json.loads((out / 'old-trap-receipts.jsonl').read_text())
            self.assertIsNone(receipt['returncode'])
            self.assertEqual(receipt['output_len'], 0)

    def test_core_guard_and_actual_signal_policy(self):
        # Mocked resource call verifies guard authoring, not native behavior.
        with patch.object(gate.resource, 'setrlimit') as limit:
            gate.no_core_dumps()
        limit.assert_called_once_with(gate.resource.RLIMIT_CORE, (0, 0))
        source = Path(gate.__file__).read_text()
        self.assertIn('completed.returncode != -signal.SIGILL', source)
        self.assertIn('preexec_fn=no_core_dumps', source)
        self.assertIn("report['full_corpus_parity_pass'] = False", source)
        self.assertNotIn('INCOMPLETE_TRAP_ARM_DEFERRED', source)
        self.assertNotIn('raise SystemExit(3)', source)
        self.assertNotIn('os.kill(', source)
        self.assertNotIn('killpg(', source)
        driver = (Path(__file__).parent / 'driver.tl').read_text()
        set_guard = 'if syscall6(157, 4, 0, 0, 0, 0, 0) != 0 { return 85; }'
        get_guard = 'if syscall6(157, 3, 0, 0, 0, 0, 0) != 0 { return 86; }'
        self.assertLess(driver.index(set_guard), driver.index(get_guard))
        self.assertLess(driver.index(get_guard), driver.index('    w_init();'))
        self.assertEqual(driver.count('syscall6('), 2)


    def test_pinned_legacy_and_actual_production_binding(self):
        # Original function bytes, not a live node twin. Only the final blank
        # line is omitted; reconstruct and pin the complete original as well.
        source = (gate.ROOT / gate.LEGACY).read_bytes()
        self.assertEqual(hashlib.sha256(source).hexdigest(),
                         '374055cd9c46622ae5c645fbc6b69aef68c013eac4abf76ac2634161e68da247')
        self.assertEqual(hashlib.sha256(source + b'\n').hexdigest(),
                         '3b6c213460b2a0d63d8e673a5b718e4f3645c4506e53f93bde7979ba1ad5a14d')
        for name in ('dx_alloc', 'dx_w', 'dx_fits128', 'dx_b2q', 'dx_q2b'):
            body = gate.extract(source, name)
            self.assertIn(body, source)
            self.assertEqual(body.count(b'fn ' + name.encode() + b'('), 1)
            with self.assertRaises(ValueError):
                gate.extract(source + b'\n' + body, name)
        live = (gate.ROOT / gate.PRICE).read_text()
        binding = gate.production_binding((gate.ROOT / gate.BINDING).read_bytes())
        for name in ('dx_b2q', 'dx_q2b'):
            self.assertEqual(live.count('fn ' + name + '('), 1)
            body = gate.extract(binding, name)
            self.assertIn(b'return dx_price_convert(', body)
            self.assertNotIn(b'w_mul(', body)
            self.assertNotIn(b'w_div(', body)
        runner = Path(gate.__file__).read_text()
        self.assertIn("adapter = production_binding((out / 'inputs' / BINDING).read_bytes())", runner)
        self.assertIn("mod != (out / 'inputs' / MODULE).read_bytes()", runner)
        self.assertIn('module = invoke([str(generator), MODEL, PREFIX]', runner)


    def test_integrated_binding_context_and_pending_checks(self):
        source = (gate.ROOT / gate.PRICE).read_bytes()
        binding = gate.production_binding(source)
        self.assertEqual(gate.BINDING, gate.PRICE)
        self.assertFalse((gate.ROOT / 'src-tl/node/pc_dex_price.tl').exists())
        self.assertIn(b'@total @span(d, 32) fn tlg_dex_price_kernel_get(', binding)
        self.assertIn(b'@total @span(v, 32) fn tlg_dex_price_kernel_put(', binding)
        self.assertEqual(binding.count(b'if s > 3 { exit(94); }'), 2)
        for wrong in (source.replace(gate.BINDING_BEGIN, b''),
                      source + gate.BINDING_BEGIN,
                      source.replace(gate.BINDING_END, b''),
                      source + gate.extract(source, 'dx_b2q')):
            with self.assertRaises(ValueError):
                gate.production_binding(wrong)



    def test_shared_runtime_checked_candidate_shape_only(self):
        # Static authoring guard only: native compiler/proof is a separate gate.
        source = (gate.ROOT / 'src-tl/node/pc_lg.tl').read_bytes()
        bodies = {name: gate.extract(source, name).decode()
                  for name in ('lr_cmp', 'lr_mul', 'lr_kw', 'lr_mulc', 'lr_divc')}
        for name, body in bodies.items():
            self.assertIn('@total @span(', body)
            for banned in ('@trusted(', '@pre(', 'extern ', 'witness ', 'require '):
                self.assertNotIn(banned, body)
        self.assertIn(b'var lr_k: [u8; 32];', source)
        self.assertIn('let k = bufaddr(lr_k);', bodies['lr_kw'])
        self.assertIn('lr_set(k, c, 0, 0, 0);', bodies['lr_kw'])
        self.assertIn('return k;', bodies['lr_kw'])
        self.assertNotIn('arena_alloc(', bodies['lr_kw'])
        self.assertIn('let s = w_s();', bodies['lr_mul'])
        self.assertIn('w_mulp_s(s, a, b, 1);', bodies['lr_mul'])
        self.assertIn('let p = s + W_P;', bodies['lr_mul'])
        self.assertNotIn('w_mulp(', bodies['lr_mul'])
        overflow = 'if (load64(p + 32) | load64(p + 40) | load64(p + 48) | load64(p + 56)) != 0 {'
        self.assertIn(overflow, bodies['lr_mul'])
        self.assertLess(bodies['lr_mul'].index('return 1;'),
                        bodies['lr_mul'].index('lr_copy(d, p);'))
        self.assertIn('return lr_mul(d, a, lr_kw(c));', bodies['lr_mulc'])
        self.assertIn('w_div(d, a, lr_kw(c));', bodies['lr_divc'])
        # Reassociation changes no offset on the valid 32-byte span domain.
        for base in (0, 1, 32, f.U64 - 32):
            for k in range(4):
                self.assertEqual(base + 24 - 8 * k, base + (24 - 8 * k))
                self.assertLessEqual(base + (24 - 8 * k) + 8, base + 32)
        self.assertIn('load64(a + (24 - 8 * k))', bodies['lr_cmp'])
        self.assertIn('load64(b + (24 - 8 * k))', bodies['lr_cmp'])


if __name__ == '__main__':
    unittest.main(verbosity=2)

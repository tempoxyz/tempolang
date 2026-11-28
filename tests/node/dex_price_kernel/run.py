#!/usr/bin/env python3
"""Finite native gate for the production price binding; not a deployment receipt.

Default only prepares input/source artifacts (no subprocess). --execute is a
heavy operation: only run with explicit permission from the heavy-lane owner.
It executes value cases in bulk and each expected-SIGILL record in a fresh
process using the SAME built ELF. Each trap child has a 1s timeout and core
dumps disabled; both trap arms share one 180s budget inside root supervision.
Only actual complete value AND signal coverage can produce a full finite PASS.
No environment variable overrides; wrappers/SHIPPY_REMOTE are left untouched.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import resource
import signal
import subprocess
import time

import fixtures

ROOT = Path(__file__).resolve().parents[3]
HERE = Path(__file__).resolve().parent
MODEL = 'examples/precompiles/dex_price_kernel.tl'
PRICE = 'src-tl/node/pc_dex.tl'
BINDING = PRICE
BINDING_BEGIN = b'// ---- gen0 price binding begin ----\n'
BINDING_END = b'// ---- gen0 price binding end ----\n'
MODULE = 'src-tl/node/pc_lg_dex_price_kernel.tl'
LEGACY = 'tests/node/dex_price_kernel/legacy_price.tl'
PREFIX = 'tlg_dex_price_kernel'
GEN0_PARTS = ('rt', 'sys', 'u256', 'num', 'lex', 'parse', 'prover',
              'check', 'x86', 'flow', 'errs', 'lin', 'aara', 'costw', 'gen0',
              'drivers/gen0')
RUNTIME_PARTS = ('src-tl/rt.tl', 'src-tl/sys.tl', 'src-tl/exec/word.tl',
                 'src-tl/node/pc_lg.tl')
# Only a private bounded scratch allocator and byte-zeroing shim. The old
# price functions, dx_w, dx_alloc and fits128 are extracted EXACT source.
SUPPORT = b'''const DX_HEAP = 512;
var dx_heap: u64;
var dx_hp: u64;
var dpk_heap: [u8; 512];
fn hd_zero(d: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 512 { store8(d + i, 0); i = i + 1; }
    return 0;
}
@legacy;
'''


def sha(data):
    return hashlib.sha256(data).hexdigest()


def extract(source, name):
    """Exact production bytes including same-line annotations; fail closed."""
    lines = source.splitlines(keepends=True)
    starts = [i for i, line in enumerate(lines)
              if re.match(rb'^(?:@[^\n]* )?fn ' + re.escape(name.encode()) + rb'\(', line)]
    if len(starts) != 1:
        raise ValueError(f'expected one {name} in production source')
    start = starts[0]
    end = next(i for i in range(start + 1, len(lines)) if lines[i].rstrip(b'\r\n') == b'}')
    return b''.join(lines[start:end + 1])



def production_binding(source):
    """Exact marked live bytes, retaining the original file's legacy context.

    No arithmetic/call rewriting: this is the actual production section, not
    a second adapter. All named functions must occur uniquely in the full file.
    """
    if source.count(BINDING_BEGIN) != 1 or source.count(BINDING_END) != 1:
        raise ValueError('production binding markers missing or duplicated')
    before, rest = source.split(BINDING_BEGIN)
    body, after = rest.split(BINDING_END)
    if not before or not after or b'@legacy;' not in after:
        raise ValueError('production binding lacks original legacy file context')
    for name in ('tlg_dex_price_kernel_get', 'tlg_dex_price_kernel_put',
                 'dx_price_convert', 'dx_b2q', 'dx_q2b'):
        if extract(source, name) != extract(body, name):
            raise ValueError('binding does not contain sole live definition '+name)
    for declaration in (b'var dx_price_args: [u8; 128];',
                        b'var dx_price_state: [u8; 128];'):
        if source.count(declaration) != 1 or body.count(declaration) != 1:
            raise ValueError('private binding storage missing or duplicated')
    return body + b'\n@legacy;\n'


def prepare(out):
    """Lightweight file authoring only; does NOT run gen0 or a TL compiler."""
    inputs = {}
    paths = [MODEL, PRICE, BINDING, MODULE, LEGACY, *RUNTIME_PARTS,
             *(f'src-tl/{part}.tl' for part in GEN0_PARTS),
             *(f'tests/node/dex_price_kernel/{name}' for name in
               ('driver.tl', 'fixtures.py', 'run.py', 'test_controls.py', 'run.sh'))]
    for path in dict.fromkeys(paths):
        inputs[path] = (ROOT / path).read_bytes()
        dest = out / 'inputs' / path
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(inputs[path])
    count = 0
    counts = {'return': 0, 'SIGILL': 0}
    # Original full input corpus is unchanged; outcome files are separate
    # evidence, NEVER compiler/helper input or synthetic signal generation.
    with (out / 'requests.bin').open('xb') as sink, \
            (out / 'normal-requests.bin').open('xb') as normal, \
            (out / 'trap-requests.bin').open('xb') as traps, \
            (out / 'expectations.jsonl').open('x') as expectations:
        for case_id, row in fixtures.indexed_requests():
            count += 1
            if count > fixtures.MAX_CASES:
                raise ValueError('too many cases for native finite fuel')
            record = fixtures.pack_request(row)
            sink.write(record)
            expected = fixtures.outcome(row)
            counts[expected] += 1
            (normal if expected == 'return' else traps).write(record)
            expectations.write(json.dumps(dict(case_id=case_id, expected=expected)) + '\n')
    if count == 0 or count * fixtures.INPUT_BYTES >= 16777216:
        raise ValueError('fixture empty or exceeds runtime stdin capacity')
    legacy = inputs[LEGACY]
    support = SUPPORT + b'\n'.join(extract(legacy, name) for name in
                                  ('dx_alloc', 'dx_w', 'dx_fits128')) + b'\n@legacy;\n'
    (out / 'support.tl').write_bytes(support)
    old = b'\n'.join(extract(legacy, name) for name in ('dx_b2q', 'dx_q2b')) + b'\n@legacy;\n'
    (out / 'old_helpers.tl').write_bytes(old)
    runtime = [inputs[path] for path in RUNTIME_PARTS]
    driver = inputs['tests/node/dex_price_kernel/driver.tl']
    # Unit separators preserve original file-local legacy/checked contexts.
    def unit(parts):
        return b'\n\x1c'.join(parts) + b'\n\x1c'
    (out / 'old.src.tl').write_bytes(unit([*runtime, support, old, driver]))
    gen0_src = b'\n'.join(inputs[f'src-tl/{part}.tl'] for part in GEN0_PARTS) + b'\n'
    (out / 'gen0.src.tl').write_bytes(gen0_src)
    manifest = dict(scope='PREPARED ONLY; no TL acceptance/native execution', total_cases=count,
                    normal_return_cases=counts['return'], expected_sigill_cases=counts['SIGILL'],
                    trap_execution='NOT_RUN; requires actual per-record signal evidence',
                    record_input_bytes=fixtures.INPUT_BYTES, record_output_bytes=fixtures.OUTPUT_BYTES,
                    production_helpers_sha256=sha(old),
                    inputs_sha256={path: sha(data) for path, data in inputs.items()},
                    requests_sha256=sha((out / 'requests.bin').read_bytes()),
                    normal_requests_sha256=sha((out / 'normal-requests.bin').read_bytes()),
                    trap_requests_sha256=sha((out / 'trap-requests.bin').read_bytes()),
                    expectations_sha256=sha((out / 'expectations.jsonl').read_bytes()))
    (out / 'prepared.json').write_text(json.dumps(manifest, indent=2) + '\n')
    return manifest


def invoke(argv, out, name, timeout, input_path=None):
    # Only the direct compiler/gen0/helper process, no shell and no network.
    # Fail closed on nonzero status OR any diagnostics. Preserve environment.
    with (out / f'{name}.stdout').open('wb') as stdout, (out / f'{name}.stderr').open('wb') as stderr:
        if input_path is None:
            subprocess.run(argv, cwd=ROOT, stdin=subprocess.DEVNULL, stdout=stdout,
                           stderr=stderr, check=True, timeout=timeout)
        else:
            with input_path.open('rb') as stdin:
                subprocess.run(argv, cwd=ROOT, stdin=stdin, stdout=stdout,
                               stderr=stderr, check=True, timeout=timeout)
    if (out / f'{name}.stderr').stat().st_size:
        raise ValueError(f'{name}: nonempty diagnostics')
    return out / f'{name}.stdout'


def build(compiler, source, out, name):
    binary = invoke([str(compiler), 'build0'], out, name, 300, source)
    if binary.read_bytes()[:4] != b'\x7fELF':
        raise ValueError(f'{name}: output is not ELF')
    binary.chmod(0o700)
    return binary


def no_core_dumps():
    # Resource guard ONLY: preserve real SIGILL, but never write crash cores.
    # No environment changes, signal generation, or native arithmetic changes.
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))


def execute_traps(binaries, out, manifest):
    """Actual one-record ELF executions; no synthetic signal or expected input."""
    started = time.monotonic()
    deadline = started + 180
    report = dict(status='RUNNING', budget_seconds=180, per_child_timeout_seconds=1,
                  core_dump_limit_bytes=0, core_limit_scope='resource guard only',
                  expected_cases_per_arm=manifest['expected_sigill_cases'],
                  arms={name: dict(attempted=0, sigill_passed=0) for name in binaries})
    receipts = {name: (out / f'{name}-trap-receipts.jsonl').open('x') for name in binaries}
    try:
        for case_id, row in fixtures.indexed_requests('SIGILL'):
            record = fixtures.pack_request(row)  # original144 input bytes ONLY
            input_hash = sha(record)
            for name, binary in binaries.items():
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise TimeoutError('global180s trap budget exhausted')
                report['arms'][name]['attempted'] += 1
                try:
                    # These fixed helper ELFs do not fork in the driver path.
                    # subprocess.run kills AND waits for its direct child on
                    # timeout; root Owned supervision bounds the whole tree.
                    completed = subprocess.run([str(binary)], cwd=ROOT, input=record,
                                               stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                               check=False, timeout=min(1, remaining),
                                               preexec_fn=no_core_dumps)
                except subprocess.TimeoutExpired as error:
                    receipts[name].write(json.dumps(dict(case_id=case_id, input_sha256=input_hash,
                                                        returncode=None, output_len=len(error.stdout or b''))) + '\n')
                    receipts[name].flush()
                    raise TimeoutError(f'{name}: trap case {case_id} exceeded child/global deadline') from error
                receipts[name].write(json.dumps(dict(case_id=case_id, input_sha256=input_hash,
                                                    returncode=completed.returncode,
                                                    output_len=len(completed.stdout))) + '\n')
                receipts[name].flush()
                if completed.returncode != -signal.SIGILL or completed.stdout or completed.stderr:
                    (out / 'trap-failure.stdout').write_bytes(completed.stdout)
                    (out / 'trap-failure.stderr').write_bytes(completed.stderr)
                    raise ValueError(f'{name}: case {case_id}: expected actual SIGILL with empty output; '
                                     f'rc={completed.returncode}, stdout={len(completed.stdout)}, '
                                     f'stderr={len(completed.stderr)}')
                report['arms'][name]['sigill_passed'] += 1
                if time.monotonic() > deadline:
                    raise TimeoutError('global180s trap budget exhausted')
        for arm in report['arms'].values():
            if arm['sigill_passed'] != manifest['expected_sigill_cases']:
                raise ValueError('trap enumeration/count differs from prepared full corpus')
        report['status'] = 'PASS'
        return report
    except BaseException as error:
        report['status'] = 'FAIL'
        report['failure'] = type(error).__name__ + ': ' + str(error)
        raise
    finally:
        for stream in receipts.values():
            stream.close()
        report['elapsed_seconds'] = time.monotonic() - started
        (out / 'trap-result.json').write_text(json.dumps(report, indent=2) + '\n')


def execute(compiler, out, manifest):
    compiler = compiler.resolve(strict=True)
    report = dict(manifest, scope='FINITE full-corpus native value+SIGILL differential; not full node/protocol proof',
                  compiler_sha256=sha(compiler.read_bytes()), arms={})
    # gen0 performs parse/check/flow_check BEFORE it prints an accepted module.
    # Never hand-author generated arithmetic or force acceptance with premises.
    generator = build(compiler, out / 'gen0.src.tl', out, 'gen0-build')
    frozen_model = out / 'inputs' / MODEL
    if (ROOT / MODEL).read_bytes() != frozen_model.read_bytes():
        raise ValueError('canonical model differs from frozen input')
    module = invoke([str(generator), MODEL, PREFIX], out, 'generate', 60)
    mod = module.read_bytes()
    if not mod.startswith(b'// Generated by gen0 from examples/precompiles/dex_price_kernel.tl:') or b'fn tlg_dex_price_kernel_convert(a: u64)' not in mod:
        raise ValueError('no accepted generated conversion module')
    if (ROOT / MODEL).read_bytes() != frozen_model.read_bytes():
        raise ValueError('canonical model changed during generation')
    if mod != (out / 'inputs' / MODULE).read_bytes():
        raise ValueError('committed canonical generated module is stale')
    report['generated_sha256'] = sha(mod)
    runtime = [(out / 'inputs' / path).read_bytes() for path in RUNTIME_PARTS]
    adapter = production_binding((out / 'inputs' / BINDING).read_bytes())
    (out / 'binding.src.tl').write_bytes(adapter)
    driver = (out / 'inputs/tests/node/dex_price_kernel/driver.tl').read_bytes()
    support = (out / 'support.tl').read_bytes()
    candidate = b'\n\x1c'.join([*runtime, support, mod, adapter, driver]) + b'\n\x1c'
    (out / 'generated.src.tl').write_bytes(candidate)
    outputs = []
    binaries = {}
    for name in ('old', 'generated'):
        source = out / f'{name}.src.tl'
        binary = build(compiler, source, out, f'{name}-build')
        binaries[name] = binary
        actual = invoke([str(binary)], out, f'{name}-run', 60, out / 'normal-requests.bin')
        if actual.stat().st_size != manifest['normal_return_cases'] * fixtures.OUTPUT_BYTES:
            raise ValueError(f'{name}: unexpected capture size')
        with actual.open('rb') as stream:
            count = fixtures.verify(stream)
        report['arms'][name] = dict(cases=count, source_sha256=sha(source.read_bytes()),
                                   binary_sha256=sha(binary.read_bytes()), output_sha256=sha(actual.read_bytes()))
        outputs.append(actual.read_bytes())
    if outputs[0] != outputs[1]:
        raise ValueError('old/generated output bytes differ')
    report['normal_old_generated_equal'] = True
    report['normal_return_cases_executed_per_arm'] = manifest['normal_return_cases']
    report['status'] = 'RUNNING_TRAP_ARM'
    report['full_corpus_parity_pass'] = False
    (out / 'result.json').write_text(json.dumps(report, indent=2) + '\n')
    try:
        report['traps'] = execute_traps(binaries, out, manifest)
    except BaseException as error:
        report['status'] = 'FAIL'
        report['failure'] = type(error).__name__ + ': ' + str(error)
        report['traps'] = json.loads((out / 'trap-result.json').read_text())
        (out / 'result.json').write_text(json.dumps(report, indent=2) + '\n')
        raise
    report['trap_cases_executed_per_arm'] = {name: arm['sigill_passed']
                                            for name, arm in report['traps']['arms'].items()}
    report['full_cases_executed_per_arm'] = {name: manifest['normal_return_cases'] + count
                                            for name, count in report['trap_cases_executed_per_arm'].items()}
    if any(count != manifest['total_cases'] for count in report['full_cases_executed_per_arm'].values()):
        raise ValueError('full-corpus actual execution count differs')
    report['trap_execution'] = 'PASS actual per-record SIGILL and empty output'
    report['full_corpus_parity_pass'] = True
    report['status'] = 'PASS'
    (out / 'result.json').write_text(json.dumps(report, indent=2) + '\n')
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', required=True, type=Path, help='new evidence directory')
    parser.add_argument('--execute', action='store_true', help='HEAVY: requires explicit lane-owner permission')
    parser.add_argument('--compiler', type=Path, default=ROOT / 'seed/tlc')
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=False)
    manifest = prepare(out)
    result = execute(args.compiler, out, manifest) if args.execute else manifest
    print(json.dumps(result, indent=2))


if __name__ == '__main__':
    main()

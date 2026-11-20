#!/usr/bin/env python3
"""Generate exact production-fill extraction; OPTIONAL later compile/native gate.
Generation imports no compiler, opens no socket, and never executes a child.
Only --run authorizes subprocess builds/native; not used when preparing artifact.
"""
import argparse, hashlib, json, os
from pathlib import Path

START = '        // start what the rate allows on connections with room\n'
END = '        if next > wrote {\n'
def extract(source):
    if source.count(START) != 1 or source.count(END) != 1:
        raise ValueError('production fill anchors not exact-once')
    return source.split(START, 1)[1].split(END, 1)[0]

PRELUDE = '''const LG_QD = 64;
const LG_MAXC = 512;
var lg_q: [u64; 512];
var lg_rk: u64;
var rf_calls: u64;
var rf_lossat: u64;
var rf_repeat: u64;
var rf_lost: u64;
var rf_answers: u64;
fn lg_write(c: u64, b: u64) -> u64 {
    let lost = 0;
    rf_calls = rf_calls + 1;
    if (rf_lossat > 0 && rf_calls == rf_lossat) || rf_repeat == 1 {
        lost = lg_q[c];
        lg_q[c] = 0;
    }
    lg_q[c] = lg_q[c] + 1;
    rf_lost = rf_lost + lost;
    return lost;
}
fn rf_case(depth: u64, lossat: u64, repeat: u64) -> u64 {
    let conns = 1;
    let next = 0;
    let nb = 160;
    let stop = 0;
    let rate = 0;
    let sent = 0;
    let live = 0;
    let now = 0;
    let t0 = 0;
    let c = 0;
    let passes = 0;
    lg_q[0] = 0;
    rf_calls = 0;
    rf_lossat = lossat;
    rf_repeat = repeat;
    rf_lost = 0;
    rf_answers = 0;
    while next < nb fuel 512 {
'''
POSTLUDE = '''        if next <= wrote || live != lg_q[0] || live > depth || sent != next {
            exit(10);
        }
        // Stand-in for returning to the real poll/read path; not a socket test.
        rf_answers = rf_answers + lg_q[0];
        live = live - lg_q[0];
        lg_q[0] = 0;
        passes = passes + 1;
    }
    if next != nb || live != 0 || rf_lost + rf_answers != nb {
        exit(11);
    }
    return passes;
}
fn main() -> u64 {
    lg_rk = mmap(160 * 8);
    let i = 0;
    while i < 160 fuel 160 {
        store64(lg_rk + i * 8, 1);
        i = i + 1;
    }
    // First case deterministically reaches old fuel=0 with q=56, next=64.
    rf_case(64, 9, 0);
    rf_case(1, 0, 0);
    rf_case(3, 0, 0);
    rf_case(64, 0, 0);
    rf_case(1, 2, 0);
    rf_case(3, 2, 0);
    rf_case(1, 0, 1);
    rf_case(3, 0, 1);
    rf_case(64, 0, 1);
    put_num(9); put(10); flush();
    return 0;
}
@legacy;
'''

def generate(old, new, out):
    out.mkdir(parents=True, exist_ok=False)
    receipts = {}
    for name, text in [('old', old), ('new', new)]:
        fill = extract(text)
        generated = PRELUDE + START + fill + POSTLUDE
        (out / (name + '.tl')).write_text(generated)
        receipts[name] = dict(source_sha256=hashlib.sha256(text.encode()).hexdigest(),
                              extracted_fill_sha256=hashlib.sha256(fill.encode()).hexdigest(),
                              harness_sha256=hashlib.sha256(generated.encode()).hexdigest())
    (out / 'generation.json').write_text(json.dumps(receipts, indent=2) + '\n')
    return receipts

def run(repo, out, compiler):
    # Deliberately imported only on the explicitly selected execution path.
    import signal, subprocess
    env = dict(os.environ, TL0C=str(compiler.resolve()), SHIPPY_REMOTE_BUILD='0')
    receipts = {}
    for name in ('old', 'new'):
        binary = (out / name).resolve()
        command = ['sh', 'tests/crypto/tlc.sh', 'build0', 'src-tl/rt.tl',
                   str((out / (name + '.tl')).resolve()), '-o', str(binary)]
        build = subprocess.run(command, cwd=repo, env=env, capture_output=True, timeout=180)
        (out / (name + '.build.stdout')).write_bytes(build.stdout)
        (out / (name + '.build.stderr')).write_bytes(build.stderr)
        if build.returncode:
            raise ValueError(f'{name} build failed: {build.returncode}')
        child = subprocess.run([str(binary)], capture_output=True, timeout=5)
        (out / (name + '.stdout')).write_bytes(child.stdout)
        (out / (name + '.stderr')).write_bytes(child.stderr)
        receipts[name] = dict(exit=child.returncode, binary_sha256=hashlib.sha256(binary.read_bytes()).hexdigest())
        if name == 'old' and child.returncode != -signal.SIGILL:
            raise ValueError('old exact extracted loop did not SIGILL')
        if name == 'new' and (child.returncode != 0 or child.stdout != b'9\n'):
            raise ValueError('new extracted loop failed nine cases')
    (out / 'native-receipt.json').write_text(json.dumps(receipts, indent=2) + '\n')

if __name__ == '__main__':
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('compiler', type=Path, nargs='?', help='supplying a compiler authorizes build/native gate')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--repo', type=Path, default=Path('.'))
    a = p.parse_args()
    from refill_layer import reverse_refill_layer
    new = (a.repo / 'src-tl/drivers/loadgen.tl').read_text()
    old = reverse_refill_layer(new)
    generate(old, new, a.out)
    if a.compiler:
        run(a.repo.resolve(), a.out, a.compiler)

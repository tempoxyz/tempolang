# BLAKE3 vectors for drivers/blake3.tl.
#   vectors.py official JSON OUT        the official test_vectors.json
#       (github.com/BLAKE3-team/BLAKE3 test_vectors/test_vectors.json): every
#       input length, all three modes, the full extended output and the
#       default 32 bytes; inputs as "pN" (byte i = i mod 251)
#   vectors.py random OUT COUNT SEED    random inputs (across block, chunk
#       and subtree boundaries), keys, contexts and output lengths, checked
#       by the 'blake3' package (pip install blake3)
import json, random, sys

def official(src, out):
    d = json.load(open(src))
    key, ctx = d['key'].encode().hex(), d['context_string'].encode().hex()
    lines = ['# official BLAKE3 test vectors (test_vectors.json)']
    for c in d['cases']:
        n = c['input_len']
        for full in (c['hash'], c['hash'][:64]):
            lines.append('h p%d %s' % (n, full))
        for full in (c['keyed_hash'], c['keyed_hash'][:64]):
            lines.append('k %s p%d %s' % (key, n, full))
        for full in (c['derive_key'], c['derive_key'][:64]):
            lines.append('d %s p%d %s' % (ctx, n, full))
    open(out, 'w').write('\n'.join(lines) + '\n')
    return len(lines) - 1

def rand(out, count, seed):
    import blake3
    rng = random.Random(seed)
    rb = lambda n: bytes(rng.getrandbits(8) for _ in range(n))
    h = lambda b: b.hex() if b else '-'
    lens = [0, 1, 63, 64, 65, 1023, 1024, 1025, 2047, 2048, 2049, 3072, 4095, 4096, 4097, 8191, 8192, 8193]
    outs = [1, 31, 32, 33, 63, 64, 65, 127, 128, 129, 200, 300]
    lines = []
    for i in range(count):
        n = lens[i % len(lens)] if i < 2 * len(lens) else rng.choice([rng.randrange(0, 200), rng.randrange(0, 9000)])
        m = rb(n)
        ol = rng.choice(outs)
        mode = i % 3
        if mode == 0:
            lines.append('h %s %s' % (h(m), blake3.blake3(m).digest(length=ol).hex()))
        elif mode == 1:
            k = rb(32)
            lines.append('k %s %s %s' % (k.hex(), h(m), blake3.blake3(m, key=k).digest(length=ol).hex()))
        else:
            # the package takes the context as a str (hashed as UTF-8)
            ctx = ''.join(chr(rng.choice([rng.randrange(32, 127), rng.randrange(160, 2000)])) for _ in range(rng.choice([0, 1, 20, 40, 300])))
            d = blake3.blake3(m, derive_key_context=ctx).digest(length=ol)
            lines.append('d %s %s %s' % (h(ctx.encode()), h(m), d.hex()))
    open(out, 'w').write('\n'.join(lines) + '\n')
    return len(lines)

if __name__ == '__main__':
    if sys.argv[1] == 'official':
        print(official(sys.argv[2], sys.argv[3]))
    else:
        print(rand(sys.argv[2], int(sys.argv[3]), int(sys.argv[4])))

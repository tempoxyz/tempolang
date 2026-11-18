#!/usr/bin/env python3
"""Deterministic input-only fixtures and a separate full-buffer integer oracle.

No subprocess/network/native code. Binary requests NEVER contain expected
outputs, fits, split-model results or oracle after-images. --self-test compares
only Python arithmetic models, not TL execution or proof acceptance.
"""
import argparse
import json

U64 = (1 << 64) - 1
U128 = (1 << 128) - 1
U256 = (1 << 256) - 1
HALF = 1 << 128
WRAP = U64 - 67232
INPUT_BYTES = 144
OUTPUT_BYTES = 129
MAX_CASES = 100000


class TickOverflow(OverflowError):
    """Python expectation for the old TL0 checked-add SIGILL, not execution."""


def checked_price(tick):
    if not 0 <= tick <= U64:
        raise ValueError('tick is not u64')
    if tick > WRAP:
        raise TickOverflow('67232 + tick overflows checked u64; expect SIGILL')
    return 67232 + tick


def outcome(row):
    """Expected raw-helper outcome. Never substitute a value for a trap."""
    return 'SIGILL' if row['tick'] > WRAP else 'return'


def indexed_requests(expected_outcome=None):
    """Stable original case IDs; filtering never changes requests()."""
    for case_id, row in enumerate(requests()):
        if expected_outcome is None or outcome(row) == expected_outcome:
            yield case_id, row


def price_reference(amount, price, q2b, up_raw):
    """Direct word arithmetic for the price core, not the checked wrapper."""
    factor, divisor = (100000, price) if q2b else (price, 100000)
    numerator = (amount * factor) & U256
    if up_raw != 0:
        rounding = ((price - 1) & U64) if q2b else 99999
        numerator = (numerator + rounding) & U256
    output = numerator // divisor if divisor else 0
    return output, int(output <= U128)


def reference(amount, tick, q2b, up_raw):
    """Exact raw helper: checked tick add, then modular U256 word math."""
    return price_reference(amount, checked_price(tick), q2b, up_raw)


def split_price(amount, price, q2b, up_raw):
    """Python transcription of revised ledger core; NOT checker evidence."""
    rounding = (U64 if price == 0 else price - 1) if q2b else 99999
    if up_raw == 0:
        rounding = 0
    factor, divisor = (100000, price) if q2b else (price, 100000)
    hi = amount // HALF
    lo = amount - hi * HALF
    low = lo * factor + rounding
    carry = low // HALF
    low_part = low - carry * HALF
    high = hi * factor + carry
    high_part = high - (high // HALF) * HALF
    output = (high_part * HALF + low_part) // divisor if divisor else 0
    return output, int(output <= U128)


def split(amount, tick, q2b, up_raw):
    return split_price(amount, checked_price(tick), q2b, up_raw)


def requests():
    """UNCHANGED full corpus, including overflow ticks; input-only rows.

    The masked price below selects directed amount boundaries only; it is
    NOT the raw-helper oracle. outcome/reference define return vs SIGILL.
    """
    ticks = [0, 1, 30767, 30768, 32768, 34768, 34769, 65534, 65535,
             65536, WRAP - 1, WRAP, WRAP + 1, WRAP + 2, U64]
    for tick in ticks:
        price = (67232 + tick) & U64
        for q2b in (False, True):
            factor, divisor = (100000, price) if q2b else (price, 100000)
            amounts = {0, 1, 2, 99999, 100000, 100001, U128 - 1, U128,
                       U128 + 1, HALF + 1, (1 << 192) - 1,
                       1 << 192, U256 - 1, U256}
            if factor:
                # Product wrap, rounding-add wrap and fits128 boundaries.
                for x in (U256 // factor, (U256 - 99999) // factor,
                          (U256 - ((price - 1) & U64)) // factor,
                          U128 * divisor // factor):
                    amounts.update(v for v in (x - 1, x, x + 1)
                                   if 0 <= v <= U256)
            for amount in sorted(amounts):
                for up_raw in (0, 7):
                    # Aligned/unaligned sources; exact, both-direction partial
                    # overlap, adjacent and disjoint destinations, arena edges.
                    for input_offset in (32, 33):
                        for offset in (0, 1, 8, 16, 24, 31, 32, 33,
                                       40, 48, 56, 63, 64, 65, 80, 95, 96):
                            # Nonuniform guards expose zeroing/copy-width bugs.
                            arena = bytearray((165 + 37 * i) & 255 for i in range(128))
                            arena[input_offset:input_offset + 32] = amount.to_bytes(32, 'little')
                            yield dict(tick=tick, q2b=q2b, up_raw=up_raw,
                                       out_offset=offset, input_offset=input_offset,
                                       before=arena.hex())


def pack_request(row):
    header = row['tick'].to_bytes(8, 'little') + bytes([
        int(row['q2b']), row['up_raw'], row['out_offset'], row['input_offset']])
    return header + bytes(4) + bytes.fromhex(row['before'])


def unpack_request(record):
    if len(record) != INPUT_BYTES or any(record[12:16]):
        raise ValueError('bad input record')
    tick = int.from_bytes(record[:8], 'little')
    q2b, up_raw, out_offset, input_offset = record[8:12]
    if q2b > 1 or up_raw not in (0, 7) or out_offset > 96 or input_offset not in (32, 33):
        raise ValueError('bad input header')
    return dict(tick=tick, q2b=bool(q2b), up_raw=up_raw,
                out_offset=out_offset, input_offset=input_offset, before=record[16:].hex())


def expected(row):
    arena = bytearray.fromhex(row['before'])
    pos = row['input_offset']
    amount = int.from_bytes(arena[pos:pos + 32], 'little')
    out, fits = reference(amount, row['tick'], row['q2b'], row['up_raw'])
    pos = row['out_offset']
    arena[pos:pos + 32] = out.to_bytes(32, 'little')
    return bytes([fits]) + arena


def verify(stream):
    """Verify ONLY normal-return capture; trap records require signal evidence."""
    count = 0
    for case_id, row in indexed_requests('return'):
        count += 1
        want = expected(row)
        got = stream.read(OUTPUT_BYTES)
        if got != want:
            raise ValueError(f'original record {case_id}: full fits+arena mismatch')
    if stream.read(1):
        raise ValueError('extra output bytes')
    return count


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--binary', help='write input-only binary records to FILE')
    parser.add_argument('--actual', help='check one arm binary output against oracle')
    parser.add_argument('--self-test', action='store_true')
    args = parser.parse_args()
    if args.actual:
        with open(args.actual, 'rb') as source:
            print(f'{verify(source)} normal-return native records match the oracle; SIGILL arm NOT checked')
        return
    count = 0
    sink = open(args.binary, 'xb') if args.binary else None
    try:
        for row in requests():
            count += 1
            if count > MAX_CASES:
                raise ValueError('fixture exceeds finite native fuel')
            if args.self_test:
                arena = bytes.fromhex(row['before'])
                pos = row['input_offset']
                amount = int.from_bytes(arena[pos:pos + 32], 'little')
                if outcome(row) == 'SIGILL':
                    for model in (split, reference):
                        try:
                            model(amount, row['tick'], row['q2b'], row['up_raw'])
                        except TickOverflow:
                            pass
                        else:
                            raise AssertionError('trap expectation replaced with a value')
                else:
                    assert split(amount, row['tick'], row['q2b'], row['up_raw']) == reference(amount, row['tick'], row['q2b'], row['up_raw'])
                assert unpack_request(pack_request(row)) == row
            if sink:
                sink.write(pack_request(row))
            elif not args.self_test:
                print(json.dumps(dict(id=count - 1, **row), separators=(',', ':')))
    finally:
        if sink:
            sink.close()
    if args.self_test:
        print(json.dumps(dict(scope='Python models ONLY; no TL compiler/native/proof', cases=count)))


if __name__ == '__main__':
    main()

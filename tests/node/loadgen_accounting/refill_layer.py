#!/usr/bin/env python3
"""Exact-once reversal of ONLY the reviewed refill bound; no snapshot substitution."""
from pathlib import Path
import hashlib, json
LAYER_SHA256 = '77b14acb17f2031a9016df3ff345242e827431eb00525b252a56824523f7eda8'
OLD_SHA256 = '69856ff60df9ce9672c1e8dd904e36b8b3e1db05ccc11ebb4c918ba3b19b58fb'
NEW_SHA256 = '6247b058a7cf735f59b6f1fcac64847e3d66565208a591c42820a2a23eae1c7a'
def reverse_refill_layer(text):
    raw = Path(__file__).with_name('refill_layer.json').read_bytes()
    if hashlib.sha256(raw).hexdigest() != LAYER_SHA256:
        raise ValueError('refill layer fixture SHA256 mismatch')
    layer = json.loads(raw)
    if (set(layer) != {'version','old_source_sha256','new_source_sha256','pairs'} or
            layer['version'] != 1 or layer['old_source_sha256'] != OLD_SHA256 or
            layer['new_source_sha256'] != NEW_SHA256 or
            [p['name'] for p in layer['pairs']] != ['bound_fill_attempts']):
        raise ValueError('refill layer schema mismatch')
    if hashlib.sha256(text.encode()).hexdigest() != NEW_SHA256:
        raise ValueError('refill candidate source SHA256 mismatch')
    for pair in reversed(layer['pairs']):
        if (set(pair) != {'name','old','new'} or not pair['old'] or not pair['new'] or
                pair['old'] == pair['new'] or text.count(pair['new']) != 1):
            raise ValueError('refill layer exact-once mismatch')
        text = text.replace(pair['new'], pair['old'], 1)
    if hashlib.sha256(text.encode()).hexdigest() != OLD_SHA256:
        raise ValueError('refill baseline changed')
    return text

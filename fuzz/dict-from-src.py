#!/usr/bin/env python3
r"""dict-from-src.py: an AFL dictionary from the sources of a tempolang harness.

Usage:
    fuzz/dict-from-src.py src-tl/tests/fuzz/hex.files [-o fuzz/dict/hex.dict]
                          [--root src-tl] [--max 2000] [--max-str 64]

The .files list names the harness's sources, one per line, relative to
src-tl/ (the --root; by default the nearest ancestor of the list named
src-tl). From each source (fuzz/fz_rt.tl is skipped: its strings are the
fuzzer protocol, not input) it takes

  - string literals (raw bytes after escapes), except @attribute("...")
    text and strings longer than --max-str;
  - numeric constants (decimal or 0x hex) of const X = N; declarations and
    literal numbers next to a comparison (== != < > <= >=), each as the
    little- and big-endian bytes of the smallest of 1/2/4/8 bytes it fits
    (0 and 1 left out);

deduplicated, most frequent first (strings, then compared numbers, then
const values), capped at --max entries, written in AFL dict format
(name="bytes" with \xNN escapes) to -o or stdout. Stdlib only.
"""

import argparse
import collections
import os
import re
import sys

ESC = {"n": 10, "t": 9, "r": 13, "0": 0, "\\": 92, '"': 34, "'": 39}
NUM = r"(0x[0-9a-fA-F_]+|[0-9][0-9_]*)"
CMP = r"(?:==|!=|<=|>=|<|>)"
RE_CONST = re.compile(r"\bconst\s+[A-Za-z_][A-Za-z0-9_]*\s*(?::[^=;]*)?=\s*" + NUM + r"\s*;")
RE_CMP_R = re.compile(CMP + r"\s*" + NUM + r"\b")
RE_CMP_L = re.compile(r"\b" + NUM + r"\s*" + CMP)
RE_ATTR = re.compile(r"@[A-Za-z_][A-Za-z0-9_]*\s*\(\s*$")


def find_root(list_path):
    d = os.path.dirname(os.path.abspath(list_path))
    while True:
        if os.path.basename(d) == "src-tl":
            return d
        parent = os.path.dirname(d)
        if parent == d:
            return os.path.join(os.getcwd(), "src-tl")
        d = parent


def unescape(body):
    out = bytearray()
    i = 0
    while i < len(body):
        c = body[i]
        if c == "\\" and i + 1 < len(body):
            e = body[i + 1]
            if e == "x" and i + 3 < len(body) + 1 and re.fullmatch(r"[0-9a-fA-F]{2}", body[i + 2 : i + 4] or ""):
                out.append(int(body[i + 2 : i + 4], 16))
                i += 4
                continue
            if e in ESC:
                out.append(ESC[e])
                i += 2
                continue
            out += e.encode()
            i += 2
            continue
        out += c.encode()
        i += 1
    return bytes(out)


def scan(text):
    """Split a source into (code with literals blanked, [(string bytes, prefix)])."""
    code = []
    strings = []
    i, n = 0, len(text)
    while i < n:
        c = text[i]
        if c == "/" and text.startswith("//", i):
            j = text.find("\n", i)
            i = n if j < 0 else j
            continue
        if c == '"':
            j = i + 1
            while j < n and text[j] != '"':
                if text[j] == "\\":
                    j += 1
                j += 1
            body = text[i + 1 : j]
            line_start = text.rfind("\n", 0, i) + 1
            strings.append((unescape(body), text[line_start:i]))
            code.append(" ")
            i = j + 1
            continue
        if c == "'":
            m = re.match(r"'(\\x[0-9a-fA-F]{2}|\\.|[^\\'])'", text[i:])
            if m:
                code.append(str(unescape(m.group(1))[0]) if unescape(m.group(1)) else " ")
                i += m.end()
                continue
        code.append(c)
        i += 1
    return "".join(code), strings


def num(s):
    s = s.replace("_", "")
    return int(s, 16) if s.lower().startswith("0x") else int(s)


def encodings(v):
    if v < 0 or v >= 1 << 64:
        return []
    for w in (1, 2, 4, 8):
        if v < 1 << (8 * w):
            if w == 1:
                return [("u8", bytes([v]))]
            le = v.to_bytes(w, "little")
            be = v.to_bytes(w, "big")
            return [("le%d" % (8 * w), le)] + ([("be%d" % (8 * w), be)] if be != le else [])
    return []


def afl_escape(b):
    out = []
    for x in b:
        if 32 <= x < 127 and x not in (34, 92):
            out.append(chr(x))
        else:
            out.append("\\x%02x" % x)
    return "".join(out)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("files", help="the harness's .files list (paths relative to src-tl/)")
    ap.add_argument("-o", "--out", help="output dict (default: stdout)")
    ap.add_argument("--root", help="directory the list's paths are relative to (default: the src-tl ancestor)")
    ap.add_argument("--max", type=int, default=2000, help="cap on entries (default 2000)")
    ap.add_argument("--max-str", type=int, default=64, help="longest string literal kept (default 64)")
    args = ap.parse_args()

    root = args.root or find_root(args.files)
    with open(args.files) as f:
        srcs = [l.split("#")[0].strip() for l in f]
    srcs = [s for s in srcs if s and os.path.basename(s) != "fz_rt.tl"]

    strs = collections.Counter()
    cmps = collections.Counter()
    consts = collections.Counter()
    missing = []
    for rel in srcs:
        path = os.path.join(root, rel)
        try:
            with open(path, encoding="utf-8", errors="replace") as f:
                text = f.read()
        except OSError:
            missing.append(rel)
            continue
        code, strings = scan(text)
        for b, prefix in strings:
            if not b or len(b) > args.max_str or RE_ATTR.search(prefix):
                continue
            # a literal holding several NUL-separated messages: each one
            for piece in b.split(b"\0"):
                if len(piece) >= 2:
                    strs[piece] += 1
        for m in RE_CONST.finditer(code):
            consts[num(m.group(1))] += 1
        for rx in (RE_CMP_R, RE_CMP_L):
            for m in rx.finditer(code):
                cmps[num(m.group(1))] += 1
    if missing:
        print("dict-from-src: missing sources: " + ", ".join(missing), file=sys.stderr)

    seen = set()
    entries = []

    def add(name, b):
        if b in seen or len(entries) >= args.max:
            return
        seen.add(b)
        entries.append((name, b))

    def ranked(c):
        return sorted(c.items(), key=lambda kv: (-kv[1], kv[0]))

    for b, _ in ranked(strs):
        add("str", b)
    # multi-byte values first (compared, then const), single bytes last;
    # 0 and 1 are already among the mutators' interesting values
    nums = []
    for rank, (counter, tag) in enumerate(((cmps, "cmp"), (consts, "const"))):
        for v, cnt in ranked(counter):
            if v in (0, 1):
                continue
            for enc, b in encodings(v):
                nums.append((len(b) == 1, rank, -cnt, v, "%s_%s" % (tag, enc), b))
    for *_, name, b in sorted(nums, key=lambda t: t[:4]):
        add(name, b)

    lines = ["# AFL dictionary from %s (%d sources): %d entries" % (args.files, len(srcs) - len(missing), len(entries))]
    for k, (name, b) in enumerate(entries):
        lines.append('%s_%d="%s"' % (name, k, afl_escape(b)))
    out = "\n".join(lines) + "\n"
    if args.out:
        with open(args.out, "w") as f:
            f.write(out)
        print("dict-from-src: %d entries -> %s" % (len(entries), args.out), file=sys.stderr)
    else:
        sys.stdout.write(out)


if __name__ == "__main__":
    main()

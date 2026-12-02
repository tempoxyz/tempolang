#!/usr/bin/env python3
# docs/ENFORCES.md from the tree (scripts/enforces.sh runs this): for each
# bug class of docs/BUGS.md's class table, the tl0c errors that reject its
# planted bugs (tests/bugrev's expect=), the passes that raise them, the
# small reject programs that pin each error (src-tl/tests/*.run lines whose
# expected output is one "tl0c: error N"), the bugrev cases and the fixes
# they put back; then the classes with no compile-time rule.
#
#   enforces.py ROOT          print the document
#   enforces.py ROOT --tests  print "reject SRC OUT N" and "bugrev NAME" for
#                             every test the document names
import os, re, sys

root = sys.argv[1]
mode = sys.argv[2] if len(sys.argv) > 2 else ""

def rd(p):
    with open(os.path.join(root, p), encoding="utf-8") as f:
        return f.read()

# docs/BUGS.md's class table: its labels, and each row's "rule today"
labels = []
rule_today = {}
inside = False
for line in rd("docs/BUGS.md").splitlines():
    if line.startswith("## Classes, by count"):
        inside = True
        continue
    if inside and line.startswith("## "):
        break
    if inside and line.startswith("| ") and not line.startswith("| class |"):
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        labels.append(cells[0])
        rule_today[cells[0]] = cells[3] if len(cells) > 3 else ""

# bugrev class= slug -> docs/BUGS.md label (scripts/enforces.classes)
slug_label = {}
for line in rd("scripts/enforces.classes").splitlines():
    if not line.strip() or line.startswith("#"):
        continue
    slug, label = line.split("\t", 1)
    if label not in rule_today:
        sys.exit("enforces: scripts/enforces.classes: %s names no docs/BUGS.md class row: %s" % (slug, label))
    slug_label[slug] = label

# one-line rule names (scripts/enforces.rules); a code without one is named by its pass
rule_name = {}
for line in rd("scripts/enforces.rules").splitlines():
    if line.strip() and not line.startswith("#"):
        c, n = line.split("\t", 1)
        rule_name[int(c)] = n

# the passes that raise each error: tl0c sources that report it by number
fail_re = re.compile(r"\b(?:sf_viol|un_fail|en_err|en_fail|ds0_fail|dt_viol|mc_err|mc_fail|es_quiet|es_head|t0_fail|t0_cx_d)\((\d+)\b")
passes = {}
tdir = os.path.join(root, "src-tl", "tl0c")
for fn in sorted(os.listdir(tdir)):
    if fn.endswith(".tl"):
        for m in fail_re.finditer(rd("src-tl/tl0c/" + fn)):
            passes.setdefault(int(m.group(1)), set()).add("tl0c/" + fn)

# reject programs: .run lines "... build0 < SRC.tl => OUT.out", OUT one tl0c error
rejects = {}
run_dir = os.path.join(root, "src-tl", "tests")
line_re = re.compile(r"^(?:!\d+\s+)?build0 < (\S+\.tl) => (\S+\.out)$")
for fn in sorted(os.listdir(run_dir)):
    if not fn.endswith(".run"):
        continue
    for line in rd("src-tl/tests/" + fn).splitlines():
        m = line_re.match(line.strip())
        if not m or not os.path.exists(os.path.join(root, m.group(2))):
            continue
        mm = re.fullmatch(r"tl0c: error (\d+) line \d+", rd(m.group(2)).strip())
        if mm:
            rejects.setdefault(int(mm.group(1)), []).append((m.group(1), m.group(2)))

# bugrev cases (tests/bugrev/run.sh's keys)
cases = []
bdir = os.path.join(root, "tests", "bugrev")
for fn in sorted(os.listdir(bdir)):
    if not fn.endswith(".rev"):
        continue
    kv = {"name": fn[:-4]}
    for line in rd("tests/bugrev/" + fn).splitlines():
        m = re.match(r"^([a-z0-9_]+)=(.*)$", line)
        if m:
            v = m.group(2).strip()
            if len(v) >= 2 and v[0] == v[-1] and v[0] in "'\"":
                v = v[1:-1]
            kv[m.group(1)] = v
    for k, kind in (("expect", "compile"), ("spec", "spec"), ("gen0", "gen0"), ("ct", "ct")):
        if k in kv:
            kv["kind"] = kind
            break
    else:
        kv["kind"] = "test"
    if kv.get("class", "") not in slug_label:
        sys.exit("enforces: tests/bugrev/%s.rev: class=%s is not in scripts/enforces.classes" % (kv["name"], kv.get("class", "")))
    cases.append(kv)

if mode == "--tests":
    named = set()
    for c in cases:
        if c["kind"] == "compile":
            named.add(int(c["expect"]))
    for n in sorted(named):
        for src, out in rejects.get(n, [])[:3]:
            print("reject %s %s %d" % (src, out, n))
    for c in cases:
        print("bugrev " + c["name"])
    sys.exit(0)

by_label = {}
for c in cases:
    by_label.setdefault(slug_label[c["class"]], []).append(c)

# a fix names a pull request (#N) or a commit; other fix= text (a planted
# canary, "this commit") is not a past bug and is left out
fix_re = re.compile(r"#\d+|\b[0-9a-f]{7,40}\b")
def fixes(cs):
    seen = []
    for c in cs:
        f = c.get("fix", "")
        if f and fix_re.search(f) and f not in seen:
            seen.append(f)
    return seen or ["none recorded by pull request or commit"]

PINS = 3   # reject programs named per error

def code_rule(n):
    p = ", ".join(sorted(passes.get(n, []))) or "raised outside tl0c's numbered reports"
    return "%d, %s (%s)" % (n, rule_name.get(n, "see the pass"), p)

BT = chr(96)
def q(s):
    return BT + s + BT

ncomp = sum(1 for c in cases if c["kind"] == "compile")
o = []
o += ["# What the compiler enforces", "",
      "Generated by scripts/enforces.sh from docs/BUGS.md's class table, tests/bugrev",
      "and the reject programs in src-tl/tests/*.run. Do not edit: scripts/enforces.sh",
      "--update rewrites it, and GROUP=core checks that it is current and that every",
      "reject program it names still fails with its error (the bugrev cases run in",
      "GROUP=core's bugrev step).", "",
      "A class is enforced when a fixed bug of that class, put back into the real tree",
      "(tests/bugrev), stops the build with a tl0c error on the bug's line. Each class",
      "below lists those errors and the passes that raise them, the small programs that",
      "pin each error, the bugrev cases, and the fixes they put back. %d bugrev cases, %d" % (len(cases), ncomp),
      "of them compile-time.", "",
      "## Enforced at compile time", ""]
missing = []
for lab in labels:
    cs = by_label.get(lab, [])
    comp = [c for c in cs if c["kind"] == "compile"]
    other = [c for c in cs if c["kind"] != "compile"]
    if not comp:
        missing.append((lab, cs))
        continue
    codes = sorted({int(c["expect"]) for c in comp})
    pins = []
    for n in codes:
        r = rejects.get(n, [])
        pins += [q(src) + " (%d)" % n for src, out in r[:PINS]]
        if len(r) > PINS:
            pins.append("%d more for %d" % (len(r) - PINS, n))
    o.append("### " + lab)
    o.append("")
    o.append("- Rejected by: " + "; ".join(code_rule(n) for n in codes))
    o.append("- Reject programs: " + (", ".join(pins) if pins else "none pins these errors yet"))
    o.append("- bugrev: " + ", ".join(q(c["name"]) + " (%s)" % c["expect"] for c in comp))
    o.append("- Bugs caught: " + "; ".join(fixes(comp)))
    if other:
        o.append("- Caught without a compile error: " + ", ".join(q(c["name"]) + " (%s)" % c["kind"] for c in other))
    o.append("")
o += ["## Not enforced at compile time", "",
      "Classes with no bugrev case that a tl0c error rejects. Their bugs are caught",
      "only by a repository test (test), a tl-ledger spec or gen0 diagnostic (spec,",
      "gen0), the constant-time checker (ct), or nothing yet. The last column is",
      "docs/BUGS.md's own rule-today entry: what is in place and what is missing.", "",
      "| class | caught by | bugrev | rule today (docs/BUGS.md) |",
      "|---|---|---|---|"]
for lab, cs in missing:
    kinds = ", ".join(sorted({c["kind"] for c in cs})) or "nothing"
    names = ", ".join(q(c["name"]) for c in cs) or "none"
    o.append("| %s | %s | %s | %s |" % (lab, kinds, names, rule_today.get(lab, "")))
o.append("")
sys.stdout.write("\n".join(o))

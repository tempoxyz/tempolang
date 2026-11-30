# Functions with their normalized bodies, one tab-separated line each:
#   file  name  line  body-tokens  signature  body  end-line
# tokens without whitespace or comments; the function's own name becomes $F
# and its parameters and let-locals $1, $2, ... in order of first use, so a
# copy renamed (or with renamed locals) hashes the same. Read by
# scripts/scorecard.sh (dup_bodies) and scripts/meter.sh (std reuse).
#   awk -f scripts/fns.awk FILE...
function emit(   i, t, sig, body, seen, k, nb) {
  for (i = 1; i <= n; i++) if (tk[i] == ":" && i > 1 && pdepth[i] == 1 && insig[i]) loc[tk[i - 1]] = 1
  sig = ""; body = ""; k = 0; nb = 0
  for (i = 1; i <= n; i++) {
    t = tk[i]
    if (t == name) t = "$F"
    else if (t in loc) { if (!(t in seen)) seen[t] = "$" (++k); t = seen[t] }
    if (insig[i]) sig = sig " " t; else { body = body " " t; nb++ }
  }
  printf "%s\t%s\t%d\t%d\t%s\t%s\t%d\n", FILENAME, name, line, nb, sig, body, FNR
  for (t in loc) delete loc[t]
}
function tok(t) {
  if (st == 0) { if (t == "fn") st = 1; return }
  if (st == 1) {
    if (t ~ /^[A-Za-z_]/) { name = t; line = FNR; st = 2; n = 0; pd = 0; prev = ""; return }
    st = 0; return
  }
  if (st == 2) {
    if (t == "(") pd++
    if (t == ";" && pd == 0) { st = 0; return }
    if (t == "{" && pd == 0) { st = 3; bd = 1; n++; tk[n] = t; insig[n] = 0; pdepth[n] = 0; return }
    n++; tk[n] = t; insig[n] = 1; pdepth[n] = pd
    if (t == ")") pd--
    return
  }
  n++; tk[n] = t; insig[n] = 0; pdepth[n] = 0
  if (prev == "let" && t ~ /^[A-Za-z_]/) loc[t] = 1
  prev = t
  if (t == "{") bd++
  else if (t == "}") { bd--; if (bd == 0) { emit(); st = 0 } }
}
FNR == 1 { st = 0 }
{
  s = $0
  while (length(s) > 0) {
    if (match(s, /^[ \t\r]+/)) { s = substr(s, RLENGTH + 1); continue }
    if (substr(s, 1, 2) == "//") break
    if (match(s, /^"([^"\\]|\\.)*"/) || match(s, /^'([^'\\]|\\.)*'/) || match(s, /^[A-Za-z_][A-Za-z0-9_]*/) || match(s, /^[0-9][A-Za-z0-9_]*/)) t = substr(s, 1, RLENGTH)
    else { t = substr(s, 1, 1); RLENGTH = 1 }
    s = substr(s, RLENGTH + 1)
    tok(t)
  }
}

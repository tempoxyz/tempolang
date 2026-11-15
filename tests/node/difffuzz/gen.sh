#!/bin/sh
# Random transaction streams for the differential fuzz (tests/node/difffuzz/run.sh).
# usage: tests/node/difffuzz/gen.sh <sign> <seed> <blocks> <txs per block>
#   sign: drivers/tx_sign.tl built (run.sh builds it)
# Prints the lines drivers/node_valrpc.tl reads after the genesis input of
# tests/node/rpc_pool/idle: per block <txs> "J eth_sendRawTransaction" lines
# then "P <ms>" (the tl builder proposes on the tip from its pool). The
# transactions come from dev keys 4..9 and are drawn with a Park-Miller
# generator (exact in any awk) from the seed:
#   0x76 calls on a fresh 2D nonce key (nonce 0) or the expiring nonce key,
#     a fee token drawn from the four dev TIP-20s or none, to: a TIP-20
#     (transfer, approve, transferFrom, transferWithMemo, permit with a
#     junk signature, mint, burn), the stablecoin DEX (place, placeFlip,
#     cancel, cancelStaleOrder, swapExactAmountIn/Out, withdraw,
#     createPair), the AccountKeychain (authorizeKey, revokeKey,
#     updateSpendingLimit), the FeeManager (setUserToken,
#     setValidatorToken), genesis contracts, or an empty account; argument
#     words from the dev addresses, tokens, small amounts and ticks, or junk;
#   EIP-1559 / legacy contract creations from key 9 on its protocol nonce
#     (counted up per transaction) with random init code built from
#     SSTORE/SLOAD/LOG/CALL/CREATE/JUMP fragments and raw bytes, ending in
#     STOP, RETURN, REVERT or INVALID;
#   gas limits mostly 1.2M over the intrinsic cost, some only a little over (out of gas
#     midway) and some 2-6M.
set -eu
SIGN=$1; SEED=$2; NB=$3; NT=$4
awk -v seed="$SEED" -v nb="$NB" -v nt="$NT" '
function rnd(n) { st = (st * 16807) % 2147483647; return st % n }
function hx(v, w,   s) { s = ""; while (w-- > 0) { s = substr(H, v % 16 + 1, 1) s; v = int(v / 16) } return s }
function rb(n,   s) { s = ""; while (n-- > 0) s = s hx(rnd(256), 2); return s }
function w(v) { return hx(0, 64 - length(v)) v }
function addr() { return substr(ADDR[rnd(NA) + 1], 3) }
function tok() { return substr(TOK[rnd(4) + 1], 3) }
function word(   r) {
  r = rnd(10)
  if (r < 3) return w(addr())
  if (r < 5) return w(tok())
  if (r < 7) return w(hx(rnd(1000000), 8))
  if (r == 7) return w(hx(rnd(2), 1))
  if (r == 8) return (rnd(2) ? w(hx(rnd(200) * 10, 4)) : "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff" hx(65536 - rnd(200) * 10, 4))
  return rb(32)
}
function amt() { return w(hx(100000000 + rnd(900000000), 8)) }
function tick(   t) { t = rnd(41) * 100 - 2000; if (rnd(4) == 0) t = rnd(401) * 10 - 2000; if (rnd(20) == 0) t = t + 5; return t < 0 ? "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff" hx(65536 + t, 4) : w(hx(t, 4)) }
function args(n,   s) { s = ""; while (n-- > 0) s = s word(); return s }
function tipcall(   r) {
  r = rnd(8)
  if (r == 0) return "a9059cbb" w(addr()) w(hx(rnd(5000), 4))
  if (r == 1) return "095ea7b3" w(addr()) word()
  if (r == 2) return "23b872dd" w(addr()) w(addr()) w(hx(rnd(5000), 4))
  if (r == 3) return "95777d59" w(addr()) w(hx(rnd(5000), 4)) rb(32)
  if (r == 4) return "d505accf" w(addr()) w(addr()) word() word() w("1b") rb(32) rb(32)
  if (r == 5) return "40c10f19" w(addr()) w(hx(rnd(5000), 4))
  if (r == 6) return "42966c68" w(hx(rnd(5000), 4))
  return rb(rnd(68))
}
function dtok() { return rnd(10) < 7 ? substr(TOK[2], 3) : tok() }
function pair() { return rnd(10) < 8 ? (rnd(2) ? w(substr(TOK[1], 3)) w(substr(TOK[2], 3)) : w(substr(TOK[2], 3)) w(substr(TOK[1], 3))) : w(tok()) w(tok()) }
function dexcall(   r) {
  r = rnd(9)
  if (r <= 1) return "63813125" w(dtok()) amt() w(hx(rnd(2), 1)) tick()
  if (r == 2) return "922828f1" w(dtok()) amt() w(hx(rnd(2), 1)) tick() tick()
  if (r == 3) return (rnd(4) ? "81649d06" : "928b0e7f") w(hx(rnd(40) + 1, 2))
  if (r == 4) return "f8856c0f" pair() w(hx(rnd(300000000), 8)) w(hx(rnd(10), 1))
  if (r == 5) return "f0122b75" pair() w(hx(rnd(300000000), 8)) w(hx(400000000 + rnd(100000000), 8))
  if (r == 6) return "08fab167" w(dtok()) w(hx(rnd(200000000), 8))
  if (r == 7) return "9ccb0744" w(tok())
  return SEL[rnd(NS) + 1] args(rnd(5))
}
function kccall(   r) {
  r = rnd(4)
  if (r == 0) return "980a6025" w(addr()) w(hx(rnd(3), 1)) w(hx(rnd(4000000000), 8)) word() w("a0") w("0")
  if (r == 1) return "5ae7ab32" w(addr())
  if (r == 2) return "cbbb4480" w(addr()) w(tok()) word()
  return "54063a55" args(rnd(6))
}
function code(   s, n, r) {
  s = ""; n = rnd(12)
  while (n-- > 0) {
    r = rnd(12)
    if (r == 0) s = s "60" hx(rnd(256), 2) "60" hx(rnd(8), 2) "55"
    else if (r == 1) s = s "60" hx(rnd(8), 2) "5450"
    else if (r == 2) s = s "60" hx(rnd(64), 2) "6000" hx(160 + rnd(3), 2)
    else if (r == 3) s = s "6000600060006000600073" tok() "61ffff" "f150"
    else if (r == 4) s = s "6000600060446000600073" substr(DEX, 3) "61ffff" "f150"
    else if (r == 5) s = s "600060006000f050"
    else if (r == 6) s = s "5b"
    else if (r == 7) s = s "60" hx(rnd(40), 2) "56"
    else if (r == 8) s = s rb(rnd(4) + 1)
    else if (r == 9) s = s "5a50" "43" "50" "4250"
    else if (r == 10) s = s "6020600060003960206000f3"
    else s = s "60" hx(rnd(32), 2) "60" hx(rnd(32), 2) "01" "60" hx(rnd(8), 2) "55"
  }
  r = rnd(4)
  return s (r == 0 ? "00" : r == 1 ? "60206000f3" : r == 2 ? "60006000fd" : "fe")
}
function gas(base,   r) { r = rnd(10); if (r < 6) return base + 1200000; if (r < 8) return base + rnd(30000); return base + 2000000 + rnd(4000000) }
BEGIN {
  H = "0123456789abcdef"; st = seed % 2147483646 + 1; for (i = 0; i < 5; i++) rnd(2)
  split("47e179ec197488593b187f80a00eb0da91f1b9d0b13f8733639f19c30a34926a 8b3a350cf5c34c9194ca85829a2df0ec3153be0318b5e2d3348e872092edffba 92db14e403b83dfe3df233f83dfa3a0d7096f21ca9b0d6d6b8d88b2b4ec1564e 4bbbf85ce3377467afe5d46f804f221813b2bb87f24d81f60f1fcdbf7cbf4356 dbda1821b80551c9d65939329250298aa3472ba22feea921c0cf5d620ea67b97", KEY, " ")
  CK = "2a871d0798f97d79848a013d4936a73bf4cc922c825d33c1cf7073dff6d409c6"
  NA = split("0x15d34aaf54267db7d7c367839aaf71a00a2c6a65 0x9965507d1a55bcc2695c58ba16fb37d819b0a4dc 0x976ea74026e726554db657fa54763abd0c3a0aa9 0x14dc79964da2c08b23698b3d3cc7ca32193d9955 0x23618e81e3f5cdf7f54c3d65f7fbc0abf5b21e8f 0xa0ee7a142d267c1f36714e4a8f75612f20a79720 0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266 0xdec0000000000000000000000000000000000000 0x0000000000000000000000000000000000000001", ADDR, " ")
  split("0x20c0000000000000000000000000000000000000 0x20c0000000000000000000000000000000000001 0x20c0000000000000000000000000000000000002 0x20c0000000000000000000000000000000000003", TOK, " ")
  NS = split("e7c98f1a 1576fa0e 2a58b330 cd27ca82 f7888aec a1634b14 6882a888 46ca626b c33f59d3 40bf2aa4", SEL, " ")
  NG = split("0x000000000022d473030f116ddee9f6b43ac78ba3 0xca11bde05977b3631167028862be2a173976ca11 0x914d7fec6aac8cd542e72bca78b30650d45643d7 0x4e59b44847b379578588920ca78fbf26c0b4956c 0x5a4d000000000000000000000000000000000000 0x403c000000000000000000000000000000000000 0x1234567890abcdef1234567890abcdef12345678", GEN, " ")
  DEX = "0xdec0000000000000000000000000000000000000"; KC = "0xaaaaaaaa00000000000000000000000000000000"; FM = "0xfeec000000000000000000000000000000000000"
  cn = 0; nk = 1 + rnd(1000000) * 1000
  for (b = 1; b <= nb; b++) {
    for (t = 0; t < nt; t++) {
      r = rnd(20)
      if (r >= 18) {
        d = code(); g = gas(800000 + 16 * length(d))
        if (r == 18) print "E", CK, 1337, cn, 1000000000, 40000000000, g, "0x", 0, "0x" d
        else print "L", CK, 1337, cn, 40000000000, g, "0x", 0, "0x" d
        cn++; continue
      }
      if (r < 6) { to = TOK[rnd(4) + 1]; d = tipcall() }
      else if (r < 11) { to = DEX; d = dexcall() }
      else if (r < 13) { to = KC; d = kccall() }
      else if (r < 15) { to = FM; d = (rnd(2) ? "e7897444" : "b60d2ddb") w(tok()) }
      else if (r < 17) { to = GEN[rnd(NG) + 1]; d = rb(rnd(100)) }
      else { to = ADDR[rnd(NA) + 1]; d = rb(rnd(8)) }
      ft = rnd(16); ft = ft < 5 ? "-" : ft < 15 ? TOK[ft % 2 + 1] : TOK[rnd(2) + 3]
      if (rnd(4) == 0) { nkey = "max"; vb = b + 1 + rnd(20); g = gas(300000) } else { nkey = nk++; vb = 0; g = gas(560000) }
      print "T", KEY[rnd(5) + 1], 1337, nkey, 0, 1000000000, 40000000000, g, ft, vb, to, 0, "0x" d
    }
    print "P", b * 1000
  }
}' > "$TMPDIR_DF/plan"
grep -v '^P ' "$TMPDIR_DF/plan" | "$SIGN" > "$TMPDIR_DF/raw"
awk -v raw="$TMPDIR_DF/raw" '
  /^P / { print; next }
  { if ((getline x < raw) <= 0) exit 1
    printf "J {\"jsonrpc\":\"2.0\",\"id\":%d,\"method\":\"eth_sendRawTransaction\",\"params\":[\"%s\"]}\n", 1000 + NR, x }' "$TMPDIR_DF/plan"

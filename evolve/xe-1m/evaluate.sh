#!/usr/bin/env bash
# nanoevolve evaluator for xe-1m: the offline xe pipelined builder
# (scripts/node-build/bench.sh, XE_PIPE=1 XE=3 FULL_R3=1, txgen's tip20
# shape) on pre-signed transactions, every chain imported and checked by a
# full-state validator frozen from the base commit.
# usage: evaluate.sh <mode> <worktree> <scratch> <out.json>
set -uo pipefail
MODE=$1; WT=$(cd "$2" && pwd); SCR=$3; OUT=$4
WD=${NE_WORK_DIR:-$SCR}
mkdir -p "$SCR" "$WD/w" "$WD/bins" "$WD/frozen" "$WD/xe1m-base"
LOG=$SCR/eval.log; : > "$LOG"
COMMON="XE_PIPE=1 XE=3 FULL_R3=1 CHECK=1 TXG=1 TS0=1796000000 VALID=25"
# scenario name -> "ACCOUNTS PER FEED"
declare -A SC=( [big]="100000 4 0" [feed]="50000 8 20000" [wide]="200000 2 0" [quick]="50000 4 0" [holdout]="120000 3 40000" )
fail() { python3 - "$OUT" "$1" "$2" <<'PY'
import json,sys
json.dump({"ok":False,"stage":sys.argv[2],"score":0.0,"scenarios":{},"metrics":{},"feedback":sys.argv[3][-6000:]},open(sys.argv[1],"w"))
PY
exit 0; }
exec 9>"$WD/bench.lock"; flock 9
cd "$WT"
# binaries keyed by every compiler and source byte (bench.sh's own key
# misses seed/tlc)
H=$( (cd "$WT" && find src-tl seed -type f -print0 | sort -z | xargs -0 sha256sum) | sha256sum | cut -c1-16)
B=$WD/bins/$H; mkdir -p "$B"
# no new @trusted functions: scripts/meter.sh --check ratchets their count
trc() { awk -F: '{ s += $NF } END { print s + 0 }'; }
TR=$(git -C "$WT" grep -c '@trusted(' -- src-tl ':!src-tl/tests' ':!src-tl/bench*' | trc)
BASE=${NE_BASE:-$(cat "$WD/base" 2>/dev/null)}
if [ -n "$BASE" ]; then
  TB=$(git -C "$WT" grep -c '@trusted(' "$BASE" -- src-tl ':!src-tl/tests' ':!src-tl/bench*' | sed "s/^$BASE://" | trc)
  [ "$TR" -le "$TB" ] || fail trusted "$((TR - TB)) new @trusted function(s) under src-tl: write them as checked code (scripts/meter.sh --check ratchets the @trusted count)"
fi
# the frozen checker: the base commit's full-state validator without r3
if [ ! -x "$WD/frozen/val-mm" ]; then
  [ "$MODE" = prepare ] || fail checker "frozen checker missing: run prepare"
  env -u PIPE_PROPOSE -u STATE_FILES -u XE_PIPE -u CANARIES FULL_R3=0 sh scripts/node-devnet/build-validator.sh seed/tlc "$WD/frozen/val-mm" >>"$LOG" 2>&1 || fail checker "$(tail -20 "$LOG")"
fi
ln -sf "$WD/frozen/val-mm" "$B/val-mm"
gate() { # gate <script>
  local t0=$(date +%s)
  if ! sh "$1" seed/tlc >"$SCR/gate.out" 2>&1; then fail "gate" "gate $1 failed: $(tail -40 "$SCR/gate.out")"; fi
  echo "gate $1 ok $(( $(date +%s) - t0 ))s" >>"$LOG"
}
case $MODE in
  check) gate tests/node/xe_pipe/run.sh; gate tests/node/xe_x3/run.sh
         python3 -c 'import json,sys; json.dump({"ok":True,"stage":"check","score":0.0,"scenarios":{},"metrics":{},"feedback":"gates ok: tests/node/xe_pipe, tests/node/xe_x3"},open(sys.argv[1],"w"))' "$OUT"; exit 0 ;;
  quick) LIST="quick" ;;
  holdout) gate tests/node/xe_pipe/run.sh; LIST="holdout" ;;
  prepare) LIST="big feed wide quick holdout" ;;
  eval) gate tests/node/xe_pipe/run.sh; LIST="big feed wide" ;;
  *) fail usage "unknown mode $MODE" ;;
esac
: > "$SCR/results"
for s in $LIST; do
  set -- ${SC[$s]}; A=$1; P=$2; F=$3
  o=$SCR/bench-$s.out
  env $COMMON W="$WD/w" BENCH_BIN="$B" ACCOUNTS=$A PER=$P FEED=$F ${NE_TASKSET:+TASKSET=$NE_TASKSET} SIGNERS=$(nproc) \
    sh scripts/node-build/bench.sh >"$o" 2>"$o.err" || fail "bench-$s" "bench $s failed: $(tail -20 "$o.err") $(tail -5 "$o")"
  IN=$(sed -n 's/^bench: input //p' "$o.err" | tail -1)
  ISHA=$(grep '^X ' "$IN" | sha256sum | cut -c1-16)
  if [ "$MODE" = prepare ]; then echo "$ISHA" > "$WD/xe1m-base/in-$s" || fail prepare "cannot record input sha"
  elif [ "$(cat "$WD/xe1m-base/in-$s" 2>/dev/null)" != "$ISHA" ]; then fail "input-$s" "scenario $s: the signed input differs from the baseline's (signing, keys or load changed)"; fi
  echo "$s $A $P $F $o" >>"$SCR/results"
done
python3 - "$OUT" "$SCR/results" "$MODE" "$LOG" <<'PY'
import json,sys,math
out,res,mode,log=sys.argv[1:5]
sc={};met={};fb=[];bad=[]
for line in open(res):
    s,a,p,f,o=line.split()
    want=int(a)*int(p)
    r={};chk={}
    for l in open(o):
        if l.startswith("RESULT check "): chk=dict(x.split("=",1) for x in l.split()[2:] if "=" in x)
        elif l.startswith("RESULT verify"): pass
        elif l.startswith("RESULT "): r=dict(x.split("=",1) for x in l.split()[1:] if "=" in x)
    why=[]
    if r.get("all_built")!="1": why.append("all_built!=1")
    if r.get("left")!="0": why.append("left=%s"%r.get("left"))
    if int(r.get("txs",0))!=want: why.append("txs=%s want %d"%(r.get("txs"),want))
    if r.get("xpipe_drop")!="0": why.append("xpipe_drop=%s"%r.get("xpipe_drop"))
    if r.get("xpipe")!="1": why.append("xpipe!=1")
    if chk.get("all_ok")!="1" or chk.get("builder_r3")!="1" or chk.get("checker_r3")!="0": why.append("check %s"%chk)
    if why: bad.append("%s: %s"%(s,", ".join(why))); continue
    tps=float(r["tx_per_s"]); sc[s]=tps/1000.0
    for k in ["tx_per_s","total_us","blocks","admit_tx_s","select_tx_s","exec_tx_s","root_tx_s","seal_tx_s","fin_tx_s","prop_other_us","x3_fill_ns","x3_k_ns","x3_emit_ns","x3_prep_ns","x3_rcpt_ns","xpp_xns"]:
        if k in r:
            try: met["%s.%s"%(s,k)]=float(r[k])
            except ValueError: pass
    fb.append("%s (%s accounts x %s, FEED=%s): %s tx/s; blocks=%s total_us=%s admit=%s select=%s exec=%s root=%s seal=%s fin=%s tx/s; x3 ns/tx fill=%s k=%s emit=%s prep=%s rcpt=%s; prop_other_us=%s"%(
        s,a,p,f,r["tx_per_s"],r.get("blocks"),r.get("total_us"),r.get("admit_tx_s"),r.get("select_tx_s"),r.get("exec_tx_s"),r.get("root_tx_s"),r.get("seal_tx_s"),r.get("fin_tx_s"),
        r.get("x3_fill_ns"),r.get("x3_k_ns"),r.get("x3_emit_ns"),r.get("x3_prep_ns"),r.get("x3_rcpt_ns"),r.get("prop_other_us")))
if bad:
    json.dump({"ok":False,"stage":"gates","score":0.0,"scenarios":sc,"metrics":met,"feedback":"gate failures: "+"; ".join(bad)+"\n"+"\n".join(fb)},open(out,"w")); sys.exit(0)
vals=list(sc.values())
score=math.exp(sum(math.log(v) for v in vals)/len(vals))
json.dump({"ok":True,"stage":mode,"score":score,"scenarios":sc,"metrics":met,
  "feedback":"score = geomean ktx/s = %.3f; every chain imported and root-checked by the frozen full-state validator\n"%score+"\n".join(fb)+"\n"+open(log).read()},open(out,"w"))
PY

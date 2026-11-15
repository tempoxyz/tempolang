#!/bin/bash
# ceiling-1 box driver: bigger blocks (genesis gas 2G) and faster blocks (500/250 ms), all-tempo vs 4+3 vs 1+6 at 15k/20k/30k.
# usage: run.sh setup | gen | ramp NAME "VALS" BLOCK_MS [RATES] | all
set -u
H=$HOME/cb; W=$H/w; L=$H/ln; B=$H/bin; T=$HOME/devnet/bin/tempo
export PATH=$HOME/devnet/bin:$HOME/.foundry/bin:$HOME/.cargo/bin:$PATH
SUDO=; [ "$(id -u)" = 0 ] || SUDO="sudo -n"
case ${1:-all} in
setup)
  command -v jq > /dev/null && command -v xz > /dev/null && command -v script > /dev/null || { $SUDO apt-get update -qq; $SUDO apt-get install -y -qq jq curl procps xz-utils bsdutils iproute2 git > /dev/null; }
  mkdir -p $W $B $HOME/devnet/bin; [ -f $W/scripts/mixnet/ramp.sh ] || tar -xJf $H/tree.txz -C $W
  cd /tmp
  [ -x $T ] || { curl -sfL https://github.com/tempoxyz/tempo/releases/download/tempo%2Fv1.18.3/tempo-v1.18.3-x86_64-unknown-linux-gnu.tar.gz | tar xz; if [ -d tempo-v1.18.3-x86_64-unknown-linux-gnu ]; then cp tempo-v1.18.3-x86_64-unknown-linux-gnu/tempo $T; else cp tempo-v1.18.3-x86_64-unknown-linux-gnu $T; fi; chmod +x $T; }
  [ -x $HOME/devnet/bin/age ] || { curl -sfL https://github.com/FiloSottile/age/releases/download/v1.3.2/age-v1.3.2-linux-amd64.tar.gz | tar xz && cp age/age $HOME/devnet/bin/age; }
  command -v cast > /dev/null || { curl -sL https://foundry.paradigm.xyz | bash > /tmp/fi.log 2>&1; $HOME/.foundry/bin/foundryup > /tmp/fu.log 2>&1; }
  cd $W && sh scripts/node-devnet/build-validator.sh seed/tlc $B/sxv > $H/build.log 2>&1; echo "build $?"
  $T --version | head -1; nproc; free -g | sed -n 2p
  echo "tempo flags:"; $T node --help 2>&1 | grep -oE -- '--(consensus\.target-block-time|consensus\.max-message-size-bytes|txpool\.pending-max-count|txpool\.max-account-slots|txpool\.pending-max-size|builder\.gaslimit)' | sort -u | tr '\n' ' '; echo ;;
gen)
  cd $W && GAS_LIMIT=2000000000 NV=7 sh scripts/mixnet/genesis.sh box > $H/gen.log 2>&1 && sh scripts/mixnet/genesis.sh decode $H/gen.log $L > /dev/null && jq -c '{gasLimit, g: .config.generalGasLimit}' $L/genesis.json && sh scripts/mixnet/fund.sh $L 10 2400 > $H/fund.log 2>&1; echo "gen $?"; tail -2 $H/fund.log | cut -c1-200 ;;
ramp)
  N=$2; V=$3; BM=$4; R=${5:-15000 20000 30000}
  cd $W; rm -rf $H/net-$N
  POOL=200000 BLOCK_MS=$BM TL_PAR=8 TL_PAR_MIN=64 TL_STREAM=0 KEEP_NET=1 MIXNET=$H/net-$N TEMPO_BIN=$T TL_VAL_BIN=$B/sxv VALS="$V" ACCOUNTS=2400 LOADERS=32 timeout 900 bash scripts/mixnet/ramp.sh $L "$R" 60 > $H/$N.log 2>&1
  echo "=== $N exit $?"; grep -E '^(ramp|cpu) ' $H/$N.log | grep -v '^cpu.*tempo' | cut -c1-330
  for f in $(ls $H/net-$N/run/*tl*/out 2>/dev/null | head -2); do echo "== $f fails=$(grep -c ' fail' $f) $(grep -ao 'mempool live/in/seen/strike/bad/old/full/refused [0-9/]*\|par blocks/rep/run [0-9/]*\|spec forks/waits/lost [0-9/]*' $f | tail -3 | tr '\n' ' ')"; grep '^P ' $f | tail -1 | cut -c1-160; done
  for f in $(ls $H/net-$N/run/*tempo*/out 2>/dev/null | head -1); do echo "== tempo $(grep -ciE 'too large|exceed|oversiz|message size' $f) size-warns, $(grep -c ERROR $f) errors"; grep ERROR $f | tail -2 | cut -c1-220; done
  MIXNET=$H/net-$N RESET=1 sh scripts/mixnet/down.sh > /dev/null 2>&1 ;;
all)
  bash $0 setup; bash $0 gen
  A="tempo tempo tempo tempo tempo tempo tempo"; M="tempo tempo tempo tempo tl tl tl"; S="tempo tl tl tl tl tl tl"
  bash $0 ramp base500 "$A" 500; bash $0 ramp mix500 "$M" 500; bash $0 ramp tl6_500 "$S" 500
  bash $0 ramp base250 "$A" 250; bash $0 ramp mix250 "$M" 250; bash $0 ramp tl6_250 "$S" 250 ;;
esac

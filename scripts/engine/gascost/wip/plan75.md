75 GiB two-box rerun plan (lead: tl loads after train 2, one commit; replays use W2's check-base --root, main 520939f+).
Box T: stage100 prep+data for bloat75gf (~/prep.log ends PREP_EXIT). No disk3 import yet.
R: create at ~09:37 PST so its 2 h covers the replays.
R steps: create m4-metal-large FRA gc75r-<hex> (FRA2 if no stock), attach_box, copy ~/tl.tgz and ~/boxbin -> /home/ubuntu/pre/bin, untar, chmod +x.
 Background on R: cd ~/tempolang; export SD=/data/storage DS=bloat75gf SIZE_MIB=76800 BLOAT_BALANCE=16777215;
 placeholder /tmp/ph (exit 0); sudo -E env BIN_FROM=/home/ubuntu/pre/bin TL_FRONT_DISK3=/tmp/ph sh scripts/storage/stage100.sh prep; stage100.sh data;
 then in parallel: sudo -E env RETH=/data/storage/bin/tempo-reth bash scripts/verify/rust_replay.sh base > ~/base.log ; sudo -E bash scripts/verify/rust_replay.sh build-rrp > ~/rrp.log
T steps at 10:27 PST (after train 2 hold): hosted: rebase ~/repos/tempolang to main; if seed changed run sh scripts/bootstrap.sh --update; pack TL_SYMS=1 STATE_FILES=disk3 sh scripts/harness/pack.sh ~/gc/bundle-h/tl-disk3; rebuild ~/tl.tgz; copy to T (pre/bundle, retar tempolang).
 On T: sudo -E env DS=bloat75gf SIZE_MIB=76800 BIN_FROM=/home/ubuntu/pre/bin BUNDLE=/home/ubuntu/pre/bundle/tl-disk3 bash scripts/engine/gascost/run.sh setup; then DS=bloat75gf BUNDLE=... run.sh arms 3 S1.
 Copy results/TAG.store x3 + bloat75gf/node-devnet/genesis.json to R ~/chains; copy summaries to hosted ~/gc/outv75b; xe_box.sh rescore TAG for memory; delete T.
R replay: sudo -E env SD=/data/storage DS=bloat75gf RR_INCR=1 RETH=/data/storage/bin/tempo-1.19.0-rrp bash scripts/verify/rust_replay.sh check-base --root /data/storage/cbroot ; then 3 parallel: RR_INCR=1 RETH=...-rrp RR_BLOCKS=<last 'final ok/pending/fail N'> run CHAIN GENESIS /data/storage/rr75-rN.
Record: replace the UNVERIFIED 75 GiB row in docs/REAL_STATE.md, label 'Rust 1.19.0 + rr_patch 1a29b37a9babbef6', base_trie_ok root; update gascost.md if numbers change; gate scorecard + meter --check; respect push holds/locks; push; delete R; tell engine lead c17488bd.

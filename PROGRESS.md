# PROGRESS (handover, wip/l1-budget-report)

Static instruction-budget report from 'tlc build0 insns' (seed/tlc of
wip/l1-insns 4afc7826) over the node programs; read-only, no source changes.

- budget-report/budgets_ft.txt: ft lanes and their callees (offline builder nb)
- budget-report/budgets_disk.txt: pipe.tl stages, v3t_*, r3, rcw_*, ak_* (disk3 pipelined validator)
- budget-report/budgets_xe.txt: src-tl/xe/* (only in the xe test programs) and the stage functions
- budget-report/budgets_all.txt: every function of every program above

Reproduce: scripts/node-build/build.sh tests/crypto/tlc.sh nb with
KEEP_SRC=nb.src, then 'seed/tlc build0 insns < nb.src'; the validator with
STATE_FILES=disk3 PIPE_PROPOSE=1 KEEP_SRC=... scripts/node-devnet/build-validator.sh
seed/tlc v, then insns over the source with whole-line comments blanked.
Line numbers map back to files through the 0x1c-separated chunks.

Status: done. Tables, notes, what-if bounds and the attribute lines to paste (attr: columns in budgets_ft.txt and budgets_xe.txt). The xe sections include current main a2235b6f (STATE_FILES=xe builder, kernel bench) compiled by this branch's seed.

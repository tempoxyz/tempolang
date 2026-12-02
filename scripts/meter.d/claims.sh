#!/bin/sh
# The claims ledger (docs/ARCHITECTURE.md, "The claims ledger and its
# audit"; docs/CLAIMS.md): scripts/claims.sh --meter counts, without Lean,
#   claims_proved     proved rows of docs/claims.list whose source still has
#                     the row's sha256 (scripts/audit.sh checks the proofs)
#   claims_validated  word.tl functions tl0tv validated whose definition and
#                     callees are unchanged (docs/claims/tl0tv.tsv)
#   claims_tcb_lines  lines of the files the proved, validated and checked
#                     rows trust, but the x86-64 model
#   claims_x86_model_lines  lines of lean/Tl0/X86.lean, the x86-64 model
# Ratchets: proved and validated only rise, the trusted base only falls; the
# model's lines rise only in a commit that raises claims_proved, with each
# new instruction form run on the processor by scripts/x86-diff.sh.
# The rise rule (scripts/claims.sh --tcb-rise): claims_tcb_lines may not
# rise from HEAD^ (CLAIMS_BASE) unless claims_validated or claims_proved
# rises with it; skipped when the clone lacks HEAD^.
set -eu
sh scripts/claims.sh --meter
sh scripts/claims.sh --tcb-rise

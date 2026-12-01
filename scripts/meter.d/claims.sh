#!/bin/sh
# The claims ledger (docs/ARCHITECTURE.md, "The claims ledger and its
# audit"; docs/CLAIMS.md): scripts/claims.sh --meter counts, without Lean,
#   claims_proved     proved rows of docs/claims.list whose source still has
#                     the row's sha256 (scripts/audit.sh checks the proofs)
#   claims_validated  word.tl functions tl0tv validated whose definition and
#                     callees are unchanged (docs/claims/tl0tv.tsv)
#   claims_tcb_lines  lines of the files the proved, validated and checked
#                     rows trust
# Ratchets: proved and validated only rise, the trusted base only falls.
set -eu
sh scripts/claims.sh --meter

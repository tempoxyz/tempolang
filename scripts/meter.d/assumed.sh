#!/bin/sh
# Assumed annotations (docs/ARCHITECTURE.md, "Assumed annotations"): every
# annotation the compiler takes on faith instead of checking (@trusted
# functions, the requirements their calls meet on trust, @modifies_assumed,
# constant @cost, @event, @jit, uncontended @atomic results, the memory
# bound's leaves, world seams, @unspecced, @unrefined, @ignore, @legacy;),
# counted by scripts/assumed.sh over the trusted table's rows. Ratchet:
# "Assumed annotations ratchet: assumed_annotations <= N"; it only falls.
set -eu
ASSUMED_ROWS=$METER_DIR/rows sh scripts/assumed.sh --summary > "$METER_DIR/assumed.sum"
grep -v '^assumed_annotations ' "$METER_DIR/assumed.sum"
n=$(sed -n 's/^assumed_annotations //p' "$METER_DIR/assumed.sum")
echo "meter assumed_annotations $n annotations taken on faith (scripts/assumed.sh)"

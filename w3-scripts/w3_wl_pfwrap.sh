#!/bin/sh
# perf-wrapped validator: records the validator and every process it forks
exec /usr/lib/linux-tools-6.8.0-151/perf record -q -F ${PF_HZ:-2999} -e ${PF_EV:-cycles} -o ${PF_OUT:?} -- ${PF_BIN:?} "$@"


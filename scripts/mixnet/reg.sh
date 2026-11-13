# Registry helpers for check.sh, fault.sh and soak.sh (sourced; POSIX sh).
# Reads the node registry scripts/mixnet/node.sh writes: MIXNET/run/<name>/
# with one-line files kind, role, rpc, ports, log, pid, cmd. A node without
# cmd is managed by another process (the shared Rust devnet's validators):
# the fault tools never signal it, move it or restart it.
MIXNET=${MIXNET:-$HOME/mixnet}; RUN=$MIXNET/run; export MIXNET
IPT=${IPT:-/usr/sbin/iptables}

reg_names() { for _d in "$RUN"/*/; do [ -f "$_d/kind" ] || continue; _d=${_d%/}; echo "${_d##*/}"; done; return 0; }
reg_get() { _v=; [ -s "$RUN/$1/$2" ] && IFS= read -r _v < "$RUN/$1/$2"; [ -n "$_v" ] && echo "$_v"; }
reg_managed() { [ -f "$RUN/$1/cmd" ]; }
reg_alive() { _p=$(reg_get "$1" pid) && [ -n "$_p" ] && kill -0 "$_p" 2> /dev/null; }
reg_is_rpc() { case $(reg_get "$1" kind) in tempo | zempo) return 0 ;; esac; return 1; }
# its p2p ports, space separated (may be empty)
reg_ports() { reg_get "$1" ports || true; }
# the port of its rpc URL (empty when none)
reg_rpcport() { _u=$(reg_get "$1" rpc) || return 0; _u=${_u##*:}; echo "${_u%%/*}"; }
# every port others reach it on: p2p ports and the rpc port
reg_lports() { echo $(reg_ports "$1") $(reg_rpcport "$1"); }
# every live pid of a managed node: its process group (node.sh starts cmd
# under setsid, so pid is the group leader), their descendants, and whatever
# already sits in its cgroup
reg_pids() {
  _p=$(reg_get "$1" pid) || return 0
  { ps -eo pid=,ppid=,pgid= | awk -v g="$_p" '
      { pid[NR] = $1; pp[NR] = $2; pg[NR] = $3 }
      END { in_[g] = 1; ch = 1
        for (i = 1; i <= NR; i++) if (pg[i] == g) in_[pid[i]] = 1
        while (ch) { ch = 0
          for (i = 1; i <= NR; i++) if (!(pid[i] in in_) && (pp[i] in in_)) { in_[pid[i]] = 1; ch = 1 } }
        for (p in in_) print p }'
    [ -f "/sys/fs/cgroup/mixnet/$1/cgroup.procs" ] && cat "/sys/fs/cgroup/mixnet/$1/cgroup.procs"
  } | sort -un | while read -r _x; do kill -0 "$_x" 2> /dev/null && echo "$_x"; done
  return 0
}
# pids of an external node: whoever listens on its ports (read only)
reg_ext_pids() {
  for _q in $(reg_lports "$1"); do
    ss -Hltnp "sport = :$_q" 2> /dev/null | grep -o 'pid=[0-9]*' | cut -d= -f2
  done | sort -un
}
# move a managed node's processes into /sys/fs/cgroup/mixnet/<name> (their
# later children inherit it), so iptables -m cgroup matches its traffic
# (reg_cg_lines prints the root shell lines that do it, for batching)
reg_cg_lines() {
  reg_managed "$1" || return 1
  echo "mkdir -p /sys/fs/cgroup/mixnet/$1"
  for _x in $(reg_pids "$1"); do echo "echo $_x > /sys/fs/cgroup/mixnet/$1/cgroup.procs 2> /dev/null || true"; done
}
reg_cg_attach() { _l=$(reg_cg_lines "$1") || return 1; echo "$_l" | sudo sh; }
reg_validators() { for _n in $(reg_names); do [ "$(reg_get "$_n" role)" = validator ] && echo "$_n"; done; return 0; }
now() { date -u +%FT%TZ; }

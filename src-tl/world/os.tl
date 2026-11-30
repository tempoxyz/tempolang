// The OS world (tl0c/det.tl, docs/HILLCLIMB.md "Implemented: determinism"):
// the functions of rt.tl and sys.tl through which deterministic code
// reaches stdout, stdin, files, processes and arguments. A world item may
// name functions a build lacks (they are skipped), so every build with
// deterministic code links this file; the simulation world
// (src-tl/world/sim.tl) replaces what a simulated node uses.
//
// Kept out of rt.tl and sys.tl so that tlc's own sources use no syntax an
// older seed lacks.

world rt { out: flush; env: read_all; }

world os {
    disk: sys_open, sys_close, sys_read_file, sys_write_part, sys_write_all, sys_write_file, sys_load_src;
    spawn: sys_fork_capture, sys_collect, sys_spawn_pipes, sys_wait, sys_execve;
    env: sys_argv_raw, sys_argv;
}

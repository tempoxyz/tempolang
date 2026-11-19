@legacy;
// Original tl-follow policy, not an embedded sh program. jq/curl/genesis/
// fetch/build remain external argv helpers; no shell -c and no fallback.
var mf_root: u64;
var mf_genesis_path: u64;
var mf_rpcs: u64;
var mf_count: u64;
var mf_bin: u64;
var mf_snap: u64;
var mf_every: u64;
var mf_epoch: u64;
var mf_rpc: u64;
var mf_rootkey: [u8; 20] = "MIXNET_FOLLOW_ROOT";
var mf_home: [u8; 5] = "HOME";
var mf_mixnet: [u8; 7] = "MIXNET";
var mf_mixsuffix: [u8; 8] = "/mixnet";
var mf_bindefault: [u8; 22] = "/bin/node_follow_full";
var mf_binkey: [u8; 14] = "TL_FOLLOW_BIN";
var mf_tlc: [u8; 4] = "TLC";
var mf_tlcdefault: [u8; 21] = "/tests/crypto/tlc.sh";
var mf_snapkey: [u8; 5] = "SNAP";
var mf_everykey: [u8; 11] = "SNAP_EVERY";
var mf_100: [u8; 4] = "100";
var mf_0: [u8; 2] = "0";
var mf_1: [u8; 2] = "1";
var mf_5: [u8; 2] = "5";
var mf_PRE: [u8; 4] = "PRE";
var mf_EPOCH: [u8; 6] = "EPOCH";
var mf_STATE: [u8; 12] = "STATE_FILES";
var mf_full: [u8; 5] = "full";
var mf_sh: [u8; 8] = "/bin/sh";
var mf_build: [u8; 31] = "/scripts/node-follow/build.sh";
var mf_genpath: [u8; 25] = "/src-tl/node/genesis.sh";
var mf_fetchpath: [u8; 36] = "/scripts/node-follow/fetch-live.sh";
var mf_jq: [u8; 3] = "jq";
var mf_r: [u8; 3] = "-r";
var mf_qepoch: [u8; 20] = ".config.epochLength";
var mf_qchain: [u8; 27] = "\"C \\(.config.chainId)\"";
var mf_curl: [u8; 5] = "curl";
var mf_sf: [u8; 4] = "-sf";
var mf_m: [u8; 3] = "-m";
var mf_X: [u8; 3] = "-X";
var mf_POST: [u8; 5] = "POST";
var mf_H: [u8; 3] = "-H";
var mf_type: [u8; 31] = "content-type: application/json";
var mf_data: [u8; 7] = "--data";
var mf_request: [u8; 76] = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_blockNumber\",\"params\":[]}";
var mf_sleep: [u8; 6] = "sleep";
var mf_BIN: [u8; 4] = "BIN";
var mf_mkdir: [u8; 6] = "mkdir";
var mf_p: [u8; 3] = "-p";
var mf_dirname: [u8; 8] = "dirname";
var mf_nl: [u8; 2] = "\n";
var mf_space: [u8; 2] = " ";
var mf_E: [u8; 3] = "E ";
var mf_P: [u8; 3] = "P ";
var mf_U: [u8; 3] = "U ";
var mf_from: [u8; 23] = "tl-follow: from block ";
var mf_over: [u8; 7] = " over ";
var mf_norpc: [u8; 23] = "tl-follow: no RPC at ";
var mf_rejected: [u8; 22] = "tl-follow: snapshot ";
var mf_rebuild: [u8; 36] = " rejected, rebuilding from genesis\n";
var mf_restart: [u8; 55] = "tl-follow: the block stream ended, starting over\n";

fn mf_pause(value: u64) -> u64 {
    mf_args(bufaddr(mf_sleep)); mf_arg(value);
    let st = mf_run(0); if st != 0 { exit(st); } return 0;
}
fn mf_line(tag: u64, value: u64) -> u64 {
    mf_text(1, tag); mf_text(1, value); return mf_text(1, bufaddr(mf_nl));
}
fn mf_pick() -> u64 {
    let tries = 0; let n = mf_len(mf_rpcs);
    while tries < 600 fuel 600 {
        let i = 0;
        while i < n fuel MF_CAP {
            let a = mf_token_start(mf_rpcs, n, i); if a >= n { break; }
            let b = mf_token_end(mf_rpcs, n, a); i = b;
            flb_copy(bufaddr(mf_url), MF_CAP, mf_rpcs + a, b - a);
            mf_args(bufaddr(mf_curl)); mf_arg(bufaddr(mf_sf));
            mf_arg(bufaddr(mf_m)); mf_arg(bufaddr(mf_5)); mf_arg(bufaddr(mf_X)); mf_arg(bufaddr(mf_POST));
            mf_arg(bufaddr(mf_H)); mf_arg(bufaddr(mf_type)); mf_arg(bufaddr(mf_data));
            mf_arg(bufaddr(mf_request)); mf_arg(bufaddr(mf_url));
            if mf_run(2) == 0 { mf_rpc = bufaddr(mf_url); return 0; }
        }
        tries = tries + 1; if tries < 600 { mf_pause(bufaddr(mf_1)); }
    }
    mf_text(2, bufaddr(mf_norpc)); mf_text(2, mf_rpcs); mf_text(2, bufaddr(mf_nl)); exit(1); return 1;
}
fn mf_produce(next: u64) -> u64 {
    if next > 1 {
        mf_args(bufaddr(mf_jq)); mf_arg(bufaddr(mf_r)); mf_arg(bufaddr(mf_qchain)); mf_arg(mf_genesis_path); mf_run(0);
    } else {
        mf_args(bufaddr(mf_sh)); mf_arg(mf_cat(mf_root, bufaddr(mf_genpath)));
        mf_arg(mf_genesis_path); mf_arg(mf_rpc); mf_genesis();
    }
    mf_line(bufaddr(mf_E), mf_epoch);
    if mf_len(mf_snap) != 0 {
        mf_text(1, bufaddr(mf_P)); mf_text(1, mf_every); mf_text(1, bufaddr(mf_space));
        mf_text(1, mf_snap); mf_text(1, bufaddr(mf_nl));
    }
    if next > 1 { mf_line(bufaddr(mf_U), mf_snap); }
    mf_args(bufaddr(mf_sh)); mf_arg(mf_cat(mf_root, bufaddr(mf_fetchpath)));
    mf_arg(mf_rpc); mf_arg(mf_dec(next)); mf_arg(mf_count); return mf_run(0);
}
fn mf_pipeline(next: u64) -> u64 {
    let producer = sys_fork_capture(); if producer == 0 { exit(mf_produce(next)); }
    let fd = sys_rfd;
    let follower = syscall6(57, 0, 0, 0, 0, 0, 0);
    if follower == 0 {
        if syscall6(33, fd, 0, 0, 0, 0, 0) != 0 { exit(126); }
        if fd != 0 { sys_close(fd); }
        // Unlike helper lookup, the original follower is a direct path.
        mf_av[0] = mf_bin; mf_av[1] = 0;
        mf_exec_abi(mf_bin, mf_av, mf_env); exit(127);
    }
    sys_close(fd);
    if slt(follower, 0) { return rt_fatal(71); }
    let st = sys_wait(follower); sys_wait(producer); return st;
}
fn mf_main() -> u64 {
    mf_init();
    if argc() < 3 { return 64; }
    mf_root = mf_get(bufaddr(mf_rootkey)); if mf_len(mf_root) == 0 { return 64; }
    mf_genesis_path = sys_argv(1); mf_rpcs = sys_argv(2);
    mf_count = bufaddr(mf_0);
    if argc() > 3 { let p = sys_argv(3); if mf_len(p) != 0 { mf_count = p; } }
    let mix = mf_default(bufaddr(mf_mixnet), mf_cat(mf_default(bufaddr(mf_home), bufaddr(mf_empty)), bufaddr(mf_mixsuffix)));
    mf_assign(bufaddr(mf_mixnet), mix);
    mf_bin = mf_default(bufaddr(mf_binkey), mf_cat(mix, bufaddr(mf_bindefault)));
    mf_assign(bufaddr(mf_BIN), mf_bin);
    let tlc = mf_default(bufaddr(mf_tlc), mf_cat(mf_root, bufaddr(mf_tlcdefault))); mf_set(bufaddr(mf_tlc), tlc);
    mf_snap = mf_default(bufaddr(mf_snapkey), bufaddr(mf_empty));
    mf_every = mf_default(bufaddr(mf_everykey), bufaddr(mf_100));
    mf_assign(bufaddr(mf_snapkey), mf_snap); mf_assign(bufaddr(mf_everykey), mf_every);
    if syscall6(21, mf_bin, 1, 0, 0, 0, 0) != 0 {
        mf_args(bufaddr(mf_dirname)); mf_arg(mf_bin); let dir = mf_capture();
        mf_args(bufaddr(mf_mkdir)); mf_arg(bufaddr(mf_p)); mf_arg(dir);
        let status = mf_run(0); if status != 0 { return status; }
        // The original build is a root-cwd subshell; parent cwd is retained.
        flush(); let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
        if slt(pid, 0) { return 71; }
        if pid == 0 {
            if syscall6(80, mf_root, 0, 0, 0, 0, 0) != 0 { exit(74); }
            mf_set(bufaddr(mf_STATE), bufaddr(mf_full));
            mf_args(bufaddr(mf_sh)); mf_arg(mf_cat(mf_root, bufaddr(mf_build))); mf_arg(tlc); mf_arg(mf_bin); exit(mf_run(1));
        }
        status = sys_wait(pid); if status != 0 { return status; }
    }
    mf_args(bufaddr(mf_jq)); mf_arg(bufaddr(mf_r)); mf_arg(bufaddr(mf_qepoch)); mf_arg(mf_genesis_path);
    mf_epoch = mf_capture(); mf_set(bufaddr(mf_EPOCH), mf_epoch); mf_set(bufaddr(mf_PRE), bufaddr(mf_0));
    let floor = mf_used; let rounds = 0;
    while rounds < 1073741824 fuel 1073741824 {
        rounds = rounds + 1; mf_used = floor; mf_pick(); let next = mf_next(mf_snap);
        mf_text(2, bufaddr(mf_from)); mf_text(2, mf_dec(next)); mf_text(2, bufaddr(mf_over)); mf_text(2, mf_rpc); mf_text(2, bufaddr(mf_nl));
        let st = mf_pipeline(next);
        let action = mf_after(st, flb_eq(mf_count, bufaddr(mf_0), 1) == 0 || mf_len(mf_count) != 1);
        if action == 1 {
            mf_text(2, bufaddr(mf_rejected)); mf_text(2, mf_snap); mf_text(2, bufaddr(mf_rebuild));
            let removed = syscall6(87, mf_snap, 0, 0, 0, 0, 0);
            if removed != 0 && removed != wsub(0, 2) { return 74; }
            continue;
        }
        if action == 2 { return st; } if action == 3 { return 0; }
        mf_text(2, bufaddr(mf_restart)); mf_pause(bufaddr(mf_5));
    }
    return 70;
}

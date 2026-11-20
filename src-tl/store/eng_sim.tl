// eng_sim.tl: eng.tl's device glue over store/simdisk.tl (the DST's
// in-memory power-loss disk). Build after store/simdisk.tl and store/eng.tl.
// The device is one simdisk of eng_sim_size bytes for the whole process;
// paths are ignored (one datadir). No lock (single process).

var eng_sim_size: u64;
var eng_sim_seed: u64;

@trusted("simdisk.tl's sd_init (@legacy): a fresh in-memory disk of size bytes") fn eng_sim_init(size: u64, seed: u64) -> u64 {
    sd_init(size, seed);
    return 0;
}

// 0: the device exists (eng.tl reads the header to tell new from old).
fn eng_dev_open(path: u64) -> u64 {
    if sd_dur == 0 {
        eng_sim_init(eng_sim_size, eng_sim_seed);
    }
    return 0;
}

fn eng_dev_size() -> u64 {
    return sd_size;
}

fn eng_dev_resize(size: u64) -> u64 {
    if size > sd_size {
        return 7;
    }
    return 0;
}

// A fresh, zeroed device (the size is the simdisk's).
fn eng_dev_create(path: u64, size: u64) -> u64 {
    if size > eng_sim_size {
        return 7;
    }
    let ca = sd_crash_at;
    let cw = sd_crash_wr;
    let cf = sd_crash_fs;
    eng_sim_init(eng_sim_size, eng_sim_seed);
    sd_crash_at = ca;
    sd_crash_wr = cw;
    sd_crash_fs = cf;
    return 0;
}

fn eng_dev_close() -> u64 {
    return 0;
}

// The simulated disk keeps its size (the import's spool needs no trim).
fn eng_dev_trim(size: u64) -> u64 {
    return 0;
}

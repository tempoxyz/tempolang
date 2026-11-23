// v2_sim.tl: store/v2.tl's device over store/simdisk.tl (the DST's
// in-memory power-loss disk; prefix v2d_). The device is one simdisk for
// the whole process, which the driver sizes and seeds with sd_init before
// v2_open; paths are ignored. simdisk.tl is @legacy, reached through the
// @trusted forwarders below.

var v2d_isopen: u64;
var v2d_resv: u64;                 // bytes at the device's end for the WAL (store/v2_wal_sim.tl)

@trusted("simdisk.tl's sd_size (@legacy): the simulated device's bytes") fn v2d_size() -> u64 {
    return sd_size;
}

// 0 opened (the device keeps whatever it holds; v2.tl tells new from old by
// its superblocks), 7 when the driver made no device.
@span(path, 4096) fn v2d_open(path: u64, create: u64) -> u64 {
    if v2d_size() == 0 {
        return 7;
    }
    v2d_isopen = 1;
    return 0;
}

// The simulated device has a fixed size: 0 when size fits it, else 1.
fn v2d_grow(size: u64) -> u64 {
    let sz = v2d_size();
    if v2d_resv > sz || size > sz - v2d_resv {
        return 1;
    }
    return 0;
}

@trusted("simdisk.tl's sd_read (@legacy) writes dst's n bytes from the device's current image; off and n are 512-byte aligned (v2.tl writes whole pages)") @span(dst, n) fn v2d_read(off: u64, dst: u64, n: u64) -> u64 {
    if off > sd_size || n > sd_size - off {
        return 1;
    }
    sd_read(off, dst, n);
    return 0;
}

@trusted("simdisk.tl's sd_write (@legacy) buffers src's n bytes at off (512-byte aligned; a crash may drop, tear or reorder it)") @span(src, n) fn v2d_write(off: u64, src: u64, n: u64) -> u64 {
    if off > sd_size || n > sd_size - off {
        return 1;
    }
    sd_write(off, src, n);
    return 0;
}

@trusted("simdisk.tl's sd_fsync (@legacy): every buffered write durable, in order (unless the driver set a crash or a lying fsync)") fn v2d_sync() -> u64 {
    sd_fsync();
    return 0;
}

fn v2d_close() -> u64 {
    v2d_isopen = 0;
    return 0;
}

// 1 once the simulated power loss happened (every later write is dropped).
@trusted("simdisk.tl's sd_crashed (@legacy)") fn v2d_crashed() -> u64 {
    return sd_crashed;
}

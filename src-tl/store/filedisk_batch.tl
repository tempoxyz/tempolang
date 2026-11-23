// filedisk_batch.tl: sd_get_batch for store/filedisk.tl, the batched
// page read of simdisk.tl's sd_get_batch on a real file: one batch of
// FDB_PAGE-byte reads through store/uring.tl's ring on filedisk's fd (link
// after filedisk.tl and uring.tl; builds that never batch need neither).
// An O_DIRECT device (sd_direct = 1) reads item by item through sd_read,
// whose bounce buffer keeps the alignment. A read past the device halts
// (74) and a read the file cannot satisfy halts (77), as sd_read does.

const FDB_PAGE = 4096;
var fdb_batches: u64;

@trusted("filedisk.tl's sd_read (@legacy): FDB_PAGE bytes at off into the caller's buffer p; sd_get_batch's contract is that every bufs[i] has FDB_PAGE bytes") fn fdb_read(off: u64, p: u64) -> u64 {
    sd_read(off, p, FDB_PAGE);
    return 0;
}

@span(offs, n * 8, bufs, n * 8) fn sd_get_batch(offs: u64, bufs: u64, n: u64) -> u64 {
    if n > 4294967296 {
        exit(74);
    }
    fdb_batches = wadd(fdb_batches, 1);
    let size = sd_size;
    let i = 0;
    while i < n fuel 4294967297 {
        let off = load64(offs + i * 8);
        if off > size || size - off < FDB_PAGE {
            exit(74);
        }
        i = i + 1;
    }
    if sd_direct == 1 {
        let j = 0;
        while j < n fuel 4294967297 {
            fdb_read(load64(offs + j * 8), load64(bufs + j * 8));
            j = j + 1;
        }
        return 0;
    }
    if ur_get_batch(sd_fd, offs, bufs, n) != 0 {
        exit(77);
    }
    sd_bytes_read = wadd(sd_bytes_read, wmul(n, FDB_PAGE));
    return 0;
}

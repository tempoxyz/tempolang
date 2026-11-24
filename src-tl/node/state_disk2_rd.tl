// state_disk2_rd.tl: STATE_FILES=disk2's forked readers (prefix sd2r_),
// docs/DISK_NODE.md 9.5. A process forked from the node that reads the
// store and never writes it (the split mempool process, TL_SPLITVAL:
// node/spv.tl sets st_fork_rd 3 in it). node/state_disk2.tl switches it
// to reader mode at its first st_back: it lists nothing, plans no
// root-ahead, and reads the store through the functions below. The reader
// holds no epoch, so a merge the node adopts may reuse a page its view
// names; the page's checksum catches it (store/v2.tl v2_pget, soft in a
// reader) and the read runs again over the newest durable superblock
// (v2_rd_refresh). That gives the right value for every key it asks for:
// a key a block wrote since the node opened is in its tables (their copy
// at the fork, or a write set the mirror stream replays), so the store is
// asked only for keys no block wrote since the open, which every
// superblock since holds. Exit 98: a read met a reused page SD2R_TRIES
// times in a row.
//
// Checked: the store reads keep the spans store/v2.tl declares.

const SD2R_TRIES = 8;

var sd2r_on: u64;                 // 1: this process is a reader
var sd2r_again: u64;              // reads run again over a newer superblock

@total fn sd2r_is() -> u64 {
    return sd2r_on;
}

@total fn sd2r_agains() -> u64 {
    return sd2r_again;
}

// This process becomes a reader.
fn sd2r_start() -> u64 {
    sd2r_on = 1;
    v2_rd_on();
    return 0;
}

// Before a read (or an iteration) that may meet a reused page.
@total fn sd2r_begin() -> u64 {
    if sd2r_on == 1 {
        v2_rd_clear();
    }
    return 0;
}

// After it, the t-th try (from 0): 1 when it met a reused page and must
// run again over the newest superblock, else 0; exit 98 past SD2R_TRIES.
fn sd2r_retry(t: u64) -> u64 {
    if sd2r_on == 0 || v2_rd_bad() == 0 {
        return 0;
    }
    if t >= SD2R_TRIES - 1 {
        exit(98);
    }
    sd2r_again = wadd(sd2r_again, 1);
    v2_rd_refresh();
    return 1;
}

@span(addr, 20, dst, 136) fn sd2r_account(addr: u64, dst: u64) -> u64 {
    let t = 0;
    while t < SD2R_TRIES fuel SD2R_TRIES {
        sd2r_begin();
        let r = v2_account(addr, dst);
        if sd2r_retry(t) == 0 {
            return r;
        }
        t = t + 1;
    }
    exit(98);
    return 0;
}

@span(addr, 20, slot, 32, out, 32) fn sd2r_slot(addr: u64, slot: u64, out: u64) -> u64 {
    let t = 0;
    while t < SD2R_TRIES fuel SD2R_TRIES {
        sd2r_begin();
        let r = v2_slot(addr, slot, out);
        if sd2r_retry(t) == 0 {
            return r;
        }
        t = t + 1;
    }
    exit(98);
    return 0;
}

@span(hash, 32, dst, cap) fn sd2r_code(hash: u64, dst: u64, cap: u64) -> u64 {
    let t = 0;
    while t < SD2R_TRIES fuel SD2R_TRIES {
        sd2r_begin();
        let r = v2_code(hash, dst, cap);
        if sd2r_retry(t) == 0 {
            return r;
        }
        t = t + 1;
    }
    exit(98);
    return 0;
}

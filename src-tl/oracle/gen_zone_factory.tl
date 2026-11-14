// zone_factory's generator for the live driver (oracle/live.tl's
// interface). examples/precompiles/zone_factory.tl against ZoneFactory
// (TIP-1091). After NEW and UNIVERSE: CELLS (genesis: next_zone_id 1, owner
// actor0); then per step
//   - once next_zone_id passed GZ_CAP below the u32 end, and one step in
//     eight at the end: ENV genesis, CELLS;
//   - one step in 40 while next_zone_id is low: ENV next_zone_id (2^32 - 1
//     minus 0..2, so the counter's end is reached: one or two zones, then
//     UnderOverflow), CELLS. The counter only moves up, as on chain: a zone
//     id is never created twice in one genesis (its portal would answer
//     AlreadyInitialized, portal storage the program leaves out);
//   - an op drawn by weight (create_zone 6, transfer_ownership 1): senders
//     the owner three times in four, else any address (the zero address
//     among them); create_zone's token the bound token half the time, else
//     any address; its config one of the three valid ones half the time,
//     else any; transfer_ownership's new owner an actor, one time in eight
//     any address; EXTERNS2, OP, CELLS.
// UNIVERSE (zone_factory.rs): actors 0..3, the three tokens, pathUSD, the
// zero address; bytes32 words the ids of CONFIGS (0..2 valid); u64 ids
// 0..GZ_CAP + 1 and the u32 end.

const GZ_CAP = 8;
const GZ_TOP = 4294967295;
const GZ_MSG_LEN = 67;

var gz_msgs: [u8; GZ_MSG_LEN] = "create_zonetransfer_ownershipownernext_zone_idgenesisnext_zone_id";
var gz_create: u64;
var gz_transfer: u64;
var gz_st_owner: u64;
var gz_st_next: u64;
var gz_owner: u64;

fn gz_name(w: u64, o: u64, n: u64) -> u64 {
    lv_wzero(w);
    let i = 0;
    while i < n fuel 32 {
        store8(w + i, gz_msgs[o + i]);
        i = i + 1;
    }
    return 0;
}

fn gen_zone_factory_init() -> u64 {
    gz_name(rq_w, 0, 11);
    gz_create = lv_need_op_w(rq_w);
    gz_name(rq_w, 11, 18);
    gz_transfer = lv_need_op_w(rq_w);
    gz_name(rq_w, 29, 5);
    gz_st_owner = lv_need_state_w(rq_w);
    gz_name(rq_w, 34, 12);
    gz_st_next = lv_need_state_w(rq_w);
    gz_owner = arena_alloc(32);
    return 0;
}

fn gen_zone_factory_start(seed: u64) -> u64 {
    lv_ask(T_CELLS, lv_list());
    return 0;
}

fn gz_next() -> u64 {
    lv_get(LV_X, gz_st_next, lv_zw, lv_zw);
    return limb[LV_X * 4];
}

fn gz_any() -> u64 {
    return lv_addr + lv_below(lv_naddr) * 32;
}

fn gz_sender() -> u64 {
    if lv_below(4) != 0 {
        return gz_owner;
    }
    return gz_any();
}

fn gen_zone_factory_step(step: u64) -> u64 {
    let next = gz_next();
    if next > GZ_CAP && (next < GZ_TOP - 3 || lv_below(8) == 0) {
        gz_name(rq_w, 46, 7);
        lv_wzero(rq_w + 32);
        lv_wzero(rq_w + 64);
        lv_wzero(rq_w + 96);
        lv_env4();
        lv_cells();
    }
    if gz_next() <= GZ_CAP && lv_below(40) == 0 {
        gz_name(rq_w, 53, 12);
        lv_wsmall(rq_w + 32, GZ_TOP - lv_below(3));
        lv_wzero(rq_w + 64);
        lv_wzero(rq_w + 96);
        lv_env4();
        lv_cells();
    }
    lv_get(LV_X, gz_st_owner, lv_zw, lv_zw);
    lv_wslot(gz_owner, LV_X);
    let j = 0;
    while j < 8 fuel 8 {
        lv_wzero(lv_arg(j));
        j = j + 1;
    }
    if lv_below(7) != 0 {
        // create_zone(sender, token, config)
        lv_wcopy(lv_arg(0), gz_sender());
        if lv_below(2) == 0 {
            lv_wcopy(lv_arg(1), lv_addr + 4 * 32);
        } else {
            lv_wcopy(lv_arg(1), gz_any());
        }
        if lv_below(2) == 0 {
            lv_wcopy(lv_arg(2), lv_b32 + lv_below(3) * 32);
        } else {
            lv_wcopy(lv_arg(2), lv_b32 + lv_below(lv_nb32) * 32);
        }
        lv_externs2(gz_create, 0);
        lv_op(gz_create, 0);
    } else {
        // transfer_ownership(sender, new_owner)
        lv_wcopy(lv_arg(0), gz_sender());
        if lv_below(8) == 0 {
            lv_wcopy(lv_arg(1), gz_any());
        } else {
            lv_wcopy(lv_arg(1), lv_addr + lv_below(lv_na) * 32);
        }
        lv_externs2(gz_transfer, 0);
        lv_op(gz_transfer, 0);
    }
    lv_cells();
    return 0;
}
@legacy;

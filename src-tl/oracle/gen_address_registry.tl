// address_registry's generator for the live driver (oracle/live.tl's
// interface). examples/precompiles/address_registry.tl against
// AddressRegistry (oracle/src/precompiles/address_registry.rs). After NEW
// and UNIVERSE: CELLS (genesis), TIME (T0 + seed % 4096); then per step
//   - one step in 40: ENV genesis (the mined pair registers once per
//     genesis), CELLS;
//   - one in 40: ENV squat (the mined pair's master id registered to an
//     address of the universe without checks), CELLS;
//   - half the steps a view (get_master of an id of the universe, else
//     resolve_recipient, resolve_virtual_address, is_virtual_address,
//     decode_virtual_address or is_implicitly_approved of any address):
//     EXTERNS2, OP, CELLS;
//   - else register_virtual_master: the sender is actor 0 (the mined master) half
//     the time, with the mined salt mostly, else any address and word;
//     EXTERNS2, WITNESS (master_id, bytes [4:8] of the registration hash),
//     OP, CELLS.
// UNIVERSE (address_registry.rs): actor 0 is test_util's VIRTUAL_MASTER,
// then three actors, address(0), a virtual address and pathUSD; bytes32
// words the mined salt, 0 and two others; u64 ids the mined master id, 0, 1.

const GAR_MSG_LEN = 148;

var gar_msgs: [u8; GAR_MSG_LEN] = "register_virtual_mastergenesissquatget_masterresolve_recipientresolve_virtual_addressis_virtual_addressdecode_virtual_addressis_implicitly_approved";
var gar_reg: u64;
// the views: get_master, then the five of one address
var gar_view: [u64; 6];
// their names' lengths in gar_msgs after "squat", one decimal digit pair each
var gar_vn: [u8; 13] = "101723182222";

fn gar_name(w: u64, o: u64, n: u64) -> u64 {
    lv_wzero(w);
    let i = 0;
    while i < n fuel 32 {
        store8(w + i, gar_msgs[o + i]);
        i = i + 1;
    }
    return 0;
}

fn gen_address_registry_init() -> u64 {
    gar_name(rq_w, 0, 23);
    gar_reg = lv_need_op_w(rq_w);
    let i = 0;
    let o = 35;
    while i < 6 fuel 6 {
        let n = (gar_vn[2 * i] - '0') * 10 + gar_vn[2 * i + 1] - '0';
        gar_name(rq_w, o, n);
        gar_view[i] = lv_need_op_w(rq_w);
        o = o + n;
        i = i + 1;
    }
    return 0;
}

fn gen_address_registry_start(seed: u64) -> u64 {
    lv_ask(T_CELLS, lv_list());
    lv_ts = LV_T0 + seed % 4096;
    lv_time();
    return 0;
}

fn gen_address_registry_step(step: u64) -> u64 {
    if lv_below(40) == 0 {
        gar_name(rq_w, 23, 7);
        lv_wzero(rq_w + 32);
        lv_wzero(rq_w + 64);
        lv_wzero(rq_w + 96);
        lv_env4();
        lv_cells();
    }
    if lv_below(40) == 0 {
        gar_name(rq_w, 30, 5);
        lv_wcopy(rq_w + 32, lv_addr + lv_below(lv_naddr) * 32);
        lv_wzero(rq_w + 64);
        lv_wzero(rq_w + 96);
        lv_env4();
        lv_cells();
    }
    if lv_below(2) == 0 {
        let v = lv_below(6);
        if v == 0 {
            // the ids (UNIVERSE's fifth list): the mined one, 0 and 1
            lv_wcopy(lv_arg(0), lv_pol + lv_below(lv_npol) * 32);
        } else {
            lv_wcopy(lv_arg(0), lv_addr + lv_below(lv_naddr) * 32);
        }
        lv_externs2(gar_view[v], 0);
        lv_op(gar_view[v], 0);
        lv_cells();
        return 0;
    }
    lv_wzero(lv_arg(2));
    if lv_below(2) == 0 {
        lv_wcopy(lv_arg(0), lv_addr);
        let s = 0;
        if lv_below(4) == 0 {
            s = lv_below(lv_nb32);
        }
        lv_wcopy(lv_arg(1), lv_b32 + s * 32);
    } else {
        lv_wcopy(lv_arg(0), lv_addr + lv_below(lv_naddr) * 32);
        lv_wcopy(lv_arg(1), lv_b32 + lv_below(lv_nb32) * 32);
    }
    lv_externs2(gar_reg, 1);
    lv_witness(gar_reg);
    lv_op(gar_reg, 0);
    lv_cells();
    return 0;
}
@legacy;

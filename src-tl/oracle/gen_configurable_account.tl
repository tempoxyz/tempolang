// configurable_account's generator for the live driver (oracle/live.tl's
// interface). examples/precompiles/configurable_account.tl against
// ConfigurableAccount (oracle/src/precompiles/configurable_account.rs).
// After NEW and UNIVERSE: CELLS (genesis), TIME (T0 + seed % 4096); then per
// step
//   - one step in 200: ENV genesis; one in 10: ENV mode (the next config
//     invalid a third of the time, one of nine ways; the current config stale
//     one time in five); one in 40: ENV code (an account's code: none, 0xfe,
//     or the configurable account marker); each followed by CELLS;
//   - an op drawn by weight (update_config 5, set_authority 3,
//     upgrade_account 4, register 2). upgrade_account and update_config are
//     mostly preceded by the handler's set_authority op for their sender
//     (origin and directly authorized account the sender, eligibility
//     PrimitiveRoot mostly); update_config's current_version is mostly the
//     sender's config_version, else off by one or at the u64 edges;
//     register's version is small or at the u64 edges. Each op: EXTERNS2,
//     OP, CELLS.
// UNIVERSE (configurable_account.rs): actors 0..3 and address(0).

const GCA_MSG_LEN = 114;

var gca_msgs: [u8; GCA_MSG_LEN] = "update_configset_authorityupgrade_accountregisterconfig_versiontx_origindirectly_authorized_accountgenesismodecode";
var gca_op: [u64; 4];
var gca_wt: [u64; 4];
var gca_st_ver: u64;
var gca_w: u64;

fn gca_name(w: u64, o: u64, n: u64) -> u64 {
    lv_wzero(w);
    let i = 0;
    while i < n fuel 32 {
        store8(w + i, gca_msgs[o + i]);
        i = i + 1;
    }
    return 0;
}

fn gen_configurable_account_init() -> u64 {
    gca_name(rq_w, 0, 13);
    gca_op[0] = lv_need_op_w(rq_w);
    gca_wt[0] = 5;
    gca_name(rq_w, 13, 13);
    gca_op[1] = lv_need_op_w(rq_w);
    gca_wt[1] = 3;
    gca_name(rq_w, 26, 15);
    gca_op[2] = lv_need_op_w(rq_w);
    gca_wt[2] = 4;
    gca_name(rq_w, 41, 8);
    gca_op[3] = lv_need_op_w(rq_w);
    gca_wt[3] = 2;
    gca_name(rq_w, 49, 14);
    gca_st_ver = lv_need_state_w(rq_w);
    gca_w = arena_alloc(32);
    return 0;
}

fn gen_configurable_account_start(seed: u64) -> u64 {
    lv_ask(T_CELLS, lv_list());
    lv_ts = LV_T0 + seed % 4096;
    lv_time();
    return 0;
}

fn gca_env(o: u64, n: u64, a: u64, b: u64) -> u64 {
    gca_name(rq_w, o, n);
    lv_wcopy(rq_w + 32, a);
    lv_wsmall(rq_w + 64, b);
    lv_wzero(rq_w + 96);
    lv_env4();
    lv_cells();
    return 0;
}

fn gca_clear() -> u64 {
    let j = 0;
    while j < 8 fuel 8 {
        lv_wzero(lv_arg(j));
        j = j + 1;
    }
    return 0;
}

fn gca_run(k: u64) -> u64 {
    lv_externs2(gca_op[k], 1);
    lv_op(gca_op[k], 0);
    lv_cells();
    return 0;
}

// set_authority(origin, directly_authorized, eligibility) as an op.
fn gca_authority(o: u64, d: u64, e: u64) -> u64 {
    gca_clear();
    lv_wcopy(lv_arg(0), lv_addr + o * 32);
    lv_wcopy(lv_arg(1), lv_addr + d * 32);
    lv_wsmall(lv_arg(2), e);
    return gca_run(1);
}

fn gca_elig() -> u64 {
    if lv_below(4) == 0 {
        return lv_below(2);
    }
    return 2;
}

fn gen_configurable_account_step(step: u64) -> u64 {
    if lv_below(200) == 0 {
        gca_env(99, 7, lv_zw, 0);
    }
    if lv_below(10) == 0 {
        let m = 0;
        if lv_below(3) == 0 {
            m = 1 + lv_below(9);
        }
        lv_wsmall(gca_w, m);
        gca_env(106, 4, gca_w, lv_below(5) == 0);
    }
    if lv_below(40) == 0 {
        gca_env(110, 4, lv_addr + lv_below(lv_naddr) * 32, lv_below(3));
    }
    let x = lv_below(gca_wt[0] + gca_wt[1] + gca_wt[2] + gca_wt[3]);
    let k = 0;
    while k < 3 fuel 4 {
        if x < gca_wt[k] {
            break;
        }
        x = x - gca_wt[k];
        k = k + 1;
    }
    let s = lv_below(lv_na);
    if lv_below(10) == 0 {
        s = lv_below(lv_naddr);
    }
    if k == 1 {
        let o = s;
        let d = s;
        if lv_below(4) == 0 {
            o = lv_below(lv_naddr);
        }
        if lv_below(4) == 0 {
            d = lv_below(lv_naddr);
        }
        return gca_authority(o, d, gca_elig());
    }
    if k == 0 {
        if lv_below(4) != 0 {
            gca_authority(s, s, gca_elig());
        }
        gca_clear();
        lv_wcopy(lv_arg(0), lv_addr + s * 32);
        lv_get(LV_X, gca_st_ver, lv_addr + s * 32, lv_zw);
        let v = limb[LV_X * 4];
        let r = lv_below(10);
        if r == 0 && v < U64_MAX {
            v = v + 1;
        } else if r == 1 && v > 0 {
            v = v - 1;
        } else if r == 2 {
            v = U64_MAX;
        } else if r == 3 {
            v = 0;
        }
        lv_wsmall(lv_arg(1), v);
        return gca_run(0);
    }
    if k == 2 {
        if lv_below(4) != 0 {
            gca_authority(s, s, gca_elig());
        }
        gca_clear();
        lv_wcopy(lv_arg(0), lv_addr + s * 32);
        return gca_run(2);
    }
    gca_clear();
    lv_wcopy(lv_arg(0), lv_addr + s * 32);
    let v = lv_below(5);
    let r = lv_below(6);
    if r == 0 {
        v = U64_MAX;
    } else if r == 1 {
        v = U64_MAX - 1;
    }
    lv_wsmall(lv_arg(1), v);
    return gca_run(3);
}
@legacy;

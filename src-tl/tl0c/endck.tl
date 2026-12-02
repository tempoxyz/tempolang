// Which sf_pv_endck functions keep their own region-end entry check
// (tl0c/safety.tl sf_pv_endck). Not part of what the checker trusts: the
// checker proves every call of these functions, so a check this list leaves
// out was redundant; the list only keeps the ones tvx needs to validate
// their callers' code without checker facts (scripts/endck-keep.sh).

// The functions of sf_pv_endck whose own region-end check tvx needs to
// validate them strict (scripts/endck-keep.sh: each one strict with the
// check and only assumed without it, in the disk3 validator), NUL-separated
// and ending in an empty name. The others need no check of their own: their
// region facts rest on callers whose facts every walk proved, which the
// root's own entry check backs (sf_pv_taint), so dropping one changes only
// what tvx can validate without checker facts, never what the code checks.
var sf_ec_keep: [u8; 3584] = "ax_load\0ax_pos\0bp_cp32\0bs_get32\0bs_get64\0bs_put32\0ch_state_out\0ct_cp_le32\0cw_put_uint_s\0cw_uint_s\0d3_head_root\0d3h_is_owner\0d3h_put64be\0d3rs_pre\0dec_field_strict\0dec_tx\0dk_g2_in\0dk_g2_out\0dkx_tr_fork\0dx_bal_read\0dx_bslot\0dx_fits128\0dx_place_inner_flip\0dx_step_in\0dx_step_out\0dx_word_tick\0ep_cmp\0ep_eq\0ep_get8\0ep_map_g1\0ep_map_g2\0ep_put8\0ev_ld8\0ev_st8\0fe_is_tip20\0fe_pid_args\0fe_pid_host\0gd_burn_hook\0gd_claim_amt\0hd_be64\0hd_copy_n\0hd_ftt_init\0hd_is_max32\0hd_is_tip20\0hd_map\0hd_map2\0hd_mc_get\0hd_mkey\0hd_put64be\0hd_sstore\0hd_u64_32\0hd_zero_n\0imp_logs_bloom\0ip_char\0ip_fmt_hex\0kc_bd\0kc_is_constrained\0kc_owd\0kc_u64m\0kc_wd\0kx_pos\0lr_add\0lr_cmp\0lr_copy\0lr_divc\0lr_hi128\0lr_mul\0lr_mulc\0lr_set\0lr_sub\0lr_zero\0mem_get_le64\0mem_put_le64\0mpt_nb\0mpt_put8\0mpt_ref\0nfin_oid\0nfin_outcome\0np_abi_check\0np_arg_boff\0np_arg_bytes\0np_be\0np_ca\0np_dex_pk_key\0np_dispatch\0np_fee_warm\0np_group_load\0np_is_tip20\0np_is_virtual\0np_slot\0np_sstore\0np_t20_kc_old\0np_t20_upd\0np_t20_uri_rd\0np_t20_uri_wr\0np_tip20\0np_u64_32\0pa_pad0\0pc_in\0pc_sub\0pc_x_ripemd160\0pcm_ld\0pcm_st\0pf_cmp\0pf_cpf\0pf_end\0pf_lcp\0pf_lcpn\0pf_lz\0pf_n\0pf_nib\0pf_r16\0pf_r32\0pf_r64\0pf_r8\0pf_w32\0pf_w8\0pp_data_s\0pp_vput\0px_fee_amt\0ripemd160_precompile\0rlp_copy_from\0rs_cget\0rs_cset\0rx_cpd\0rx_mac_body\0rx_mac_hdr\0rx_seal_s\0sha256_to\0sig_account\0sig_config\0sig_tempo\0sn_byte\0sn_ld32\0sq_slot\0sq_uint\0st_cp32\0st_hk_take\0std_bytes_cp20\0std_bytes_cp32\0std_bytes_zero32\0tf_args\0tf_put_at\0tf_put_bytes\0tf_put_str\0tf_usd_p\0tlg_account_keychain_fp\0tlg_account_keychain_fp_apply_limit\0tlg_account_keychain_fp_authorize_key_with_witness\0tlg_account_keychain_fp_burn_key_authorization_witness\0tlg_account_keychain_fp_is_admin_key\0tlg_account_keychain_fp_is_key_authorization_witness_burned\0tlg_account_keychain_fp_revoke_key\0tlg_address_registry_acct\0tlg_address_registry_get\0tlg_address_registry_nw\0tlg_address_registry_put\0tlg_address_registry_slot\0tlg_fee_manager_node_fp\0tlg_fee_manager_node_fp_collected_fee\0tlg_fee_manager_node_fp_get_pool\0tlg_fee_manager_node_fp_liquidity_balance\0tlg_fee_manager_node_get\0tlg_fee_manager_node_put\0tlg_fee_manager_node_rebalance_swap\0tlg_fee_manager_node_ws\0tlg_nonce_fp\0tlg_nonce_fp_check_and_mark_expiring_nonce\0tlg_nonce_fp_get_nonce\0tlg_nonce_fp_increment_nonce\0tlg_nonce_get\0tlg_nonce_put\0tlg_nonce_ws\0tlg_receive_policy_guard_acct\0tlg_receive_policy_guard_fp\0tlg_receive_policy_guard_fp_burn_blocked_receipt\0tlg_receive_policy_guard_fp_claim\0tlg_receive_policy_guard_get\0tlg_receive_policy_guard_nw\0tlg_receive_policy_guard_put\0tlg_receive_policy_guard_slot\0tlg_receive_policy_guard_ws\0tlg_stablecoin_dex_node_fp\0tlg_stablecoin_dex_node_fp_balance_of\0tlg_stablecoin_dex_node_fp_book_index_for_key\0tlg_stablecoin_dex_node_get\0tlg_stablecoin_dex_node_put\0tlg_stablecoin_dex_node_sx16\0tlg_stablecoin_dex_node_ws\0tlg_storage_credits_get\0tlg_storage_credits_put\0tlg_storage_credits_ws\0tlg_validator_config_get\0tlg_zone_factory_get\0tlg_zone_verifier_get\0tlg_zone_verifier_put\0tp_is_precompile\0tp_valid_native_account\0tr_commit\0tr_fork\0tr_summarize\0tr_version\0v2_ar_lr\0v2_cp32\0v2_eq32\0v2_k8\0v2_root\0v2_s_cnt\0v2_s_cp\0v2_s_kind\0v2_s_lcp\0v2_sroot\0v2_z32\0v2_zero32\0v2oc_who\0v2r_st\0v2x_cs\0v2x_pid\0v3p_kh\0v3t_aeq\0v3t_ahash\0v3t_amiss_holds\0v3t_aset\0v3t_cp20\0v3t_kw20\0v3t_kw32\0v3t_lcand\0v3t_nz32\0v3t_r\0v3t_shash\0vc_sload\0vg_commit\0vg_fin_state\0vg_fline\0vgb_bp_item\0vgc_failed\0vgl_sf_bl_root\0vgl_state_sload\0vgl_vt_node_propose\0w_sar\0wa_b64url\0wk_hash\0wk_k64\0wk_out\0wk_slot\0zc_rec_lt\0zc_rec_swap\0zc_sift\0\0";

// Whether function i's name is in sf_ec_keep.
@total fn sf_ec_kept(i: u64) -> u64 {
    if i >= SF_FN {
        return 0;
    }
    let y = fl_sym[i];
    if y >= SYM_CAP {
        return 0;
    }
    let st = sym_start[y];
    let n = sym_len[y];
    let p = 0;
    let k = 0;
    let same = 1;
    let steps = 0;
    // walk the list once: k counts the bytes of the current name, same
    // whether they all matched the symbol's so far
    while steps < 3584 fuel 3584 {
        steps = steps + 1;
        if p >= 3584 {
            return 0;
        }
        let c = sf_ec_keep[p];
        if c == 0 {
            if k == 0 {
                return 0;
            }
            if same && k == n {
                return 1;
            }
            k = 0;
            same = 1;
        } else {
            if k >= n {
                same = 0;
            } else {
                let q = wadd(st, k);
                if q >= POOL_CAP {
                    return 0;
                }
                if sym_pool[q] != c {
                    same = 0;
                }
            }
            k = wadd(k, 1);
        }
        p = p + 1;
    }
    return 0;
}

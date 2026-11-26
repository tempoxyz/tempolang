// node pc_abi.tl: alloy's ABI decoding verdict for every Tempo precompile
// call. Reference: tempoxyz/tempo 123d4f7 crates/precompiles/src/dispatch.rs
// (abi_decoder_config_for_spec: memory_limit 16 MiB, strict(is_t11),
// validate_allow_trailing_bytes(is_t12); decode_call: a decode error is an
// empty revert, after the input cost and the selector / fork check, before
// the static-call check and any storage access) and alloy-sol-types 1.7.3
// with Tempo's strict-mode patch (abi/decoder.rs, abi/token.rs,
// types/data_type.rs), configurable_account/shim.rs (validate only).
//
// API
//   np_abi_ok(gid, inp, n) -> 1 / 0
//       The verdict for calldata inp (n bytes, selector included) sent to
//       precompile group gid (PA_* below) at the current fork (gas_tempo):
//       0 when alloy's decode of the call fails (the caller answers
//       np_rev_empty()), 1 when it decodes, and also 1 when n < 4, when the
//       selector is not one of gid's or not dispatched at this fork (the
//       caller's own missing / unknown selector paths answer those). Each
//       precompile entry point calls it once, right after its input cost,
//       its selector read and any pre-dispatch check, and before anything
//       else. Sets np_abi_bad (1 after a decode error), which np_need
//       (pc_tip20.tl) also honours.
//   np_abi_desc(gid, sel) -> desc (0: no such selector in gid)
//   np_abi_check(inp, n, desc, strict, validate, trail) -> 1 / 0
//       The decoder itself for one descriptor, under one configuration:
//       strict (canonical offsets, zero padding, no gaps; T11+), validate
//       (type_check of every value word, UTF-8 strings; T11+ and the account
//       shim) and trail (trailing bytes allowed after a strict encoding; T12+).
//   np_abi_bool(inp, i)   word i != 0 (bool before T11)
//   np_abi_utf8(p, len)   1 when p[0..len) is valid UTF-8 (core::str::from_utf8)
//   np_abi_lossy(p, len)  String::from_utf8_lossy of p[0..len): a buffer
//                         (reused by the next call) holding the text with
//                         each maximal invalid subsequence replaced by
//                         EF BF BD; its length in np_abi_lossy_len
//
// The three precompile regimes (dispatch.rs):
//   before T11  lax: values are truncated to their type when used (uintN
//               the low N/8 bytes, intN the low bytes sign-interpreted,
//               address the low 20 bytes, bool word != 0, bytesN the first
//               N bytes, enums out of range __Invalid); only offsets,
//               lengths and bounds are checked (an offset or length word
//               still needs 24 zero high bytes: utils::as_offset); no
//               padding is required; trailing bytes are allowed; strings
//               are lossy UTF-8.
//   T11         strict and validating, no trailing bytes: every value word
//               canonical (type_check), every offset equal to the next
//               expected position (take_indirection vs strict_next_offset),
//               zero padding after dynamic data, valid UTF-8 strings, and
//               the encoding ends exactly at the end of the calldata.
//   T12+        as T11, trailing bytes allowed.
// In every regime the decoder may reserve at most 16 MiB (DynSeqToken
// reserve_elements: len * size_of::<Token>; PackedSeqToken reserve: len)
// and nest 16 decoders deep, so aliased offsets before T11 that would
// expand to a huge value fail as alloy fails, after at most ~1M token
// visits and without allocating anything.
//
// Descriptors are the Solidity signatures themselves, one string per
// precompile (pa_s_*): "name(types)" with structs written as tuples, and
// two notes that are not part of the signature: "enumK" is a uint8 Solidity
// enum with K variants (strict decoding rejects a value >= K), and a
// trailing ">k" / "<k" schedules the selector since / until TEMPO_Tk
// (dispatch! #[schedule]). pa_init parses each one into a type tree
// (pa_code) and hashes the signature (enumK hashed as uint8) for its
// selector, so a typo shows up as a selector no handler knows, and files
// it under (gid, selector).

const PA_TIP20 = 1;       // 0x20c0.. tokens: ITIP20 + IRolesAuth
const PA_FACTORY = 2;     // 0x20fc..
const PA_TIP403 = 3;      // 0x403c..
const PA_GUARD = 4;       // 0xb10c.. ReceivePolicyGuard
const PA_REG = 5;         // 0xfdc0.. AddressRegistry
const PA_NONCE = 6;
const PA_SIGVER = 7;      // 0x5165..
const PA_KC = 8;          // 0xaaaa.. AccountKeychain
const PA_CA = 9;          // 0xaacc.. ConfigurableAccount
const PA_CREDITS = 10;    // 0x1060.. StorageCredits
const PA_DEX = 11;        // 0xdec0..
const PA_FEE = 12;        // 0xfeec.. IFeeManager + ITIPFeeAMM
const PA_CHAN = 13;       // 0x4d50.. TIP20ChannelReserve
const PA_VC = 14;         // 0xcccc..
const PA_VC2 = 15;        // 0xcccc..01
const PA_COMMITTEE = 16;  // 0xc077..
const PA_ZF = 17;         // 0x5af2.. ZoneFactory
const PA_ZV = 18;         // 0x5a56.. ZoneVerifier
const PA_SHIM = 19;       // the 0xef account shim (validate only, trailing allowed)

const PA_UINT = 1;        // + byte count
const PA_INT = 2;         // + byte count
const PA_FB = 3;          // + byte count (bytesN)
const PA_ADDR = 4;
const PA_BOOL = 5;
const PA_BYTES = 6;
const PA_STR = 7;
const PA_ENUM = 8;        // + variant count
const PA_DARR = 9;        // + element
const PA_FARR = 10;       // + count (2 bytes) + element
const PA_TUP = 11;        // + member count + members

const PA_NCODE = 4096;
const PA_HSIZE = 1024;
const PA_MEMLIMIT = 16777216;   // ABI_DECODER_MEMORY_LIMIT
const PA_DEPTH = 16;            // AbiDecoderConfig recursion_limit
const PA_FUEL = 33554432;       // loops over calldata words or string bytes

var pa_s_tip20: [u8; 1600] = "name();symbol();decimals();currency();totalSupply();supplyCap();transferPolicyId();paused();logoURI()>5;balanceOf(address);allowance(address,address);quoteToken();nextQuoteToken();PAUSE_ROLE();UNPAUSE_ROLE();ISSUER_ROLE();BURN_BLOCKED_ROLE();BURN_AT_ROLE()>12;transferFrom(address,address,uint256);transfer(address,uint256);approve(address,uint256);changeTransferPolicyId(uint64);setSupplyCap(uint256);setLogoURI(string)>5;pause();unpause();setNextQuoteToken(address);completeQuoteTokenUpdate();mint(address,uint256);mintWithMemo(address,uint256,bytes32);burn(uint256);burnWithMemo(uint256,bytes32);burnBlocked(address,uint256);burnAt(address,uint256)>12;transferWithMemo(address,uint256,bytes32);transferFromWithMemo(address,address,uint256,bytes32);distributeReward(uint256);setRewardRecipient(address);claimRewards();globalRewardPerToken();optedInSupply();userRewardInfo(address);getPendingRewards(address);permit(address,address,uint256,uint256,uint8,bytes32,bytes32)>2;nonces(address)>2;DOMAIN_SEPARATOR()>2;hasRole(address,bytes32);getRoleAdmin(bytes32);grantRole(bytes32,address);revokeRole(bytes32,address);renounceRole(bytes32);setRoleAdmin(bytes32,bytes32)";
var pa_s_factory: [u8; 256] = "createToken(string,string,string,address,address,bytes32);createToken(string,string,string,address,address,bytes32,string)>5;isTIP20(address);getTokenAddress(address,bytes32)";
var pa_s_tip403: [u8; 1024] = "policyIdCounter();policyExists(uint64);tokenTransferPolicyId(address)>9;policyData(uint64);isAuthorized(uint64,address);isAuthorizedSender(uint64,address)>2;isAuthorizedRecipient(uint64,address)>2;isAuthorizedMintRecipient(uint64,address)>2;compoundPolicyData(uint64)>2;receivePolicy(address)>6;validateReceivePolicy(address,address,address)>6;setReceivePolicy(uint64,uint64,address)>6;migrateTransferPolicyIds(address[])>9;createPolicy(address,enum3);createPolicyWithAccounts(address,enum3,address[]);setPolicyAdmin(uint64,address);modifyPolicyWhitelist(uint64,address,bool);modifyPolicyBlacklist(uint64,address,bool);createCompoundPolicy(uint64,uint64,uint64)>2";
var pa_s_guard: [u8; 96] = "balanceOf(bytes);claim(address,bytes);burnBlockedReceipt(bytes)";
var pa_s_reg: [u8; 256] = "registerVirtualMaster(bytes32);getMaster(bytes4);resolveRecipient(address);resolveVirtualAddress(address);isVirtualAddress(address);decodeVirtualAddress(address);isImplicitlyApproved(address)>5";
var pa_s_nonce: [u8; 32] = "getNonce(address,uint256)";
var pa_s_sigver: [u8; 256] = "recover(bytes32,bytes);verify(address,bytes32,bytes);verifyKeychain(address,bytes32,bytes)>6;verifyKeychainAdmin(address,bytes32,bytes)>6;verifyConfigurableAccount(address,bytes32,bytes)>14";
var pa_s_kc: [u8; 1024] = "authorizeKey(address,enum4,uint64,bool,(address,uint256)[]);authorizeKey(address,enum4,(uint64,bool,(address,uint256,uint64)[],bool,(address,(bytes4,address[])[])[]))>3;authorizeKey(address,enum4,(uint64,bool,(address,uint256,uint64)[],bool,(address,(bytes4,address[])[])[]),bytes32)>5;authorizeAdminKey(address,enum4,bytes32)>6<14;burnKeyAuthorizationWitness(bytes32)>5;revokeKey(address);updateSpendingLimit(address,address,uint256);setAllowedCalls(address,(address,(bytes4,address[])[])[])>3;removeAllowedCalls(address,address)>3;getKey(address,address);getRemainingLimit(address,address,address)<3;getRemainingLimitWithPeriod(address,address,address)>3;getAllowedCalls(address,address)>3;isKeyAuthorizationWitnessBurned(address,bytes32)>5;isAdminKey(address,address)>6;getTransactionKey()";
var pa_s_ca: [u8; 256] = "deriveAccount(bytes32,uint8,(address,uint8)[]);getConfigCommitment(address);updateConfig((bytes32,uint64,uint8,(address,uint8)[]),uint8,(address,uint8)[]);upgradeAccount(uint8,(address,uint8)[])";
var pa_s_credits: [u8; 96] = "balanceOf(address);modeOf(address);budgetOf(address);setMode(enum3);setBudget(uint64)";
var pa_s_dex: [u8; 1024] = "place(address,uint128,bool,int16);placeFlip(address,uint128,bool,int16,int16);balanceOf(address,address);getOrder(uint128);getTickLevel(address,int16,bool);pairKey(address,address);books(bytes32);nextOrderId();createPair(address);withdraw(address,uint128);cancel(uint128);cancelStaleOrder(uint128);swapExactAmountIn(address,address,uint128,uint128);swapExactAmountOut(address,address,uint128,uint128);quoteSwapExactAmountIn(address,address,uint128);quoteSwapExactAmountOut(address,address,uint128);MIN_TICK();MAX_TICK();TICK_SPACING();PRICE_SCALE();MIN_ORDER_AMOUNT();MIN_PRICE();MAX_PRICE();tickToPrice(int16);priceToTick(uint32);storageCredits(address)>7;bookIndexForKey(bytes32)>8;bookKeyForIndex(uint32)>8;setBookIndex(uint32)>8";
var pa_s_fee: [u8; 512] = "userTokens(address);validatorTokens(address);collectedFees(address,address);setValidatorToken(address);setUserToken(address);distributeFees(address,address);M();N();SCALE();MIN_LIQUIDITY();getPoolId(address,address);getPool(address,address);pools(bytes32);totalSupply(bytes32);liquidityBalances(bytes32,address);mint(address,address,uint256,address);burn(address,address,uint256,address);rebalanceSwap(address,address,uint256,address)";
var pa_s_chan: [u8; 1024] = "CLOSE_GRACE_PERIOD();VOUCHER_TYPEHASH();open(address,address,address,uint96,bytes32,address);settle((address,address,address,address,bytes32,address,bytes32),uint96,bytes);topUp((address,address,address,address,bytes32,address,bytes32),uint96);close((address,address,address,address,bytes32,address,bytes32),uint96,uint96,bytes);requestClose((address,address,address,address,bytes32,address,bytes32));withdraw((address,address,address,address,bytes32,address,bytes32));getChannel((address,address,address,address,bytes32,address,bytes32));getChannelState(bytes32);getChannelStatesBatch(bytes32[]);computeChannelId(address,address,address,address,bytes32,address,bytes32);getVoucherDigest(bytes32,uint96);domainSeparator();storageCredits(address)>7";
var pa_s_vc: [u8; 512] = "owner();getValidators();getNextFullDkgCeremony();validatorsArray(uint256);validators(address);validatorCount();addValidator(address,bytes32,bool,string,string);updateValidator(address,bytes32,string,string);changeValidatorStatus(address,bool);changeValidatorStatusByIndex(uint64,bool)>1;changeOwner(address);setNextFullDkgCeremony(uint64)";
var pa_s_vc2: [u8; 768] = "owner();getActiveValidators();getInitializedAtHeight();validatorCount();validatorByIndex(uint64);validatorByAddress(address);validatorByPublicKey(bytes32);getNextNetworkIdentityRotationEpoch();isInitialized();addValidator(address,bytes32,string,string,address,bytes);deactivateValidator(uint64);rotateValidator(uint64,bytes32,string,string,bytes);setFeeRecipient(uint64,address);setIpAddresses(uint64,string,string);transferValidatorOwnership(uint64,address);transferOwnership(address);setNetworkIdentityRotationEpoch(uint64);migrateValidator(uint64);initializeIfMigrated()";
var pa_s_committee: [u8; 64] = "getCommitteeMembers();setCommitteeMembers(uint64,bytes32[])";
var pa_s_zf: [u8; 192] = "owner();transferOwnership(address);createZone((address,bool,bool,address[],address[],address,address[],uint8,string));nextZoneId();zones(uint32);isZonePortal(address)";
var pa_s_zv: [u8; 160] = "verify(uint32,uint64,uint64,bytes32,uint64,uint256,(bytes32,bytes32),(bytes32,bytes32,uint64,uint64),(uint64,uint64),bytes32,bytes,bytes)";
var pa_s_shim: [u8; 96] = "isValidSignature(bytes32,bytes);onERC721Received(address,address,uint256,bytes)";

var pa_inited: u64;
var pa_err: u64;          // descriptor table errors (bad text, duplicate selector)
var pa_nsel: u64;         // selectors filed
var pa_ndesc: u64;        // type nodes
var pa_code: [u8; 4096];  // type trees, preorder (position 0 unused: desc 0 = none)
@capacity(PA_NCODE, drop) var pa_nc: u64;
var pa_dyn: [u8; 4096];   // per node: Token::DYNAMIC
var pa_minw: [u64; 4096]; // Token::MINIMUM_WORDS
var pa_hw: [u64; 4096];   // tuple / fixed array: the head words its decode_sequence sets
var pa_size: [u64; 4096]; // size_of::<Token>() (WordToken 32, PackedSeqToken 16, DynSeqToken 24)
var pa_end: [u64; 4096];  // position after the node's subtree
var pa_hk: [u64; 1024];   // (gid << 32) | selector, 0: empty
var pa_hd: [u64; 1024];   // descriptor (the parameter tuple's position)
var pa_hs: [u64; 1024];   // dispatched from this gas_tempo on (0: always)
var pa_hu: [u64; 1024];   // dispatched below this gas_tempo (0: no end)
var pa_suf: [u64; 64];    // the parser's array suffix stack
var pa_sufn: u64;
var pa_hb: u64;           // signature text to hash (256 bytes)
var pa_hh: u64;           // its keccak (32 bytes)

// decoder state: the Decoder stack (children are made and dropped LIFO)
var pa_data: u64;         // calldata after the selector
var pa_len: u64;          // its length
var pa_strict: u64;
var pa_valid: u64;
var pa_mem: u64;          // memory_used
var pa_v: u64;            // value of the last pa_take_off / pa_num
var pa_base: [u64; 20];   // a decoder's buffer start in pa_data (it runs to the end)
var pa_off: [u64; 20];    // its offset
var pa_next: [u64; 20];   // its strict_next_offset
var pa_start: [u64; 20];  // its start in its parent's buffer

var np_abi_bad: u64;      // 1 after np_abi_ok found a decode error in this call
var np_abi_lossy_len: u64;
var pa_lossy: u64;        // np_abi_lossy's buffer (mmap, 3 * PA_MEMLIMIT reserved)

@once fn pa_init() -> u64 {
    if pa_inited == 1 {
        return 0;
    }
    pa_inited = 1;
    pa_nc = 1;
    pa_hb = nd_alloc(256);
    pa_hh = nd_alloc(32);
    pa_load(PA_TIP20, pa_s_tip20);
    pa_load(PA_FACTORY, pa_s_factory);
    pa_load(PA_TIP403, pa_s_tip403);
    pa_load(PA_GUARD, pa_s_guard);
    pa_load(PA_REG, pa_s_reg);
    pa_load(PA_NONCE, pa_s_nonce);
    pa_load(PA_SIGVER, pa_s_sigver);
    pa_load(PA_KC, pa_s_kc);
    pa_load(PA_CA, pa_s_ca);
    pa_load(PA_CREDITS, pa_s_credits);
    pa_load(PA_DEX, pa_s_dex);
    pa_load(PA_FEE, pa_s_fee);
    pa_load(PA_CHAN, pa_s_chan);
    pa_load(PA_VC, pa_s_vc);
    pa_load(PA_VC2, pa_s_vc2);
    pa_load(PA_COMMITTEE, pa_s_committee);
    pa_load(PA_ZF, pa_s_zf);
    pa_load(PA_ZV, pa_s_zv);
    pa_load(PA_SHIM, pa_s_shim);
    return 0;
}

// ---- descriptor table -------------------------------------------------------

// TEMPO_Tk for a schedule note's k.
@total fn pa_fork(k: u64) -> u64 {
    if k == 0 { return Fork.T0; }
    if k == 1 { return Fork.T1; }
    if k == 2 { return Fork.T2; }
    if k == 3 { return Fork.T3; }
    if k == 4 { return Fork.T4; }
    if k == 5 { return Fork.T5; }
    if k == 6 { return Fork.T6; }
    if k == 7 { return Fork.T7; }
    if k == 8 { return Fork.T8; }
    if k == 9 { return Fork.T9; }
    if k == 10 { return Fork.T10; }
    if k == 11 { return Fork.T11; }
    if k == 12 { return Fork.T12; }
    if k == 13 { return Fork.T13; }
    if k == 14 { return Fork.T14; }
    if k == 15 { return Fork.T15; }
    pa_err = wadd(pa_err, 1);
    return 0;
}

@total fn pa_digit(c: u64) -> u64 {
    return c >= 48 && c <= 57;
}

@total fn pa_alnum(c: u64) -> u64 {
    return pa_digit(c) || (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || c == 95;
}

// Decimal number at t + p into pa_v; returns the position after it.
fn pa_num(t: u64, p: u64) -> u64 {
    pa_v = 0;
    while pa_digit(load8(t + p)) fuel 8 {
        pa_v = pa_v * 10 + load8(t + p) - 48;
        p = p + 1;
    }
    return p;
}

@total fn pa_emit(b: u64) -> u64 {
    if pa_nc >= PA_NCODE {
        pa_err = wadd(pa_err, 1);
        return 0;
    }
    pa_code[pa_nc] = b & 255;
    pa_nc = pa_nc + 1;
    return 0;
}

// Parses the type at t + p into pa_code; returns the position after it
// (array suffixes included). "T[2][]" is an array of T[2]: the last suffix
// is the outermost node, so suffixes are emitted last to first.
fn pa_ptype(t: u64, p: u64) -> u64 {
    let q = p;
    if load8(t + p) == 40 {
        let d = 0;
        while 1 fuel 512 {
            let c = load8(t + q);
            if c == 0 {
                pa_err = pa_err + 1;
                return q;
            }
            if c == 40 { d = d + 1; }
            if c == 41 {
                d = d - 1;
                if d == 0 {
                    q = q + 1;
                    break;
                }
            }
            q = q + 1;
        }
    } else {
        while pa_alnum(load8(t + q)) fuel 64 {
            q = q + 1;
        }
    }
    let e = q;
    let s0 = pa_sufn;
    while load8(t + e) == 91 fuel 8 {
        let k = 0;
        if load8(t + e + 1) == 93 {
            e = e + 2;
        } else {
            e = pa_num(t, e + 1);
            k = pa_v + 1;
            if load8(t + e) != 93 || pa_v == 0 || pa_v > 65535 {
                pa_err = pa_err + 1;
            }
            e = e + 1;
        }
        if pa_sufn < 64 {
            pa_suf[pa_sufn] = k;
            pa_sufn = pa_sufn + 1;
        }
    }
    while pa_sufn > s0 fuel 8 {
        pa_sufn = pa_sufn - 1;
        let k2 = pa_suf[pa_sufn];
        if k2 == 0 {
            pa_emit(PA_DARR);
        } else {
            pa_emit(PA_FARR);
            pa_emit(((k2 - 1) >> 8) & 255);
            pa_emit((k2 - 1) & 255);
        }
    }
    let c0 = load8(t + p);
    if c0 == 40 {
        pa_emit(PA_TUP);
        let cpos = pa_nc;
        pa_emit(0);
        let m = 0;
        let r = p + 1;
        if load8(t + r) != 41 {
            while 1 fuel 64 {
                r = pa_ptype(t, r);
                m = m + 1;
                let c = load8(t + r);
                r = r + 1;
                if c == 41 {
                    break;
                }
                if c != 44 {
                    pa_err = pa_err + 1;
                    break;
                }
            }
        }
        if cpos < PA_NCODE {
            pa_code[cpos] = m;
        }
        return e;
    }
    let ln = q - p;
    if c0 == 97 && ln == 7 {
        pa_emit(PA_ADDR);                       // address
    } else if c0 == 98 && load8(t + p + 1) == 111 && ln == 4 {
        pa_emit(PA_BOOL);                       // bool
    } else if c0 == 115 && ln == 6 {
        pa_emit(PA_STR);                        // string
    } else if c0 == 98 && load8(t + p + 1) == 121 && ln == 5 {
        pa_emit(PA_BYTES);                      // bytes
    } else if c0 == 98 && load8(t + p + 1) == 121 {
        pa_num(t, p + 5);                       // bytesN
        pa_emit(PA_FB);
        pa_emit(pa_v);
        if pa_v == 0 || pa_v > 32 { pa_err = pa_err + 1; }
    } else if c0 == 117 {
        pa_num(t, p + 4);                       // uintN
        pa_emit(PA_UINT);
        pa_emit(pa_v / 8);
        if pa_v == 0 || pa_v > 256 || pa_v % 8 != 0 { pa_err = pa_err + 1; }
    } else if c0 == 105 {
        pa_num(t, p + 3);                       // intN
        pa_emit(PA_INT);
        pa_emit(pa_v / 8);
        if pa_v == 0 || pa_v > 256 || pa_v % 8 != 0 { pa_err = pa_err + 1; }
    } else if c0 == 101 {
        pa_num(t, p + 4);                       // enumK: a uint8 enum of K variants
        pa_emit(PA_ENUM);
        pa_emit(pa_v);
        if pa_v == 0 || pa_v > 255 { pa_err = pa_err + 1; }
    } else {
        pa_err = pa_err + 1;
    }
    return e;
}

// Fills pa_dyn / pa_minw / pa_hw / pa_size / pa_end for the node at pos;
// returns its end.
fn pa_info(pos: u64) -> u64 {
    let k = pa_code[pos];
    let e = pos + 1;
    pa_dyn[pos] = 0;
    pa_minw[pos] = 1;
    pa_hw[pos] = 0;
    pa_size[pos] = 32;
    if k == PA_UINT || k == PA_INT || k == PA_FB || k == PA_ENUM {
        e = pos + 2;
    } else if k == PA_BYTES || k == PA_STR {
        pa_dyn[pos] = 1;
        pa_size[pos] = 16;
    } else if k == PA_DARR {
        e = pa_info(pos + 1);
        pa_dyn[pos] = 1;
        pa_size[pos] = 24;
    } else if k == PA_FARR {
        let n = (pa_code[pos + 1] << 8) | pa_code[pos + 2];
        let el = pos + 3;
        e = pa_info(el);
        pa_dyn[pos] = pa_dyn[el];
        pa_hw[pos] = pa_minw[el] * n;
        pa_size[pos] = pa_size[el] * n;
        if pa_dyn[pos] == 0 {
            pa_minw[pos] = pa_hw[pos];
        }
    } else if k == PA_TUP {
        let m = pa_code[pos + 1];
        let r = pos + 2;
        let i = 0;
        let hw = 0;
        let sz = 0;
        let dy = 0;
        while i < m fuel 64 {
            let r2 = pa_info(r);
            dy = dy | pa_dyn[r];
            hw = hw + pa_minw[r];
            sz = sz + pa_size[r];
            r = r2;
            i = i + 1;
        }
        e = r;
        pa_dyn[pos] = dy;
        pa_hw[pos] = hw;
        pa_size[pos] = sz;
        if dy == 0 {
            pa_minw[pos] = hw;
        }
    } else if k != PA_ADDR && k != PA_BOOL {
        pa_err = pa_err + 1;
    }
    pa_end[pos] = e;
    pa_ndesc = pa_ndesc + 1;
    return e;
}

@total fn pa_slot(key: u64) -> u64 {
    let s = key & 0xffffffff;
    return (s ^ (s >> 11) ^ (s >> 21) ^ ((key >> 32) * 131)) & (PA_HSIZE - 1);
}

@total fn pa_put(key: u64, desc: u64, since: u64, until: u64) -> u64 {
    let h = pa_slot(key);
    let i = 0;
    while i < PA_HSIZE fuel 1024 {
        if pa_hk[h] == key {
            pa_err = wadd(pa_err, 1);          // one selector twice in a precompile
            return 0;
        }
        if pa_hk[h] == 0 {
            pa_hk[h] = key;
            pa_hd[h] = desc;
            pa_hs[h] = since;
            pa_hu[h] = until;
            pa_nsel = wadd(pa_nsel, 1);
            return 0;
        }
        h = (h + 1) & (PA_HSIZE - 1);
        i = i + 1;
    }
    pa_err = wadd(pa_err, 1);
    return 0;
}

// The slot of key plus one, 0 when absent.
@total fn pa_find(key: u64) -> u64 {
    let h = pa_slot(key);
    let i = 0;
    while i < PA_HSIZE fuel 1024 {
        if pa_hk[h] == key {
            return h + 1;
        }
        if pa_hk[h] == 0 {
            return 0;
        }
        h = (h + 1) & (PA_HSIZE - 1);
        i = i + 1;
    }
    return 0;
}

// Files every signature of text t (';'-separated, NUL-terminated) under gid.
fn pa_load(gid: u64, t: u64) -> u64 {
    let p = 0;
    while load8(t + p) != 0 fuel 256 {
        let a = p;
        while load8(t + a) != 40 && load8(t + a) != 0 fuel 64 {
            a = a + 1;
        }
        let root = pa_nc;
        let e = pa_ptype(t, a);
        // the signature as hashed: enumK -> uint8
        let hn = 0;
        let i = p;
        while i < e fuel 256 {
            let c = load8(t + i);
            if c == 101 && load8(t + i + 1) == 110 && load8(t + i + 2) == 117 && load8(t + i + 3) == 109 {
                store8(pa_hb + hn, 117);
                store8(pa_hb + hn + 1, 105);
                store8(pa_hb + hn + 2, 110);
                store8(pa_hb + hn + 3, 116);
                store8(pa_hb + hn + 4, 56);
                hn = hn + 5;
                i = i + 4;
                while pa_digit(load8(t + i)) fuel 4 {
                    i = i + 1;
                }
            } else {
                if hn < 255 {
                    store8(pa_hb + hn, c);
                    hn = hn + 1;
                }
                i = i + 1;
            }
        }
        keccak256(pa_hb, hn, pa_hh);
        let sel = np_be(pa_hh, 4);
        pa_info(root);
        let since = 0;
        let until = 0;
        while load8(t + e) == 62 || load8(t + e) == 60 fuel 4 {
            let c2 = load8(t + e);
            e = pa_num(t, e + 1);
            if c2 == 62 {
                since = pa_fork(pa_v);
            } else {
                until = pa_fork(pa_v);
            }
        }
        if load8(t + e) == 59 {
            e = e + 1;
        } else if load8(t + e) != 0 {
            pa_err = pa_err + 1;
            return 0;
        }
        pa_put((gid << 32) | sel, root, since, until);
        p = e;
    }
    return 0;
}

// ---- the decoder (abi/decoder.rs, abi/token.rs) -----------------------------

@total fn pa_blen(s: u64) -> u64 {
    if s >= 20 {
        return 0;
    }
    let b = pa_base[s];
    if b > pa_len {
        return 0;
    }
    return pa_len - b;
}

// Decoder::child(offset): decoder s + 1 on s's buffer from offset o on.
@total fn pa_child(s: u64, o: u64) -> u64 {
    if s >= PA_DEPTH {
        return 0;                               // RecursionLimitExceeded
    }
    if o > pa_blen(s) {
        return 0;                               // Overrun
    }
    pa_base[s + 1] = wadd(pa_base[s], o);
    pa_off[s + 1] = 0;
    pa_next[s + 1] = 0;
    pa_start[s + 1] = o;
    return 1;
}

// Drop of child decoder s: under strict, its parent's next offset moves past
// everything the child consumed or declared as head.
fn pa_drop(s: u64) -> u64 {
    if pa_strict == 1 {
        let m = pa_off[s];
        if pa_next[s] > m {
            m = pa_next[s];
        }
        let c = pa_start[s] + m;
        if c > pa_next[s - 1] {
            pa_next[s - 1] = c;
        }
    }
    return 1;
}

// take_word: the word's address, 0 on Overrun.
fn pa_take_word(s: u64) -> u64 {
    if pa_off[s] + 32 > pa_blen(s) {
        return 0;
    }
    let p = pa_data + pa_base[s] + pa_off[s];
    pa_off[s] = pa_off[s] + 32;
    return p;
}

// take_offset: utils::as_offset (24 zero high bytes), the value in pa_v.
fn pa_take_off(s: u64) -> u64 {
    let p = pa_take_word(s);
    if p == 0 || hd_iszero(p, 24) == 0 {
        return 0;
    }
    pa_v = np_be(p + 24, 8);
    return 1;
}

// take_indirection: decoder s + 1 at the offset word's target (strict: the
// offset must be the next expected position).
fn pa_indir(s: u64) -> u64 {
    if pa_take_off(s) == 0 {
        return 0;
    }
    if pa_strict == 1 && pa_v != pa_next[s] {
        return 0;                               // ReserMismatch
    }
    return pa_child(s, pa_v);
}

// set_strict_head_words. More head words than the calldata has bytes can
// never decode (each is read or bounds-checked right after), so those fail
// at once instead of overflowing.
fn pa_heads(s: u64, words: u64) -> u64 {
    if pa_strict == 1 {
        if words > pa_len {
            return 0;
        }
        let o = pa_off[s] + words * 32;
        if o > pa_next[s] {
            pa_next[s] = o;
        }
    }
    return 1;
}

@total fn pa_reserve(bytes: u64) -> u64 {
    if pa_mem > PA_MEMLIMIT {
        return 0;
    }
    if bytes > PA_MEMLIMIT - pa_mem {
        return 0;                               // MemoryLimitExceeded
    }
    pa_mem = wadd(pa_mem, bytes);
    return 1;
}

// reserve_elements::<T>(n) with size_of::<T>() = size.
@total fn pa_reserve_el(n: u64, size: u64) -> u64 {
    if size == 0 {
        return 1;
    }
    if pa_mem > PA_MEMLIMIT {
        return 0;
    }
    if n > (PA_MEMLIMIT - pa_mem) / size {
        return 0;
    }
    pa_mem = wadd(pa_mem, wmul(n, size));
    return 1;
}

// SolType::valid_token of value word w for node t.
fn pa_word_ok(t: u64, w: u64) -> u64 {
    let k = pa_code[t];
    if k == PA_ADDR {
        return hd_iszero(w, 12);
    }
    if k == PA_BOOL {
        return hd_iszero(w, 31) && load8(w + 31) <= 1;
    }
    if k == PA_UINT {
        return hd_iszero(w, 32 - pa_code[t + 1]);
    }
    if k == PA_FB {
        let nb = pa_code[t + 1];
        return hd_iszero(w + nb, 32 - nb);
    }
    if k == PA_ENUM {
        return hd_iszero(w, 31) && load8(w + 31) < pa_code[t + 1];
    }
    if k == PA_INT {
        let ib = pa_code[t + 1];
        if ib == 32 {
            return 1;
        }
        let ext = 0;
        if (load8(w + 32 - ib) & 128) != 0 {
            ext = 255;
        }
        let i = 0;
        while i < 32 - ib fuel 32 {
            if load8(w + i) != ext {
                return 0;
            }
            i = i + 1;
        }
        return 1;
    }
    return 1;
}

// Token::decode_from for node t from decoder s, with type_check when
// validating.
fn pa_dec(t: u64, s: u64) -> u64 {
    if pa_dyn[t] == 0 && pa_valid == 0 {
        // a static value without validation reads its words and nothing else
        let nb = pa_minw[t] * 32;
        if nb > pa_blen(s) - pa_off[s] {
            return 0;
        }
        pa_off[s] = pa_off[s] + nb;
        return 1;
    }
    let k = pa_code[t];
    if k == PA_TUP {
        if pa_dyn[t] == 0 {
            return pa_seq(t, s);
        }
        if pa_indir(s) == 0 || pa_seq(t, s + 1) == 0 {
            return 0;
        }
        return pa_drop(s + 1);
    }
    if k == PA_FARR {
        if pa_dyn[t] == 0 {
            return pa_fseq(t, s);
        }
        if pa_indir(s) == 0 || pa_fseq(t, s + 1) == 0 {
            return 0;
        }
        return pa_drop(s + 1);
    }
    if k == PA_BYTES || k == PA_STR {
        // PackedSeqToken: offset, length, data, zero padding (strict)
        if pa_indir(s) == 0 {
            return 0;
        }
        let c = s + 1;
        if pa_take_off(c) == 0 {
            return 0;
        }
        let ln = pa_v;
        if ln > pa_blen(c) - pa_off[c] {
            return 0;
        }
        let p = pa_data + pa_base[c] + pa_off[c];
        pa_off[c] = pa_off[c] + ln;
        if pa_strict == 1 {
            let pad = (32 - ln % 32) % 32;
            if pad > pa_blen(c) - pa_off[c] || hd_iszero(p + ln, pad) == 0 {
                return 0;
            }
            pa_off[c] = pa_off[c] + pad;
        }
        if pa_reserve(ln) == 0 {
            return 0;
        }
        if pa_valid == 1 && k == PA_STR && np_abi_utf8(p, ln) == 0 {
            return 0;
        }
        return pa_drop(c);
    }
    if k == PA_DARR {
        // DynSeqToken: offset, length, then the elements in a raw child
        if pa_indir(s) == 0 {
            return 0;
        }
        let a = s + 1;
        if pa_take_off(a) == 0 {
            return 0;
        }
        let ln = pa_v;
        let el = t + 1;
        if ln > pa_len {
            return 0;                           // more elements than calldata words
        }
        let req = pa_minw[el] * ln;
        if pa_child(a, pa_off[a]) == 0 {
            return 0;
        }
        let b = a + 1;
        if pa_heads(b, req) == 0 || req > (pa_blen(b) - pa_off[b]) / 32 {
            return 0;
        }
        let i = 0;
        if pa_strict == 1 && pa_dyn[el] == 1 {
            // the vector grows after each element: 1, 1, 2, 4, ... up to ln
            let cap = 0;
            while i < ln fuel PA_FUEL {
                if pa_dec(el, b) == 0 {
                    return 0;
                }
                if i == cap {
                    let add = cap;
                    if add == 0 {
                        add = 1;
                    }
                    if add > ln - i {
                        add = ln - i;
                    }
                    if pa_reserve_el(add, pa_size[el]) == 0 {
                        return 0;
                    }
                    cap = cap + add;
                }
                i = i + 1;
            }
        } else {
            if pa_reserve_el(ln, pa_size[el]) == 0 {
                return 0;
            }
            if pa_dyn[el] == 1 || pa_valid == 1 {
                while i < ln fuel PA_FUEL {
                    if pa_dec(el, b) == 0 {
                        return 0;
                    }
                    i = i + 1;
                }
            }
        }
        pa_drop(b);
        return pa_drop(a);
    }
    // a value word
    let w = pa_take_word(s);
    if w == 0 {
        return 0;
    }
    if pa_valid == 1 {
        return pa_word_ok(t, w);
    }
    return 1;
}

// decode_sequence of tuple t in decoder s.
fn pa_seq(t: u64, s: u64) -> u64 {
    if pa_heads(s, pa_hw[t]) == 0 {
        return 0;
    }
    let m = pa_code[t + 1];
    let r = t + 2;
    let i = 0;
    while i < m fuel 64 {
        if pa_dec(r, s) == 0 {
            return 0;
        }
        r = pa_end[r];
        i = i + 1;
    }
    return 1;
}

// decode_sequence of fixed array t in decoder s.
fn pa_fseq(t: u64, s: u64) -> u64 {
    if pa_heads(s, pa_hw[t]) == 0 {
        return 0;
    }
    let n = (pa_code[t + 1] << 8) | pa_code[t + 2];
    let i = 0;
    while i < n fuel 65536 {
        if pa_dec(t + 3, s) == 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// ---- API ---------------------------------------------------------------------

fn np_abi_desc(gid: u64, sel: u64) -> u64 {
    pa_init();
    let h = pa_find((gid << 32) | sel);
    if h == 0 {
        return 0;
    }
    return pa_hd[h - 1];
}

// decode_sequence_with_config of the call's parameters (inp: selector
// included) under one configuration: 1 decodes, 0 fails.
fn np_abi_check(inp: u64, n: u64, desc: u64, strict: u64, validate: u64, trail: u64) -> u64 {
    if desc == 0 || n < 4 {
        return 1;
    }
    pa_data = inp + 4;
    pa_len = n - 4;
    pa_strict = strict;
    pa_valid = validate | strict;
    pa_mem = 0;
    pa_base[0] = 0;
    pa_off[0] = 0;
    pa_next[0] = 0;
    pa_start[0] = 0;
    if pa_seq(desc, 0) == 0 {
        return 0;
    }
    if strict == 1 && trail == 0 && pa_next[0] != pa_len {
        return 0;                               // trailing bytes (ReserMismatch)
    }
    return 1;
}

fn np_abi_ok(gid: u64, inp: u64, n: u64) -> u64 {
    pa_init();
    np_abi_bad = 0;
    if n < 4 {
        return 1;
    }
    let h = pa_find((gid << 32) | np_be(inp, 4));
    if h == 0 {
        return 1;
    }
    h = h - 1;
    if gas_tempo < pa_hs[h] || (pa_hu[h] != 0 && gas_tempo >= pa_hu[h]) {
        return 1;                               // not dispatched at this fork
    }
    let v = 0;
    if gid == PA_SHIM {
        v = np_abi_check(inp, n, pa_hd[h], 0, 1, 1);
    } else {
        v = np_abi_check(inp, n, pa_hd[h], gas_tempo >= Fork.T11, gas_tempo >= Fork.T11, gas_tempo >= Fork.T12);
    }
    np_abi_bad = v == 0;
    return v;
}

// A bool argument word as alloy decodes it before T11 (any nonzero word);
// from T11 np_abi_ok has already required 0 or 1.
@total fn np_abi_bool(inp: u64, i: u64) -> u64 {
    return hd_iszero(np_arg(inp, i), 32) == 0;
}

// One step of core::str::lossy's Utf8Chunks over p[i..len): the index after
// the next character when it is valid, else (1 << 63) | the end of the
// maximal invalid subsequence starting at i.
// A missing continuation byte reads as 0, which no lead byte accepts, so
// each "i >= len" exit below returns what the byte checks would.
@span(p, len) @pre(i < len) @total fn pa_utf8_step(p: u64, i: u64, len: u64) -> u64 {
    let b = load8(p + i);
    i = i + 1;
    if b < 128 {
        return i;
    }
    let bad = 1 << 63;
    if i >= len { return bad | i; }
    let c1 = load8(p + i);
    if b >= 0xc2 && b <= 0xdf {
        if c1 < 0x80 || c1 > 0xbf { return bad | i; }
        return i + 1;
    }
    if b >= 0xe0 && b <= 0xef {
        let ok = 0;
        if b == 0xe0 { ok = c1 >= 0xa0 && c1 <= 0xbf; }
        else if b == 0xed { ok = c1 >= 0x80 && c1 <= 0x9f; }
        else { ok = c1 >= 0x80 && c1 <= 0xbf; }
        if ok == 0 { return bad | i; }
        i = i + 1;
        if i >= len { return bad | i; }
        let c2 = load8(p + i);
        if c2 < 0x80 || c2 > 0xbf { return bad | i; }
        return i + 1;
    }
    if b >= 0xf0 && b <= 0xf4 {
        let ok4 = 0;
        if b == 0xf0 { ok4 = c1 >= 0x90 && c1 <= 0xbf; }
        else if b == 0xf4 { ok4 = c1 >= 0x80 && c1 <= 0x8f; }
        else { ok4 = c1 >= 0x80 && c1 <= 0xbf; }
        if ok4 == 0 { return bad | i; }
        i = i + 1;
        if i >= len { return bad | i; }
        let c3 = load8(p + i);
        if c3 < 0x80 || c3 > 0xbf { return bad | i; }
        i = i + 1;
        if i >= len { return bad | i; }
        let c4 = load8(p + i);
        if c4 < 0x80 || c4 > 0xbf { return bad | i; }
        return i + 1;
    }
    return bad | i;
}

@total @span(p, len) @pre(len <= PA_FUEL) fn np_abi_utf8(p: u64, len: u64) -> u64 {
    let i = 0;
    let k = 0;                                  // steps taken: each reads at least one byte, so k <= i
    while i < len && k < len fuel PA_FUEL {
        let r = pa_utf8_step(p, i, len);
        if (r >> 63) != 0 {
            return 0;
        }
        i = r;
        k = k + 1;
    }
    if i < len {
        return 0;                               // unreachable (k <= i)
    }
    return 1;
}

@once @span(p, len) fn np_abi_lossy(p: u64, len: u64) -> u64 {
    if pa_lossy == 0 {
        pa_lossy = nd_mmap(3 * PA_MEMLIMIT);
    }
    np_abi_lossy_len = 0;
    if len > PA_MEMLIMIT {
        return 0;                               // longer than any decodable string
    }
    let o = 0;
    let i = 0;
    while i < len fuel PA_FUEL {
        let r = pa_utf8_step(p, i, len);
        if (r >> 63) != 0 {
            store8(pa_lossy + o, 0xef);
            store8(pa_lossy + o + 1, 0xbf);
            store8(pa_lossy + o + 2, 0xbd);
            o = o + 3;
            i = r & ((1 << 63) - 1);
        } else {
            while i < r fuel 4 {
                store8(pa_lossy + o, load8(p + i));
                o = o + 1;
                i = i + 1;
            }
        }
    }
    np_abi_lossy_len = o;
    return pa_lossy;
}
@legacy;

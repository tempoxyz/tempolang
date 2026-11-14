// spf out.tl: the SPF's error vocabulary and its result line (docs/ARCHITECTURE.md, Output and fixtures).
// Owner: driver+assembly lane. Pure: writes only the output buffer given to so_begin.
//
// Errors: every lane reports a zone_spf::Error with spf_fail(SE_x, SI_y, block_index)
// and returns 1 up its stack. The first error recorded wins (an inner database error
// survives an outer map to a generic execution error, as map_block_execution_error).
//   spf_fail(code, inner, idx) -> 1     idx = SPF_NOIDX for variants without block_index
//   spf_failed() -> 0/1   spf_err_code()   spf_err_inner()   spf_err_idx()   spf_err_clear()
// SE_* follow the Rust enum order (crates/spf/src/lib.rs), SE_MalformedInput and SE_Internal last.
// SI_* name the wrapped error of MptValidation (StatelessSparseTrieError), WitnessDatabase
// (WitnessDatabaseError) and ZoneChainId (ZoneChainIdError); SI_NONE elsewhere.
//
// The line (so_*): so_begin(addr, cap); so_byte(c); so_dec(v); so_hash(addr32); so_name(k)
// so_line_err(); so_end() -> length written. Bytes past cap are dropped (so_end reports cap).

const SPF_NOIDX = 0xffffffffffffffff;
const SI_NONE = 0;
const SE_ZoneChainId = 1;
const SE_MptValidation = 2;
const SE_WitnessDatabase = 3;
const SE_MissingTempoStorage = 4;
const SE_EmptyZoneBatch = 5;
const SE_InvalidCheckpointOnlyBlock = 6;
const SE_MissingTempoHeaders = 7;
const SE_PortalWorkCapacityExceeded = 8;
const SE_InvalidBatchShape = 9;
const SE_ChainIdMismatch = 10;
const SE_InitialTempoCheckpointMismatch = 11;
const SE_BlockParentHashMismatch = 12;
const SE_BlockNumberMismatch = 13;
const SE_BlockNumberOverflow = 14;
const SE_InvalidTimestampMillisPart = 15;
const SE_BlockTimestampOverflow = 16;
const SE_ParentTimestampOverflow = 17;
const SE_BlockTimestampRegression = 18;
const SE_TempoInputsWithoutHeader = 19;
const SE_FinalizationEncryptedSendersWithoutCount = 20;
const SE_FinalizationEncryptedSenderCountMismatch = 21;
const SE_TransactionDecoding = 22;
const SE_SystemTransactionInUserList = 23;
const SE_BlockPreExecution = 24;
const SE_MissingParentBaseFee = 25;
const SE_AdvanceTempoExecution = 26;
const SE_AdvanceTempoRevert = 27;
const SE_FinalizeWithdrawalBatchExecution = 28;
const SE_TransactionSignature = 29;
const SE_TransactionExecution = 30;
const SE_BlockPostExecution = 31;
const SE_BlockAssembly = 32;
const SE_EvmEnvironment = 33;
const SE_UnexpectedBalancedAccess = 34;
const SE_FinalTempoBlockNumberMismatch = 35;
const SE_AnchorBlockNumberBeforeTempo = 36;
const SE_UnexpectedTempoAncestryHeaders = 37;
const SE_TempoAncestryLengthMismatch = 38;
const SE_TempoAncestryHeaderDecoding = 39;
const SE_TempoAncestryHeaderNumberMismatch = 40;
const SE_TempoAncestryBlockNumberOverflow = 41;
const SE_TempoAncestryParentHashMismatch = 42;
const SE_TempoAnchorHashMismatch = 43;
const SE_WithdrawalBatchIndexMismatch = 44;
const SE_MalformedInput = 45;
const SE_Internal = 46;     // no Rust variant: a lane returned failure without recording one
const SE_COUNT = 46;
const SI_DuplicateNodeHash = 47;
const SI_InvalidNodeEncoding = 48;
const SI_MissingStateRootNode = 49;
const SI_InvalidSparseTrie = 50;
const SI_StateRootMismatch = 51;
const SI_IncompleteAccountProof = 52;
const SI_InvalidAccountValue = 53;
const SI_IncompleteStorageProof = 54;
const SI_InvalidStorageValue = 55;
const SI_IncompleteStateUpdate = 56;
const SI_Mpt = 57;
const SI_MissingCode = 58;
const SI_DuplicateBytecodeHash = 59;
const SI_ConflictingBlockHash = 60;
const SI_InvalidTempoHeader = 61;
const SI_ZoneIdOutOfRange = 62;
const SI_InvalidParentChainId = 63;
const SI_InvalidZoneChainId = 64;
const SO_NAMES_LEN = 1422;

// Name k (an SE_ or SI_ code) is the k-th space-terminated word, counting from 1.
var so_names: [u8; SO_NAMES_LEN] = "ZoneChainId MptValidation WitnessDatabase MissingTempoStorage EmptyZoneBatch InvalidCheckpointOnlyBlock MissingTempoHeaders PortalWorkCapacityExceeded InvalidBatchShape ChainIdMismatch InitialTempoCheckpointMismatch BlockParentHashMismatch BlockNumberMismatch BlockNumberOverflow InvalidTimestampMillisPart BlockTimestampOverflow ParentTimestampOverflow BlockTimestampRegression TempoInputsWithoutHeader FinalizationEncryptedSendersWithoutCount FinalizationEncryptedSenderCountMismatch TransactionDecoding SystemTransactionInUserList BlockPreExecution MissingParentBaseFee AdvanceTempoExecution AdvanceTempoRevert FinalizeWithdrawalBatchExecution TransactionSignature TransactionExecution BlockPostExecution BlockAssembly EvmEnvironment UnexpectedBalancedAccess FinalTempoBlockNumberMismatch AnchorBlockNumberBeforeTempo UnexpectedTempoAncestryHeaders TempoAncestryLengthMismatch TempoAncestryHeaderDecoding TempoAncestryHeaderNumberMismatch TempoAncestryBlockNumberOverflow TempoAncestryParentHashMismatch TempoAnchorHashMismatch WithdrawalBatchIndexMismatch MalformedInput Internal DuplicateNodeHash InvalidNodeEncoding MissingStateRootNode InvalidSparseTrie StateRootMismatch IncompleteAccountProof InvalidAccountValue IncompleteStorageProof InvalidStorageValue IncompleteStateUpdate Mpt MissingCode DuplicateBytecodeHash ConflictingBlockHash InvalidTempoHeader ZoneIdOutOfRange InvalidParentChainId InvalidZoneChainId ";

var so_code: u64;
var so_inner: u64;
var so_idx: u64;

fn spf_fail(code: u64, inner: u64, idx: u64) -> u64 {
    if so_code == 0 {
        so_code = code;
        so_inner = inner;
        so_idx = idx;
    }
    return 1;
}

fn spf_failed() -> u64 {
    return so_code != 0;
}

fn spf_err_code() -> u64 {
    return so_code;
}

fn spf_err_inner() -> u64 {
    return so_inner;
}

fn spf_err_idx() -> u64 {
    return so_idx;
}

fn spf_err_clear() -> u64 {
    so_code = 0;
    so_inner = 0;
    so_idx = 0;
    return 0;
}

var so_buf: u64;
var so_cap: u64;
var so_n: u64;

fn so_begin(addr: u64, cap: u64) -> u64 {
    so_buf = addr;
    so_cap = cap;
    so_n = 0;
    return 0;
}

fn so_byte(c: u64) -> u64 {
    if so_n < so_cap {
        store8(so_buf + so_n, c);
        so_n = so_n + 1;
    }
    return 0;
}

fn so_end() -> u64 {
    return so_n;
}

fn so_dec(v: u64) -> u64 {
    if v >= 10 {
        so_dec(v / 10);
    }
    so_byte('0' + v % 10);
    return 0;
}

fn so_hexdigit(d: u64) -> u64 {
    if d < 10 {
        return so_byte('0' + d);
    }
    return so_byte('a' + d - 10);
}

// 0x + n bytes at a as lowercase hex.
fn so_hex(a: u64, n: u64) -> u64 {
    so_byte('0');
    so_byte('x');
    let i = 0;
    while i < n fuel 1048576 {
        let b = load8(a + i);
        so_hexdigit(b >> 4);
        so_hexdigit(b & 15);
        i = i + 1;
    }
    return 0;
}

fn so_hash(a: u64) -> u64 {
    return so_hex(a, 32);
}

fn so_name(k: u64) -> u64 {
    let i = 0;
    let w = 1;
    while w < k fuel 256 {
        while so_names[i] != ' ' fuel 64 {
            i = i + 1;
        }
        i = i + 1;
        w = w + 1;
    }
    while so_names[i] != ' ' fuel 64 {
        so_byte(so_names[i]);
        i = i + 1;
    }
    return 0;
}

// err <Variant>[ <Inner>][ block_index=<n>]\n
fn so_line_err() -> u64 {
    so_byte('e');
    so_byte('r');
    so_byte('r');
    so_byte(' ');
    so_name(so_code);
    if so_inner != SI_NONE {
        so_byte(' ');
        so_name(so_inner);
    }
    if so_idx != SPF_NOIDX {
        so_byte(' ');
        so_byte('b');
        so_byte('l');
        so_byte('o');
        so_byte('c');
        so_byte('k');
        so_byte('_');
        so_byte('i');
        so_byte('n');
        so_byte('d');
        so_byte('e');
        so_byte('x');
        so_byte('=');
        so_dec(so_idx);
    }
    so_byte('\n');
    return 0;
}
@legacy;

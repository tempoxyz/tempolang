//! The expected-line formatter (docs/ARCHITECTURE.md, Output and fixtures).

use alloy_primitives::B256;
use zone_primitives::constants::ZoneChainIdError;
use zone_spf::{BatchOutput, Error, StatelessSparseTrieError, WitnessDatabaseError};

fn hash(h: &B256) -> String {
    format!("{h:#x}")
}

/// "ok ..." or "err <Variant>[ <Inner>][ block_index=<n>]", without a trailing newline.
pub fn line(result: &Result<BatchOutput, Error>) -> String {
    match result {
        Ok(out) => format!(
            "ok {} {} {} {} {} {} {} {} {} {} {}",
            out.next_zone_height,
            hash(&out.block_transition.prevBlockHash),
            hash(&out.block_transition.nextBlockHash),
            hash(&out.deposit_queue_transition.prevProcessedHash),
            hash(&out.deposit_queue_transition.nextProcessedHash),
            out.deposit_queue_transition.prevDepositNumber,
            out.deposit_queue_transition.nextDepositNumber,
            out.token_enablement_transition.prevProcessedTokenCount,
            out.token_enablement_transition.nextProcessedTokenCount,
            hash(&out.withdrawal_queue_hash),
            out.last_batch_commitment.withdrawal_batch_index,
        ),
        Err(error) => {
            let (name, inner, block_index) = describe(error);
            let mut s = format!("err {name}");
            if let Some(inner) = inner {
                s.push(' ');
                s.push_str(inner);
            }
            if let Some(index) = block_index {
                s.push_str(&format!(" block_index={index}"));
            }
            s
        }
    }
}

fn mpt_name(e: &StatelessSparseTrieError) -> &'static str {
    use StatelessSparseTrieError::*;
    match e {
        DuplicateNodeHash { .. } => "DuplicateNodeHash",
        InvalidNodeEncoding => "InvalidNodeEncoding",
        MissingStateRootNode { .. } => "MissingStateRootNode",
        InvalidSparseTrie => "InvalidSparseTrie",
        StateRootMismatch { .. } => "StateRootMismatch",
        IncompleteAccountProof { .. } => "IncompleteAccountProof",
        InvalidAccountValue { .. } => "InvalidAccountValue",
        IncompleteStorageProof { .. } => "IncompleteStorageProof",
        InvalidStorageValue { .. } => "InvalidStorageValue",
        IncompleteStateUpdate => "IncompleteStateUpdate",
    }
}

fn wdb_name(e: &WitnessDatabaseError) -> &'static str {
    use WitnessDatabaseError::*;
    match e {
        Mpt(_) => "Mpt",
        MissingCode { .. } => "MissingCode",
        DuplicateBytecodeHash { .. } => "DuplicateBytecodeHash",
        ConflictingBlockHash { .. } => "ConflictingBlockHash",
        InvalidTempoHeader => "InvalidTempoHeader",
    }
}

fn chain_id_name(e: &ZoneChainIdError) -> &'static str {
    match e {
        ZoneChainIdError::ZoneIdOutOfRange { .. } => "ZoneIdOutOfRange",
        ZoneChainIdError::InvalidParentChainId(_) => "InvalidParentChainId",
        ZoneChainIdError::InvalidZoneChainId(_) => "InvalidZoneChainId",
    }
}

/// (variant, inner variant, block_index) for every zone_spf::Error variant. The match is
/// exhaustive on purpose: a new variant upstream fails to compile here.
pub fn describe(error: &Error) -> (&'static str, Option<&'static str>, Option<usize>) {
    use Error::*;
    match error {
        ZoneChainId(e) => ("ZoneChainId", Some(chain_id_name(e)), None),
        MptValidation(e) => ("MptValidation", Some(mpt_name(e)), None),
        WitnessDatabase(e) => ("WitnessDatabase", Some(wdb_name(e)), None),
        MissingTempoStorage { .. } => ("MissingTempoStorage", None, None),
        EmptyZoneBatch => ("EmptyZoneBatch", None, None),
        InvalidCheckpointOnlyBlock { block_index } => ("InvalidCheckpointOnlyBlock", None, Some(*block_index)),
        MissingTempoHeaders { block_index } => ("MissingTempoHeaders", None, Some(*block_index)),
        PortalWorkCapacityExceeded { block_index } => ("PortalWorkCapacityExceeded", None, Some(*block_index)),
        InvalidBatchShape => ("InvalidBatchShape", None, None),
        ChainIdMismatch { .. } => ("ChainIdMismatch", None, None),
        InitialTempoCheckpointMismatch { .. } => ("InitialTempoCheckpointMismatch", None, None),
        BlockParentHashMismatch { block_index, .. } => ("BlockParentHashMismatch", None, Some(*block_index)),
        BlockNumberMismatch { .. } => ("BlockNumberMismatch", None, None),
        BlockNumberOverflow => ("BlockNumberOverflow", None, None),
        InvalidTimestampMillisPart { block_index, .. } => ("InvalidTimestampMillisPart", None, Some(*block_index)),
        BlockTimestampOverflow { block_index } => ("BlockTimestampOverflow", None, Some(*block_index)),
        ParentTimestampOverflow { block_index } => ("ParentTimestampOverflow", None, Some(*block_index)),
        BlockTimestampRegression { .. } => ("BlockTimestampRegression", None, None),
        TempoInputsWithoutHeader { block_index } => ("TempoInputsWithoutHeader", None, Some(*block_index)),
        FinalizationEncryptedSendersWithoutCount { block_index } => {
            ("FinalizationEncryptedSendersWithoutCount", None, Some(*block_index))
        }
        FinalizationEncryptedSenderCountMismatch { block_index, .. } => {
            ("FinalizationEncryptedSenderCountMismatch", None, Some(*block_index))
        }
        TransactionDecoding { block_index, .. } => ("TransactionDecoding", None, Some(*block_index)),
        SystemTransactionInUserList { block_index, .. } => ("SystemTransactionInUserList", None, Some(*block_index)),
        BlockPreExecution { block_index } => ("BlockPreExecution", None, Some(*block_index)),
        MissingParentBaseFee { block_index } => ("MissingParentBaseFee", None, Some(*block_index)),
        AdvanceTempoExecution { block_index } => ("AdvanceTempoExecution", None, Some(*block_index)),
        AdvanceTempoRevert { block_index, .. } => ("AdvanceTempoRevert", None, Some(*block_index)),
        FinalizeWithdrawalBatchExecution { block_index } => {
            ("FinalizeWithdrawalBatchExecution", None, Some(*block_index))
        }
        TransactionSignature { block_index, .. } => ("TransactionSignature", None, Some(*block_index)),
        TransactionExecution { block_index, .. } => ("TransactionExecution", None, Some(*block_index)),
        BlockPostExecution { block_index } => ("BlockPostExecution", None, Some(*block_index)),
        BlockAssembly { block_index } => ("BlockAssembly", None, Some(*block_index)),
        EvmEnvironment => ("EvmEnvironment", None, None),
        UnexpectedBalancedAccess { .. } => ("UnexpectedBalancedAccess", None, None),
        FinalTempoBlockNumberMismatch { .. } => ("FinalTempoBlockNumberMismatch", None, None),
        AnchorBlockNumberBeforeTempo { .. } => ("AnchorBlockNumberBeforeTempo", None, None),
        UnexpectedTempoAncestryHeaders => ("UnexpectedTempoAncestryHeaders", None, None),
        TempoAncestryLengthMismatch { .. } => ("TempoAncestryLengthMismatch", None, None),
        TempoAncestryHeaderDecoding { .. } => ("TempoAncestryHeaderDecoding", None, None),
        TempoAncestryHeaderNumberMismatch { .. } => ("TempoAncestryHeaderNumberMismatch", None, None),
        TempoAncestryBlockNumberOverflow => ("TempoAncestryBlockNumberOverflow", None, None),
        TempoAncestryParentHashMismatch { .. } => ("TempoAncestryParentHashMismatch", None, None),
        TempoAnchorHashMismatch { .. } => ("TempoAnchorHashMismatch", None, None),
        WithdrawalBatchIndexMismatch { .. } => ("WithdrawalBatchIndexMismatch", None, None),
    }
}

/// Every variant name, for the coverage report.
pub const ALL_VARIANTS: &[&str] = &[
    "ZoneChainId", "MptValidation", "WitnessDatabase", "MissingTempoStorage", "EmptyZoneBatch",
    "InvalidCheckpointOnlyBlock", "MissingTempoHeaders", "PortalWorkCapacityExceeded", "InvalidBatchShape",
    "ChainIdMismatch", "InitialTempoCheckpointMismatch", "BlockParentHashMismatch", "BlockNumberMismatch",
    "BlockNumberOverflow", "InvalidTimestampMillisPart", "BlockTimestampOverflow", "ParentTimestampOverflow",
    "BlockTimestampRegression", "TempoInputsWithoutHeader", "FinalizationEncryptedSendersWithoutCount",
    "FinalizationEncryptedSenderCountMismatch", "TransactionDecoding", "SystemTransactionInUserList",
    "BlockPreExecution", "MissingParentBaseFee", "AdvanceTempoExecution", "AdvanceTempoRevert",
    "FinalizeWithdrawalBatchExecution", "TransactionSignature", "TransactionExecution", "BlockPostExecution",
    "BlockAssembly", "EvmEnvironment", "UnexpectedBalancedAccess", "FinalTempoBlockNumberMismatch",
    "AnchorBlockNumberBeforeTempo", "UnexpectedTempoAncestryHeaders", "TempoAncestryLengthMismatch",
    "TempoAncestryHeaderDecoding", "TempoAncestryHeaderNumberMismatch", "TempoAncestryBlockNumberOverflow",
    "TempoAncestryParentHashMismatch", "TempoAnchorHashMismatch", "WithdrawalBatchIndexMismatch",
];

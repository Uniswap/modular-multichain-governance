// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

/// @notice Subset of the deployed CCIP OffRamp 2.0.0 used by the fork tests. One OffRamp executes
///         the messages to a chain from every source.
interface ICCIPOffRamp {
    /// @dev State of a message on the destination chain. A message in `FAILURE` can be executed
    ///      again, one in `SUCCESS` cannot.
    enum MessageExecutionState {
        UNTOUCHED,
        IN_PROGRESS,
        SUCCESS,
        FAILURE
    }

    /// @dev Configuration of the lane from one source chain.
    /// @param router Router the lane's messages are routed to receivers through.
    /// @param isEnabled Whether the lane's messages are executed at all.
    /// @param onRamps OnRamps on the source chain messages are accepted from, ABI encoded.
    /// @param defaultCCVs Verifiers of a message to a receiver that names none.
    /// @param laneMandatedCCVs Verifiers every message on the lane needs.
    struct SourceChainConfig {
        address router;
        bool isEnabled;
        bytes[] onRamps;
        address[] defaultCCVs;
        address[] laneMandatedCCVs;
    }

    /// @notice Logged by every `execute` that does not revert.
    /// @param sourceChainSelector CCIP chain selector of the chain the message was sent on.
    /// @param messageNumber Number the source chain's OnRamp gave the message.
    /// @param messageId Hash of the encoded message.
    /// @param state `SUCCESS` or `FAILURE`.
    /// @param returnData What verifying the message or calling the receiver reverted with, cut
    ///        to 132 bytes. Empty on success.
    event ExecutionStateChanged(
        uint64 indexed sourceChainSelector,
        uint64 indexed messageNumber,
        bytes32 indexed messageId,
        MessageExecutionState state,
        bytes returnData
    );

    /// @notice Thrown when a message in `FAILURE` fails again.
    error NoStateProgressMade(bytes32 messageId, bytes err);

    /// @notice Thrown when a message is in `SUCCESS` already.
    error SkippedAlreadyExecutedMessage(
        bytes32 messageId, uint64 sourceChainSelector, uint64 messageNumber
    );

    /// @notice What the OffRamp wraps a receiver's revert data in.
    error ReceiverError(bytes err);

    /// @notice Thrown when a message names another OffRamp.
    error InvalidOffRamp(address expected, bytes got);

    /// @notice Thrown when a gas limit override is below the gas limit of the message.
    error InvalidGasLimitOverride(uint32 messageGasLimit, uint32 gasLimitOverride);

    /// @notice Verifies a message and calls its receiver through the Router, callable by anyone.
    /// @dev A message that fails verification or whose receiver reverts ends up in `FAILURE`
    ///      without `execute` reverting.
    /// @param encodedMessage Message as the source chain's OnRamp logged it.
    /// @param ccvs Verifiers that attest to the message.
    /// @param verifierResults Attestation of each verifier in `ccvs`.
    /// @param gasLimitOverride Gas to call the receiver with, zero for the message's gas limit.
    function execute(
        bytes calldata encodedMessage,
        address[] calldata ccvs,
        bytes[] calldata verifierResults,
        uint32 gasLimitOverride
    ) external;

    /// @notice State of a message.
    function getExecutionState(bytes32 messageId) external view returns (MessageExecutionState);

    /// @notice Configuration of the lane from a source chain.
    function getSourceChainConfig(uint64 sourceChainSelector)
        external
        view
        returns (SourceChainConfig memory);
}

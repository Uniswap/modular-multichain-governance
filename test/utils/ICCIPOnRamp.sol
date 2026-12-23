// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

/// @notice Subset of the deployed CCIP OnRamp 2.0.0 used by the fork tests. One OnRamp takes the
///         messages from a chain to every destination, the Router forwards them to it.
interface ICCIPOnRamp {
    /// @dev What one party charges for a message, in the order: the verifiers, the executor,
    ///      the network fee.
    /// @param issuer Party the fee goes to, for a verifier the address messages name it by.
    /// @param destGasLimit Gas the party's part takes on the destination chain.
    /// @param destBytesOverhead Bytes the party's part takes on the destination chain.
    /// @param feeTokenAmount Fee in the token the message's fee is paid in.
    /// @param extraArgs Arguments the sender passed for the party, if any.
    struct Receipt {
        address issuer;
        uint32 destGasLimit;
        uint32 destBytesOverhead;
        uint256 feeTokenAmount;
        bytes extraArgs;
    }

    /// @dev Configuration of the lane to one destination chain.
    /// @param router Router allowed to forward messages for the lane.
    /// @param messageNumber Number of the last message sent on the lane.
    /// @param addressBytesLength Byte length of an address on the destination chain.
    /// @param tokenReceiverAllowed Whether a message may name a token receiver.
    /// @param messageNetworkFeeUSDCents Flat fee of a message without tokens.
    /// @param tokenNetworkFeeUSDCents Flat fee of a message with tokens.
    /// @param baseExecutionGasCost Gas charged for executing any message.
    /// @param defaultExecutor Executor of a message that names none.
    /// @param laneMandatedCCVs Verifiers every message on the lane is charged for.
    /// @param defaultCCVs Verifiers of a message that names none.
    /// @param offRamp OffRamp on the destination chain, as unpadded bytes.
    struct DestChainConfig {
        address router;
        uint64 messageNumber;
        uint8 addressBytesLength;
        bool tokenReceiverAllowed;
        uint16 messageNetworkFeeUSDCents;
        uint16 tokenNetworkFeeUSDCents;
        uint32 baseExecutionGasCost;
        address defaultExecutor;
        address[] laneMandatedCCVs;
        address[] defaultCCVs;
        bytes offRamp;
    }

    /// @notice Logged for every message sent, this is what the verifiers observe and attest to.
    /// @param destChainSelector CCIP chain selector of the destination chain.
    /// @param sender Caller of the Router's `ccipSend`.
    /// @param messageId Hash of `encodedMessage`.
    /// @param feeToken Token the fee was paid in, the wrapped native token for a fee in native
    ///        currency.
    /// @param tokenAmountBeforeTokenPoolFees Amount of the token sent along, if any.
    /// @param encodedMessage Message as executed on the destination chain, see `CCIPRelayer`.
    /// @param receipts What each party charged.
    /// @param verifierBlobs One entry per verifier, for the committee verifier its version tag.
    event CCIPMessageSent(
        uint64 indexed destChainSelector,
        address indexed sender,
        bytes32 indexed messageId,
        address feeToken,
        uint256 tokenAmountBeforeTokenPoolFees,
        bytes encodedMessage,
        Receipt[] receipts,
        bytes[] verifierBlobs
    );

    /// @notice Thrown by the FeeQuoter the OnRamp prices messages with, when a message's data is
    ///         longer than the destination chain is configured to take.
    error MessageTooLarge(uint256 maxSize, uint256 actualSize);

    /// @notice Number the next message to a destination chain gets, they count up from one.
    function getExpectedNextMessageNumber(uint64 destChainSelector) external view returns (uint64);

    /// @notice Configuration of the lane to a destination chain.
    function getDestChainConfig(uint64 destChainSelector)
        external
        view
        returns (DestChainConfig memory);
}

// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

/// @notice Subset of the deployed CCIP Router used by the fork tests, beyond what the modules
///         themselves depend on (see `src/modules/ccip/IRouterClient.sol`).
interface ICCIPRouter {
    /// @notice Logged on the destination chain once the Router has called a receiver, whether or
    ///         not the receiver reverted.
    /// @param messageId Id of the message, the hash of its encoding.
    /// @param sourceChainSelector CCIP chain selector of the chain the message was sent on.
    /// @param offRamp OffRamp that routed the message.
    /// @param calldataHash Hash of the calldata the receiver was called with.
    event MessageExecuted(
        bytes32 messageId, uint64 sourceChainSelector, address offRamp, bytes32 calldataHash
    );

    /// @notice Thrown on the destination chain when the gas left does not cover the gas limit a
    ///         receiver is to be called with.
    error NotEnoughGasForCall();

    /// @notice OnRamp that takes the messages for a destination chain, zero if there is none.
    function getOnRamp(uint64 destChainSelector) external view returns (address);

    /// @notice Whether `offRamp` may route messages from a source chain to receivers.
    function isOffRamp(uint64 sourceChainSelector, address offRamp) external view returns (bool);
}

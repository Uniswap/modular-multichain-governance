// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {MultichainAction} from "src/types/MultichainAction.sol";

/// @title Multichain Messages
/// @notice Encodes and decodes the messages SenderHub sends, with the layout `IDecoder` documents.
/// @dev Neither hub uses this library, so a test that compares a hub's message to one encoded here
///      also checks the hub's layout.
library MultichainMessages {
    /// @notice Encodes a message.
    /// @param messageId Message ID SenderHub gives the message.
    /// @param receiverHub Receiver Hub the message targets.
    /// @param deadline Last timestamp at which the Receiver Hub makes the calls.
    /// @param action Chain the message targets, and the calls for the Receiver Hub to make there.
    function encode(
        uint256 messageId,
        address receiverHub,
        uint256 deadline,
        MultichainAction memory action
    ) internal pure returns (bytes memory) {
        return abi.encode(messageId, receiverHub, deadline, action);
    }

    /// @notice Message ID a SenderHub gives one of its messages.
    /// @param senderHub SenderHub that sends the message.
    /// @param index Number of messages the SenderHub sent before it.
    function messageIdAt(address senderHub, uint256 index) internal pure returns (uint256) {
        return (uint256(uint160(senderHub)) << 96) + index;
    }

    /// @notice Decodes a message into its fields.
    function decode(bytes memory multichainMessage)
        internal
        pure
        returns (
            uint256 messageId,
            address receiverHub,
            uint256 deadline,
            MultichainAction memory action
        )
    {
        return abi.decode(multichainMessage, (uint256, address, uint256, MultichainAction));
    }

    /// @notice Decodes the message ID of a message.
    function messageIdOf(bytes memory multichainMessage) internal pure returns (uint256 messageId) {
        (messageId,,,) = decode(multichainMessage);
    }
}

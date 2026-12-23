// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {Call} from "src/types/Call.sol";

interface IEncoder {
    /// @notice Thrown when the call value is invalid.
    /// @dev This handles the case where some bridges disallow non-zero call values in messages.
    error InvalidCallValue();

    /// @notice Thrown when a bridge is not set.
    /// @dev This handles the case where a bridge address is not set on an encoder.
    error BridgeNotSet();

    /// @notice Thrown when the message is larger than the bridge carries.
    /// @dev This handles the case where a bridge limits the size of a message.
    error MessageTooLarge();

    /// @notice Encodes a multichain message into bridge calls for SenderHub to make.
    /// @dev This ensures the sender of every message is always SenderHub, rather than the modules.
    /// @param chainId Chain the message targets.
    /// @param receiverHub Receiver Hub on the target chain, as configured on SenderHub.
    ///        Modules that do not address a receiver may ignore it.
    /// @param value Sum of the values of the calls in the message.
    /// @param multichainMessage Encoded multichain message, which the module carries unchanged.
    /// @return Bridge call(s) for SenderHub to make.
    function encode(
        uint256 chainId,
        address receiverHub,
        uint256 value,
        bytes calldata multichainMessage
    ) external returns (Call[] memory);
}

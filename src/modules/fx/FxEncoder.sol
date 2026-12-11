// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {IFxRoot} from "src/interfaces/bridges/IFxRoot.sol";
import {IEncoder} from "src/interfaces/modules/IEncoder.sol";
import {FxError} from "src/modules/fx/FxError.sol";
import {Call} from "src/types/Call.sol";

/// @title Polygon Fx Encoder.
/// @notice Encodes message to send to FxRoot on Ethereum (Polygon's bridge).
contract FxEncoder is IEncoder {
    /// @notice Polygon's FxRoot.
    address public immutable FX_ROOT;

    /// @notice Largest state sync, in bytes, that Polygon's validators relay with its data.
    /// @dev A larger state sync is accepted by the FxRoot but reaches Polygon with empty data,
    ///      which the FxChild cannot decode, and the action is lost.
    uint256 public constant MAX_STATE_SYNC_SIZE = 30_000;

    /// @dev Bytes the FxRoot adds to a message padded to a whole number of words. It syncs
    ///      `abi.encode(msg.sender, receiver, message)`, three head words and the message's length.
    uint256 internal constant STATE_SYNC_OVERHEAD = 128;

    constructor(address fxRoot) {
        FX_ROOT = fxRoot;
    }

    /// @notice Encodes a multichain message for the Polygon FxRoot.
    /// @dev Call value MUST be zero. The state sync the FxRoot sends for the message MUST NOT be
    ///      larger than `MAX_STATE_SYNC_SIZE`.
    /// @dev An FxRoot reaches one chain, so the chain Id is ignored.
    /// @param receiverHub Receiver Hub on the remote chain. MUST be set on SenderHub.
    /// @param value Sum of the values of the calls in the message. MUST be zero.
    /// @param multichainMessage Encoded `MultichainMessage` to send to Polygon.
    /// @return Bridge call(s) for SenderHub to make.
    function encode(uint256, address receiverHub, uint256 value, bytes calldata multichainMessage)
        public
        view
        returns (Call[] memory)
    {
        require(receiverHub != address(0x00), InvalidReceiverHub());
        require(value == 0, InvalidCallValue());

        // Round the message up to whole words, as the state sync pads it.
        // forge-lint: disable-next-line(divide-before-multiply)
        uint256 paddedLength = ((multichainMessage.length + 31) / 32) * 32;
        require(
            STATE_SYNC_OVERHEAD + paddedLength <= MAX_STATE_SYNC_SIZE, FxError.StateSyncTooLarge()
        );

        Call[] memory bridgeCalls = new Call[](1);

        bridgeCalls[0] = Call({
            target: FX_ROOT,
            value: 0,
            data: abi.encodeCall(IFxRoot.sendMessageToChild, (receiverHub, multichainMessage))
        });

        return bridgeCalls;
    }
}

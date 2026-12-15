// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {IFxMessageProcessor} from "src/interfaces/bridges/IFxMessageProcessor.sol";
import {IDecoder} from "src/interfaces/modules/IDecoder.sol";

/// @title Polygon Fx Decoder.
/// @notice Decodes message on Polygon from the FxRoot to FxChild system.
contract FxDecoder is IDecoder {
    /// @notice Sender Hub on Ethereum.
    address public immutable SENDER_HUB;

    /// @notice Receiver Hub on local chain.
    address public immutable RECEIVER_HUB;

    /// @notice Polygon FxChild contract.
    address public immutable FX_CHILD;

    constructor(address senderHub, address receiverHub, address fxChild) {
        SENDER_HUB = senderHub;
        RECEIVER_HUB = receiverHub;
        FX_CHILD = fxChild;
    }

    /// @notice Decodes a message from Polygon's FxChild contract.
    /// @param caller Account that called the Receiver Hub. MUST be the FxChild.
    /// @param data Data encoded in `processMessageFromRoot` from FxChild.
    /// @return Encoded `MultichainMessage`, as SenderHub sent it.
    /// @return Always true, so the Receiver Hub never logs a message from this decoder as
    ///         `Pending`.
    function decode(address caller, bytes calldata data) public view returns (bytes memory, bool) {
        require(msg.sender == RECEIVER_HUB, CallerNotReceiverHub());
        require(caller == FX_CHILD, InvalidReceiverHubCaller());
        require(data.length >= 4, CalldataTooShort());

        bytes4 selector = bytes4(data[:4]);
        require(selector == IFxMessageProcessor.processMessageFromRoot.selector, InvalidSelector());

        bytes calldata encodedMessageFromRoot = data[4:];
        (, address rootMessageSender, bytes memory multichainMessage) =
            abi.decode(encodedMessageFromRoot, (uint256, address, bytes));
        require(rootMessageSender == SENDER_HUB, NotFromSenderHub());

        return (multichainMessage, true);
    }
}

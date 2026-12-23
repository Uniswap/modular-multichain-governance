// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {Owned} from "lib/solmate/src/auth/Owned.sol";
import {IReceiverHub} from "src/interfaces/IReceiverHub.sol";
import {IDecoder} from "src/interfaces/modules/IDecoder.sol";
import {Call} from "src/types/Call.sol";
import {MultichainAction} from "src/types/MultichainAction.sol";

/// @title Receiver Hub.
/// @notice Receives messages from arbitrary bridges, dispatches decoders, and forwards the decoded
///         calls as the owner of the Uniswap protocol on the respective chain.
contract ReceiverHub is Owned(msg.sender), IReceiverHub {
    /// @inheritdoc IReceiverHub
    mapping(bytes4 selector => address) public decoders;

    /// @inheritdoc IReceiverHub
    mapping(bytes4 interfaceId => bool) public supportsInterface;

    /// @inheritdoc IReceiverHub
    mapping(bytes32 messageHash => bool) public consumed;

    constructor() {
        // Declare ERC-165. Bridges that ask the receiver through ERC-165, such as CCIP, skip a
        // receiver that does not declare it.
        setSupportsInterface(IReceiverHub.supportsInterface.selector, true);
    }

    /// @inheritdoc IReceiverHub
    function setDecoder(bytes4 selector, address decoder) public onlyOwner {
        decoders[selector] = decoder;

        emit SetDecoder(selector, decoder);
    }

    /// @inheritdoc IReceiverHub
    function setSupportsInterface(bytes4 interfaceId, bool support) public onlyOwner {
        supportsInterface[interfaceId] = support;

        emit SetSupportsInterface(interfaceId, support);
    }

    /// @inheritdoc IReceiverHub
    function withdraw(address recipient) public onlyOwner {
        (bool success,) = recipient.call{value: address(this).balance}(new bytes(0));

        require(success, WithdrawFail());
    }

    /// @inheritdoc IReceiverHub
    fallback() external payable {
        address decoder = decoders[msg.sig];
        require(address(decoder) != address(0x00), NoDecoderForSelector(msg.sig));

        (bytes memory multichainMessage, bool ready) =
            IDecoder(decoder).decode(msg.sender, msg.data);
        // Skip the message ID, which is only needed to make the messageHash unique.
        (, address receiverHub, uint256 deadline, MultichainAction memory action) =
            abi.decode(multichainMessage, (uint256, address, uint256, MultichainAction));

        // Revert on a message bound to another chain or Receiver Hub, so that relaying one here
        // leaves no receipt.
        require(action.chainId == block.chainid, NotToThisChain(action.chainId));
        require(receiverHub == address(this), NotToReceiverHub(receiverHub));

        bytes32 messageHash = keccak256(multichainMessage);
        Disposition disposition;

        if (consumed[messageHash]) {
            // Succeed without making the calls again, so a delivery through another bridge closes
            // and any call value it carries reaches this hub.
            disposition = Disposition.AlreadyConsumed;
        } else if (block.timestamp > deadline) {
            // Succeed without making the calls once the message is past its deadline, so any call
            // value reaches this hub instead of staying in the bridge.
            disposition = Disposition.Expired;
        } else if (!ready) {
            // Succeed without making the calls while the decoder says they must wait, so a later
            // call to this hub can make them.
            disposition = Disposition.Pending;
        } else {
            disposition = Disposition.CallsMade;
        }

        if (disposition == Disposition.CallsMade) {
            // Consume the message before making its calls, so a call that delivers it again cannot
            // repeat them. A call that fails reverts this too, so the message can be retried.
            consumed[messageHash] = true;

            Call[] memory calls = action.calls;

            for (uint256 i; i < calls.length; i++) {
                address target = calls[i].target;
                uint256 value = calls[i].value;
                bytes memory data = calls[i].data;

                (bool success, bytes memory returnedData) = target.call{value: value}(data);

                require(success, CallFail(target, returnedData));
            }
        }

        emit MultichainMessageReceived(msg.sig, messageHash, disposition, msg.sender, decoder);
    }

    /// @inheritdoc IReceiverHub
    receive() external payable {}
}

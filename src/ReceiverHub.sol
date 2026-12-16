// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {Owned} from "lib/solmate/src/auth/Owned.sol";
import {IReceiverHub} from "src/interfaces/IReceiverHub.sol";
import {IDecoder} from "src/interfaces/modules/IDecoder.sol";
import {Call} from "src/types/Call.sol";
import {MultichainMessage} from "src/types/MultichainMessage.sol";

/// @title Receiver Hub.
/// @notice Receives messages from arbitrary bridges, dispatches decoders, and forwards the decoded
///         calls as the owner of the Uniswap protocol on the respective chain.
contract ReceiverHub is Owned(msg.sender), IReceiverHub {
    /// @inheritdoc IReceiverHub
    mapping(bytes4 selector => address) public decoders;

    /// @inheritdoc IReceiverHub
    mapping(bytes4 interfaceId => bool) public supportsInterface;

    /// @inheritdoc IReceiverHub
    uint256 public latestCallsMadeDeadline;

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
        MultichainMessage memory decoded = abi.decode(multichainMessage, (MultichainMessage));

        // Revert on a message bound to another chain or Receiver Hub, so that relaying one here
        // leaves no receipt.
        require(decoded.chainId == block.chainid, NotToThisChain(decoded.chainId));
        require(decoded.receiverHub == address(this), NotToReceiverHub(decoded.receiverHub));

        bytes32 disposition = CallsMade.selector;

        if (block.timestamp > decoded.deadline) {
            // Succeed without making the calls once the message is past its deadline, so any call
            // value reaches this hub instead of staying in the bridge.
            disposition = Expired.selector;
        } else if (decoded.deadline < latestCallsMadeDeadline) {
            // Succeed without making the calls once this hub has made the calls of a message sent
            // in a later block, so an older message never overwrites a newer one.
            disposition = Stale.selector;
        } else if (!ready) {
            // Succeed without making the calls while the decoder says they must wait, so a later
            // call to this hub can make them.
            disposition = Pending.selector;
        }

        if (disposition == CallsMade.selector) {
            // Record the deadline before making the calls, so a call that reenters this hub with
            // an older message finds it stale. The checks above leave the deadline at or above
            // the recorded one.
            latestCallsMadeDeadline = decoded.deadline;

            Call[] memory calls = decoded.calls;

            for (uint256 i; i < calls.length; i++) {
                address target = calls[i].target;
                uint256 value = calls[i].value;
                bytes memory data = calls[i].data;

                (bool success, bytes memory returnedData) = target.call{value: value}(data);

                require(success, CallFail(target, returnedData));
            }
        }

        emit MultichainMessageReceived(
            msg.sig, keccak256(multichainMessage), disposition, msg.sender, decoder
        );
    }

    /// @inheritdoc IReceiverHub
    receive() external payable {}
}

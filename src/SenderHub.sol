// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {Owned} from "lib/solmate/src/auth/Owned.sol";
import {ISenderHub} from "src/interfaces/ISenderHub.sol";
import {IEncoder} from "src/interfaces/modules/IEncoder.sol";
import {Call} from "src/types/Call.sol";
import {MultichainAction} from "src/types/MultichainAction.sol";
import {MultichainMessage} from "src/types/MultichainMessage.sol";

/// @title Sender Hub.
/// @notice Receives an array of MultichainAction's from governance, dispatches encoders, and sends
///         multichain actions to bridges based on each action's target chain Id.
contract SenderHub is Owned(msg.sender), ISenderHub {
    /// @dev Highest message timeout the hub accepts, which keeps `block.timestamp + messageTimeout`
    ///      from overflowing.
    uint256 internal constant MAX_MESSAGE_TIMEOUT = 365 days;

    /// @inheritdoc ISenderHub
    uint256 public immutable MIN_MESSAGE_TIMEOUT;

    /// @inheritdoc ISenderHub
    uint256 public messageTimeout;

    /// @inheritdoc ISenderHub
    uint256 public nextMessageId;

    /// @inheritdoc ISenderHub
    mapping(uint256 chainId => address) public encoders;

    /// @inheritdoc ISenderHub
    mapping(uint256 chainId => address) public receiverHubs;

    constructor(uint256 minMessageTimeout, uint256 initialMessageTimeout) {
        require(minMessageTimeout != 0, InvalidMinMessageTimeout());

        MIN_MESSAGE_TIMEOUT = minMessageTimeout;

        _setMessageTimeout(initialMessageTimeout);
    }

    /// @inheritdoc ISenderHub
    function setMessageTimeout(uint256 newMessageTimeout) public onlyOwner {
        _setMessageTimeout(newMessageTimeout);
    }

    /// @inheritdoc ISenderHub
    function setEncoder(uint256 chainId, address encoder) public onlyOwner {
        encoders[chainId] = encoder;

        emit SetEncoder(chainId, encoder);
    }

    /// @inheritdoc ISenderHub
    function setReceiverHub(uint256 chainId, address receiverHub) public onlyOwner {
        receiverHubs[chainId] = receiverHub;

        emit SetReceiverHub(chainId, receiverHub);
    }

    /// @inheritdoc ISenderHub
    function withdraw() public onlyOwner {
        (bool success,) = owner.call{value: address(this).balance}(new bytes(0));

        require(success, WithdrawFail());
    }

    /// @inheritdoc ISenderHub
    function sendMultichainActions(MultichainAction[] calldata actions) public payable onlyOwner {
        for (uint256 i; i < actions.length; i++) {
            uint256 chainId = actions[i].chainId;
            address encoder = encoders[chainId];
            require(encoder != address(0x00), EncoderNotSet(chainId));

            // Encode the message and sum its call values once, so encoders never read the calls.
            // Scope the message's locals to this block, so the bridge calls below fit the stack.
            bytes32 messageHash;
            Call[] memory bridgeCalls;
            {
                // Bind the message to the same Receiver Hub the encoder addresses the bridge to.
                address receiverHub = receiverHubs[chainId];
                require(receiverHub != address(0x00), ReceiverHubNotSet(chainId));

                Call[] calldata calls = actions[i].calls;
                uint256 value = 0; // avoid uninitialized-local lint warning
                for (uint256 j; j < calls.length; j++) {
                    value += calls[j].value;
                }

                bytes memory multichainMessage = abi.encode(
                    MultichainMessage({
                        messageId: nextMessageId++,
                        receiverHub: receiverHub,
                        deadline: block.timestamp + messageTimeout,
                        action: actions[i]
                    })
                );
                messageHash = keccak256(multichainMessage);

                bridgeCalls =
                    IEncoder(encoder).encode(chainId, receiverHub, value, multichainMessage);
            }

            // The array may hold more than one bridge call if the encoder is a composite encoder.
            for (uint256 j; j < bridgeCalls.length; j++) {
                address bridge = bridgeCalls[j].target;
                uint256 bridgeValue = bridgeCalls[j].value;
                bytes memory data = bridgeCalls[j].data;

                (bool success, bytes memory returnedData) = bridge.call{value: bridgeValue}(data);

                require(success, CallFail(bridge, returnedData));

                emit MultichainMessageSent(chainId, bridge, messageHash, encoder);
            }
        }
    }

    /// @dev Sets the message timeout, reverting if it is below `MIN_MESSAGE_TIMEOUT` or above
    ///      `MAX_MESSAGE_TIMEOUT`.
    function _setMessageTimeout(uint256 newMessageTimeout) internal {
        require(
            newMessageTimeout >= MIN_MESSAGE_TIMEOUT && newMessageTimeout <= MAX_MESSAGE_TIMEOUT,
            InvalidMessageTimeout()
        );

        messageTimeout = newMessageTimeout;

        emit SetMessageTimeout(newMessageTimeout);
    }
}

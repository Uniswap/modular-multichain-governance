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
    /// @dev Highest message timeout the hub accepts. It keeps `messageLifetimeZeroAt`, at most a
    ///      timestamp plus twice this value, within a `uint48`.
    uint48 internal constant MAX_MESSAGE_TIMEOUT = 365 days;

    /// @dev After the owner decreases the timeout, the second value of `deadlineAt` rises one
    ///      second for every 4 seconds of send time, so lifetimes shrink by 3/4 of a second per
    ///      second and a decrease of N seconds takes 4N/3 seconds to take full effect. The second
    ///      value rises 3 seconds per 12-second Ethereum block, and still rises with 6-second
    ///      blocks.
    uint256 internal constant DEADLINE_RISE_DIVISOR = 4;

    /// @inheritdoc ISenderHub
    uint48 public immutable MIN_MESSAGE_TIMEOUT;

    // We declare `messageTimeout` and `messageLifetimeZeroAt` as `uint48`, before the mappings, so
    // the compiler packs them with `owner` (20 bytes) into storage slot 0: 20 + 6 + 6 = 32 bytes.
    // `onlyOwner` reads that slot first in `sendMultichainActions`, so reading both values costs no
    // further cold storage read. A `uint48` timestamp lasts about 8.9 million years.

    /// @inheritdoc ISenderHub
    uint48 public messageTimeout;

    /// @inheritdoc ISenderHub
    uint48 public messageLifetimeZeroAt;

    /// @inheritdoc ISenderHub
    mapping(uint256 chainId => address) public encoders;

    /// @inheritdoc ISenderHub
    mapping(uint256 chainId => address) public receiverHubs;

    constructor(uint48 minMessageTimeout, uint48 initialMessageTimeout) {
        require(minMessageTimeout != 0, InvalidMinMessageTimeout());

        MIN_MESSAGE_TIMEOUT = minMessageTimeout;

        _setMessageTimeout(initialMessageTimeout);
    }

    /// @inheritdoc ISenderHub
    function setMessageTimeout(uint48 newMessageTimeout) public onlyOwner {
        _setMessageTimeout(newMessageTimeout);
    }

    /// @inheritdoc ISenderHub
    function deadlineAt(uint256 sendTime) public view returns (uint256) {
        uint256 timeoutDeadline = sendTime + messageTimeout;
        uint256 divisor = DEADLINE_RISE_DIVISOR;
        uint256 transitionDeadline = (sendTime + (divisor - 1) * messageLifetimeZeroAt) / divisor;

        return timeoutDeadline > transitionDeadline ? timeoutDeadline : transitionDeadline;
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
        // Give every message this call sends the same deadline, so the Receiver Hub never finds
        // one of them stale because another from this call ran first.
        uint256 deadline = deadlineAt(block.timestamp);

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
                        chainId: chainId, receiverHub: receiverHub, deadline: deadline, calls: calls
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

    /// @dev Sets the message timeout and `messageLifetimeZeroAt`, reverting if the timeout is below
    ///      `MIN_MESSAGE_TIMEOUT` or above `MAX_MESSAGE_TIMEOUT`.
    function _setMessageTimeout(uint48 newMessageTimeout) internal {
        require(
            newMessageTimeout >= MIN_MESSAGE_TIMEOUT && newMessageTimeout <= MAX_MESSAGE_TIMEOUT,
            InvalidMessageTimeout()
        );

        // Set `messageLifetimeZeroAt` so that, in this block, the second value of `deadlineAt`
        // equals the deadline a message gets before the change. Then no later send gets an
        // earlier deadline. Adding `divisor - 2` before dividing by `divisor - 1` rounds up, so
        // the second value is never a second short. The result fits in a `uint48`, since it is at
        // most a timestamp plus 4/3 of `MAX_MESSAGE_TIMEOUT`.
        uint256 divisor = DEADLINE_RISE_DIVISOR;
        uint256 deadline = deadlineAt(block.timestamp);
        uint256 lifetimeZeroAt =
            (divisor * deadline - block.timestamp + divisor - 2) / (divisor - 1);
        // forge-lint: disable-next-line(unsafe-typecast)
        messageLifetimeZeroAt = uint48(lifetimeZeroAt);
        messageTimeout = newMessageTimeout;

        emit SetMessageTimeout(newMessageTimeout, messageLifetimeZeroAt);
    }
}

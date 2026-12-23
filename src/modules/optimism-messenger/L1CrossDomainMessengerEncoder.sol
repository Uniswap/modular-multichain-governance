// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {Owned} from "lib/solmate/src/auth/Owned.sol";
import {ICrossDomainMessenger} from "src/interfaces/bridges/ICrossDomainMessenger.sol";
import {IEncoder} from "src/interfaces/modules/IEncoder.sol";
import {
    ICrossDomainMessengerCalls
} from "src/modules/optimism-messenger/ICrossDomainMessengerCalls.sol";
import {Call} from "src/types/Call.sol";

/// @title OP Stack L1CrossDomainMessenger Encoder
/// @notice Encodes messages for the L1CrossDomainMessenger of OP Stack chains.
/// @dev The messenger deposits through the chain's OptimismPortal2. Unlike a deposit made on the
///      portal directly, a message whose call fails on the remote chain is recorded by the
///      L2CrossDomainMessenger, which holds the Ether the message carries until anyone relays it
///      again.
contract L1CrossDomainMessengerEncoder is Owned(msg.sender), IEncoder {
    /// @notice Logged when the minimum gas limit is set.
    /// @param minGasLimit New minimum gas limit.
    event SetMinGasLimit(uint32 minGasLimit);

    /// @notice Logged when an OP Stack chain's L1CrossDomainMessenger is set.
    /// @param chainId OP Stack chain's chain Id.
    /// @param messenger Chain's L1CrossDomainMessenger.
    event SetMessenger(uint256 indexed chainId, address indexed messenger);

    /// @notice Largest deposit data, in bytes, that an OptimismPortal2 takes.
    /// @dev The portal reverts on a larger one.
    uint256 public constant MAX_DEPOSIT_DATA_SIZE = 120_000;

    /// @dev Bytes around a message padded to a whole number of words. The deposit's data is the
    ///      messenger's `relayMessage` call, 228 bytes before its `message`, which is the
    ///      `crossDomainMessengerCall` selector and the offset and length of the message, padded
    ///      to three words.
    uint256 internal constant DEPOSIT_OVERHEAD = 324;

    /// @notice Least gas the Receiver Hub is called with on the remote chain.
    /// @dev The messenger buys this much gas and its own overhead on top. A message that needs
    ///      more fails on the remote chain and can be relayed again with more gas.
    uint32 public minGasLimit;

    /// @notice Maps chain Id's to L1CrossDomainMessengers.
    mapping(uint256 chainId => address) public messengers;

    /// @notice Sets the minimum gas limit.
    /// @param newMinGasLimit New minimum gas limit.
    function setMinGasLimit(uint32 newMinGasLimit) external onlyOwner {
        minGasLimit = newMinGasLimit;

        emit SetMinGasLimit(newMinGasLimit);
    }

    /// @notice Sets the L1CrossDomainMessenger for a given chain Id.
    /// @param chainId OP Stack chain's chain Id.
    /// @param messenger OP Stack chain's L1CrossDomainMessenger.
    function setMessenger(uint256 chainId, address messenger) external onlyOwner {
        messengers[chainId] = messenger;

        emit SetMessenger(chainId, messenger);
    }

    /// @notice Encodes a multichain message for an OP Stack L1CrossDomainMessenger.
    /// @dev The L1CrossDomainMessenger is unique to each OP Stack chain.
    /// @dev The value is the sum of all call values, the messenger forwards all of it.
    /// @dev The data is the message behind a `crossDomainMessengerCall` function selector.
    /// @dev The deposit the messenger makes of the message MUST NOT be larger than
    ///      `MAX_DEPOSIT_DATA_SIZE`.
    /// @param chainId OP Stack chain the message targets.
    /// @param receiverHub Receiver Hub on the remote chain.
    /// @param value Sum of the values of the calls in the message.
    /// @param multichainMessage Encoded multichain message to send to the OP Stack chain.
    /// @return Bridge call(s) for SenderHub to make.
    function encode(
        uint256 chainId,
        address receiverHub,
        uint256 value,
        bytes calldata multichainMessage
    ) public view returns (Call[] memory) {
        address messenger = messengers[chainId];

        require(messenger != address(0x00), BridgeNotSet());

        // Round the message up to whole words, as the deposit's data pads it.
        // forge-lint: disable-next-line(divide-before-multiply)
        uint256 paddedLength = ((multichainMessage.length + 31) / 32) * 32;
        require(DEPOSIT_OVERHEAD + paddedLength <= MAX_DEPOSIT_DATA_SIZE, MessageTooLarge());

        Call[] memory bridgeCalls = new Call[](1);

        bridgeCalls[0] = Call({
            target: messenger,
            value: value,
            data: abi.encodeCall(
                ICrossDomainMessenger.sendMessage,
                (
                    receiverHub,
                    abi.encodeCall(
                        ICrossDomainMessengerCalls.crossDomainMessengerCall, (multichainMessage)
                    ),
                    minGasLimit
                )
            )
        });

        return bridgeCalls;
    }
}

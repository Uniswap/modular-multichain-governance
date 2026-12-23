// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {Owned} from "lib/solmate/src/auth/Owned.sol";
import {IInbox} from "src/interfaces/bridges/IInbox.sol";
import {IEncoder} from "src/interfaces/modules/IEncoder.sol";
import {IArbitrumCalls} from "src/modules/arbitrum-orbit/IArbitrumCalls.sol";
import {Call} from "src/types/Call.sol";

/// @title Arbitrum Orbit Inbox Encoder
/// @notice Encodes messages for the Inbox bridge of Arbitrum Orbit chains.
contract InboxEncoder is Owned(msg.sender), IEncoder {
    /// @notice Logged when gas parameters are set.
    /// @param gasLimit New gas limit.
    /// @param maxFeePerGas New max fee per gas.
    /// @param maxSubmissionCost New max submission cost.
    event SetGasParameters(uint256 gasLimit, uint256 maxFeePerGas, uint256 maxSubmissionCost);

    /// @notice Logged when Arbitrum Orbit Inbox is set.
    /// @param chainId Arbitrum Orbit's chain Id.
    /// @param inbox Chain's Inbox.
    event SetInbox(uint256 indexed chainId, address indexed inbox);

    /// @notice Largest ticket, in bytes, that an Inbox on Ethereum takes.
    /// @dev The Inbox's `maxDataSize`, 90% of the 131,072 bytes Ethereum's nodes take in one
    ///      transaction. The Inbox reverts on a larger ticket. An Inbox set to take less still
    ///      reverts by itself.
    /// @dev A ticket is the Inbox's header, then the ticket's data, unpadded. The data is the
    ///      `arbitrumCall` to the Receiver Hub.
    ///
    ///      | part of ticket          |   bytes |
    ///      | ----------------------- | ------: |
    ///      | header                  |     288 |
    ///      | `arbitrumCall` selector |       4 |
    ///      | message offset          |      32 |
    ///      | message length          |      32 |
    ///      | max message size        | 117,600 |
    ///      | largest ticket          | 117,956 |
    ///
    uint256 public constant MAX_DATA_SIZE = 117_964;

    /// @dev Bytes of a ticket around the padded message: the header, the `arbitrumCall` selector,
    ///      and the offset and length of the message. See `MAX_DATA_SIZE`.
    uint256 internal constant TICKET_OVERHEAD = 356;

    /// @notice Governance-owned timelock.
    /// @dev For gas refunds.
    address public immutable TIMELOCK;

    /// @notice Gas limit.
    uint256 public gasLimit;

    /// @notice Max fee per gas.
    uint256 public maxFeePerGas;

    /// @notice Max submission cost.
    uint256 public maxSubmissionCost;

    /// @notice Maps chain Id's to Arbitrum Orbit Inboxes.
    mapping(uint256 chainId => address) public inboxes;

    constructor(address timelock) {
        TIMELOCK = timelock;
    }

    /// @notice Sets gas parameters.
    /// @param newGasLimit New gas limit.
    /// @param newMaxFeePerGas New max fee per gas.
    /// @param newMaxSubmissionCost New max submission cost.
    function setGasParameters(
        uint256 newGasLimit,
        uint256 newMaxFeePerGas,
        uint256 newMaxSubmissionCost
    ) external onlyOwner {
        gasLimit = newGasLimit;
        maxFeePerGas = newMaxFeePerGas;
        maxSubmissionCost = newMaxSubmissionCost;

        emit SetGasParameters(newGasLimit, newMaxFeePerGas, newMaxSubmissionCost);
    }

    /// @notice Sets Arbitrum Orbit for a given chainId.
    /// @param chainId Arbitrum Orbit's chain Id.
    /// @param inbox Arbitrum Orbit chain's Inbox.
    function setInbox(uint256 chainId, address inbox) external onlyOwner {
        inboxes[chainId] = inbox;

        emit SetInbox(chainId, inbox);
    }

    /// @notice Encodes a multichain message for an Arbitrum Orbit Inbox.
    /// @dev The Inbox is unique to each Arbitrum Orbit chain.
    /// @dev The value is the sum of all call values and the gas parameters.
    /// @dev The data is the message behind an `arbitrumCall` function selector.
    /// @dev The ticket the Inbox makes of the message MUST NOT be larger than `MAX_DATA_SIZE`.
    /// @param chainId Arbitrum Orbit chain the message targets.
    /// @param receiverHub Receiver Hub on the remote chain.
    /// @param value Sum of the values of the calls in the message.
    /// @param multichainMessage Encoded multichain message to send to the Arbitrum Orbit chain.
    /// @return Bridge call(s) for SenderHub to make.
    function encode(
        uint256 chainId,
        address receiverHub,
        uint256 value,
        bytes calldata multichainMessage
    ) public view returns (Call[] memory) {
        address inbox = inboxes[chainId];

        require(inbox != address(0x00), BridgeNotSet());

        // Round the message up to whole words, as the ticket's data pads it.
        // forge-lint: disable-next-line(divide-before-multiply)
        uint256 paddedLength = ((multichainMessage.length + 31) / 32) * 32;
        require(TICKET_OVERHEAD + paddedLength <= MAX_DATA_SIZE, MessageTooLarge());

        uint256 gasValue = (gasLimit * maxFeePerGas) + maxSubmissionCost;

        Call[] memory bridgeCalls = new Call[](1);

        bridgeCalls[0] = Call({
            target: inbox,
            value: value + gasValue,
            data: abi.encodeCall(
                IInbox.createRetryableTicket,
                (
                    receiverHub,
                    value,
                    maxSubmissionCost,
                    TIMELOCK,
                    TIMELOCK,
                    gasLimit,
                    maxFeePerGas,
                    abi.encodeCall(IArbitrumCalls.arbitrumCall, (multichainMessage))
                )
            )
        });

        return bridgeCalls;
    }
}

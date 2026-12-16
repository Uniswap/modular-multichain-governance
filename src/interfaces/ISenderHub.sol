// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {MultichainAction} from "src/types/MultichainAction.sol";

interface ISenderHub {
    /// @notice Thrown when an encoder is not set for the given chain Id.
    /// @param chainId The chain Id not matched.
    error EncoderNotSet(uint256 chainId);

    /// @notice Thrown when a receiver hub is not set for the given chain Id.
    /// @param chainId The chain Id not matched.
    error ReceiverHubNotSet(uint256 chainId);

    /// @notice Thrown when a bridge call fails.
    /// @param bridge Bridge that threw.
    /// @param revertData Data reverted.
    error CallFail(address bridge, bytes revertData);

    /// @notice Thrown when a message timeout is below `MIN_MESSAGE_TIMEOUT` or above 365 days.
    error InvalidMessageTimeout();

    /// @notice Thrown when the minimum message timeout is zero.
    error InvalidMinMessageTimeout();

    /// @notice Thrown when the owner does not accept the Ether withdrawn.
    error WithdrawFail();

    /// @notice Logged when encoder is set.
    /// @param chainId Chain the encoder targets.
    /// @param encoder Encoder module.
    event SetEncoder(uint256 indexed chainId, address indexed encoder);

    /// @notice Logged for each bridge call that sends a multichain message.
    /// @dev `encoder` is not indexed, since it is `encoders(chainId)` when the hub sent the
    ///      message. `messageHash` is not unique: identical messages share it.
    /// @param chainId Chain the message targets.
    /// @param bridge Bridge called (returned by `encoder`).
    /// @param messageHash Hash of the encoded `MultichainMessage`, which the `ReceiverHub` logs
    ///        when it receives the message.
    /// @param encoder Encoder module.
    event MultichainMessageSent(
        uint256 indexed chainId,
        address indexed bridge,
        bytes32 indexed messageHash,
        address encoder
    );

    /// @notice Logged when a receiver hub is set.
    /// @param chainId Chain where the `receiverHub` exists.
    /// @param receiverHub Receiver hub on the remote chain.
    event SetReceiverHub(uint256 indexed chainId, address indexed receiverHub);

    /// @notice Logged when the message timeout is set.
    /// @param messageTimeout Message timeout, in seconds.
    /// @param messageLifetimeZeroAt Value of `messageLifetimeZeroAt` the hub set with the timeout.
    event SetMessageTimeout(uint48 messageTimeout, uint48 messageLifetimeZeroAt);

    /// @notice Lowest message timeout the hub accepts, set at deployment.
    /// @return Minimum message timeout, in seconds.
    function MIN_MESSAGE_TIMEOUT() external view returns (uint48);

    /// @notice Shortest time after sending that a message stays executable.
    /// @dev `deadlineAt` gives a message at least this long. A message sent while a decrease to the
    ///      timeout takes effect gets longer. See `messageLifetimeZeroAt`.
    /// @return Message timeout, in seconds.
    function messageTimeout() external view returns (uint48);

    /// @notice Value that makes a decrease to the timeout take effect gradually.
    /// @dev `deadlineAt(t)` returns the later of `t + messageTimeout` and
    ///      `(t + 3 * messageLifetimeZeroAt) / 4`. The second value rises a quarter of a second
    ///      for each second of send time, so after a decrease, lifetimes shrink by 3/4 of a second
    ///      per second until they reach the new timeout. That keeps a message sent after a
    ///      decrease from getting an earlier deadline than one sent before it.
    ///
    ///      When the owner changes the timeout, the hub sets this value so that, at that moment,
    ///      the second value equals the deadline a message would have gotten before the change.
    ///      The name says what the value is: the time at which the second value would give a
    ///      message no time left.
    ///
    ///      For example, if the owner decreases the timeout from 30 days to 14 days on day 0, this
    ///      value is day 40. A message sent on day 4 gets day 31, and from day 21 and 8 hours on
    ///      every message gets 14 days.
    /// @return Timestamp, in seconds.
    function messageLifetimeZeroAt() external view returns (uint48);

    /// @notice Gives the deadline a message sent at `sendTime` gets, if the owner does not change
    ///         the timeout before then.
    /// @dev Returns the later of `sendTime + messageTimeout` and
    ///      `(sendTime + 3 * messageLifetimeZeroAt) / 4`. `sendMultichainActions` calls this with
    ///      `block.timestamp`.
    /// @param sendTime Timestamp the message is sent at.
    /// @return Deadline, as a timestamp.
    function deadlineAt(uint256 sendTime) external view returns (uint256);

    /// @notice Maps chain Id's to encoder modules.
    /// @param chainId Chain the encoder targets.
    /// @return Encoder module.
    function encoders(uint256 chainId) external view returns (address);

    /// @notice Maps chain Id's to receiver hubs
    /// @param chainId Chain where the `receiverHub` exists.
    /// @return Receiver Hub.
    function receiverHubs(uint256 chainId) external view returns (address);

    /// @notice Sets encoder to chain Id.
    /// @param chainId Chain Id.
    /// @param encoder Encoder module.
    function setEncoder(uint256 chainId, address encoder) external;

    /// @notice Sets receiver hub to chain Id.
    /// @param chainId Chain Id.
    /// @param receiverHub Receiver hub.
    function setReceiverHub(uint256 chainId, address receiverHub) external;

    /// @notice Sets the message timeout for messages sent from then on, and sets
    ///         `messageLifetimeZeroAt` so no later message gets an earlier deadline.
    /// @dev Reverts with `InvalidMessageTimeout` if `newMessageTimeout` is below
    ///      `MIN_MESSAGE_TIMEOUT` or above 365 days.
    /// @param newMessageTimeout Message timeout, in seconds.
    function setMessageTimeout(uint48 newMessageTimeout) external;

    /// @notice Sends the Ether balance to the owner.
    /// @dev The balance is what earlier sends were paid in excess of what their bridge calls spent.
    function withdraw() external;

    /// @notice Sends an array of multichain actions.
    /// @param actions Multichain actions.
    function sendMultichainActions(MultichainAction[] calldata actions) external payable;
}

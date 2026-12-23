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
    ///      message. Every message has a different `messageHash`, including one from another
    ///      SenderHub. The bridge calls of one message share it.
    /// @param chainId Chain the message targets.
    /// @param bridge Bridge called (returned by `encoder`).
    /// @param messageHash Hash of the encoded multichain message, which the `ReceiverHub` logs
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
    event SetMessageTimeout(uint256 messageTimeout);

    /// @notice Lowest message timeout the hub accepts, set at deployment.
    /// @return Minimum message timeout, in seconds.
    function MIN_MESSAGE_TIMEOUT() external view returns (uint256);

    /// @notice Time after sending that a message stays executable.
    /// @dev Each message's deadline is the timestamp it was sent at plus the timeout at that time.
    /// @return Message timeout, in seconds.
    function messageTimeout() external view returns (uint256);

    /// @notice Message ID the hub gives the next message it sends.
    /// @dev The hub gives each message one ID, however many bridge calls send it and whichever chain
    ///      it targets. No other message has the same ID, including one from another SenderHub. IDs
    ///      do not order messages.
    /// @return Next message ID.
    function nextMessageId() external view returns (uint256);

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

    /// @notice Sets the message timeout for messages sent from then on.
    /// @dev Reverts with `InvalidMessageTimeout` if `newMessageTimeout` is below
    ///      `MIN_MESSAGE_TIMEOUT` or above 365 days.
    /// @param newMessageTimeout Message timeout, in seconds.
    function setMessageTimeout(uint256 newMessageTimeout) external;

    /// @notice Sends the Ether balance to the owner.
    /// @dev The balance is what earlier sends were paid in excess of what their bridge calls spent.
    function withdraw() external;

    /// @notice Sends an array of multichain actions.
    /// @param actions Multichain actions.
    function sendMultichainActions(MultichainAction[] calldata actions) external payable;
}

// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

interface IReceiverHub {
    /// @notice Thrown when a decoder is not set for the given selector.
    /// @param selector The selector not matched.
    error NoDecoderForSelector(bytes4 selector);

    /// @notice Thrown when a call fails.
    /// @param target Target contract that threw.
    /// @param revertData Data reverted.
    error CallFail(address target, bytes revertData);

    /// @notice Thrown when a message targets another chain.
    /// @param chainId Chain Id the message targets.
    error NotToThisChain(uint256 chainId);

    /// @notice Thrown when a message targets another Receiver Hub.
    /// @param receiverHub Receiver Hub the message targets.
    error NotToReceiverHub(address receiverHub);

    /// @notice Thrown when the recipient does not accept the native asset withdrawn.
    error WithdrawFail();

    /// @notice Its selector is emitted as the `MultichainMessageReceived.disposition` topic when
    ///         the hub receives the message after its deadline and makes no calls.
    /// @dev Not thrown.
    error Expired();

    /// @notice Its selector is emitted as the `MultichainMessageReceived.disposition` topic when
    ///         the hub doesn't make the calls because the decoder returned false for `ready`.
    /// @dev Not thrown.
    error Pending();

    /// @notice Its selector is emitted as the `MultichainMessageReceived.disposition` topic when
    ///         the hub receives a message whose deadline is earlier than
    ///         `latestCallsMadeDeadline`, and makes no calls.
    /// @dev Not thrown. The `SenderHub` gives a message sent in a later block a later deadline,
    ///      so such a message was sent before one whose calls the hub has made.
    error Stale();

    /// @notice Logged when a decoder is set.
    /// @dev When `decoder` is the zero address, the selector becomes un-set.
    /// @param selector Four byte selector used to dispatch the decoder.
    /// @param decoder Decoder module to decode incoming messages matching the selector.
    event SetDecoder(bytes4 indexed selector, address indexed decoder);

    /// @notice Logged when an interface ID is supported.
    /// @param interfaceId Interface ID to set.
    /// @param support True if the interface is supported.
    event SetSupportsInterface(bytes4 indexed interfaceId, bool support);

    /// @notice Logged when a multichain message is received.
    /// @dev `decoder` is not indexed, since it is `decoders(selector)` when the hub dispatched
    ///      the message. The `caller` MAY NOT be a bridge.
    /// @param selector Calldata selector, which dispatches the `decoder`.
    /// @param messageHash Hash of the encoded `MultichainMessage`, which the `SenderHub` logged
    ///        when it sent the message.
    /// @param disposition Result of the message. `CallsMade.selector` if the hub made the calls,
    ///        `Expired.selector` if the message was past its deadline, `Stale.selector` if its
    ///        deadline was earlier than `latestCallsMadeDeadline`, `Pending.selector` if neither
    ///        but the decoder returned `ready` false.
    /// @param caller Caller, which may be a bridge contract or a relayer account.
    /// @param decoder Decoder module used to decode the message.
    event MultichainMessageReceived(
        bytes4 indexed selector,
        bytes32 indexed messageHash,
        bytes32 indexed disposition,
        address caller,
        address decoder
    );

    /// @notice Emitted as the `MultichainMessageReceived.disposition` topic when the hub made the
    ///         calls.
    /// @dev Not emitted as its own event.
    event CallsMade();

    /// @notice Maps selectors to decoder modules.
    /// @param selector Selector to use in dispatching.
    /// @return Decoder module.
    function decoders(bytes4 selector) external view returns (address);

    /// @notice Latest deadline of a message whose calls the hub has made.
    /// @dev The hub makes no calls for a message with an earlier deadline, and logs it `Stale`.
    /// @return Deadline, as a timestamp.
    function latestCallsMadeDeadline() external view returns (uint256);

    /// @notice Returns whether an interface is supported.
    /// @param interfaceId Interface ID to set.
    /// @return True if the interface is supported.
    function supportsInterface(bytes4 interfaceId) external view returns (bool);

    /// @notice Sets the selector-decoder pair.
    /// @param selector Selector to use in dispatching.
    /// @param decoder Decoder module to be dispatched.
    function setDecoder(bytes4 selector, address decoder) external;

    /// @notice Sets whether an interface is supported.
    /// @param interfaceId Interface ID to set.
    /// @param support True if the interface is supported.
    function setSupportsInterface(bytes4 interfaceId, bool support) external;

    /// @notice Sends the hub's whole balance of this chain's native asset to `recipient`.
    /// @param recipient Account that receives the balance.
    function withdraw(address recipient) external;

    /// @notice Captures bridge messages and dispatches a decoder.
    fallback() external payable;

    /// @dev Does nothing, Solidity compiler throws a warning if this doesn't exist.
    receive() external payable;
}

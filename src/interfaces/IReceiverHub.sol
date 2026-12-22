// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

interface IReceiverHub {
    /// @notice What the hub did with a message it received.
    /// @param CallsMade The hub made every call.
    /// @param Expired The hub made no call, as the message was past its deadline.
    /// @param Pending The hub made no call, as the decoder returned `ready` false.
    /// @param AlreadyConsumed The hub made no call, as the message was already consumed.
    enum Disposition {
        CallsMade,
        Expired,
        Pending,
        AlreadyConsumed
    }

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
    /// @param disposition What the hub did with the message.
    /// @param caller Caller, which may be a bridge contract or a relayer account.
    /// @param decoder Decoder module used to decode the message.
    event MultichainMessageReceived(
        bytes4 indexed selector,
        bytes32 indexed messageHash,
        Disposition indexed disposition,
        address caller,
        address decoder
    );

    /// @notice Maps selectors to decoder modules.
    /// @param selector Selector to use in dispatching.
    /// @return Decoder module.
    function decoders(bytes4 selector) external view returns (address);

    /// @notice Returns whether an interface is supported.
    /// @param interfaceId Interface ID to set.
    /// @return True if the interface is supported.
    function supportsInterface(bytes4 interfaceId) external view returns (bool);

    /// @notice Returns whether the hub has consumed a message, i.e. by making its calls
    /// @dev The hub makes the calls of each message at most once, whichever bridges and decoders
    ///      deliver it.
    /// @param messageHash Hash of the encoded `MultichainMessage`.
    /// @return True if the message is consumed.
    function consumed(bytes32 messageHash) external view returns (bool);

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

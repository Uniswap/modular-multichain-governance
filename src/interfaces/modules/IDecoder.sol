// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

interface IDecoder {
    /// @notice Thrown when the caller of the decoder is not the Receiver Hub.
    error CallerNotReceiverHub();

    /// @notice Thrown when the account that called the Receiver Hub is not the expected one.
    error InvalidReceiverHubCaller();

    /// @notice Thrown when the origin-side sender of the message is not the Sender Hub.
    error NotFromSenderHub();

    /// @notice Thrown when the payload is shorter than a function selector.
    error CalldataTooShort();

    /// @notice Thrown when the payload's selector does not match the module's.
    error InvalidSelector();

    /// @notice Decodes a bridge call into the message SenderHub sent, and says whether the
    ///         Receiver Hub makes its calls now.
    /// @dev We provide the ReceiverHub's calldata as an argument to this function rather than
    ///      forward the calldata directly to ensure decoders all have the same interface. A decoder
    ///      MUST revert on a message it does not accept, and MUST return the whole message whether
    ///      `ready` is true or false.
    /// @param caller The address that called the ReceiverHub.
    /// @param data The full calldata received by the ReceiverHub.
    /// @return multichainMessage Encoded `MultichainMessage`, as SenderHub sent it.
    /// @return ready True if the decoder lets the Receiver Hub make the calls now, which it does
    ///         unless the message is past its deadline. False if the decoder accepts the message
    ///         but its calls wait for a later call to the Receiver Hub. The Receiver Hub then logs
    ///         the delivery as `Pending`, or as `Expired` if the message is past its deadline.
    function decode(address caller, bytes calldata data)
        external
        returns (bytes memory multichainMessage, bool ready);
}

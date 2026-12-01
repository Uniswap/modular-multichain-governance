// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

/// @notice Subset of the deployed CCIP CommitteeVerifier 2.0.0 used by the fork tests. It accepts
///         a message once enough of the signers configured for the message's source chain have
///         signed it.
interface ICCIPCommitteeVerifier {
    /// @dev Signers of the messages from one source chain.
    /// @param sourceChainSelector CCIP chain selector of the source chain.
    /// @param threshold Number of signatures a message needs.
    /// @param signers Accounts whose signatures count.
    struct SignatureConfig {
        uint64 sourceChainSelector;
        uint8 threshold;
        address[] signers;
    }

    /// @notice Thrown when an attestation holds fewer signatures than the threshold.
    error WrongNumberOfSignatures();

    /// @notice Thrown when a signature is not by one of the signers.
    error UnauthorizedSigner();

    /// @notice Owner of the verifier, who alone sets the signers.
    function owner() external view returns (address);

    /// @notice Tag every attestation for this verifier starts with, part of what is signed.
    function versionTag() external view returns (bytes4);

    /// @notice Signers and threshold for the messages from a source chain.
    function getSignatureConfig(uint64 sourceChainSelector)
        external
        view
        returns (address[] memory signers, uint8 threshold);

    /// @notice Replaces the signers of source chains. A replaced set of signers is void at once.
    function applySignatureConfigs(
        uint64[] calldata sourceChainSelectorsToRemove,
        SignatureConfig[] calldata signatureConfigs
    ) external;
}

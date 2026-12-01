// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

/// @notice Subset of the deployed CCIP VersionedVerifierResolver 2.0.0 used by the fork tests.
///         Ramps and messages name a verifier by its resolver, which holds the verifier contract
///         for each version.
interface ICCIPVerifierResolver {
    /// @dev Verifier contract of one version.
    struct InboundImplementation {
        bytes4 version;
        address verifier;
    }

    /// @notice Verifier contract that checks an attestation on the destination chain, picked by
    ///         the version tag the attestation starts with. Zero if there is none.
    function getInboundImplementation(bytes calldata verifierResults)
        external
        view
        returns (address);

    /// @notice Verifier contracts of every version the resolver knows.
    function getAllInboundImplementations() external view returns (InboundImplementation[] memory);
}

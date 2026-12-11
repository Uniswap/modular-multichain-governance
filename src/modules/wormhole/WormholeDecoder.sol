// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {IWormhole, VerifiableMessage} from "src/interfaces/bridges/IWormhole.sol";
import {IDecoder} from "src/interfaces/modules/IDecoder.sol";
import {IWormholeCalls} from "src/modules/wormhole/IWormholeCalls.sol";
import {WormholeError} from "src/modules/wormhole/WormholeError.sol";

/// @title Wormhole Decoder
/// @notice Decodes Wormhole "Verifiable Message" messages.
contract WormholeDecoder is IDecoder {
    /// @notice Wormhole-defined chain Id for Ethereum.
    uint16 constant ETH_WORMHOLE_CHAIN_ID = 2;

    /// @notice Message timeout.
    uint256 constant MSG_TIMEOUT = 14 days;

    /// @notice Sender Hub on Ethereum.
    address public immutable SENDER_HUB;

    /// @notice Receiver Hub on local chain.
    address public immutable RECEIVER_HUB;

    /// @notice Wormhole core on local chain.
    address public immutable WORMHOLE;

    /// @notice Maps Verifiable Message hashes to whether they have been consumed on this chain.
    /// @dev The Wormhole core computes the hash over the message body, which includes the emitter
    ///      and its sequence number, so every published message has a distinct hash. The guardian
    ///      signatures are not part of the hash, so re-signing a message does not change it.
    /// @dev Messages may be relayed in any order.
    mapping(bytes32 hash => bool) public consumed;

    constructor(address senderHub, address receiverHub, address wormhole) {
        SENDER_HUB = senderHub;
        RECEIVER_HUB = receiverHub;
        WORMHOLE = wormhole;
    }

    /// @notice Decodes a custom-encoded message containing the encoded Wormhole Verifiable Mesasge.
    /// @dev Anyone can relay a message.
    /// @dev Verification and message format is checked by Wormhole core.
    /// @dev `vm.emitterChainId` refers to the Wormhole-defined "chainId" system, which is separate
    ///      from the EIP-155 chain Id. The `receiverChainId` refers to the EIP-155 chain Id.
    /// @dev Each hash is consumed at most once, so a Verifiable Message cannot be replayed.
    /// @param data Encoded `wormholeCall` function.
    /// @return Encoded `MultichainMessage`, as SenderHub sent it.
    function decode(address, bytes calldata data) public returns (bytes memory) {
        require(msg.sender == RECEIVER_HUB, CallerNotReceiverHub());
        require(data.length >= 4, CalldataTooShort());

        bytes4 selector = bytes4(data[:4]);
        require(selector == IWormholeCalls.wormholeCall.selector, InvalidSelector());

        bytes calldata encodedWormholeMessage = data[4:];
        bytes memory wormholeMessage = abi.decode(encodedWormholeMessage, (bytes));

        (VerifiableMessage memory vm, bool valid, string memory reason) =
            IWormhole(WORMHOLE).parseAndVerifyVM(wormholeMessage);

        require(valid, WormholeError.ParseVerifyVM(reason));
        require(SENDER_HUB == address(uint160(uint256(vm.emitterAddress))), NotFromSenderHub());
        require(vm.emitterChainId == ETH_WORMHOLE_CHAIN_ID, WormholeError.NotFromEthereum());
        require(vm.timestamp + MSG_TIMEOUT >= block.timestamp, WormholeError.Expired());

        (uint256 receiverChainId, bytes memory multichainMessage) =
            abi.decode(vm.payload, (uint256, bytes));
        require(receiverChainId == block.chainid, WormholeError.NotToThisChain());
        require(!consumed[vm.hash], WormholeError.AlreadyConsumed());

        consumed[vm.hash] = true;

        return multichainMessage;
    }
}

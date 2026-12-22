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

    /// @notice Sender Hub on Ethereum.
    address public immutable SENDER_HUB;

    /// @notice Receiver Hub on local chain.
    address public immutable RECEIVER_HUB;

    /// @notice Wormhole core on local chain.
    address public immutable WORMHOLE;

    constructor(address senderHub, address receiverHub, address wormhole) {
        SENDER_HUB = senderHub;
        RECEIVER_HUB = receiverHub;
        WORMHOLE = wormhole;
    }

    /// @notice Decodes a custom-encoded message containing the encoded Wormhole Verifiable Message.
    /// @dev Anyone can relay a message.
    /// @dev Verification and message format is checked by Wormhole core.
    /// @dev `vm.emitterChainId` refers to the Wormhole-defined "chainId" system, which is separate
    ///      from the EIP-155 chain Id. The Receiver Hub checks the chain the message targets.
    /// @dev Messages may be relayed in any order, and more than once. The Receiver Hub makes the
    ///      calls of each message at most once.
    /// @param data Encoded `wormholeCall` function.
    /// @return Encoded `MultichainMessage`, as SenderHub sent it.
    /// @return Always true, so the Receiver Hub never logs a message from this decoder as
    ///         `Pending`.
    function decode(address, bytes calldata data) public view returns (bytes memory, bool) {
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

        return (vm.payload, true);
    }
}

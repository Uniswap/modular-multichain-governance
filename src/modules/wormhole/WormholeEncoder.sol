// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {IWormhole} from "src/interfaces/bridges/IWormhole.sol";
import {IEncoder} from "src/interfaces/modules/IEncoder.sol";
import {Call} from "src/types/Call.sol";

/// @title Wormhole Encoder
/// @notice Encodes messages for the Wormhole bridge.
/// @dev While Wormhole defines their own custom chain Id's, we can avoid this complication by
///      simply encoding the target chain's EIP-155 chain Id into the payload to be checked on the
///      remote chain's Decoder module.
/// @dev Replay protection lives entirely in the Decoder, which consumes the hash of each Verifiable
///      Message, so this contract holds no state.
contract WormholeEncoder is IEncoder {
    /// @notice Wormhole-defined "Consistency Level".
    /// @dev We set to `1`, which means "Finalized on Ethereum".
    uint8 public constant CONSISTENCY_LEVEL = 1;

    /// @notice Wormhole core on Ethereum.
    address public immutable WORMHOLE;

    constructor(address wormhole) {
        WORMHOLE = wormhole;
    }

    /// @notice Encodes a multichain message for the Wormhole core.
    /// @dev The local Wormhole core is the same for all remote networks.
    /// @dev The payload contains the chain Id and the message.
    /// @dev The receiver hub argument is ignored since a published Wormhole message is not addressed
    ///      to anyone.
    /// @param chainId Chain the message targets.
    /// @param value Sum of the values of the calls in the message. MUST be zero.
    /// @param multichainMessage Encoded `MultichainMessage` for the remote Receiver Hub.
    /// @return Bridge call(s) for SenderHub to make.
    function encode(uint256 chainId, address, uint256 value, bytes calldata multichainMessage)
        public
        view
        returns (Call[] memory)
    {
        uint256 messageFee = IWormhole(WORMHOLE).messageFee();

        require(value == 0, InvalidCallValue());

        Call[] memory bridgeCalls = new Call[](1);

        bridgeCalls[0] = Call({
            target: WORMHOLE,
            value: messageFee,
            data: abi.encodeCall(
                IWormhole.publishMessage,
                (0, abi.encode(chainId, multichainMessage), CONSISTENCY_LEVEL)
            )
        });

        return bridgeCalls;
    }
}

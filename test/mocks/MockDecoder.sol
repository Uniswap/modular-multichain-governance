// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {IDecoder} from "src/interfaces/modules/IDecoder.sol";
import {Call} from "src/types/Call.sol";
import {MultichainAction} from "src/types/MultichainAction.sol";
import {MultichainMessage} from "src/types/MultichainMessage.sol";

contract MockDecoder is IDecoder {
    bytes internal _returnMultichainMessage;
    bytes internal _returnCalls;
    bool internal _returnsCalls;
    bool internal _ready;

    bool public shouldRevert;
    bytes public revertData;

    uint256 public decodeCount;
    address public lastCaller;
    bytes public lastData;

    constructor() {
        _returnCalls = abi.encode(new Call[](0));
        _returnsCalls = true;
        _ready = true;
    }

    /// @notice Returns `ready` from every later `decode`.
    function setReady(bool ready) external {
        _ready = ready;
    }

    /// @notice Returns `multichainMessage` unchanged from every later `decode`.
    function setReturnMultichainMessage(bytes memory multichainMessage) external {
        _returnMultichainMessage = multichainMessage;
        _returnsCalls = false;
    }

    /// @notice Returns a `MultichainMessage` carrying `calls` from every later `decode`, bound to
    ///         this chain and to the caller of `decode`.
    function setReturnCalls(Call[] memory calls) external {
        _returnCalls = abi.encode(calls);
        _returnsCalls = true;
    }

    function setRevert(bool revert_, bytes memory data) external {
        shouldRevert = revert_;
        revertData = data;
    }

    function decode(address caller, bytes calldata data) external returns (bytes memory, bool) {
        if (shouldRevert) {
            bytes memory rd = revertData;
            if (rd.length == 0) revert();
            assembly {
                revert(add(rd, 0x20), mload(rd))
            }
        }

        decodeCount += 1;
        lastCaller = caller;
        lastData = data;

        if (!_returnsCalls) return (_returnMultichainMessage, _ready);

        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: msg.sender,
                deadline: type(uint256).max,
                action: MultichainAction({
                    chainId: block.chainid, calls: abi.decode(_returnCalls, (Call[]))
                })
            })
        );

        return (multichainMessage, _ready);
    }
}

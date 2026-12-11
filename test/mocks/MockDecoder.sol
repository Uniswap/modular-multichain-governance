// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {IDecoder} from "src/interfaces/modules/IDecoder.sol";
import {Call} from "src/types/Call.sol";
import {MultichainMessage} from "src/types/MultichainMessage.sol";

contract MockDecoder is IDecoder {
    bytes internal _returnMultichainMessage;

    bool public shouldRevert;
    bytes public revertData;

    uint256 public decodeCount;
    address public lastCaller;
    bytes public lastData;

    constructor() {
        _returnMultichainMessage = abi.encode(MultichainMessage({calls: new Call[](0)}));
    }

    function setReturnMultichainMessage(bytes memory multichainMessage) external {
        _returnMultichainMessage = multichainMessage;
    }

    /// @notice Returns a `MultichainMessage` carrying `calls` from every later `decode`.
    function setReturnCalls(Call[] memory calls) external {
        _returnMultichainMessage = abi.encode(MultichainMessage({calls: calls}));
    }

    function setRevert(bool revert_, bytes memory data) external {
        shouldRevert = revert_;
        revertData = data;
    }

    function decode(address caller, bytes calldata data) external returns (bytes memory) {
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

        return _returnMultichainMessage;
    }
}

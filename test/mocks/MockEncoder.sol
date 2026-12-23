// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {IEncoder} from "src/interfaces/modules/IEncoder.sol";
import {Call} from "src/types/Call.sol";

contract MockEncoder is IEncoder {
    Call[] internal _returnCalls;

    bool public shouldRevert;
    bytes public revertData;

    address public reenterTarget;
    bytes public reenterData;

    uint256 public encodeCount;
    uint256 public lastChainId;
    address public lastReceiverHub;
    uint256 public lastValue;
    bytes public lastMultichainMessage;

    function setReturnCalls(Call[] memory calls) external {
        delete _returnCalls;
        for (uint256 i; i < calls.length; i++) {
            _returnCalls.push(
                Call({target: calls[i].target, value: calls[i].value, data: calls[i].data})
            );
        }
    }

    function setRevert(bool revert_, bytes memory data) external {
        shouldRevert = revert_;
        revertData = data;
    }

    /// @notice Calls `target` with `data` from the next `encode`, once.
    function setReenter(address target, bytes memory data) external {
        reenterTarget = target;
        reenterData = data;
    }

    function returnCalls() external view returns (Call[] memory) {
        return _returnCalls;
    }

    function encode(
        uint256 chainId,
        address receiverHub,
        uint256 value,
        bytes calldata multichainMessage
    ) external returns (Call[] memory) {
        if (shouldRevert) {
            bytes memory data = revertData;
            if (data.length == 0) revert();
            assembly {
                revert(add(data, 0x20), mload(data))
            }
        }

        encodeCount += 1;
        lastChainId = chainId;
        lastReceiverHub = receiverHub;
        lastValue = value;
        lastMultichainMessage = multichainMessage;

        address target = reenterTarget;
        if (target != address(0x00)) {
            reenterTarget = address(0x00);
            (bool success,) = target.call(reenterData);
            require(success);
        }

        return _returnCalls;
    }
}

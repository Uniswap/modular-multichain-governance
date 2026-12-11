// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {Test} from "lib/forge-std/src/Test.sol";
import {IWormhole} from "src/interfaces/bridges/IWormhole.sol";
import {IEncoder} from "src/interfaces/modules/IEncoder.sol";
import {WormholeEncoder} from "src/modules/wormhole/WormholeEncoder.sol";
import {Call} from "src/types/Call.sol";
import {MultichainAction} from "src/types/MultichainAction.sol";
import {MockWormhole} from "test/mocks/MockWormhole.sol";

contract WormholeEncoderFuzzTest is Test {
    function testFuzzEncode(
        address receiverHub,
        uint256 chainId,
        uint256 messageFee,
        uint256 callCount
    ) public {
        messageFee = bound(messageFee, 0, 100 ether);
        callCount = bound(callCount, 0, 8);

        MockWormhole wormhole = new MockWormhole();
        wormhole.setMessageFee(messageFee);

        WormholeEncoder encoder = new WormholeEncoder(address(wormhole));

        MultichainAction memory action;
        action.chainId = chainId;
        action.calls = new Call[](callCount);

        for (uint256 i; i < callCount; i++) {
            action.calls[i] = Call({target: vm.addr(i + 1), value: 0, data: abi.encode(i)});
        }

        Call[] memory bridgeCalls = encoder.encode(receiverHub, action);

        assertEq(bridgeCalls.length, 1);
        assertEq(bridgeCalls[0].target, address(wormhole));
        assertEq(bridgeCalls[0].value, messageFee);
        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(
                IWormhole.publishMessage, (uint32(0), abi.encode(chainId, action.calls), uint8(1))
            )
        );
    }

    function testFuzzEncodeDeterministic(
        address receiverHub,
        address otherReceiverHub,
        uint256 chainId,
        uint256 callCount
    ) public {
        callCount = bound(callCount, 0, 8);

        MockWormhole wormhole = new MockWormhole();
        WormholeEncoder encoder = new WormholeEncoder(address(wormhole));

        MultichainAction memory action;
        action.chainId = chainId;
        action.calls = new Call[](callCount);

        for (uint256 i; i < callCount; i++) {
            action.calls[i] = Call({target: vm.addr(i + 1), value: 0, data: abi.encode(i)});
        }

        Call[] memory firstBridgeCalls = encoder.encode(receiverHub, action);

        Call[] memory secondBridgeCalls = encoder.encode(otherReceiverHub, action);

        assertEq(abi.encode(firstBridgeCalls), abi.encode(secondBridgeCalls));
    }

    function testFuzzEncodeInvalidCallValue(
        address receiverHub,
        uint256 chainId,
        uint256 callCount,
        uint256 badIndex,
        uint256 badValue
    ) public {
        callCount = bound(callCount, 1, 8);
        badIndex = bound(badIndex, 0, callCount - 1);
        badValue = bound(badValue, 1, type(uint256).max);

        MockWormhole wormhole = new MockWormhole();

        WormholeEncoder encoder = new WormholeEncoder(address(wormhole));

        MultichainAction memory action;
        action.chainId = chainId;
        action.calls = new Call[](callCount);
        for (uint256 i; i < callCount; i++) {
            action.calls[i] = Call({
                target: vm.addr(i + 1), value: i == badIndex ? badValue : 0, data: abi.encode(i)
            });
        }

        vm.expectRevert(IEncoder.InvalidCallValue.selector);
        encoder.encode(receiverHub, action);
    }

    function testFuzzEncodeAnyCaller(
        address caller,
        address receiverHub,
        uint256 chainId,
        uint256 messageFee,
        uint256 callCount
    ) public {
        vm.assume(caller != VM_ADDRESS);

        messageFee = bound(messageFee, 0, 100 ether);
        callCount = bound(callCount, 0, 8);

        MockWormhole wormhole = new MockWormhole();
        wormhole.setMessageFee(messageFee);

        WormholeEncoder encoder = new WormholeEncoder(address(wormhole));

        MultichainAction memory action;
        action.chainId = chainId;
        action.calls = new Call[](callCount);

        for (uint256 i; i < callCount; i++) {
            action.calls[i] = Call({target: vm.addr(i + 1), value: 0, data: abi.encode(i)});
        }

        Call[] memory expectedBridgeCalls = encoder.encode(receiverHub, action);

        vm.prank(caller);
        Call[] memory bridgeCalls = encoder.encode(receiverHub, action);

        assertEq(abi.encode(bridgeCalls), abi.encode(expectedBridgeCalls));
    }
}

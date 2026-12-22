// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {Test} from "lib/forge-std/src/Test.sol";
import {IWormhole} from "src/interfaces/bridges/IWormhole.sol";
import {IEncoder} from "src/interfaces/modules/IEncoder.sol";
import {WormholeEncoder} from "src/modules/wormhole/WormholeEncoder.sol";
import {Call} from "src/types/Call.sol";
import {MultichainAction} from "src/types/MultichainAction.sol";
import {MultichainMessage} from "src/types/MultichainMessage.sol";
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

        Call[] memory calls = new Call[](callCount);

        for (uint256 i; i < callCount; i++) {
            calls[i] = Call({target: vm.addr(i + 1), value: 0, data: abi.encode(i)});
        }

        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: receiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: chainId, calls: calls})
            })
        );

        Call[] memory bridgeCalls = encoder.encode(chainId, receiverHub, 0, multichainMessage);

        assertEq(bridgeCalls.length, 1);
        assertEq(bridgeCalls[0].target, address(wormhole));
        assertEq(bridgeCalls[0].value, messageFee);
        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(IWormhole.publishMessage, (uint32(0), multichainMessage, uint8(1)))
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

        Call[] memory calls = new Call[](callCount);

        for (uint256 i; i < callCount; i++) {
            calls[i] = Call({target: vm.addr(i + 1), value: 0, data: abi.encode(i)});
        }

        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: receiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: chainId, calls: calls})
            })
        );

        Call[] memory firstBridgeCalls = encoder.encode(chainId, receiverHub, 0, multichainMessage);

        Call[] memory secondBridgeCalls =
            encoder.encode(chainId, otherReceiverHub, 0, multichainMessage);

        assertEq(abi.encode(firstBridgeCalls), abi.encode(secondBridgeCalls));
    }

    function testFuzzEncodeInvalidCallValue(
        address receiverHub,
        uint256 chainId,
        uint256 value,
        bytes calldata multichainMessage
    ) public {
        value = bound(value, 1, type(uint256).max);

        MockWormhole wormhole = new MockWormhole();

        WormholeEncoder encoder = new WormholeEncoder(address(wormhole));

        vm.expectRevert(IEncoder.InvalidCallValue.selector);
        encoder.encode(chainId, receiverHub, value, multichainMessage);
    }

    function testFuzzEncodeCarriesMessageVerbatim(
        address receiverHub,
        uint256 chainId,
        uint256 messageFee,
        bytes calldata multichainMessage
    ) public {
        messageFee = bound(messageFee, 0, 100 ether);

        MockWormhole wormhole = new MockWormhole();
        wormhole.setMessageFee(messageFee);

        WormholeEncoder encoder = new WormholeEncoder(address(wormhole));

        Call[] memory bridgeCalls = encoder.encode(chainId, receiverHub, 0, multichainMessage);

        assertEq(bridgeCalls.length, 1);
        assertEq(bridgeCalls[0].target, address(wormhole));
        assertEq(bridgeCalls[0].value, messageFee);
        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(IWormhole.publishMessage, (uint32(0), multichainMessage, uint8(1)))
        );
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

        Call[] memory calls = new Call[](callCount);

        for (uint256 i; i < callCount; i++) {
            calls[i] = Call({target: vm.addr(i + 1), value: 0, data: abi.encode(i)});
        }

        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: receiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: chainId, calls: calls})
            })
        );

        Call[] memory expectedBridgeCalls =
            encoder.encode(chainId, receiverHub, 0, multichainMessage);

        vm.prank(caller);
        Call[] memory bridgeCalls = encoder.encode(chainId, receiverHub, 0, multichainMessage);

        assertEq(abi.encode(bridgeCalls), abi.encode(expectedBridgeCalls));
    }
}

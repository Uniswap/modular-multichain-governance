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

contract WormholeEncoderTest is Test {
    WormholeEncoder internal encoder;
    MockWormhole internal wormhole;

    address internal bob = vm.addr(2);
    address internal senderHub = vm.addr(3);
    address internal receiverHub = vm.addr(4);
    address internal otherReceiverHub = vm.addr(5);
    address internal wormholeEoa = vm.addr(6);
    address internal callTargetA = vm.addr(7);
    address internal callTargetB = vm.addr(8);
    address internal callTargetC = vm.addr(9);

    uint256 internal constant CHAIN_ID = 8453;

    uint32 internal constant WORMHOLE_NONCE_FIELD = 0;
    uint8 internal constant CONSISTENCY_LEVEL = 1;

    uint256 internal constant MESSAGE_FEE = 0.01 ether;

    uint256 internal constant FIRST_VALUE = 1 ether;

    bytes internal constant FIRST_DATA = hex"01";
    bytes internal constant SECOND_DATA = hex"0202";
    bytes internal constant CALL_DATA = hex"dead";

    function setUp() public {
        wormhole = new MockWormhole();
        encoder = new WormholeEncoder(address(wormhole));
    }

    function testConstructor() public {
        WormholeEncoder fresh = new WormholeEncoder(address(wormhole));

        assertEq(fresh.WORMHOLE(), address(wormhole));
        assertEq(fresh.CONSISTENCY_LEVEL(), CONSISTENCY_LEVEL);

        (bool success, bytes memory returnData) =
            address(fresh).call(abi.encodeWithSignature("owner()"));

        assertFalse(success);
        assertEq(returnData.length, 0);
    }

    function testEncode() public {
        wormhole.setMessageFee(MESSAGE_FEE);

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: callTargetA, value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: receiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: CHAIN_ID, calls: calls})
            })
        );

        Call[] memory bridgeCalls = encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);

        assertEq(bridgeCalls.length, 1);
        assertEq(bridgeCalls[0].target, address(wormhole));
        assertEq(bridgeCalls[0].value, MESSAGE_FEE);
        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(
                IWormhole.publishMessage,
                (WORMHOLE_NONCE_FIELD, multichainMessage, CONSISTENCY_LEVEL)
            )
        );
    }

    function testEncodeCarriesMessageVerbatim() public {
        wormhole.setMessageFee(MESSAGE_FEE);

        bytes memory multichainMessage = hex"deadbeefdeadbeefdeadbeefdeadbeefdeadbeef01";

        Call[] memory bridgeCalls = encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);

        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(
                IWormhole.publishMessage,
                (WORMHOLE_NONCE_FIELD, multichainMessage, CONSISTENCY_LEVEL)
            )
        );
    }

    function testEncodeAnyCaller() public {
        wormhole.setMessageFee(MESSAGE_FEE);

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: callTargetA, value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: receiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: CHAIN_ID, calls: calls})
            })
        );

        vm.prank(senderHub);
        Call[] memory senderHubBridgeCalls =
            encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);

        vm.prank(bob);
        Call[] memory bobBridgeCalls = encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);

        assertEq(bobBridgeCalls.length, 1);
        assertEq(bobBridgeCalls[0].target, senderHubBridgeCalls[0].target);
        assertEq(bobBridgeCalls[0].value, senderHubBridgeCalls[0].value);
        assertEq(bobBridgeCalls[0].data, senderHubBridgeCalls[0].data);
    }

    function testEncodeWormholeNonceFieldZero() public view {
        Call[] memory calls = new Call[](0);
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: receiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: CHAIN_ID, calls: calls})
            })
        );

        encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);

        Call[] memory bridgeCalls = encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);

        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(
                IWormhole.publishMessage,
                (WORMHOLE_NONCE_FIELD, multichainMessage, CONSISTENCY_LEVEL)
            )
        );
    }

    function testEncodeDeterministic() public view {
        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: callTargetA, value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: receiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: CHAIN_ID, calls: calls})
            })
        );

        Call[] memory firstBridgeCalls = encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);

        Call[] memory secondBridgeCalls =
            encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);

        assertEq(firstBridgeCalls[0].target, secondBridgeCalls[0].target);
        assertEq(firstBridgeCalls[0].value, secondBridgeCalls[0].value);
        assertEq(firstBridgeCalls[0].data, secondBridgeCalls[0].data);
    }

    function testEncodeEmptyCalls() public {
        wormhole.setMessageFee(MESSAGE_FEE);

        Call[] memory calls = new Call[](0);
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: receiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: CHAIN_ID, calls: calls})
            })
        );

        Call[] memory bridgeCalls = encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);

        assertEq(bridgeCalls[0].value, MESSAGE_FEE);
    }

    function testEncodeMultipleCalls() public {
        wormhole.setMessageFee(MESSAGE_FEE);

        Call[] memory calls = new Call[](3);
        calls[0] = Call({target: callTargetA, value: 0, data: FIRST_DATA});
        calls[1] = Call({target: callTargetB, value: 0, data: SECOND_DATA});
        calls[2] = Call({target: callTargetC, value: 0, data: ""});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: receiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: CHAIN_ID, calls: calls})
            })
        );

        Call[] memory bridgeCalls = encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);

        assertEq(bridgeCalls[0].value, MESSAGE_FEE);
        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(
                IWormhole.publishMessage,
                (WORMHOLE_NONCE_FIELD, multichainMessage, CONSISTENCY_LEVEL)
            )
        );
    }

    function testEncodeZeroMessageFee() public {
        wormhole.setMessageFee(0);

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: callTargetA, value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: receiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: CHAIN_ID, calls: calls})
            })
        );

        Call[] memory bridgeCalls = encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);

        assertEq(bridgeCalls[0].value, 0);
    }

    function testEncodeReceiverHubIgnored() public view {
        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: callTargetA, value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: receiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: CHAIN_ID, calls: calls})
            })
        );

        Call[] memory withZero = encoder.encode(CHAIN_ID, address(0x00), 0, multichainMessage);

        Call[] memory withAddress = encoder.encode(CHAIN_ID, otherReceiverHub, 0, multichainMessage);

        assertEq(withZero[0].target, withAddress[0].target);
        assertEq(withZero[0].value, withAddress[0].value);
        assertEq(
            withZero[0].data,
            abi.encodeCall(
                IWormhole.publishMessage,
                (WORMHOLE_NONCE_FIELD, multichainMessage, CONSISTENCY_LEVEL)
            )
        );
        assertEq(
            withAddress[0].data,
            abi.encodeCall(
                IWormhole.publishMessage,
                (WORMHOLE_NONCE_FIELD, multichainMessage, CONSISTENCY_LEVEL)
            )
        );
    }

    function testEncodeInvalidCallValue() public {
        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: callTargetA, value: FIRST_VALUE, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: receiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: CHAIN_ID, calls: calls})
            })
        );

        vm.expectRevert(IEncoder.InvalidCallValue.selector);
        encoder.encode(CHAIN_ID, receiverHub, FIRST_VALUE, multichainMessage);
    }

    function testEncodeWormholeNotAContract() public {
        WormholeEncoder eoaWormholeEncoder = new WormholeEncoder(wormholeEoa);

        Call[] memory calls = new Call[](0);
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: receiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: CHAIN_ID, calls: calls})
            })
        );

        assertEq(wormholeEoa.code.length, 0);

        (bool success, bytes memory returnData) = address(eoaWormholeEncoder)
            .call(
                abi.encodeCall(
                    WormholeEncoder.encode, (CHAIN_ID, receiverHub, 0, multichainMessage)
                )
            );

        assertFalse(success);
        assertEq(returnData.length, 0);
    }
}

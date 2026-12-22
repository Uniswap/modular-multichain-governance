// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {Test} from "lib/forge-std/src/Test.sol";
import {IFxMessageProcessor} from "src/interfaces/bridges/IFxMessageProcessor.sol";
import {IDecoder} from "src/interfaces/modules/IDecoder.sol";
import {FxDecoder} from "src/modules/fx/FxDecoder.sol";
import {Call} from "src/types/Call.sol";
import {MultichainAction} from "src/types/MultichainAction.sol";
import {MultichainMessage} from "src/types/MultichainMessage.sol";

contract FxDecoderTest is Test {
    FxDecoder internal decoder;

    address internal bob = vm.addr(1);
    address internal senderHub = vm.addr(2);
    address internal receiverHub = vm.addr(3);
    address internal fxChild = vm.addr(4);
    address internal callTargetA = vm.addr(5);

    uint256 internal constant STATE_ID = 7;

    uint256 internal constant FIRST_VALUE = 1 ether;

    bytes4 internal constant WRONG_SELECTOR = 0x11223344;

    bytes internal constant CALL_DATA = hex"dead";
    bytes internal constant SHORT_PAYLOAD = hex"112233";
    bytes internal constant GARBAGE_TAIL = hex"deadbeef";

    function setUp() public {
        decoder = new FxDecoder(senderHub, receiverHub, fxChild);
    }

    function testConstructor() public {
        FxDecoder fresh = new FxDecoder(senderHub, receiverHub, fxChild);

        assertEq(fresh.SENDER_HUB(), senderHub);
        assertEq(fresh.RECEIVER_HUB(), receiverHub);
        assertEq(fresh.FX_CHILD(), fxChild);
    }

    function testDecode() public {
        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: callTargetA, value: FIRST_VALUE, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: receiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );

        vm.prank(receiverHub);
        (bytes memory decoded, bool ready) = decoder.decode(
            fxChild,
            abi.encodeCall(
                IFxMessageProcessor.processMessageFromRoot, (STATE_ID, senderHub, multichainMessage)
            )
        );

        assertEq(decoded, multichainMessage);
        assertTrue(ready);
    }

    function testDecodeEmptyMessage() public {
        vm.prank(receiverHub);
        (bytes memory decoded, bool ready) = decoder.decode(
            fxChild,
            abi.encodeCall(IFxMessageProcessor.processMessageFromRoot, (STATE_ID, senderHub, ""))
        );

        assertEq(decoded.length, 0);
        assertTrue(ready);
    }

    function testDecodeCallerNotReceiverHub() public {
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: receiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: block.chainid, calls: new Call[](0)})
            })
        );

        vm.prank(bob);
        vm.expectRevert(IDecoder.CallerNotReceiverHub.selector);
        decoder.decode(
            fxChild,
            abi.encodeCall(
                IFxMessageProcessor.processMessageFromRoot, (STATE_ID, senderHub, multichainMessage)
            )
        );
    }

    function testDecodeInvalidReceiverHubCaller() public {
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: receiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: block.chainid, calls: new Call[](0)})
            })
        );

        vm.prank(receiverHub);
        vm.expectRevert(IDecoder.InvalidReceiverHubCaller.selector);
        decoder.decode(
            bob,
            abi.encodeCall(
                IFxMessageProcessor.processMessageFromRoot, (STATE_ID, senderHub, multichainMessage)
            )
        );
    }

    function testDecodeNotFromSenderHub() public {
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: receiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: block.chainid, calls: new Call[](0)})
            })
        );

        vm.prank(receiverHub);
        vm.expectRevert(IDecoder.NotFromSenderHub.selector);
        decoder.decode(
            fxChild,
            abi.encodeCall(
                IFxMessageProcessor.processMessageFromRoot, (STATE_ID, bob, multichainMessage)
            )
        );
    }

    function testDecodeCalldataTooShort() public {
        vm.prank(receiverHub);
        vm.expectRevert(IDecoder.CalldataTooShort.selector);
        decoder.decode(fxChild, SHORT_PAYLOAD);
    }

    function testDecodeExactlyFourBytes() public {
        vm.prank(receiverHub);
        (bool success, bytes memory returnData) = address(decoder)
            .call(
                abi.encodeCall(
                    IDecoder.decode,
                    (fxChild, abi.encodePacked(IFxMessageProcessor.processMessageFromRoot.selector))
                )
            );

        assertFalse(success);
        assertEq(returnData.length, 0);
    }

    function testDecodeInvalidSelector() public {
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: receiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: block.chainid, calls: new Call[](0)})
            })
        );

        vm.prank(receiverHub);
        vm.expectRevert(IDecoder.InvalidSelector.selector);
        decoder.decode(
            fxChild, abi.encodeWithSelector(WRONG_SELECTOR, STATE_ID, senderHub, multichainMessage)
        );
    }

    function testDecodeStateIdIgnored() public {
        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: callTargetA, value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: receiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );

        vm.prank(receiverHub);
        (bytes memory zeroStateId, bool zeroStateIdReady) = decoder.decode(
            fxChild,
            abi.encodeCall(
                IFxMessageProcessor.processMessageFromRoot, (0, senderHub, multichainMessage)
            )
        );

        vm.prank(receiverHub);
        (bytes memory maxStateId, bool maxStateIdReady) = decoder.decode(
            fxChild,
            abi.encodeCall(
                IFxMessageProcessor.processMessageFromRoot,
                (type(uint256).max, senderHub, multichainMessage)
            )
        );

        assertEq(zeroStateId, multichainMessage);
        assertTrue(zeroStateIdReady);
        assertEq(maxStateId, multichainMessage);
        assertTrue(maxStateIdReady);
    }

    function testDecodeMalformedOuterPayload() public {
        vm.prank(receiverHub);
        (bool success, bytes memory returnData) = address(decoder)
            .call(
                abi.encodeCall(
                    IDecoder.decode,
                    (
                        fxChild,
                        abi.encodePacked(
                            IFxMessageProcessor.processMessageFromRoot.selector, GARBAGE_TAIL
                        )
                    )
                )
            );

        assertFalse(success);
        assertEq(returnData.length, 0);
    }

    function testDecodeMalformedMessageVerbatim() public {
        vm.prank(receiverHub);
        (bytes memory decoded, bool ready) = decoder.decode(
            fxChild,
            abi.encodeCall(
                IFxMessageProcessor.processMessageFromRoot, (STATE_ID, senderHub, GARBAGE_TAIL)
            )
        );

        assertEq(decoded, GARBAGE_TAIL);
        assertTrue(ready);
    }
}

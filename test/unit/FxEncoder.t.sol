// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {Test} from "lib/forge-std/src/Test.sol";
import {IFxRoot} from "src/interfaces/bridges/IFxRoot.sol";
import {IEncoder} from "src/interfaces/modules/IEncoder.sol";
import {FxEncoder} from "src/modules/fx/FxEncoder.sol";
import {FxError} from "src/modules/fx/FxError.sol";
import {Call} from "src/types/Call.sol";
import {MultichainAction} from "src/types/MultichainAction.sol";
import {MultichainMessage} from "src/types/MultichainMessage.sol";

contract FxEncoderTest is Test {
    FxEncoder internal encoder;

    address internal bob = vm.addr(1);
    address internal fxRoot = vm.addr(2);
    address internal receiverHub = vm.addr(3);
    address internal callTargetA = vm.addr(4);
    address internal callTargetB = vm.addr(5);
    address internal callTargetC = vm.addr(6);

    uint256 internal constant CHAIN_ID = 137;
    uint256 internal constant OTHER_CHAIN_ID = 8453;

    uint256 internal constant CALL_VALUE = 1 ether;

    uint256 internal constant MAX_STATE_SYNC_SIZE = 30_000;

    // Bytes the FxRoot adds to a message padded to a whole number of words.
    uint256 internal constant STATE_SYNC_OVERHEAD = 128;

    // Byte length of the state sync for one call without data, and the longest data that keeps
    // the state sync for one call within the maximum. State sync lengths are multiples of a word,
    // the longest that fits is 29,984 bytes.
    uint256 internal constant EMPTY_CALL_STATE_SYNC_SIZE = 544;
    uint256 internal constant MAX_CALL_DATA_LENGTH = 29_440;

    // Calls without data, each 160 bytes of a state sync that is 384 bytes without calls, that
    // fill the largest state sync that fits.
    uint256 internal constant MAX_EMPTY_CALLS = 185;

    // Longest message, in bytes, whose padded state sync fits: 29,984 bytes less the 128 bytes the
    // FxRoot adds.
    uint256 internal constant MAX_MESSAGE_LENGTH = 29_856;

    bytes internal constant FIRST_DATA = hex"01";
    bytes internal constant SECOND_DATA = hex"0202";
    bytes internal constant CALL_DATA = hex"dead";

    function setUp() public {
        encoder = new FxEncoder(fxRoot);
    }

    function testConstructor() public {
        FxEncoder fresh = new FxEncoder(fxRoot);

        assertEq(fresh.FX_ROOT(), fxRoot);
        assertEq(fresh.MAX_STATE_SYNC_SIZE(), MAX_STATE_SYNC_SIZE);

        (bool success, bytes memory returnData) =
            address(fresh).call(abi.encodeWithSignature("owner()"));

        assertFalse(success);
        assertEq(returnData.length, 0);
    }

    function testEncode() public view {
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
        assertEq(bridgeCalls[0].target, fxRoot);
        assertEq(bridgeCalls[0].value, 0);
        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(IFxRoot.sendMessageToChild, (receiverHub, multichainMessage))
        );
    }

    function testEncodeCarriesMessageVerbatim() public view {
        bytes memory multichainMessage = hex"deadbeef00112233";

        Call[] memory bridgeCalls = encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);

        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(IFxRoot.sendMessageToChild, (receiverHub, multichainMessage))
        );
    }

    function testEncodeInvalidCallValue() public {
        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: callTargetA, value: 1, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: receiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: CHAIN_ID, calls: calls})
            })
        );

        vm.expectRevert(IEncoder.InvalidCallValue.selector);
        encoder.encode(CHAIN_ID, receiverHub, 1, multichainMessage);
    }

    function testEncodeEmptyCalls() public view {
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

        assertEq(bridgeCalls.length, 1);
        assertEq(bridgeCalls[0].target, fxRoot);
        assertEq(bridgeCalls[0].value, 0);
        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(IFxRoot.sendMessageToChild, (receiverHub, multichainMessage))
        );
    }

    function testEncodeMultipleCalls() public view {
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

        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(IFxRoot.sendMessageToChild, (receiverHub, multichainMessage))
        );
    }

    function testEncodeDataAtMaximum() public view {
        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: callTargetA, value: 0, data: new bytes(MAX_CALL_DATA_LENGTH)});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: receiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: CHAIN_ID, calls: calls})
            })
        );

        bytes memory stateSync = abi.encode(address(this), receiverHub, multichainMessage);

        assertEq(stateSync.length, EMPTY_CALL_STATE_SYNC_SIZE + MAX_CALL_DATA_LENGTH);
        assertLe(stateSync.length, MAX_STATE_SYNC_SIZE);
        assertGt(stateSync.length + 32, MAX_STATE_SYNC_SIZE);

        Call[] memory bridgeCalls = encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);

        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(IFxRoot.sendMessageToChild, (receiverHub, multichainMessage))
        );
    }

    function testEncodeDataTooLarge() public {
        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: callTargetA, value: 0, data: new bytes(MAX_CALL_DATA_LENGTH + 1)});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: receiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: CHAIN_ID, calls: calls})
            })
        );

        bytes memory stateSync = abi.encode(address(this), receiverHub, multichainMessage);

        assertEq(stateSync.length, EMPTY_CALL_STATE_SYNC_SIZE + MAX_CALL_DATA_LENGTH + 32);
        assertGt(stateSync.length, MAX_STATE_SYNC_SIZE);

        vm.expectRevert(FxError.StateSyncTooLarge.selector);
        encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);
    }

    function testEncodeMessageAtMaximum() public view {
        bytes memory multichainMessage = new bytes(MAX_MESSAGE_LENGTH);

        bytes memory stateSync = abi.encode(address(this), receiverHub, multichainMessage);

        assertLe(stateSync.length, MAX_STATE_SYNC_SIZE);

        Call[] memory bridgeCalls = encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);

        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(IFxRoot.sendMessageToChild, (receiverHub, multichainMessage))
        );
    }

    function testEncodeUnalignedMessageAtMaximum() public view {
        bytes memory multichainMessage = new bytes(MAX_MESSAGE_LENGTH - 1);

        bytes memory stateSync = abi.encode(address(this), receiverHub, multichainMessage);

        assertLe(stateSync.length, MAX_STATE_SYNC_SIZE);

        Call[] memory bridgeCalls = encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);

        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(IFxRoot.sendMessageToChild, (receiverHub, multichainMessage))
        );
    }

    function testEncodeUnalignedMessageTooLarge() public {
        bytes memory multichainMessage = new bytes(MAX_MESSAGE_LENGTH + 1);

        bytes memory stateSync = abi.encode(address(this), receiverHub, multichainMessage);

        assertGt(stateSync.length, MAX_STATE_SYNC_SIZE);
        assertLe(STATE_SYNC_OVERHEAD + multichainMessage.length, MAX_STATE_SYNC_SIZE);

        vm.expectRevert(FxError.StateSyncTooLarge.selector);
        encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);
    }

    function testEncodeCallsAtMaximum() public view {
        Call[] memory calls = new Call[](MAX_EMPTY_CALLS);
        for (uint256 i; i < MAX_EMPTY_CALLS; i++) {
            calls[i] = Call({target: callTargetA, value: 0, data: ""});
        }
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: receiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: CHAIN_ID, calls: calls})
            })
        );

        bytes memory stateSync = abi.encode(address(this), receiverHub, multichainMessage);

        assertLe(stateSync.length, MAX_STATE_SYNC_SIZE);

        Call[] memory bridgeCalls = encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);

        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(IFxRoot.sendMessageToChild, (receiverHub, multichainMessage))
        );
    }

    function testEncodeCallsTooLarge() public {
        Call[] memory calls = new Call[](MAX_EMPTY_CALLS + 1);
        for (uint256 i; i < MAX_EMPTY_CALLS + 1; i++) {
            calls[i] = Call({target: callTargetA, value: 0, data: ""});
        }
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: receiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: CHAIN_ID, calls: calls})
            })
        );

        bytes memory stateSync = abi.encode(address(this), receiverHub, multichainMessage);

        assertGt(stateSync.length, MAX_STATE_SYNC_SIZE);

        vm.expectRevert(FxError.StateSyncTooLarge.selector);
        encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);
    }

    function testEncodeDataTooLargeCheckOrder() public {
        Call[] memory calls = new Call[](1);
        calls[0] = Call({
            target: callTargetA, value: CALL_VALUE, data: new bytes(MAX_CALL_DATA_LENGTH + 1)
        });
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: receiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: CHAIN_ID, calls: calls})
            })
        );

        vm.expectRevert(IEncoder.InvalidCallValue.selector);
        encoder.encode(CHAIN_ID, receiverHub, CALL_VALUE, multichainMessage);
    }

    function testEncodeChainIdIgnored() public view {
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

        Call[] memory bridgeCallsA = encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);
        Call[] memory bridgeCallsB =
            encoder.encode(OTHER_CHAIN_ID, receiverHub, 0, multichainMessage);

        assertEq(bridgeCallsA[0].target, fxRoot);
        assertEq(bridgeCallsB[0].target, fxRoot);
        assertEq(bridgeCallsA[0].value, bridgeCallsB[0].value);
        assertEq(bridgeCallsA[0].data, bridgeCallsB[0].data);
    }

    function testEncodeAnyCaller() public {
        Call[] memory calls = new Call[](0);
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: receiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: CHAIN_ID, calls: calls})
            })
        );

        vm.prank(bob);
        Call[] memory bridgeCalls = encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);

        assertEq(bridgeCalls[0].target, fxRoot);
    }
}

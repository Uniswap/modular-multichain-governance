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

contract FxEncoderFuzzTest is Test {
    address internal fxRoot = vm.addr(100);
    address internal fixedReceiverHub = vm.addr(101);

    uint256 internal constant CHAIN_ID = 137;

    uint256 internal constant MAX_STATE_SYNC_SIZE = 30_000;

    function testFuzzEncode(address receiverHub, uint256 chainId, uint256 callCount) public {
        if (receiverHub == address(0x00)) receiverHub = fixedReceiverHub;

        callCount = bound(callCount, 0, 8);

        FxEncoder encoder = new FxEncoder(fxRoot);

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
        assertEq(bridgeCalls[0].target, fxRoot);
        assertEq(bridgeCalls[0].value, 0);
        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(IFxRoot.sendMessageToChild, (receiverHub, multichainMessage))
        );
    }

    function testFuzzEncodeCarriesMessageVerbatim(
        address receiverHub,
        uint256 chainId,
        bytes calldata multichainMessage
    ) public {
        if (receiverHub == address(0x00)) receiverHub = fixedReceiverHub;

        vm.assume(multichainMessage.length <= 1000);

        FxEncoder encoder = new FxEncoder(fxRoot);

        Call[] memory bridgeCalls = encoder.encode(chainId, receiverHub, 0, multichainMessage);

        assertEq(bridgeCalls.length, 1);
        assertEq(bridgeCalls[0].target, fxRoot);
        assertEq(bridgeCalls[0].value, 0);
        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(IFxRoot.sendMessageToChild, (receiverHub, multichainMessage))
        );
    }

    function testFuzzEncodeUnalignedMessageSize(uint256 messageLength) public {
        messageLength = bound(messageLength, MAX_STATE_SYNC_SIZE - 200, MAX_STATE_SYNC_SIZE);

        FxEncoder encoder = new FxEncoder(fxRoot);

        bytes memory multichainMessage = new bytes(messageLength);
        uint256 stateSyncSize =
            abi.encode(address(this), fixedReceiverHub, multichainMessage).length;

        if (stateSyncSize > MAX_STATE_SYNC_SIZE) {
            vm.expectRevert(FxError.StateSyncTooLarge.selector);
            encoder.encode(CHAIN_ID, fixedReceiverHub, 0, multichainMessage);
        } else {
            Call[] memory bridgeCalls =
                encoder.encode(CHAIN_ID, fixedReceiverHub, 0, multichainMessage);

            assertEq(
                bridgeCalls[0].data,
                abi.encodeCall(IFxRoot.sendMessageToChild, (fixedReceiverHub, multichainMessage))
            );
        }
    }

    function testFuzzEncodeStateSyncSize(uint256 callCount, uint256 dataLength) public {
        callCount = bound(callCount, 1, 8);
        dataLength = bound(dataLength, 0, 8000);

        FxEncoder encoder = new FxEncoder(fxRoot);

        Call[] memory calls = new Call[](callCount);
        for (uint256 i; i < callCount; i++) {
            calls[i] = Call({target: vm.addr(i + 1), value: 0, data: new bytes(dataLength)});
        }
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: fixedReceiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: CHAIN_ID, calls: calls})
            })
        );

        // The state sync is 384 bytes without calls, and each call adds 160 bytes and its data,
        // padded to a word.
        uint256 stateSyncSize = 384 + (callCount * (160 + ((dataLength + 31) / 32) * 32));

        assertEq(
            abi.encode(address(this), fixedReceiverHub, multichainMessage).length, stateSyncSize
        );

        if (stateSyncSize > MAX_STATE_SYNC_SIZE) {
            vm.expectRevert(FxError.StateSyncTooLarge.selector);
            encoder.encode(CHAIN_ID, fixedReceiverHub, 0, multichainMessage);
        } else {
            Call[] memory bridgeCalls =
                encoder.encode(CHAIN_ID, fixedReceiverHub, 0, multichainMessage);

            assertEq(
                bridgeCalls[0].data,
                abi.encodeCall(IFxRoot.sendMessageToChild, (fixedReceiverHub, multichainMessage))
            );
        }
    }

    function testFuzzEncodeInvalidCallValue(uint256 callCount, uint256 badValue) public {
        callCount = bound(callCount, 1, 8);
        badValue = bound(badValue, 1, type(uint256).max);

        FxEncoder encoder = new FxEncoder(fxRoot);

        Call[] memory calls = new Call[](callCount);
        for (uint256 i; i < callCount; i++) {
            calls[i] = Call({target: vm.addr(i + 1), value: 0, data: abi.encode(i)});
        }
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: fixedReceiverHub,
                deadline: block.timestamp,
                action: MultichainAction({chainId: CHAIN_ID, calls: calls})
            })
        );

        vm.expectRevert(IEncoder.InvalidCallValue.selector);
        encoder.encode(CHAIN_ID, fixedReceiverHub, badValue, multichainMessage);
    }
}

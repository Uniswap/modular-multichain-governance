// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {Test} from "lib/forge-std/src/Test.sol";
import {IInbox} from "src/interfaces/bridges/IInbox.sol";
import {IEncoder} from "src/interfaces/modules/IEncoder.sol";
import {IArbitrumCalls} from "src/modules/arbitrum-orbit/IArbitrumCalls.sol";
import {InboxEncoder} from "src/modules/arbitrum-orbit/InboxEncoder.sol";
import {Call} from "src/types/Call.sol";
import {MultichainAction} from "src/types/MultichainAction.sol";
import {MultichainMessages} from "test/utils/MultichainMessages.sol";

contract InboxEncoderFuzzTest is Test {
    address internal admin = vm.addr(101);
    address internal fixedReceiverHub = vm.addr(102);
    address internal fixedInbox = vm.addr(103);
    address internal timelock = vm.addr(100);

    uint256 internal constant CHAIN_ID = 42161;

    uint256 internal constant MAX_DATA_SIZE = 117_964;

    // Bytes the Inbox puts in front of a ticket's data, nine words.
    uint256 internal constant TICKET_HEADER_LENGTH = 288;

    function testFuzzSetGasParameters(
        address owner,
        address caller,
        bool callerIsOwner,
        uint256 gasLimit,
        uint256 maxFeePerGas,
        uint256 maxSubmissionCost
    ) public {
        if (callerIsOwner) caller = owner;
        else if (caller == owner) caller = address(uint160(caller) ^ 1);

        vm.assume(owner != VM_ADDRESS && caller != VM_ADDRESS);

        vm.prank(owner);
        InboxEncoder encoder = new InboxEncoder(timelock);

        if (caller == owner) {
            vm.expectEmit(address(encoder));
            emit InboxEncoder.SetGasParameters(gasLimit, maxFeePerGas, maxSubmissionCost);

            vm.prank(caller);
            encoder.setGasParameters(gasLimit, maxFeePerGas, maxSubmissionCost);

            assertEq(encoder.gasLimit(), gasLimit);
            assertEq(encoder.maxFeePerGas(), maxFeePerGas);
            assertEq(encoder.maxSubmissionCost(), maxSubmissionCost);
        } else {
            vm.prank(caller);
            vm.expectRevert("UNAUTHORIZED");
            encoder.setGasParameters(gasLimit, maxFeePerGas, maxSubmissionCost);

            assertEq(encoder.gasLimit(), 0);
            assertEq(encoder.maxFeePerGas(), 0);
            assertEq(encoder.maxSubmissionCost(), 0);
        }
    }

    function testFuzzSetInbox(
        address owner,
        address caller,
        bool callerIsOwner,
        uint256 chainId,
        address inbox
    ) public {
        if (callerIsOwner) caller = owner;
        else if (caller == owner) caller = address(uint160(caller) ^ 1);

        vm.assume(owner != VM_ADDRESS && caller != VM_ADDRESS);

        vm.prank(owner);
        InboxEncoder encoder = new InboxEncoder(timelock);

        if (caller == owner) {
            vm.expectEmit(address(encoder));
            emit InboxEncoder.SetInbox(chainId, inbox);

            vm.prank(caller);
            encoder.setInbox(chainId, inbox);

            assertEq(encoder.inboxes(chainId), inbox);
        } else {
            vm.prank(caller);
            vm.expectRevert("UNAUTHORIZED");
            encoder.setInbox(chainId, inbox);

            assertEq(encoder.inboxes(chainId), address(0x00));
        }
    }

    function testFuzzEncode(
        address receiverHub,
        uint256 chainId,
        address inbox,
        uint256 gasLimit,
        uint256 maxFeePerGas,
        uint256 maxSubmissionCost,
        uint256[8] calldata callValues
    ) public {
        if (receiverHub == address(0x00)) receiverHub = fixedReceiverHub;
        if (inbox == address(0x00)) inbox = fixedInbox;

        gasLimit = bound(gasLimit, 0, 1_000_000_000);
        maxFeePerGas = bound(maxFeePerGas, 0, 1_000 gwei);
        maxSubmissionCost = bound(maxSubmissionCost, 0, 1 ether);

        vm.prank(admin);
        InboxEncoder encoder = new InboxEncoder(timelock);

        vm.prank(admin);
        encoder.setInbox(chainId, inbox);

        vm.prank(admin);
        encoder.setGasParameters(gasLimit, maxFeePerGas, maxSubmissionCost);

        Call[] memory calls = new Call[](8);

        uint256 l2CallValue;
        for (uint256 i; i < 8; i++) {
            uint256 callValue = bound(callValues[i], 0, 10 ether);
            l2CallValue += callValue;
            calls[i] = Call({target: vm.addr(i + 1), value: callValue, data: abi.encode(i)});
        }

        bytes memory multichainMessage = MultichainMessages.encode({
            messageId: 0,
            receiverHub: receiverHub,
            deadline: block.timestamp,
            action: MultichainAction({chainId: chainId, calls: calls})
        });

        Call[] memory bridgeCalls =
            encoder.encode(chainId, receiverHub, l2CallValue, multichainMessage);

        assertEq(bridgeCalls.length, 1);
        assertEq(bridgeCalls[0].target, inbox);
        assertEq(bridgeCalls[0].value, l2CallValue + (gasLimit * maxFeePerGas) + maxSubmissionCost);
        assertEq(bridgeCalls[0].value - l2CallValue, (gasLimit * maxFeePerGas) + maxSubmissionCost);
        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(
                IInbox.createRetryableTicket,
                (
                    receiverHub,
                    l2CallValue,
                    maxSubmissionCost,
                    timelock,
                    timelock,
                    gasLimit,
                    maxFeePerGas,
                    abi.encodeCall(IArbitrumCalls.arbitrumCall, (multichainMessage))
                )
            )
        );
    }

    function testFuzzEncodeCarriesMessageVerbatim(
        address receiverHub,
        uint256 chainId,
        address inbox,
        uint256 value,
        bytes calldata multichainMessage
    ) public {
        if (receiverHub == address(0x00)) receiverHub = fixedReceiverHub;
        if (inbox == address(0x00)) inbox = fixedInbox;

        value = bound(value, 0, 100 ether);

        vm.prank(admin);
        InboxEncoder encoder = new InboxEncoder(timelock);

        vm.prank(admin);
        encoder.setInbox(chainId, inbox);

        Call[] memory bridgeCalls = encoder.encode(chainId, receiverHub, value, multichainMessage);

        assertEq(bridgeCalls.length, 1);
        assertEq(bridgeCalls[0].target, inbox);
        assertEq(bridgeCalls[0].value, value);
        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(
                IInbox.createRetryableTicket,
                (
                    receiverHub,
                    value,
                    0,
                    timelock,
                    timelock,
                    0,
                    0,
                    abi.encodeCall(IArbitrumCalls.arbitrumCall, (multichainMessage))
                )
            )
        );
    }

    function testFuzzEncodeBridgeNotSet(address receiverHub, uint256 chainId, uint256 callCount)
        public
    {
        if (receiverHub == address(0x00)) receiverHub = fixedReceiverHub;

        callCount = bound(callCount, 0, 8);

        vm.prank(admin);
        InboxEncoder encoder = new InboxEncoder(timelock);

        Call[] memory calls = new Call[](callCount);
        for (uint256 i; i < callCount; i++) {
            calls[i] = Call({target: vm.addr(i + 1), value: i, data: abi.encode(i)});
        }

        bytes memory multichainMessage = MultichainMessages.encode({
            messageId: 0,
            receiverHub: receiverHub,
            deadline: block.timestamp,
            action: MultichainAction({chainId: chainId, calls: calls})
        });

        assertEq(encoder.inboxes(chainId), address(0x00));

        vm.expectRevert(IEncoder.BridgeNotSet.selector);
        encoder.encode(chainId, receiverHub, 0, multichainMessage);
    }

    function testFuzzEncodeUnalignedMessageSize(uint256 messageLength) public {
        messageLength = bound(messageLength, MAX_DATA_SIZE - 600, MAX_DATA_SIZE);

        vm.prank(admin);
        InboxEncoder encoder = new InboxEncoder(timelock);

        vm.prank(admin);
        encoder.setInbox(CHAIN_ID, fixedInbox);

        bytes memory multichainMessage = new bytes(messageLength);
        bytes memory data = abi.encodeCall(IArbitrumCalls.arbitrumCall, (multichainMessage));

        if (TICKET_HEADER_LENGTH + data.length > MAX_DATA_SIZE) {
            vm.expectRevert(IEncoder.MessageTooLarge.selector);
            encoder.encode(CHAIN_ID, fixedReceiverHub, 0, multichainMessage);
        } else {
            Call[] memory bridgeCalls =
                encoder.encode(CHAIN_ID, fixedReceiverHub, 0, multichainMessage);

            assertEq(
                bridgeCalls[0].data,
                abi.encodeCall(
                    IInbox.createRetryableTicket,
                    (fixedReceiverHub, 0, 0, timelock, timelock, 0, 0, data)
                )
            );
        }
    }
}

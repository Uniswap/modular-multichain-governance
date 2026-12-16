// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {Test} from "lib/forge-std/src/Test.sol";
import {SenderHub} from "src/SenderHub.sol";
import {ISenderHub} from "src/interfaces/ISenderHub.sol";
import {Call} from "src/types/Call.sol";
import {MultichainAction} from "src/types/MultichainAction.sol";
import {MultichainMessage} from "src/types/MultichainMessage.sol";
import {MockEncoder} from "test/mocks/MockEncoder.sol";
import {MockTarget} from "test/mocks/MockTarget.sol";

contract SenderHubFuzzTest is Test {
    uint48 internal constant MIN_MESSAGE_TIMEOUT = 7 days;
    uint48 internal constant MESSAGE_TIMEOUT = 14 days;
    address internal admin = vm.addr(100);
    address internal fixedReceiverHub = vm.addr(101);

    uint256 internal constant CHAIN_ID = 8453;

    function testFuzzSetEncoder(
        address owner,
        address caller,
        bool callerIsOwner,
        uint256 chainId,
        address encoder
    ) public {
        if (callerIsOwner) caller = owner;
        else if (caller == owner) caller = address(uint160(caller) ^ 1);

        vm.assume(owner != VM_ADDRESS && caller != VM_ADDRESS);

        vm.prank(owner);
        SenderHub senderHub = new SenderHub(MIN_MESSAGE_TIMEOUT, MESSAGE_TIMEOUT);

        assertEq(senderHub.owner(), owner);

        if (caller == owner) {
            vm.expectEmit(address(senderHub));
            emit ISenderHub.SetEncoder(chainId, encoder);

            vm.prank(caller);
            senderHub.setEncoder(chainId, encoder);

            assertEq(senderHub.encoders(chainId), encoder);
        } else {
            vm.prank(caller);
            vm.expectRevert("UNAUTHORIZED");
            senderHub.setEncoder(chainId, encoder);

            assertEq(senderHub.encoders(chainId), address(0x00));
        }
    }

    function testFuzzSetReceiverHub(
        address owner,
        address caller,
        bool callerIsOwner,
        uint256 chainId,
        address receiverHub
    ) public {
        if (callerIsOwner) caller = owner;
        else if (caller == owner) caller = address(uint160(caller) ^ 1);

        vm.assume(owner != VM_ADDRESS && caller != VM_ADDRESS);

        vm.prank(owner);
        SenderHub senderHub = new SenderHub(MIN_MESSAGE_TIMEOUT, MESSAGE_TIMEOUT);

        if (caller == owner) {
            vm.expectEmit(address(senderHub));
            emit ISenderHub.SetReceiverHub(chainId, receiverHub);

            vm.prank(caller);
            senderHub.setReceiverHub(chainId, receiverHub);

            assertEq(senderHub.receiverHubs(chainId), receiverHub);
        } else {
            vm.prank(caller);
            vm.expectRevert("UNAUTHORIZED");
            senderHub.setReceiverHub(chainId, receiverHub);

            assertEq(senderHub.receiverHubs(chainId), address(0x00));
        }
    }

    function testFuzzConstructorMessageTimeout(
        uint48 minMessageTimeout,
        uint48 initialMessageTimeout
    ) public {
        vm.prank(admin);
        if (minMessageTimeout == 0) {
            vm.expectRevert(ISenderHub.InvalidMinMessageTimeout.selector);
            new SenderHub(minMessageTimeout, initialMessageTimeout);
        } else if (initialMessageTimeout < minMessageTimeout || initialMessageTimeout > 365 days) {
            vm.expectRevert(ISenderHub.InvalidMessageTimeout.selector);
            new SenderHub(minMessageTimeout, initialMessageTimeout);
        } else {
            SenderHub senderHub = new SenderHub(minMessageTimeout, initialMessageTimeout);

            assertEq(senderHub.MIN_MESSAGE_TIMEOUT(), minMessageTimeout);
            assertEq(senderHub.messageTimeout(), initialMessageTimeout);
        }
    }

    function testFuzzSetMessageTimeout(
        address owner,
        address caller,
        bool callerIsOwner,
        uint48 minMessageTimeout,
        uint48 newMessageTimeout
    ) public {
        if (callerIsOwner) caller = owner;
        else if (caller == owner) caller = address(uint160(caller) ^ 1);

        vm.assume(owner != VM_ADDRESS && caller != VM_ADDRESS);

        minMessageTimeout = uint48(bound(minMessageTimeout, 1, 365 days));

        vm.prank(owner);
        SenderHub senderHub = new SenderHub(minMessageTimeout, minMessageTimeout);

        if (caller != owner) {
            vm.prank(caller);
            vm.expectRevert("UNAUTHORIZED");
            senderHub.setMessageTimeout(newMessageTimeout);

            assertEq(senderHub.messageTimeout(), minMessageTimeout);
        } else if (newMessageTimeout < minMessageTimeout || newMessageTimeout > 365 days) {
            vm.prank(caller);
            vm.expectRevert(ISenderHub.InvalidMessageTimeout.selector);
            senderHub.setMessageTimeout(newMessageTimeout);

            assertEq(senderHub.messageTimeout(), minMessageTimeout);
        } else {
            vm.expectEmit(address(senderHub));
            emit ISenderHub.SetMessageTimeout(
                newMessageTimeout,
                uint48(block.timestamp + (4 * uint256(minMessageTimeout) + 2) / 3)
            );

            vm.prank(caller);
            senderHub.setMessageTimeout(newMessageTimeout);

            assertEq(senderHub.messageTimeout(), newMessageTimeout);
        }
    }

    function testFuzzDeadlineAtIncreases(
        uint48 initialMessageTimeout,
        uint32[8] calldata gaps,
        bool[8] calldata changes,
        uint48[8] calldata newMessageTimeouts
    ) public {
        initialMessageTimeout = uint48(bound(initialMessageTimeout, MIN_MESSAGE_TIMEOUT, 365 days));

        uint256 timestamp = 1_800_000_000;
        vm.warp(timestamp);

        vm.prank(admin);
        SenderHub senderHub = new SenderHub(MIN_MESSAGE_TIMEOUT, initialMessageTimeout);

        uint256 previousDeadline = senderHub.deadlineAt(timestamp);

        for (uint256 i; i < 8; i++) {
            timestamp += bound(gaps[i], 6, 400 days);
            vm.warp(timestamp);

            if (changes[i]) {
                uint48 newMessageTimeout =
                    uint48(bound(newMessageTimeouts[i], MIN_MESSAGE_TIMEOUT, 365 days));

                uint256 deadlineBefore = senderHub.deadlineAt(timestamp);

                vm.prank(admin);
                senderHub.setMessageTimeout(newMessageTimeout);

                assertGe(senderHub.deadlineAt(timestamp), deadlineBefore);
            }

            uint256 deadline = senderHub.deadlineAt(timestamp);

            assertGt(deadline, previousDeadline);
            assertGe(deadline, timestamp + senderHub.messageTimeout());

            previousDeadline = deadline;
        }
    }

    function testFuzzSendMultichainActions(
        address owner,
        address caller,
        bool callerIsOwner,
        uint256 chainId,
        uint256 callCount,
        uint256 value
    ) public {
        if (callerIsOwner) caller = owner;
        else if (caller == owner) caller = address(uint160(caller) ^ 1);

        vm.assume(owner != VM_ADDRESS && caller != VM_ADDRESS);

        callCount = bound(callCount, 0, 8);
        value = bound(value, 0, 100 ether);

        vm.prank(owner);
        SenderHub senderHub = new SenderHub(MIN_MESSAGE_TIMEOUT, MESSAGE_TIMEOUT);

        MockEncoder encoder = new MockEncoder();
        MockTarget bridge = new MockTarget();

        vm.prank(owner);
        senderHub.setEncoder(chainId, address(encoder));

        vm.prank(owner);
        senderHub.setReceiverHub(chainId, fixedReceiverHub);

        Call[] memory bridgeCalls = new Call[](callCount);
        for (uint256 i; i < callCount; i++) {
            bridgeCalls[i] = Call({target: address(bridge), value: 0, data: abi.encode(i)});
        }
        encoder.setReturnCalls(bridgeCalls);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = chainId;
        actions[0].calls = new Call[](0);

        vm.deal(caller, value);
        vm.deal(address(this), value);

        if (caller == owner) {
            vm.prank(caller);
            senderHub.sendMultichainActions{value: value}(actions);

            assertEq(encoder.encodeCount(), 1);
            assertEq(encoder.lastChainId(), chainId);
            assertEq(bridge.callCount(), callCount);
            assertEq(address(senderHub).balance, value);

            for (uint256 i; i < callCount; i++) {
                assertEq(bridge.dataAt(i), abi.encode(i));
            }
        } else {
            vm.prank(caller);
            vm.expectRevert("UNAUTHORIZED");
            senderHub.sendMultichainActions{value: value}(actions);

            assertEq(encoder.encodeCount(), 0);
            assertEq(bridge.callCount(), 0);
            assertEq(address(senderHub).balance, 0);
        }
    }

    function testFuzzSendMultichainActionsValueAccounting(
        uint256[8] calldata callValues,
        uint256 msgValue
    ) public {
        vm.prank(admin);
        SenderHub senderHub = new SenderHub(MIN_MESSAGE_TIMEOUT, MESSAGE_TIMEOUT);

        MockEncoder encoder = new MockEncoder();
        MockTarget bridge = new MockTarget();

        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, fixedReceiverHub);

        Call[] memory bridgeCalls = new Call[](8);
        uint256 totalForwarded;
        for (uint256 i; i < 8; i++) {
            uint256 callValue = bound(callValues[i], 0, 10 ether);
            totalForwarded += callValue;
            bridgeCalls[i] = Call({target: address(bridge), value: callValue, data: abi.encode(i)});
        }
        encoder.setReturnCalls(bridgeCalls);

        msgValue = bound(msgValue, totalForwarded, totalForwarded + 100 ether);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        vm.deal(admin, msgValue);

        vm.prank(admin);
        senderHub.sendMultichainActions{value: msgValue}(actions);

        assertEq(address(bridge).balance, totalForwarded);
        assertEq(address(senderHub).balance, msgValue - totalForwarded);
        assertEq(totalForwarded, msgValue - address(senderHub).balance);
    }

    function testFuzzSendMultichainActionsReceiverHubNotSet(uint256 chainId) public {
        vm.prank(admin);
        SenderHub senderHub = new SenderHub(MIN_MESSAGE_TIMEOUT, MESSAGE_TIMEOUT);

        MockEncoder encoder = new MockEncoder();

        vm.prank(admin);
        senderHub.setEncoder(chainId, address(encoder));

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = chainId;
        actions[0].calls = new Call[](0);

        vm.prank(admin);
        vm.expectRevert(abi.encodeWithSelector(ISenderHub.ReceiverHubNotSet.selector, chainId));
        senderHub.sendMultichainActions(actions);
    }

    function testFuzzSendMultichainActionsDeadline(uint256 messageTimeout, uint256 timestamp)
        public
    {
        messageTimeout = bound(messageTimeout, MIN_MESSAGE_TIMEOUT, 365 days);
        timestamp = bound(timestamp, 0, type(uint64).max);

        vm.prank(admin);
        SenderHub senderHub = new SenderHub(MIN_MESSAGE_TIMEOUT, uint48(messageTimeout));

        MockEncoder encoder = new MockEncoder();

        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, fixedReceiverHub);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        vm.warp(timestamp);

        vm.prank(admin);
        senderHub.sendMultichainActions(actions);

        MultichainMessage memory decoded =
            abi.decode(encoder.lastMultichainMessage(), (MultichainMessage));

        assertEq(decoded.deadline, timestamp + messageTimeout);
    }

    function testFuzzSendMultichainActionsEncodesMessage(
        uint256 chainId,
        uint256 callCount,
        bytes calldata data
    ) public {
        callCount = bound(callCount, 0, 8);

        vm.prank(admin);
        SenderHub senderHub = new SenderHub(MIN_MESSAGE_TIMEOUT, MESSAGE_TIMEOUT);

        MockEncoder encoder = new MockEncoder();

        vm.prank(admin);
        senderHub.setEncoder(chainId, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(chainId, fixedReceiverHub);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = chainId;
        actions[0].calls = new Call[](callCount);
        for (uint256 i; i < callCount; i++) {
            actions[0].calls[i] =
                Call({target: vm.addr(i + 1), value: 0, data: abi.encodePacked(data, i)});
        }

        vm.prank(admin);
        senderHub.sendMultichainActions(actions);

        assertEq(encoder.lastChainId(), chainId);
        assertEq(encoder.lastReceiverHub(), fixedReceiverHub);
        assertEq(
            encoder.lastMultichainMessage(),
            abi.encode(
                MultichainMessage({
                    chainId: actions[0].chainId,
                    receiverHub: senderHub.receiverHubs(actions[0].chainId),
                    deadline: block.timestamp + MESSAGE_TIMEOUT,
                    calls: actions[0].calls
                })
            )
        );
    }

    function testFuzzSendMultichainActionsMessageHash(
        uint256 chainId,
        uint256 callCount,
        bytes calldata data
    ) public {
        callCount = bound(callCount, 0, 8);

        vm.prank(admin);
        SenderHub senderHub = new SenderHub(MIN_MESSAGE_TIMEOUT, MESSAGE_TIMEOUT);

        MockEncoder encoder = new MockEncoder();
        MockTarget bridge = new MockTarget();

        vm.prank(admin);
        senderHub.setEncoder(chainId, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(chainId, fixedReceiverHub);

        Call[] memory bridgeCalls = new Call[](1);
        bridgeCalls[0] = Call({target: address(bridge), value: 0, data: data});
        encoder.setReturnCalls(bridgeCalls);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = chainId;
        actions[0].calls = new Call[](callCount);
        for (uint256 i; i < callCount; i++) {
            actions[0].calls[i] =
                Call({target: vm.addr(i + 1), value: 0, data: abi.encodePacked(data, i)});
        }

        vm.expectEmit(address(senderHub));
        emit ISenderHub.MultichainMessageSent(
            chainId,
            address(bridge),
            keccak256(
                abi.encode(
                    MultichainMessage({
                        chainId: actions[0].chainId,
                        receiverHub: senderHub.receiverHubs(actions[0].chainId),
                        deadline: block.timestamp + MESSAGE_TIMEOUT,
                        calls: actions[0].calls
                    })
                )
            ),
            address(encoder)
        );

        vm.prank(admin);
        senderHub.sendMultichainActions(actions);
    }

    function testFuzzSendMultichainActionsSumsCallValues(
        uint256 callCount,
        uint256[8] calldata callValues
    ) public {
        callCount = bound(callCount, 0, 8);

        vm.prank(admin);
        SenderHub senderHub = new SenderHub(MIN_MESSAGE_TIMEOUT, MESSAGE_TIMEOUT);

        MockEncoder encoder = new MockEncoder();

        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, fixedReceiverHub);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](callCount);
        uint256 totalValue;
        for (uint256 i; i < callCount; i++) {
            uint256 callValue = bound(callValues[i], 0, 1_000_000 ether);
            totalValue += callValue;
            actions[0].calls[i] = Call({target: vm.addr(i + 1), value: callValue, data: ""});
        }

        vm.prank(admin);
        senderHub.sendMultichainActions(actions);

        assertEq(encoder.lastValue(), totalValue);
    }

    function testFuzzWithdraw(
        address owner,
        address caller,
        bool callerIsOwner,
        uint256 excess,
        uint256 ownerBalance
    ) public {
        if (callerIsOwner) caller = owner;
        else if (caller == owner) caller = address(uint160(caller) ^ 1);

        vm.assume(owner != VM_ADDRESS && caller != VM_ADDRESS);
        vm.assume(owner.code.length == 0);
        assumeNotPrecompile(owner);

        excess = bound(excess, 0, 100 ether);
        ownerBalance = bound(ownerBalance, 0, 100 ether);

        vm.prank(owner);
        SenderHub senderHub = new SenderHub(MIN_MESSAGE_TIMEOUT, MESSAGE_TIMEOUT);

        MockEncoder encoder = new MockEncoder();

        vm.prank(owner);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(owner);
        senderHub.setReceiverHub(CHAIN_ID, fixedReceiverHub);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        // The encoder returns no bridge calls, so all of the value sent is excess.
        vm.deal(owner, ownerBalance + excess);

        vm.prank(owner);
        senderHub.sendMultichainActions{value: excess}(actions);

        assertEq(address(senderHub).balance, excess);
        assertEq(owner.balance, ownerBalance);

        if (caller == owner) {
            vm.prank(caller);
            senderHub.withdraw();

            assertEq(address(senderHub).balance, 0);
            assertEq(owner.balance, ownerBalance + excess);
        } else {
            vm.prank(caller);
            vm.expectRevert("UNAUTHORIZED");
            senderHub.withdraw();

            assertEq(address(senderHub).balance, excess);
            assertEq(owner.balance, ownerBalance);
        }
    }

    function testFuzzSendMultichainActionsBridgeCallFail(
        address bridge,
        uint256 value,
        bytes calldata data
    ) public {
        vm.assume(bridge != VM_ADDRESS);

        value = bound(value, 1, type(uint256).max);

        vm.prank(admin);
        SenderHub senderHub = new SenderHub(MIN_MESSAGE_TIMEOUT, MESSAGE_TIMEOUT);

        MockEncoder encoder = new MockEncoder();

        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, fixedReceiverHub);

        Call[] memory bridgeCalls = new Call[](1);
        bridgeCalls[0] = Call({target: bridge, value: value, data: data});
        encoder.setReturnCalls(bridgeCalls);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        assertEq(address(senderHub).balance, 0);

        vm.prank(admin);
        (bool success, bytes memory returnData) =
            address(senderHub).call(abi.encodeCall(SenderHub.sendMultichainActions, (actions)));

        assertFalse(success);
        assertEq(
            returnData, abi.encodeWithSelector(ISenderHub.CallFail.selector, bridge, bytes(""))
        );
    }
}

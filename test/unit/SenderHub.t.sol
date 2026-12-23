// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {Test, Vm, stdError} from "lib/forge-std/src/Test.sol";
import {Owned} from "lib/solmate/src/auth/Owned.sol";
import {SenderHub} from "src/SenderHub.sol";
import {ISenderHub} from "src/interfaces/ISenderHub.sol";
import {IEncoder} from "src/interfaces/modules/IEncoder.sol";
import {Call} from "src/types/Call.sol";
import {MultichainAction} from "src/types/MultichainAction.sol";
import {MockEncoder} from "test/mocks/MockEncoder.sol";
import {MockTarget} from "test/mocks/MockTarget.sol";
import {MultichainMessages} from "test/utils/MultichainMessages.sol";

contract SenderHubTest is Test {
    uint256 internal constant MIN_MESSAGE_TIMEOUT = 7 days;
    uint256 internal constant MESSAGE_TIMEOUT = 14 days;
    uint256 internal constant SEND_TIMESTAMP = 1_800_000_000;
    SenderHub internal senderHub;
    MockEncoder internal encoder;
    MockTarget internal bridge;

    address internal admin = vm.addr(1);
    address internal bob = vm.addr(2);
    address internal receiverHub = vm.addr(3);
    address internal otherReceiverHub = vm.addr(4);
    address internal thirdReceiverHub = vm.addr(5);
    address internal actionTarget = vm.addr(6);
    address internal encoderEoa = vm.addr(7);

    uint256 internal constant CHAIN_ID = 8453;
    uint256 internal constant OTHER_CHAIN_ID = 42161;
    uint256 internal constant THIRD_CHAIN_ID = 137;

    uint256 internal constant FUNDING = 10 ether;
    uint256 internal constant BRIDGE_VALUE = 1 ether;
    uint256 internal constant SPENT_VALUE = 0.4 ether;

    bytes internal constant BRIDGE_DATA = hex"c0ffee";
    bytes internal constant ACTION_DATA = hex"dead";
    bytes internal constant FIRST_DATA = hex"01";
    bytes internal constant SECOND_DATA = hex"02";
    bytes internal constant THIRD_DATA = hex"03";

    function setUp() public {
        vm.prank(admin);
        senderHub = new SenderHub(MIN_MESSAGE_TIMEOUT, MESSAGE_TIMEOUT);

        encoder = new MockEncoder();
        bridge = new MockTarget();
    }

    function testConstructor() public {
        vm.expectEmit();
        emit Owned.OwnershipTransferred(address(0x00), admin);

        vm.expectEmit();
        emit ISenderHub.SetMessageTimeout(MESSAGE_TIMEOUT);

        vm.prank(admin);
        SenderHub fresh = new SenderHub(MIN_MESSAGE_TIMEOUT, MESSAGE_TIMEOUT);

        assertEq(fresh.owner(), admin);
        assertEq(fresh.MIN_MESSAGE_TIMEOUT(), MIN_MESSAGE_TIMEOUT);
        assertEq(fresh.messageTimeout(), MESSAGE_TIMEOUT);
        assertEq(fresh.nextMessageId(), uint256(uint160(address(fresh))) << 96);
    }

    function testConstructorMessageTimeoutAtMin() public {
        vm.prank(admin);
        SenderHub fresh = new SenderHub(MIN_MESSAGE_TIMEOUT, MIN_MESSAGE_TIMEOUT);

        assertEq(fresh.messageTimeout(), MIN_MESSAGE_TIMEOUT);
    }

    function testConstructorMessageTimeoutBelowMin() public {
        vm.prank(admin);
        vm.expectRevert(ISenderHub.InvalidMessageTimeout.selector);
        new SenderHub(MIN_MESSAGE_TIMEOUT, MIN_MESSAGE_TIMEOUT - 1);
    }

    function testConstructorMessageTimeoutAtMax() public {
        vm.prank(admin);
        SenderHub fresh = new SenderHub(MIN_MESSAGE_TIMEOUT, 365 days);

        assertEq(fresh.messageTimeout(), 365 days);
    }

    function testConstructorMessageTimeoutAboveMax() public {
        vm.prank(admin);
        vm.expectRevert(ISenderHub.InvalidMessageTimeout.selector);
        new SenderHub(MIN_MESSAGE_TIMEOUT, 365 days + 1);
    }

    function testConstructorMinMessageTimeoutAboveMax() public {
        vm.prank(admin);
        vm.expectRevert(ISenderHub.InvalidMessageTimeout.selector);
        new SenderHub(365 days + 1, 365 days + 1);
    }

    function testConstructorZeroMinMessageTimeout() public {
        vm.prank(admin);
        vm.expectRevert(ISenderHub.InvalidMinMessageTimeout.selector);
        new SenderHub(0, MESSAGE_TIMEOUT);
    }

    function testSetMessageTimeout() public {
        vm.expectEmit(address(senderHub));
        emit ISenderHub.SetMessageTimeout(MESSAGE_TIMEOUT * 2);

        vm.prank(admin);
        senderHub.setMessageTimeout(MESSAGE_TIMEOUT * 2);

        assertEq(senderHub.messageTimeout(), MESSAGE_TIMEOUT * 2);
    }

    function testSetMessageTimeoutAtMin() public {
        vm.expectEmit(address(senderHub));
        emit ISenderHub.SetMessageTimeout(MIN_MESSAGE_TIMEOUT);

        vm.prank(admin);
        senderHub.setMessageTimeout(MIN_MESSAGE_TIMEOUT);

        assertEq(senderHub.messageTimeout(), MIN_MESSAGE_TIMEOUT);
    }

    function testSetMessageTimeoutBelowMin() public {
        vm.prank(admin);
        vm.expectRevert(ISenderHub.InvalidMessageTimeout.selector);
        senderHub.setMessageTimeout(MIN_MESSAGE_TIMEOUT - 1);

        assertEq(senderHub.messageTimeout(), MESSAGE_TIMEOUT);
    }

    function testSetMessageTimeoutAtMax() public {
        vm.expectEmit(address(senderHub));
        emit ISenderHub.SetMessageTimeout(365 days);

        vm.prank(admin);
        senderHub.setMessageTimeout(365 days);

        assertEq(senderHub.messageTimeout(), 365 days);
    }

    function testSetMessageTimeoutAboveMax() public {
        vm.prank(admin);
        vm.expectRevert(ISenderHub.InvalidMessageTimeout.selector);
        senderHub.setMessageTimeout(365 days + 1);

        assertEq(senderHub.messageTimeout(), MESSAGE_TIMEOUT);
    }

    function testSetMessageTimeoutMaxUint() public {
        vm.prank(admin);
        vm.expectRevert(ISenderHub.InvalidMessageTimeout.selector);
        senderHub.setMessageTimeout(type(uint256).max);

        assertEq(senderHub.messageTimeout(), MESSAGE_TIMEOUT);
    }

    function testSetMessageTimeoutZero() public {
        vm.prank(admin);
        vm.expectRevert(ISenderHub.InvalidMessageTimeout.selector);
        senderHub.setMessageTimeout(0);

        assertEq(senderHub.messageTimeout(), MESSAGE_TIMEOUT);
    }

    function testSetMessageTimeoutNotOwner() public {
        vm.prank(bob);
        vm.expectRevert("UNAUTHORIZED");
        senderHub.setMessageTimeout(MESSAGE_TIMEOUT * 2);

        assertEq(senderHub.messageTimeout(), MESSAGE_TIMEOUT);
    }

    function testSetEncoder() public {
        vm.expectEmit(address(senderHub));
        emit ISenderHub.SetEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        assertEq(senderHub.encoders(CHAIN_ID), address(encoder));
    }

    function testSetEncoderOverwrite() public {
        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        MockEncoder second = new MockEncoder();

        vm.expectEmit(address(senderHub));
        emit ISenderHub.SetEncoder(CHAIN_ID, address(second));

        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(second));

        assertEq(senderHub.encoders(CHAIN_ID), address(second));
    }

    function testSetEncoderZeroAddress() public {
        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.expectEmit(address(senderHub));
        emit ISenderHub.SetEncoder(CHAIN_ID, address(0x00));

        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(0x00));

        assertEq(senderHub.encoders(CHAIN_ID), address(0x00));
    }

    function testSetEncoderNotOwner() public {
        vm.prank(bob);
        vm.expectRevert("UNAUTHORIZED");
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        assertEq(senderHub.encoders(CHAIN_ID), address(0x00));
    }

    function testSetReceiverHub() public {
        vm.expectEmit(address(senderHub));
        emit ISenderHub.SetReceiverHub(CHAIN_ID, receiverHub);

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        assertEq(senderHub.receiverHubs(CHAIN_ID), receiverHub);
    }

    function testSetReceiverHubOverwrite() public {
        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        vm.expectEmit(address(senderHub));
        emit ISenderHub.SetReceiverHub(CHAIN_ID, otherReceiverHub);

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, otherReceiverHub);

        assertEq(senderHub.receiverHubs(CHAIN_ID), otherReceiverHub);
    }

    function testSetReceiverHubZeroAddress() public {
        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        vm.expectEmit(address(senderHub));
        emit ISenderHub.SetReceiverHub(CHAIN_ID, address(0x00));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, address(0x00));

        assertEq(senderHub.receiverHubs(CHAIN_ID), address(0x00));
    }

    function testSetReceiverHubNotOwner() public {
        vm.prank(bob);
        vm.expectRevert("UNAUTHORIZED");
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        assertEq(senderHub.receiverHubs(CHAIN_ID), address(0x00));
    }

    function testSendMultichainActions() public {
        vm.deal(admin, FUNDING);

        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        Call[] memory bridgeCalls = new Call[](1);
        bridgeCalls[0] = Call({target: address(bridge), value: BRIDGE_VALUE, data: BRIDGE_DATA});
        encoder.setReturnCalls(bridgeCalls);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](1);
        actions[0].calls[0] = Call({target: actionTarget, value: BRIDGE_VALUE, data: ACTION_DATA});

        bytes32 messageHash = keccak256(
            MultichainMessages.encode({
                messageId: MultichainMessages.messageIdAt(address(senderHub), 0),
                receiverHub: senderHub.receiverHubs(actions[0].chainId),
                deadline: block.timestamp + MESSAGE_TIMEOUT,
                action: MultichainAction({chainId: actions[0].chainId, calls: actions[0].calls})
            })
        );

        vm.expectEmit(address(senderHub));
        emit ISenderHub.MultichainMessageSent(
            CHAIN_ID, address(bridge), messageHash, address(encoder)
        );

        vm.prank(admin);
        senderHub.sendMultichainActions{value: BRIDGE_VALUE}(actions);

        assertEq(encoder.encodeCount(), 1);
        assertEq(encoder.lastReceiverHub(), receiverHub);
        assertEq(encoder.lastChainId(), CHAIN_ID);
        assertEq(encoder.lastValue(), BRIDGE_VALUE);
        assertEq(
            encoder.lastMultichainMessage(),
            MultichainMessages.encode({
                messageId: MultichainMessages.messageIdAt(address(senderHub), 0),
                receiverHub: senderHub.receiverHubs(actions[0].chainId),
                deadline: block.timestamp + MESSAGE_TIMEOUT,
                action: MultichainAction({chainId: actions[0].chainId, calls: actions[0].calls})
            })
        );
        assertEq(bridge.callCount(), 1);
        assertEq(bridge.dataAt(0), BRIDGE_DATA);
        assertEq(bridge.valueAt(0), BRIDGE_VALUE);
        assertEq(address(bridge).balance, BRIDGE_VALUE);
    }

    function testSendMultichainActionsEncodesMessage() public {
        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](2);
        actions[0].calls[0] = Call({target: actionTarget, value: 0, data: FIRST_DATA});
        actions[0].calls[1] = Call({target: actionTarget, value: 0, data: SECOND_DATA});

        vm.prank(admin);
        senderHub.sendMultichainActions(actions);

        assertEq(
            encoder.lastMultichainMessage(),
            MultichainMessages.encode({
                messageId: MultichainMessages.messageIdAt(address(senderHub), 0),
                receiverHub: senderHub.receiverHubs(actions[0].chainId),
                deadline: block.timestamp + MESSAGE_TIMEOUT,
                action: MultichainAction({chainId: actions[0].chainId, calls: actions[0].calls})
            })
        );
    }

    function testSendMultichainActionsMessageLayout() public {
        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](1);
        actions[0].calls[0] = Call({target: actionTarget, value: BRIDGE_VALUE, data: ACTION_DATA});

        vm.warp(SEND_TIMESTAMP);

        vm.prank(admin);
        senderHub.sendMultichainActions(actions);

        bytes memory expected = bytes.concat(
            abi.encode(
                uint256(uint160(address(senderHub))) << 96,
                receiverHub,
                SEND_TIMESTAMP + MESSAGE_TIMEOUT,
                uint256(0x80),
                CHAIN_ID,
                uint256(0x40),
                uint256(1)
            ),
            abi.encode(
                uint256(0x20),
                actionTarget,
                BRIDGE_VALUE,
                uint256(0x60),
                uint256(ACTION_DATA.length),
                bytes32(ACTION_DATA)
            )
        );

        assertEq(encoder.lastMultichainMessage(), expected);
    }

    function testSendMultichainActionsSetsDeadline() public {
        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        vm.warp(SEND_TIMESTAMP);

        vm.prank(admin);
        senderHub.sendMultichainActions(actions);

        (,, uint256 deadline,) = MultichainMessages.decode(encoder.lastMultichainMessage());

        assertEq(deadline, SEND_TIMESTAMP + MESSAGE_TIMEOUT);
    }

    function testSendMultichainActionsDeadlineAfterSetMessageTimeout() public {
        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        vm.warp(SEND_TIMESTAMP);

        vm.prank(admin);
        senderHub.sendMultichainActions(actions);

        (,, uint256 firstDeadline,) = MultichainMessages.decode(encoder.lastMultichainMessage());

        vm.prank(admin);
        senderHub.setMessageTimeout(MESSAGE_TIMEOUT * 2);

        vm.prank(admin);
        senderHub.sendMultichainActions(actions);

        (,, uint256 secondDeadline,) = MultichainMessages.decode(encoder.lastMultichainMessage());

        assertEq(firstDeadline, SEND_TIMESTAMP + MESSAGE_TIMEOUT);
        assertEq(secondDeadline, SEND_TIMESTAMP + MESSAGE_TIMEOUT * 2);
    }

    function testSendMultichainActionsDeadlineAfterDecrease() public {
        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        vm.warp(SEND_TIMESTAMP);

        vm.prank(admin);
        senderHub.sendMultichainActions(actions);

        (,, uint256 firstDeadline,) = MultichainMessages.decode(encoder.lastMultichainMessage());

        vm.prank(admin);
        senderHub.setMessageTimeout(MIN_MESSAGE_TIMEOUT);

        vm.warp(SEND_TIMESTAMP + 1);

        vm.prank(admin);
        senderHub.sendMultichainActions(actions);

        (,, uint256 secondDeadline,) = MultichainMessages.decode(encoder.lastMultichainMessage());

        assertEq(firstDeadline, SEND_TIMESTAMP + MESSAGE_TIMEOUT);
        assertEq(secondDeadline, SEND_TIMESTAMP + 1 + MIN_MESSAGE_TIMEOUT);
    }

    function testSendMultichainActionsBindsDestination() public {
        vm.prank(admin);
        senderHub.setEncoder(OTHER_CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(OTHER_CHAIN_ID, otherReceiverHub);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = OTHER_CHAIN_ID;
        actions[0].calls = new Call[](1);
        actions[0].calls[0] = Call({target: actionTarget, value: 0, data: ACTION_DATA});

        vm.prank(admin);
        senderHub.sendMultichainActions(actions);

        (, address boundReceiverHub,, MultichainAction memory action) =
            MultichainMessages.decode(encoder.lastMultichainMessage());

        assertEq(action.chainId, OTHER_CHAIN_ID);
        assertEq(boundReceiverHub, otherReceiverHub);
        assertEq(encoder.lastReceiverHub(), otherReceiverHub);
        assertEq(action.calls.length, 1);
        assertEq(action.calls[0].data, ACTION_DATA);
    }

    function testSendMultichainActionsEmitsMessageHash() public {
        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        Call[] memory bridgeCalls = new Call[](1);
        bridgeCalls[0] = Call({target: address(bridge), value: 0, data: BRIDGE_DATA});
        encoder.setReturnCalls(bridgeCalls);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](2);
        actions[0].calls[0] = Call({target: actionTarget, value: 0, data: FIRST_DATA});
        actions[0].calls[1] = Call({target: actionTarget, value: 0, data: SECOND_DATA});

        vm.recordLogs();

        vm.prank(admin);
        senderHub.sendMultichainActions(actions);

        Vm.Log[] memory logs = vm.getRecordedLogs();

        assertEq(logs.length, 1);
        assertEq(logs[0].topics.length, 4);
        assertEq(logs[0].topics[0], ISenderHub.MultichainMessageSent.selector);
        assertEq(logs[0].topics[1], bytes32(CHAIN_ID));
        assertEq(logs[0].topics[2], bytes32(uint256(uint160(address(bridge)))));
        assertEq(logs[0].topics[3], keccak256(encoder.lastMultichainMessage()));
        assertEq(logs[0].data, abi.encode(address(encoder)));
    }

    function testSendMultichainActionsSumsCallValues() public {
        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](3);
        actions[0].calls[0] = Call({target: actionTarget, value: BRIDGE_VALUE, data: FIRST_DATA});
        actions[0].calls[1] = Call({target: actionTarget, value: 0, data: SECOND_DATA});
        actions[0].calls[2] = Call({target: actionTarget, value: SPENT_VALUE, data: THIRD_DATA});

        vm.prank(admin);
        senderHub.sendMultichainActions(actions);

        assertEq(encoder.lastValue(), BRIDGE_VALUE + SPENT_VALUE);
    }

    function testSendMultichainActionsCallValueOverflow() public {
        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](2);
        actions[0].calls[0] =
            Call({target: actionTarget, value: type(uint256).max, data: FIRST_DATA});
        actions[0].calls[1] = Call({target: actionTarget, value: 1, data: SECOND_DATA});

        vm.prank(admin);
        vm.expectRevert(stdError.arithmeticError);
        senderHub.sendMultichainActions(actions);
    }

    function testSendMultichainActionsCallValuesSumToMax() public {
        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](2);
        actions[0].calls[0] =
            Call({target: actionTarget, value: type(uint256).max - 1, data: FIRST_DATA});
        actions[0].calls[1] = Call({target: actionTarget, value: 1, data: SECOND_DATA});

        vm.prank(admin);
        senderHub.sendMultichainActions(actions);

        assertEq(encoder.lastValue(), type(uint256).max);
    }

    function testSendMultichainActionsCallValueOverflowEncoderNotSet() public {
        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](2);
        actions[0].calls[0] =
            Call({target: actionTarget, value: type(uint256).max, data: FIRST_DATA});
        actions[0].calls[1] = Call({target: actionTarget, value: 1, data: SECOND_DATA});

        vm.prank(admin);
        vm.expectRevert(abi.encodeWithSelector(ISenderHub.EncoderNotSet.selector, CHAIN_ID));
        senderHub.sendMultichainActions(actions);
    }

    function testSendMultichainActionsEmptyActions() public {
        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        MultichainAction[] memory actions = new MultichainAction[](0);

        vm.recordLogs();

        vm.prank(admin);
        senderHub.sendMultichainActions(actions);

        assertEq(vm.getRecordedLogs().length, 0);
        assertEq(encoder.encodeCount(), 0);
        assertEq(bridge.callCount(), 0);
    }

    function testSendMultichainActionsEmptyBridgeCalls() public {
        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        encoder.setReturnCalls(new Call[](0));

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        vm.recordLogs();

        vm.prank(admin);
        senderHub.sendMultichainActions(actions);

        assertEq(vm.getRecordedLogs().length, 0);
        assertEq(encoder.encodeCount(), 1);
        assertEq(bridge.callCount(), 0);
    }

    function testSendMultichainActionsMultipleBridgeCalls() public {
        vm.deal(admin, FUNDING);

        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        MockTarget secondBridge = new MockTarget();
        MockTarget thirdBridge = new MockTarget();

        Call[] memory bridgeCalls = new Call[](3);
        bridgeCalls[0] = Call({target: address(bridge), value: 0, data: FIRST_DATA});
        bridgeCalls[1] =
            Call({target: address(secondBridge), value: BRIDGE_VALUE, data: SECOND_DATA});
        bridgeCalls[2] =
            Call({target: address(thirdBridge), value: 2 * BRIDGE_VALUE, data: THIRD_DATA});
        encoder.setReturnCalls(bridgeCalls);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        bytes32 messageHash = keccak256(
            MultichainMessages.encode({
                messageId: MultichainMessages.messageIdAt(address(senderHub), 0),
                receiverHub: senderHub.receiverHubs(actions[0].chainId),
                deadline: block.timestamp + MESSAGE_TIMEOUT,
                action: MultichainAction({chainId: actions[0].chainId, calls: actions[0].calls})
            })
        );

        vm.recordLogs();

        vm.prank(admin);
        senderHub.sendMultichainActions{value: 3 * BRIDGE_VALUE}(actions);

        Vm.Log[] memory logs = vm.getRecordedLogs();

        assertEq(logs.length, 3);
        for (uint256 i; i < logs.length; i++) {
            assertEq(logs[i].emitter, address(senderHub));
            assertEq(logs[i].topics[0], ISenderHub.MultichainMessageSent.selector);
            assertEq(logs[i].topics[1], bytes32(CHAIN_ID));
            assertEq(logs[i].topics[3], messageHash);
            assertEq(logs[i].data, abi.encode(address(encoder)));
        }
        assertEq(logs[0].topics[2], bytes32(uint256(uint160(address(bridge)))));
        assertEq(logs[1].topics[2], bytes32(uint256(uint160(address(secondBridge)))));
        assertEq(logs[2].topics[2], bytes32(uint256(uint160(address(thirdBridge)))));
        assertEq(bridge.callCount(), 1);
        assertEq(bridge.lastData(), FIRST_DATA);
        assertEq(bridge.lastValue(), 0);
        assertEq(secondBridge.callCount(), 1);
        assertEq(secondBridge.lastData(), SECOND_DATA);
        assertEq(secondBridge.lastValue(), BRIDGE_VALUE);
        assertEq(thirdBridge.callCount(), 1);
        assertEq(thirdBridge.lastData(), THIRD_DATA);
        assertEq(thirdBridge.lastValue(), 2 * BRIDGE_VALUE);
    }

    function testSendMultichainActionsMultipleActions() public {
        MockEncoder encoderB = new MockEncoder();
        MockEncoder encoderC = new MockEncoder();
        MockTarget bridgeB = new MockTarget();
        MockTarget bridgeC = new MockTarget();

        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setEncoder(OTHER_CHAIN_ID, address(encoderB));

        vm.prank(admin);
        senderHub.setEncoder(THIRD_CHAIN_ID, address(encoderC));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        vm.prank(admin);
        senderHub.setReceiverHub(OTHER_CHAIN_ID, otherReceiverHub);

        vm.prank(admin);
        senderHub.setReceiverHub(THIRD_CHAIN_ID, thirdReceiverHub);

        Call[] memory bridgeCalls = new Call[](1);
        bridgeCalls[0] = Call({target: address(bridge), value: 0, data: FIRST_DATA});
        encoder.setReturnCalls(bridgeCalls);
        bridgeCalls[0] = Call({target: address(bridgeB), value: 0, data: SECOND_DATA});
        encoderB.setReturnCalls(bridgeCalls);
        bridgeCalls[0] = Call({target: address(bridgeC), value: 0, data: THIRD_DATA});
        encoderC.setReturnCalls(bridgeCalls);

        MultichainAction[] memory actions = new MultichainAction[](3);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);
        actions[1].chainId = OTHER_CHAIN_ID;
        actions[1].calls = new Call[](0);
        actions[2].chainId = THIRD_CHAIN_ID;
        actions[2].calls = new Call[](0);

        vm.expectEmit(address(senderHub));
        emit ISenderHub.MultichainMessageSent(
            CHAIN_ID,
            address(bridge),
            keccak256(
                MultichainMessages.encode({
                    messageId: MultichainMessages.messageIdAt(address(senderHub), 0),
                    receiverHub: senderHub.receiverHubs(actions[0].chainId),
                    deadline: block.timestamp + MESSAGE_TIMEOUT,
                    action: MultichainAction({chainId: actions[0].chainId, calls: actions[0].calls})
                })
            ),
            address(encoder)
        );
        vm.expectEmit(address(senderHub));
        emit ISenderHub.MultichainMessageSent(
            OTHER_CHAIN_ID,
            address(bridgeB),
            keccak256(
                MultichainMessages.encode({
                    messageId: MultichainMessages.messageIdAt(address(senderHub), 1),
                    receiverHub: senderHub.receiverHubs(actions[1].chainId),
                    deadline: block.timestamp + MESSAGE_TIMEOUT,
                    action: MultichainAction({chainId: actions[1].chainId, calls: actions[1].calls})
                })
            ),
            address(encoderB)
        );
        vm.expectEmit(address(senderHub));
        emit ISenderHub.MultichainMessageSent(
            THIRD_CHAIN_ID,
            address(bridgeC),
            keccak256(
                MultichainMessages.encode({
                    messageId: MultichainMessages.messageIdAt(address(senderHub), 2),
                    receiverHub: senderHub.receiverHubs(actions[2].chainId),
                    deadline: block.timestamp + MESSAGE_TIMEOUT,
                    action: MultichainAction({chainId: actions[2].chainId, calls: actions[2].calls})
                })
            ),
            address(encoderC)
        );

        vm.prank(admin);
        senderHub.sendMultichainActions(actions);

        assertEq(encoder.lastReceiverHub(), receiverHub);
        assertEq(encoderB.lastReceiverHub(), otherReceiverHub);
        assertEq(encoderC.lastReceiverHub(), thirdReceiverHub);
        assertEq(bridge.dataAt(0), FIRST_DATA);
        assertEq(bridgeB.dataAt(0), SECOND_DATA);
        assertEq(bridgeC.dataAt(0), THIRD_DATA);
    }

    function testSendMultichainActionsMultipleActionsEncodesEachMessage() public {
        MockEncoder encoderB = new MockEncoder();
        MockEncoder encoderC = new MockEncoder();

        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setEncoder(OTHER_CHAIN_ID, address(encoderB));

        vm.prank(admin);
        senderHub.setEncoder(THIRD_CHAIN_ID, address(encoderC));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        vm.prank(admin);
        senderHub.setReceiverHub(OTHER_CHAIN_ID, otherReceiverHub);

        vm.prank(admin);
        senderHub.setReceiverHub(THIRD_CHAIN_ID, thirdReceiverHub);

        MultichainAction[] memory actions = new MultichainAction[](3);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](1);
        actions[0].calls[0] = Call({target: actionTarget, value: BRIDGE_VALUE, data: FIRST_DATA});
        actions[1].chainId = OTHER_CHAIN_ID;
        actions[1].calls = new Call[](2);
        actions[1].calls[0] = Call({target: actionTarget, value: SPENT_VALUE, data: SECOND_DATA});
        actions[1].calls[1] = Call({target: actionTarget, value: SPENT_VALUE, data: THIRD_DATA});
        actions[2].chainId = THIRD_CHAIN_ID;
        actions[2].calls = new Call[](1);
        actions[2].calls[0] = Call({target: actionTarget, value: 0, data: ACTION_DATA});

        vm.prank(admin);
        senderHub.sendMultichainActions(actions);

        assertEq(encoder.lastChainId(), CHAIN_ID);
        assertEq(encoder.lastReceiverHub(), receiverHub);
        assertEq(encoder.lastValue(), BRIDGE_VALUE);
        assertEq(
            encoder.lastMultichainMessage(),
            MultichainMessages.encode({
                messageId: MultichainMessages.messageIdAt(address(senderHub), 0),
                receiverHub: senderHub.receiverHubs(actions[0].chainId),
                deadline: block.timestamp + MESSAGE_TIMEOUT,
                action: MultichainAction({chainId: actions[0].chainId, calls: actions[0].calls})
            })
        );
        assertEq(encoderB.lastChainId(), OTHER_CHAIN_ID);
        assertEq(encoderB.lastReceiverHub(), otherReceiverHub);
        assertEq(encoderB.lastValue(), SPENT_VALUE * 2);
        assertEq(
            encoderB.lastMultichainMessage(),
            MultichainMessages.encode({
                messageId: MultichainMessages.messageIdAt(address(senderHub), 1),
                receiverHub: senderHub.receiverHubs(actions[1].chainId),
                deadline: block.timestamp + MESSAGE_TIMEOUT,
                action: MultichainAction({chainId: actions[1].chainId, calls: actions[1].calls})
            })
        );
        assertEq(encoderC.lastChainId(), THIRD_CHAIN_ID);
        assertEq(encoderC.lastReceiverHub(), thirdReceiverHub);
        assertEq(encoderC.lastValue(), 0);
        assertEq(
            encoderC.lastMultichainMessage(),
            MultichainMessages.encode({
                messageId: MultichainMessages.messageIdAt(address(senderHub), 2),
                receiverHub: senderHub.receiverHubs(actions[2].chainId),
                deadline: block.timestamp + MESSAGE_TIMEOUT,
                action: MultichainAction({chainId: actions[2].chainId, calls: actions[2].calls})
            })
        );
    }

    function testSendMultichainActionsSameChainIdTwice() public {
        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        Call[] memory bridgeCalls = new Call[](1);
        bridgeCalls[0] = Call({target: address(bridge), value: 0, data: BRIDGE_DATA});
        encoder.setReturnCalls(bridgeCalls);

        MultichainAction[] memory actions = new MultichainAction[](2);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);
        actions[1].chainId = CHAIN_ID;
        actions[1].calls = new Call[](0);

        bytes32 firstMessageHash = keccak256(
            MultichainMessages.encode({
                messageId: MultichainMessages.messageIdAt(address(senderHub), 0),
                receiverHub: senderHub.receiverHubs(actions[0].chainId),
                deadline: block.timestamp + MESSAGE_TIMEOUT,
                action: MultichainAction({chainId: actions[0].chainId, calls: actions[0].calls})
            })
        );

        bytes32 secondMessageHash = keccak256(
            MultichainMessages.encode({
                messageId: MultichainMessages.messageIdAt(address(senderHub), 1),
                receiverHub: senderHub.receiverHubs(actions[1].chainId),
                deadline: block.timestamp + MESSAGE_TIMEOUT,
                action: MultichainAction({chainId: actions[1].chainId, calls: actions[1].calls})
            })
        );

        vm.expectEmit(address(senderHub));
        emit ISenderHub.MultichainMessageSent(
            CHAIN_ID, address(bridge), firstMessageHash, address(encoder)
        );
        vm.expectEmit(address(senderHub));
        emit ISenderHub.MultichainMessageSent(
            CHAIN_ID, address(bridge), secondMessageHash, address(encoder)
        );

        vm.prank(admin);
        senderHub.sendMultichainActions(actions);

        assertEq(encoder.encodeCount(), 2);
        assertEq(bridge.callCount(), 2);
    }

    function testSendMultichainActionsMessageId() public {
        MockEncoder otherEncoder = new MockEncoder();

        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        vm.prank(admin);
        senderHub.setEncoder(OTHER_CHAIN_ID, address(otherEncoder));

        vm.prank(admin);
        senderHub.setReceiverHub(OTHER_CHAIN_ID, otherReceiverHub);

        MultichainAction[] memory actions = new MultichainAction[](2);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);
        actions[1].chainId = OTHER_CHAIN_ID;
        actions[1].calls = new Call[](0);

        assertEq(senderHub.nextMessageId(), MultichainMessages.messageIdAt(address(senderHub), 0));

        vm.prank(admin);
        senderHub.sendMultichainActions(actions);

        assertEq(
            MultichainMessages.messageIdOf(encoder.lastMultichainMessage()),
            MultichainMessages.messageIdAt(address(senderHub), 0)
        );
        assertEq(
            MultichainMessages.messageIdOf(otherEncoder.lastMultichainMessage()),
            MultichainMessages.messageIdAt(address(senderHub), 1)
        );
        assertEq(senderHub.nextMessageId(), MultichainMessages.messageIdAt(address(senderHub), 2));

        vm.prank(admin);
        senderHub.sendMultichainActions(actions);

        assertEq(
            MultichainMessages.messageIdOf(encoder.lastMultichainMessage()),
            MultichainMessages.messageIdAt(address(senderHub), 2)
        );
        assertEq(
            MultichainMessages.messageIdOf(otherEncoder.lastMultichainMessage()),
            MultichainMessages.messageIdAt(address(senderHub), 3)
        );
        assertEq(senderHub.nextMessageId(), MultichainMessages.messageIdAt(address(senderHub), 4));
    }

    function testSendMultichainActionsReplacementSenderHub() public {
        MockEncoder otherEncoder = new MockEncoder();

        vm.startPrank(admin);
        SenderHub otherSenderHub = new SenderHub(MIN_MESSAGE_TIMEOUT, MESSAGE_TIMEOUT);
        senderHub.setEncoder(CHAIN_ID, address(encoder));
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);
        otherSenderHub.setEncoder(CHAIN_ID, address(otherEncoder));
        otherSenderHub.setReceiverHub(CHAIN_ID, receiverHub);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](1);
        actions[0].calls[0] = Call({target: actionTarget, value: 0, data: ACTION_DATA});

        senderHub.sendMultichainActions(actions);
        otherSenderHub.sendMultichainActions(actions);
        vm.stopPrank();

        (uint256 messageId, address hub, uint256 messageDeadline, MultichainAction memory action) =
            MultichainMessages.decode(encoder.lastMultichainMessage());
        (
            uint256 otherMessageId,
            address otherHub,
            uint256 otherDeadline,
            MultichainAction memory otherAction
        ) = MultichainMessages.decode(otherEncoder.lastMultichainMessage());

        assertEq(hub, otherHub);
        assertEq(messageDeadline, otherDeadline);
        assertEq(abi.encode(action), abi.encode(otherAction));
        assertNotEq(messageId, otherMessageId);
        assertNotEq(
            keccak256(encoder.lastMultichainMessage()),
            keccak256(otherEncoder.lastMultichainMessage())
        );
    }

    function testSendMultichainActionsMultipleBridgeCallsShareMessageId() public {
        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        MockTarget secondBridge = new MockTarget();

        Call[] memory bridgeCalls = new Call[](2);
        bridgeCalls[0] = Call({target: address(bridge), value: 0, data: FIRST_DATA});
        bridgeCalls[1] = Call({target: address(secondBridge), value: 0, data: SECOND_DATA});
        encoder.setReturnCalls(bridgeCalls);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        vm.recordLogs();

        vm.prank(admin);
        senderHub.sendMultichainActions(actions);

        Vm.Log[] memory logs = vm.getRecordedLogs();

        assertEq(logs.length, 2);
        assertEq(logs[0].topics[3], keccak256(encoder.lastMultichainMessage()));
        assertEq(logs[1].topics[3], keccak256(encoder.lastMultichainMessage()));
        assertEq(
            MultichainMessages.messageIdOf(encoder.lastMultichainMessage()),
            MultichainMessages.messageIdAt(address(senderHub), 0)
        );
        assertEq(senderHub.nextMessageId(), MultichainMessages.messageIdAt(address(senderHub), 1));
    }

    function testSendMultichainActionsRevertKeepsNextMessageId() public {
        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        Call[] memory bridgeCalls = new Call[](1);
        bridgeCalls[0] = Call({target: address(bridge), value: 0, data: BRIDGE_DATA});
        encoder.setReturnCalls(bridgeCalls);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        vm.prank(admin);
        senderHub.sendMultichainActions(actions);

        bridge.setRevert(true);

        vm.prank(admin);
        vm.expectRevert(
            abi.encodeWithSelector(
                ISenderHub.CallFail.selector,
                address(bridge),
                abi.encodeWithSelector(MockTarget.MockTargetRevert.selector, 1)
            )
        );
        senderHub.sendMultichainActions(actions);

        assertEq(senderHub.nextMessageId(), MultichainMessages.messageIdAt(address(senderHub), 1));

        bridge.setRevert(false);

        vm.prank(admin);
        senderHub.sendMultichainActions(actions);

        assertEq(
            MultichainMessages.messageIdOf(encoder.lastMultichainMessage()),
            MultichainMessages.messageIdAt(address(senderHub), 1)
        );
    }

    function testSendMultichainActionsReentrantSendMessageId() public {
        MockEncoder otherEncoder = new MockEncoder();

        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        vm.prank(admin);
        senderHub.setEncoder(OTHER_CHAIN_ID, address(otherEncoder));

        vm.prank(admin);
        senderHub.setReceiverHub(OTHER_CHAIN_ID, otherReceiverHub);

        vm.prank(admin);
        senderHub.transferOwnership(address(encoder));

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        MultichainAction[] memory nestedActions = new MultichainAction[](1);
        nestedActions[0].chainId = OTHER_CHAIN_ID;
        nestedActions[0].calls = new Call[](0);

        encoder.setReenter(
            address(senderHub), abi.encodeCall(SenderHub.sendMultichainActions, (nestedActions))
        );

        vm.prank(address(encoder));
        senderHub.sendMultichainActions(actions);

        assertEq(encoder.encodeCount(), 1);
        assertEq(otherEncoder.encodeCount(), 1);
        assertEq(
            MultichainMessages.messageIdOf(encoder.lastMultichainMessage()),
            MultichainMessages.messageIdAt(address(senderHub), 0)
        );
        assertEq(
            MultichainMessages.messageIdOf(otherEncoder.lastMultichainMessage()),
            MultichainMessages.messageIdAt(address(senderHub), 1)
        );
        assertEq(senderHub.nextMessageId(), MultichainMessages.messageIdAt(address(senderHub), 2));
    }

    function testSendMultichainActionsEncoderNotSet() public {
        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        assertEq(senderHub.encoders(CHAIN_ID), address(0x00));

        vm.prank(admin);
        vm.expectRevert(abi.encodeWithSelector(ISenderHub.EncoderNotSet.selector, CHAIN_ID));
        senderHub.sendMultichainActions(actions);
    }

    function testSendMultichainActionsReceiverHubNotSet() public {
        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        assertEq(senderHub.receiverHubs(CHAIN_ID), address(0x00));

        vm.prank(admin);
        vm.expectRevert(abi.encodeWithSelector(ISenderHub.ReceiverHubNotSet.selector, CHAIN_ID));
        senderHub.sendMultichainActions(actions);
    }

    function testSendMultichainActionsReceiverHubNotSetBeforeCallValueOverflow() public {
        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](2);
        actions[0].calls[0] =
            Call({target: actionTarget, value: type(uint256).max, data: FIRST_DATA});
        actions[0].calls[1] = Call({target: actionTarget, value: 1, data: SECOND_DATA});

        vm.prank(admin);
        vm.expectRevert(abi.encodeWithSelector(ISenderHub.ReceiverHubNotSet.selector, CHAIN_ID));
        senderHub.sendMultichainActions(actions);
    }

    function testSendMultichainActionsReceiverHubNotSetBeforeEncode() public {
        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        encoder.setRevert(true, abi.encodeWithSelector(IEncoder.BridgeNotSet.selector));

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        vm.prank(admin);
        vm.expectRevert(abi.encodeWithSelector(ISenderHub.ReceiverHubNotSet.selector, CHAIN_ID));
        senderHub.sendMultichainActions(actions);
    }

    function testSendMultichainActionsReceiverHubUnset() public {
        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, address(0x00));

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        vm.prank(admin);
        vm.expectRevert(abi.encodeWithSelector(ISenderHub.ReceiverHubNotSet.selector, CHAIN_ID));
        senderHub.sendMultichainActions(actions);
    }

    function testSendMultichainActionsEncoderNotSetBeforeReceiverHub() public {
        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        assertEq(senderHub.encoders(CHAIN_ID), address(0x00));
        assertEq(senderHub.receiverHubs(CHAIN_ID), address(0x00));

        vm.prank(admin);
        vm.expectRevert(abi.encodeWithSelector(ISenderHub.EncoderNotSet.selector, CHAIN_ID));
        senderHub.sendMultichainActions(actions);
    }

    function testSendMultichainActionsEncoderReverts() public {
        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        encoder.setRevert(true, abi.encodeWithSelector(IEncoder.InvalidCallValue.selector));

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        vm.prank(admin);
        vm.expectRevert(IEncoder.InvalidCallValue.selector);
        senderHub.sendMultichainActions(actions);
    }

    function testSendMultichainActionsEncoderNotAContract() public {
        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, encoderEoa);

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        assertEq(encoderEoa.code.length, 0);

        vm.prank(admin);
        (bool success, bytes memory returnData) =
            address(senderHub).call(abi.encodeCall(SenderHub.sendMultichainActions, (actions)));

        assertFalse(success);
        assertEq(returnData.length, 0);
    }

    function testSendMultichainActionsBridgeCallReverts() public {
        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        bridge.setRevert(true);

        Call[] memory bridgeCalls = new Call[](1);
        bridgeCalls[0] = Call({target: address(bridge), value: 0, data: BRIDGE_DATA});
        encoder.setReturnCalls(bridgeCalls);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        vm.prank(admin);
        (bool success, bytes memory returnData) =
            address(senderHub).call(abi.encodeCall(SenderHub.sendMultichainActions, (actions)));

        assertFalse(success);
        assertEq(
            returnData,
            abi.encodeWithSelector(
                ISenderHub.CallFail.selector,
                address(bridge),
                abi.encodeWithSelector(MockTarget.MockTargetRevert.selector, uint256(0))
            )
        );
    }

    function testSendMultichainActionsLaterBridgeCallReverts() public {
        MockEncoder encoderB = new MockEncoder();
        MockTarget bridgeB = new MockTarget();

        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setEncoder(OTHER_CHAIN_ID, address(encoderB));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        vm.prank(admin);
        senderHub.setReceiverHub(OTHER_CHAIN_ID, otherReceiverHub);

        bridgeB.setRevert(true);

        Call[] memory bridgeCalls = new Call[](1);
        bridgeCalls[0] = Call({target: address(bridge), value: 0, data: FIRST_DATA});
        encoder.setReturnCalls(bridgeCalls);
        bridgeCalls[0] = Call({target: address(bridgeB), value: 0, data: SECOND_DATA});
        encoderB.setReturnCalls(bridgeCalls);

        MultichainAction[] memory actions = new MultichainAction[](2);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);
        actions[1].chainId = OTHER_CHAIN_ID;
        actions[1].calls = new Call[](0);

        vm.prank(admin);
        (bool success, bytes memory returnData) =
            address(senderHub).call(abi.encodeCall(SenderHub.sendMultichainActions, (actions)));

        assertFalse(success);
        assertEq(
            returnData,
            abi.encodeWithSelector(
                ISenderHub.CallFail.selector,
                address(bridgeB),
                abi.encodeWithSelector(MockTarget.MockTargetRevert.selector, uint256(0))
            )
        );
    }

    function testSendMultichainActionsSecondBridgeCallReverts() public {
        MockTarget secondBridge = new MockTarget();

        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        Call[] memory bridgeCalls = new Call[](2);
        bridgeCalls[0] = Call({target: address(bridge), value: 0, data: FIRST_DATA});
        bridgeCalls[1] = Call({target: address(secondBridge), value: 0, data: SECOND_DATA});
        encoder.setReturnCalls(bridgeCalls);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        secondBridge.setRevert(true);

        vm.prank(admin);
        (bool success, bytes memory returnData) =
            address(senderHub).call(abi.encodeCall(SenderHub.sendMultichainActions, (actions)));

        assertFalse(success);
        assertEq(
            returnData,
            abi.encodeWithSelector(
                ISenderHub.CallFail.selector,
                address(secondBridge),
                abi.encodeWithSelector(MockTarget.MockTargetRevert.selector, uint256(0))
            )
        );
        assertEq(bridge.callCount(), 0);
        assertEq(senderHub.nextMessageId(), MultichainMessages.messageIdAt(address(senderHub), 0));

        secondBridge.setRevert(false);

        vm.prank(admin);
        senderHub.sendMultichainActions(actions);

        assertEq(bridge.callCount(), 1);
        assertEq(secondBridge.callCount(), 1);
        assertEq(senderHub.nextMessageId(), MultichainMessages.messageIdAt(address(senderHub), 1));
    }

    function testSendMultichainActionsInsufficientValue() public {
        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        Call[] memory bridgeCalls = new Call[](1);
        bridgeCalls[0] = Call({target: address(bridge), value: BRIDGE_VALUE, data: BRIDGE_DATA});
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
            returnData,
            abi.encodeWithSelector(ISenderHub.CallFail.selector, address(bridge), bytes(""))
        );
        assertEq(bridge.callCount(), 0);
    }

    function testSendMultichainActionsExcessValue() public {
        vm.deal(admin, FUNDING);

        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        Call[] memory bridgeCalls = new Call[](1);
        bridgeCalls[0] = Call({target: address(bridge), value: SPENT_VALUE, data: BRIDGE_DATA});
        encoder.setReturnCalls(bridgeCalls);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        vm.prank(admin);
        senderHub.sendMultichainActions{value: BRIDGE_VALUE}(actions);

        assertEq(address(bridge).balance, SPENT_VALUE);
        assertEq(address(senderHub).balance, BRIDGE_VALUE - SPENT_VALUE);
    }

    function testSendMultichainActionsZeroValue() public {
        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        Call[] memory bridgeCalls = new Call[](1);
        bridgeCalls[0] = Call({target: address(bridge), value: 0, data: BRIDGE_DATA});
        encoder.setReturnCalls(bridgeCalls);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        vm.prank(admin);
        senderHub.sendMultichainActions{value: 0}(actions);

        assertEq(bridge.callCount(), 1);
        assertEq(bridge.valueAt(0), 0);
        assertEq(address(senderHub).balance, 0);
    }

    function testSendMultichainActionsNotOwner() public {
        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        Call[] memory bridgeCalls = new Call[](1);
        bridgeCalls[0] = Call({target: address(bridge), value: 0, data: BRIDGE_DATA});
        encoder.setReturnCalls(bridgeCalls);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        vm.prank(bob);
        vm.expectRevert("UNAUTHORIZED");
        senderHub.sendMultichainActions(actions);

        assertEq(bridge.callCount(), 0);
        assertEq(encoder.encodeCount(), 0);
    }

    function testSendMultichainActionsNotOwnerWithValue() public {
        vm.deal(bob, FUNDING);

        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        Call[] memory bridgeCalls = new Call[](1);
        bridgeCalls[0] = Call({target: address(bridge), value: 0, data: BRIDGE_DATA});
        encoder.setReturnCalls(bridgeCalls);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        vm.prank(bob);
        vm.expectRevert("UNAUTHORIZED");
        senderHub.sendMultichainActions{value: BRIDGE_VALUE}(actions);

        assertEq(bridge.callCount(), 0);
        assertEq(encoder.encodeCount(), 0);
        assertEq(address(senderHub).balance, 0);
    }

    function testWithdraw() public {
        vm.deal(admin, FUNDING);

        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        Call[] memory bridgeCalls = new Call[](1);
        bridgeCalls[0] = Call({target: address(bridge), value: SPENT_VALUE, data: BRIDGE_DATA});
        encoder.setReturnCalls(bridgeCalls);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        vm.prank(admin);
        senderHub.sendMultichainActions{value: BRIDGE_VALUE}(actions);

        assertEq(address(senderHub).balance, BRIDGE_VALUE - SPENT_VALUE);
        assertEq(admin.balance, FUNDING - BRIDGE_VALUE);

        vm.prank(admin);
        senderHub.withdraw();

        assertEq(address(senderHub).balance, 0);
        assertEq(admin.balance, FUNDING - SPENT_VALUE);
        assertEq(address(bridge).balance, SPENT_VALUE);
    }

    function testWithdrawZeroBalance() public {
        assertEq(address(senderHub).balance, 0);

        vm.prank(admin);
        senderHub.withdraw();

        assertEq(address(senderHub).balance, 0);
        assertEq(admin.balance, 0);
    }

    function testWithdrawNotOwner() public {
        vm.deal(address(senderHub), BRIDGE_VALUE);

        vm.prank(bob);
        vm.expectRevert("UNAUTHORIZED");
        senderHub.withdraw();

        assertEq(address(senderHub).balance, BRIDGE_VALUE);
        assertEq(bob.balance, 0);
    }

    function testWithdrawAfterOwnershipTransfer() public {
        vm.deal(address(senderHub), BRIDGE_VALUE);

        vm.prank(admin);
        senderHub.transferOwnership(bob);

        vm.prank(admin);
        vm.expectRevert("UNAUTHORIZED");
        senderHub.withdraw();

        vm.prank(bob);
        senderHub.withdraw();

        assertEq(address(senderHub).balance, 0);
        assertEq(bob.balance, BRIDGE_VALUE);
        assertEq(admin.balance, 0);
    }

    function testWithdrawOwnerRejectsEther() public {
        // The mock encoder has no `receive` or `fallback`, so it cannot take Ether.
        vm.prank(address(encoder));
        SenderHub rejecting = new SenderHub(MIN_MESSAGE_TIMEOUT, MESSAGE_TIMEOUT);

        vm.deal(address(rejecting), BRIDGE_VALUE);

        vm.prank(address(encoder));
        vm.expectRevert(ISenderHub.WithdrawFail.selector);
        rejecting.withdraw();

        assertEq(address(rejecting).balance, BRIDGE_VALUE);
    }

    function testWithdrawThenSend() public {
        vm.deal(admin, FUNDING);
        vm.deal(address(senderHub), BRIDGE_VALUE);

        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        Call[] memory bridgeCalls = new Call[](1);
        bridgeCalls[0] = Call({target: address(bridge), value: BRIDGE_VALUE, data: BRIDGE_DATA});
        encoder.setReturnCalls(bridgeCalls);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        vm.prank(admin);
        senderHub.withdraw();

        // The balance an earlier send left is gone, so a send without value no longer has it to spend.
        vm.prank(admin);
        (bool success, bytes memory returnData) =
            address(senderHub).call(abi.encodeCall(SenderHub.sendMultichainActions, (actions)));

        assertFalse(success);
        assertEq(
            returnData,
            abi.encodeWithSelector(ISenderHub.CallFail.selector, address(bridge), bytes(""))
        );

        vm.prank(admin);
        senderHub.sendMultichainActions{value: BRIDGE_VALUE}(actions);

        assertEq(bridge.callCount(), 1);
        assertEq(address(bridge).balance, BRIDGE_VALUE);
        assertEq(address(senderHub).balance, 0);
    }

    function testWithdrawReenteredByBridge() public {
        vm.deal(admin, FUNDING);

        vm.prank(admin);
        senderHub.setEncoder(CHAIN_ID, address(encoder));

        vm.prank(admin);
        senderHub.setReceiverHub(CHAIN_ID, receiverHub);

        // The bridge is not the owner, so it cannot withdraw the hub's Ether in the middle of a send.
        bridge.setReenter(address(senderHub), abi.encodeCall(SenderHub.withdraw, ()), 0);

        Call[] memory bridgeCalls = new Call[](1);
        bridgeCalls[0] = Call({target: address(bridge), value: 0, data: BRIDGE_DATA});
        encoder.setReturnCalls(bridgeCalls);

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0].chainId = CHAIN_ID;
        actions[0].calls = new Call[](0);

        vm.prank(admin);
        (bool success, bytes memory returnData) = address(senderHub).call{value: BRIDGE_VALUE}(
            abi.encodeCall(SenderHub.sendMultichainActions, (actions))
        );

        assertFalse(success);
        assertEq(
            returnData,
            abi.encodeWithSelector(ISenderHub.CallFail.selector, address(bridge), bytes(""))
        );
        assertEq(admin.balance, FUNDING);
        assertEq(address(senderHub).balance, 0);
    }

    function testEncodersDefault() public view {
        assertEq(senderHub.encoders(0), address(0x00));
        assertEq(senderHub.encoders(CHAIN_ID), address(0x00));
        assertEq(senderHub.encoders(type(uint256).max), address(0x00));
    }

    function testReceiverHubsDefault() public view {
        assertEq(senderHub.receiverHubs(0), address(0x00));
        assertEq(senderHub.receiverHubs(CHAIN_ID), address(0x00));
        assertEq(senderHub.receiverHubs(type(uint256).max), address(0x00));
    }
}

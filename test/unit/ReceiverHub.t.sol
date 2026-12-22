// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {Test, Vm} from "lib/forge-std/src/Test.sol";
import {Owned} from "lib/solmate/src/auth/Owned.sol";
import {ReceiverHub} from "src/ReceiverHub.sol";
import {IReceiverHub} from "src/interfaces/IReceiverHub.sol";
import {IDecoder} from "src/interfaces/modules/IDecoder.sol";
import {Call} from "src/types/Call.sol";
import {MultichainAction} from "src/types/MultichainAction.sol";
import {MultichainMessage} from "src/types/MultichainMessage.sol";
import {MockDecoder} from "test/mocks/MockDecoder.sol";
import {MockTarget} from "test/mocks/MockTarget.sol";

contract ReceiverHubTest is Test {
    ReceiverHub internal receiverHub;
    MockDecoder internal decoder;
    MockTarget internal target;

    address internal admin = vm.addr(1);
    address internal bob = vm.addr(2);
    address internal relayer = vm.addr(3);
    address internal otherDecoder = vm.addr(4);
    address internal decoderEoa = vm.addr(5);
    address internal eoaTarget = vm.addr(6);
    address internal otherReceiverHub = vm.addr(7);

    uint256 internal constant OTHER_CHAIN_ID = 42161;

    bytes4 internal constant DECODER_SELECTOR = 0x11223344;
    bytes4 internal constant OTHER_SELECTOR = 0xdeadbeef;
    bytes4 internal constant ZERO_SELECTOR = 0x00000000;
    bytes4 internal constant PADDED_SELECTOR = 0xab000000;
    bytes4 internal constant OWNER_SELECTOR = bytes4(keccak256("owner()"));
    bytes4 internal constant ERC165_INTERFACE_ID = 0x01ffc9a7;
    bytes4 internal constant OTHER_INTERFACE_ID = 0xa1b2c3d4;
    bytes4 internal constant UNSUPPORTED_INTERFACE_ID = 0xffffffff;

    bytes internal constant DISPATCH_CALLDATA = hex"11223344";
    bytes internal constant DISPATCH_CALLDATA_WITH_SUFFIX = hex"1122334455";
    bytes internal constant SHORT_CALLDATA = hex"ab";
    bytes internal constant ZERO_CALLDATA = hex"00000000";

    bytes internal constant CALL_DATA = hex"c0ffee";
    bytes internal constant MALFORMED_MESSAGE = hex"deadbeef";
    bytes internal constant TRAILING_BYTE = hex"ff";
    bytes internal constant FIRST_DATA = hex"01";
    bytes internal constant SECOND_DATA = hex"02";
    bytes internal constant THIRD_DATA = hex"03";

    uint256 internal constant CALL_VALUE = 1 ether;
    uint256 internal constant FUNDING = 6 ether;
    uint256 internal constant DEADLINE = 1_800_000_000;

    function setUp() public {
        vm.prank(admin);
        receiverHub = new ReceiverHub();

        decoder = new MockDecoder();
        target = new MockTarget();
    }

    function testConstructor() public {
        vm.expectEmit();
        emit Owned.OwnershipTransferred(address(0x00), admin);
        vm.expectEmit();
        emit IReceiverHub.SetSupportsInterface(ERC165_INTERFACE_ID, true);

        vm.prank(admin);
        ReceiverHub fresh = new ReceiverHub();

        assertEq(fresh.owner(), admin);
        assertTrue(fresh.supportsInterface(ERC165_INTERFACE_ID));
    }

    function testSetDecoder() public {
        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.SetDecoder(DECODER_SELECTOR, address(decoder));

        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        assertEq(receiverHub.decoders(DECODER_SELECTOR), address(decoder));
    }

    function testSetDecoderOverwrite() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        MockDecoder second = new MockDecoder();

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.SetDecoder(DECODER_SELECTOR, address(second));

        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(second));

        assertEq(receiverHub.decoders(DECODER_SELECTOR), address(second));
    }

    function testSetDecoderZeroAddress() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.SetDecoder(DECODER_SELECTOR, address(0x00));

        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(0x00));

        assertEq(receiverHub.decoders(DECODER_SELECTOR), address(0x00));

        vm.prank(relayer);
        (bool success, bytes memory returnData) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertFalse(success);
        assertEq(
            returnData,
            abi.encodeWithSelector(IReceiverHub.NoDecoderForSelector.selector, DECODER_SELECTOR)
        );
    }

    function testSetDecoderZeroSelector() public {
        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.SetDecoder(ZERO_SELECTOR, address(decoder));

        vm.prank(admin);
        receiverHub.setDecoder(ZERO_SELECTOR, address(decoder));

        assertEq(receiverHub.decoders(ZERO_SELECTOR), address(decoder));
    }

    function testSetDecoderNotOwner() public {
        vm.prank(bob);
        vm.expectRevert("UNAUTHORIZED");
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        assertEq(receiverHub.decoders(DECODER_SELECTOR), address(0x00));
    }

    function testSetSupportsInterface() public {
        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.SetSupportsInterface(OTHER_INTERFACE_ID, true);

        vm.prank(admin);
        receiverHub.setSupportsInterface(OTHER_INTERFACE_ID, true);

        assertTrue(receiverHub.supportsInterface(OTHER_INTERFACE_ID));
    }

    function testSetSupportsInterfaceFalse() public {
        vm.prank(admin);
        receiverHub.setSupportsInterface(OTHER_INTERFACE_ID, true);

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.SetSupportsInterface(OTHER_INTERFACE_ID, false);

        vm.prank(admin);
        receiverHub.setSupportsInterface(OTHER_INTERFACE_ID, false);

        assertFalse(receiverHub.supportsInterface(OTHER_INTERFACE_ID));
    }

    function testSetSupportsInterfaceNotOwner() public {
        vm.prank(bob);
        vm.expectRevert("UNAUTHORIZED");
        receiverHub.setSupportsInterface(OTHER_INTERFACE_ID, true);

        assertFalse(receiverHub.supportsInterface(OTHER_INTERFACE_ID));
    }

    function testSupportsInterfaceDefault() public view {
        assertTrue(receiverHub.supportsInterface(ERC165_INTERFACE_ID));
        assertFalse(receiverHub.supportsInterface(OTHER_INTERFACE_ID));
        assertFalse(receiverHub.supportsInterface(ZERO_SELECTOR));
        assertFalse(receiverHub.supportsInterface(UNSUPPORTED_INTERFACE_ID));
    }

    function testFallback() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        decoder.setReturnCalls(calls);

        bytes32 messageHash = keccak256(
            abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: address(receiverHub),
                    deadline: type(uint256).max,
                    action: MultichainAction({chainId: block.chainid, calls: calls})
                })
            )
        );

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            messageHash,
            IReceiverHub.Disposition.CallsMade,
            relayer,
            address(decoder)
        );

        vm.prank(relayer);
        (bool success,) = address(receiverHub).call(DISPATCH_CALLDATA_WITH_SUFFIX);

        assertTrue(success);
        assertEq(decoder.decodeCount(), 1);
        assertEq(decoder.lastCaller(), relayer);
        assertEq(decoder.lastData(), DISPATCH_CALLDATA_WITH_SUFFIX);
        assertEq(target.callCount(), 1);
        assertEq(target.dataAt(0), CALL_DATA);
        assertEq(target.valueAt(0), 0);
    }

    function testFallbackEmitsMessageHash() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        bytes memory multichainMessage = bytes.concat(
            abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: address(receiverHub),
                    deadline: type(uint256).max,
                    action: MultichainAction({chainId: block.chainid, calls: calls})
                })
            ),
            TRAILING_BYTE
        );
        decoder.setReturnMultichainMessage(multichainMessage);

        vm.recordLogs();

        vm.prank(relayer);
        (bool success,) = address(receiverHub).call(DISPATCH_CALLDATA);

        Vm.Log[] memory logs = vm.getRecordedLogs();

        assertTrue(success);
        assertEq(target.callCount(), 1);
        assertEq(logs.length, 1);
        assertEq(logs[0].topics.length, 4);
        assertEq(logs[0].topics[0], IReceiverHub.MultichainMessageReceived.selector);
        assertEq(logs[0].topics[1], bytes32(DECODER_SELECTOR));
        assertEq(logs[0].topics[2], keccak256(multichainMessage));
        assertEq(logs[0].topics[3], bytes32(uint256(IReceiverHub.Disposition.CallsMade)));
        assertEq(logs[0].data, abi.encode(relayer, address(decoder)));
    }

    function testFallbackMessageLayout() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        bytes memory multichainMessage = bytes.concat(
            abi.encode(
                uint256(0x20),
                uint256(0),
                address(receiverHub),
                DEADLINE,
                uint256(0x80),
                block.chainid,
                uint256(0x40),
                uint256(1)
            ),
            abi.encode(
                uint256(0x20),
                address(target),
                CALL_VALUE,
                uint256(0x60),
                uint256(CALL_DATA.length),
                bytes32(CALL_DATA)
            )
        );
        decoder.setReturnMultichainMessage(multichainMessage);

        vm.warp(DEADLINE);
        vm.deal(address(receiverHub), CALL_VALUE);

        vm.prank(relayer);
        (bool success,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(success);
        assertEq(target.callCount(), 1);
        assertEq(target.lastData(), CALL_DATA);
        assertEq(target.lastValue(), CALL_VALUE);
    }

    function testDispositionValues() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        assertEq(uint256(IReceiverHub.Disposition.CallsMade), 0);
        assertEq(uint256(IReceiverHub.Disposition.Expired), 1);
        assertEq(uint256(IReceiverHub.Disposition.Pending), 2);
        assertEq(uint256(IReceiverHub.Disposition.AlreadyConsumed), 3);

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: address(receiverHub),
                deadline: DEADLINE,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );

        decoder.setReturnMultichainMessage(multichainMessage);

        vm.warp(DEADLINE);

        decoder.setReady(false);

        vm.recordLogs();

        vm.prank(relayer);
        (bool pendingSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(pendingSuccess);

        Vm.Log[] memory pendingLogs = vm.getRecordedLogs();

        assertEq(pendingLogs.length, 1);
        assertEq(pendingLogs[0].topics[3], bytes32(uint256(2)));

        vm.warp(DEADLINE + 1);

        decoder.setReady(true);

        vm.recordLogs();

        vm.prank(relayer);
        (bool expiredSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(expiredSuccess);

        Vm.Log[] memory expiredLogs = vm.getRecordedLogs();

        assertEq(expiredLogs.length, 1);
        assertEq(expiredLogs[0].topics[3], bytes32(uint256(1)));

        vm.warp(DEADLINE);

        vm.recordLogs();

        vm.prank(relayer);
        (bool callsMadeSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(callsMadeSuccess);

        Vm.Log[] memory callsMadeLogs = vm.getRecordedLogs();

        assertEq(callsMadeLogs.length, 1);
        assertEq(callsMadeLogs[0].topics[3], bytes32(uint256(0)));

        vm.recordLogs();

        vm.prank(relayer);
        (bool alreadyConsumedSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(alreadyConsumedSuccess);

        Vm.Log[] memory alreadyConsumedLogs = vm.getRecordedLogs();

        assertEq(alreadyConsumedLogs.length, 1);
        assertEq(alreadyConsumedLogs[0].topics[3], bytes32(uint256(3)));
    }

    function testFallbackDecoderNotSet() public {
        vm.prank(relayer);
        (bool success, bytes memory returnData) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertFalse(success);
        assertEq(
            returnData,
            abi.encodeWithSelector(IReceiverHub.NoDecoderForSelector.selector, DECODER_SELECTOR)
        );
    }

    function testFallbackDecoderUnset() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(0x00));

        vm.prank(relayer);
        (bool success, bytes memory returnData) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertFalse(success);
        assertEq(
            returnData,
            abi.encodeWithSelector(IReceiverHub.NoDecoderForSelector.selector, DECODER_SELECTOR)
        );
    }

    function testFallbackAnyCaller() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        decoder.setReturnCalls(new Call[](0));

        bytes32 messageHash = keccak256(
            abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: address(receiverHub),
                    deadline: type(uint256).max,
                    action: MultichainAction({chainId: block.chainid, calls: new Call[](0)})
                })
            )
        );

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR, messageHash, IReceiverHub.Disposition.CallsMade, bob, address(decoder)
        );

        vm.prank(bob);
        (bool success,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(success);
        assertEq(decoder.decodeCount(), 1);
        assertEq(decoder.lastCaller(), bob);
    }

    function testFallbackEmptyCalls() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        decoder.setReturnCalls(new Call[](0));

        bytes32 messageHash = keccak256(
            abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: address(receiverHub),
                    deadline: type(uint256).max,
                    action: MultichainAction({chainId: block.chainid, calls: new Call[](0)})
                })
            )
        );

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            messageHash,
            IReceiverHub.Disposition.CallsMade,
            relayer,
            address(decoder)
        );

        vm.prank(relayer);
        (bool success,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(success);
        assertEq(target.callCount(), 0);
    }

    function testFallbackMultipleCalls() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](3);
        calls[0] = Call({target: address(target), value: 0, data: FIRST_DATA});
        calls[1] = Call({target: address(target), value: 0, data: SECOND_DATA});
        calls[2] = Call({target: address(target), value: 0, data: THIRD_DATA});
        decoder.setReturnCalls(calls);

        bytes32 messageHash = keccak256(
            abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: address(receiverHub),
                    deadline: type(uint256).max,
                    action: MultichainAction({chainId: block.chainid, calls: calls})
                })
            )
        );

        vm.expectEmit(address(receiverHub), 1);
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            messageHash,
            IReceiverHub.Disposition.CallsMade,
            relayer,
            address(decoder)
        );

        vm.prank(relayer);
        (bool success,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(success);
        assertEq(target.callCount(), 3);
        assertEq(target.dataAt(0), FIRST_DATA);
        assertEq(target.dataAt(1), SECOND_DATA);
        assertEq(target.dataAt(2), THIRD_DATA);
    }

    function testFallbackForwardsValue() public {
        vm.deal(address(receiverHub), FUNDING);

        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        MockTarget targetB = new MockTarget();
        MockTarget targetC = new MockTarget();

        Call[] memory calls = new Call[](3);
        calls[0] = Call({target: address(target), value: CALL_VALUE, data: FIRST_DATA});
        calls[1] = Call({target: address(targetB), value: 2 * CALL_VALUE, data: SECOND_DATA});
        calls[2] = Call({target: address(targetC), value: 3 * CALL_VALUE, data: THIRD_DATA});
        decoder.setReturnCalls(calls);

        vm.prank(relayer);
        (bool success,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(success);
        assertEq(address(target).balance, CALL_VALUE);
        assertEq(address(targetB).balance, 2 * CALL_VALUE);
        assertEq(address(targetC).balance, 3 * CALL_VALUE);
        assertEq(address(receiverHub).balance, 0);
        assertEq(target.valueAt(0), CALL_VALUE);
        assertEq(targetB.valueAt(0), 2 * CALL_VALUE);
        assertEq(targetC.valueAt(0), 3 * CALL_VALUE);
    }

    function testFallbackWithMsgValue() public {
        vm.deal(relayer, FUNDING);

        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: CALL_VALUE, data: FIRST_DATA});
        decoder.setReturnCalls(calls);

        vm.prank(relayer);
        (bool success,) = address(receiverHub).call{value: CALL_VALUE}(DISPATCH_CALLDATA);

        assertTrue(success);
        assertEq(address(target).balance, CALL_VALUE);
        assertEq(address(receiverHub).balance, 0);
    }

    function testFallbackShortCalldata() public {
        vm.prank(admin);
        receiverHub.setDecoder(PADDED_SELECTOR, address(decoder));

        decoder.setReturnCalls(new Call[](0));

        bytes32 messageHash = keccak256(
            abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: address(receiverHub),
                    deadline: type(uint256).max,
                    action: MultichainAction({chainId: block.chainid, calls: new Call[](0)})
                })
            )
        );

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            PADDED_SELECTOR,
            messageHash,
            IReceiverHub.Disposition.CallsMade,
            relayer,
            address(decoder)
        );

        vm.prank(relayer);
        (bool success,) = address(receiverHub).call(SHORT_CALLDATA);

        assertTrue(success);
        assertEq(decoder.decodeCount(), 1);
        assertEq(decoder.lastData(), SHORT_CALLDATA);
    }

    function testFallbackZeroSelector() public {
        vm.prank(admin);
        receiverHub.setDecoder(ZERO_SELECTOR, address(decoder));

        decoder.setReturnCalls(new Call[](0));

        bytes32 messageHash = keccak256(
            abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: address(receiverHub),
                    deadline: type(uint256).max,
                    action: MultichainAction({chainId: block.chainid, calls: new Call[](0)})
                })
            )
        );

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            ZERO_SELECTOR,
            messageHash,
            IReceiverHub.Disposition.CallsMade,
            relayer,
            address(decoder)
        );

        vm.prank(relayer);
        (bool success,) = address(receiverHub).call(ZERO_CALLDATA);

        assertTrue(success);
        assertEq(decoder.decodeCount(), 1);
        assertEq(decoder.lastData(), ZERO_CALLDATA);
    }

    function testFallbackShadowedSelector() public {
        vm.prank(admin);
        receiverHub.setDecoder(OWNER_SELECTOR, address(decoder));

        vm.prank(admin);
        receiverHub.setDecoder(IReceiverHub.decoders.selector, address(decoder));

        vm.prank(admin);
        receiverHub.setDecoder(IReceiverHub.supportsInterface.selector, address(decoder));

        vm.prank(admin);
        receiverHub.setDecoder(IReceiverHub.setDecoder.selector, address(decoder));

        vm.prank(admin);
        receiverHub.setDecoder(IReceiverHub.setSupportsInterface.selector, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        decoder.setReturnCalls(calls);

        vm.recordLogs();

        assertEq(receiverHub.owner(), admin);
        assertEq(receiverHub.decoders(OWNER_SELECTOR), address(decoder));
        assertFalse(receiverHub.supportsInterface(OTHER_INTERFACE_ID));

        vm.prank(admin);
        receiverHub.setDecoder(OTHER_SELECTOR, otherDecoder);

        assertEq(receiverHub.decoders(OTHER_SELECTOR), otherDecoder);

        vm.prank(admin);
        receiverHub.setSupportsInterface(OTHER_INTERFACE_ID, true);

        assertTrue(receiverHub.supportsInterface(OTHER_INTERFACE_ID));

        assertEq(decoder.decodeCount(), 0);
        assertEq(target.callCount(), 0);
        assertEq(vm.getRecordedLogs().length, 2);
    }

    function testFallbackDecoderReverts() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        decoder.setRevert(true, abi.encodeWithSelector(IDecoder.InvalidSelector.selector));

        vm.prank(relayer);
        (bool success, bytes memory returnData) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertFalse(success);
        assertEq(returnData, abi.encodeWithSelector(IDecoder.InvalidSelector.selector));
    }

    function testFallbackDecoderNotAContract() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, decoderEoa);

        assertEq(decoderEoa.code.length, 0);

        vm.prank(relayer);
        (bool success, bytes memory returnData) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertFalse(success);
        assertEq(returnData.length, 0);
    }

    function testFallbackNotToThisChain() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        target.setRevert(true);

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        decoder.setReturnMultichainMessage(
            abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: address(receiverHub),
                    deadline: type(uint256).max,
                    action: MultichainAction({chainId: OTHER_CHAIN_ID, calls: calls})
                })
            )
        );

        vm.prank(relayer);
        (bool success, bytes memory returnData) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertFalse(success);
        assertEq(
            returnData, abi.encodeWithSelector(IReceiverHub.NotToThisChain.selector, OTHER_CHAIN_ID)
        );
    }

    function testFallbackNotToReceiverHub() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        target.setRevert(true);

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        decoder.setReturnMultichainMessage(
            abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: otherReceiverHub,
                    deadline: type(uint256).max,
                    action: MultichainAction({chainId: block.chainid, calls: calls})
                })
            )
        );

        vm.prank(relayer);
        (bool success, bytes memory returnData) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertFalse(success);
        assertEq(
            returnData,
            abi.encodeWithSelector(IReceiverHub.NotToReceiverHub.selector, otherReceiverHub)
        );
    }

    function testFallbackNotToThisChainBeforeReceiverHub() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        decoder.setReturnMultichainMessage(
            abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: otherReceiverHub,
                    deadline: type(uint256).max,
                    action: MultichainAction({chainId: OTHER_CHAIN_ID, calls: new Call[](0)})
                })
            )
        );

        vm.prank(relayer);
        (bool success, bytes memory returnData) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertFalse(success);
        assertEq(
            returnData, abi.encodeWithSelector(IReceiverHub.NotToThisChain.selector, OTHER_CHAIN_ID)
        );
    }

    function testFallbackBeforeDeadline() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: address(receiverHub),
                deadline: DEADLINE,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );
        decoder.setReturnMultichainMessage(multichainMessage);

        vm.warp(DEADLINE - 1);

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            keccak256(multichainMessage),
            IReceiverHub.Disposition.CallsMade,
            relayer,
            address(decoder)
        );

        vm.prank(relayer);
        (bool success, bytes memory returnData) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(success);
        assertEq(returnData.length, 0);
        assertEq(target.callCount(), 1);
    }

    function testFallbackAtDeadline() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: address(receiverHub),
                deadline: DEADLINE,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );
        decoder.setReturnMultichainMessage(multichainMessage);

        vm.warp(DEADLINE);

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            keccak256(multichainMessage),
            IReceiverHub.Disposition.CallsMade,
            relayer,
            address(decoder)
        );

        vm.prank(relayer);
        (bool success, bytes memory returnData) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(success);
        assertEq(returnData.length, 0);
        assertEq(target.callCount(), 1);
    }

    function testFallbackEarlierDeadlineAfterLater() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory earlierCalls = new Call[](1);
        earlierCalls[0] = Call({target: address(target), value: 0, data: FIRST_DATA});
        bytes memory earlierMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: address(receiverHub),
                deadline: DEADLINE,
                action: MultichainAction({chainId: block.chainid, calls: earlierCalls})
            })
        );

        Call[] memory laterCalls = new Call[](1);
        laterCalls[0] = Call({target: address(target), value: 0, data: SECOND_DATA});
        bytes memory laterMessage = abi.encode(
            MultichainMessage({
                messageId: 1,
                receiverHub: address(receiverHub),
                deadline: DEADLINE + 1,
                action: MultichainAction({chainId: block.chainid, calls: laterCalls})
            })
        );

        decoder.setReturnMultichainMessage(laterMessage);

        vm.prank(relayer);
        (bool laterSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(laterSuccess);

        decoder.setReturnMultichainMessage(earlierMessage);

        vm.prank(relayer);
        (bool earlierSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(earlierSuccess);
        assertEq(target.callCount(), 2);
        assertEq(target.dataAt(0), SECOND_DATA);
        assertEq(target.dataAt(1), FIRST_DATA);
    }

    function testFallbackExpired() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: address(receiverHub),
                deadline: DEADLINE,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );
        decoder.setReturnMultichainMessage(multichainMessage);

        vm.warp(DEADLINE + 1);

        vm.recordLogs();

        vm.prank(relayer);
        (bool success, bytes memory returnData) = address(receiverHub).call(DISPATCH_CALLDATA);

        Vm.Log[] memory logs = vm.getRecordedLogs();

        assertTrue(success);
        assertEq(returnData.length, 0);
        assertEq(target.callCount(), 0);
        assertEq(logs.length, 1);
        assertEq(logs[0].emitter, address(receiverHub));
        assertEq(logs[0].topics.length, 4);
        assertEq(logs[0].topics[0], IReceiverHub.MultichainMessageReceived.selector);
        assertEq(logs[0].topics[1], bytes32(DECODER_SELECTOR));
        assertEq(logs[0].topics[2], keccak256(multichainMessage));
        assertEq(logs[0].topics[3], bytes32(uint256(IReceiverHub.Disposition.Expired)));
        assertEq(logs[0].data, abi.encode(relayer, address(decoder)));
    }

    function testFallbackExpiredKeepsValue() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: CALL_VALUE, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: address(receiverHub),
                deadline: DEADLINE,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );
        decoder.setReturnMultichainMessage(multichainMessage);

        vm.deal(relayer, CALL_VALUE);

        vm.warp(DEADLINE + 1);

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            keccak256(multichainMessage),
            IReceiverHub.Disposition.Expired,
            relayer,
            address(decoder)
        );

        vm.prank(relayer);
        (bool success, bytes memory returnData) =
            address(receiverHub).call{value: CALL_VALUE}(DISPATCH_CALLDATA);

        assertTrue(success);
        assertEq(returnData.length, 0);
        assertEq(target.callCount(), 0);
        assertEq(address(target).balance, 0);
        assertEq(address(receiverHub).balance, CALL_VALUE);
    }

    function testFallbackPending() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: address(receiverHub),
                deadline: DEADLINE,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );
        decoder.setReturnMultichainMessage(multichainMessage);
        decoder.setReady(false);

        vm.recordLogs();

        vm.prank(relayer);
        (bool success, bytes memory returnData) = address(receiverHub).call(DISPATCH_CALLDATA);

        Vm.Log[] memory logs = vm.getRecordedLogs();

        assertTrue(success);
        assertEq(returnData.length, 0);
        assertEq(decoder.decodeCount(), 1);
        assertEq(target.callCount(), 0);
        assertEq(logs.length, 1);
        assertEq(logs[0].emitter, address(receiverHub));
        assertEq(logs[0].topics.length, 4);
        assertEq(logs[0].topics[0], IReceiverHub.MultichainMessageReceived.selector);
        assertEq(logs[0].topics[1], bytes32(DECODER_SELECTOR));
        assertEq(logs[0].topics[2], keccak256(multichainMessage));
        assertEq(logs[0].topics[3], bytes32(uint256(IReceiverHub.Disposition.Pending)));
        assertEq(logs[0].data, abi.encode(relayer, address(decoder)));
    }

    function testFallbackPendingKeepsValue() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: CALL_VALUE, data: CALL_DATA});
        decoder.setReturnCalls(calls);
        decoder.setReady(false);

        vm.deal(relayer, CALL_VALUE);

        vm.prank(relayer);
        (bool success,) = address(receiverHub).call{value: CALL_VALUE}(DISPATCH_CALLDATA);

        assertTrue(success);
        assertEq(target.callCount(), 0);
        assertEq(address(target).balance, 0);
        assertEq(address(receiverHub).balance, CALL_VALUE);
    }

    function testFallbackPendingThenReady() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: address(receiverHub),
                deadline: DEADLINE,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );
        decoder.setReturnMultichainMessage(multichainMessage);
        decoder.setReady(false);

        vm.recordLogs();

        vm.prank(relayer);
        (bool pendingSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(pendingSuccess);
        assertEq(target.callCount(), 0);

        decoder.setReady(true);

        vm.prank(relayer);
        (bool readySuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        Vm.Log[] memory logs = vm.getRecordedLogs();

        assertTrue(readySuccess);
        assertEq(target.callCount(), 1);
        assertEq(target.lastData(), CALL_DATA);
        assertEq(logs.length, 2);
        assertEq(logs[0].topics[2], keccak256(multichainMessage));
        assertEq(logs[0].topics[3], bytes32(uint256(IReceiverHub.Disposition.Pending)));
        assertEq(logs[1].topics[2], keccak256(multichainMessage));
        assertEq(logs[1].topics[3], bytes32(uint256(IReceiverHub.Disposition.CallsMade)));
    }

    function testFallbackPendingThenReadyAfterLaterDeadline() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory earlierCalls = new Call[](1);
        earlierCalls[0] = Call({target: address(target), value: 0, data: FIRST_DATA});
        bytes memory earlierMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: address(receiverHub),
                deadline: DEADLINE,
                action: MultichainAction({chainId: block.chainid, calls: earlierCalls})
            })
        );

        Call[] memory laterCalls = new Call[](1);
        laterCalls[0] = Call({target: address(target), value: 0, data: SECOND_DATA});
        bytes memory laterMessage = abi.encode(
            MultichainMessage({
                messageId: 1,
                receiverHub: address(receiverHub),
                deadline: DEADLINE + 1,
                action: MultichainAction({chainId: block.chainid, calls: laterCalls})
            })
        );

        decoder.setReturnMultichainMessage(earlierMessage);
        decoder.setReady(false);

        vm.prank(relayer);
        (bool pendingSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(pendingSuccess);
        assertEq(target.callCount(), 0);

        decoder.setReturnMultichainMessage(laterMessage);
        decoder.setReady(true);

        vm.prank(relayer);
        (bool laterSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(laterSuccess);

        decoder.setReturnMultichainMessage(earlierMessage);

        vm.prank(relayer);
        (bool earlierSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(earlierSuccess);
        assertEq(target.callCount(), 2);
        assertEq(target.dataAt(0), SECOND_DATA);
        assertEq(target.dataAt(1), FIRST_DATA);
    }

    function testFallbackExpiredBeforePending() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: address(receiverHub),
                deadline: DEADLINE,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );
        decoder.setReturnMultichainMessage(multichainMessage);
        decoder.setReady(false);

        vm.warp(DEADLINE + 1);

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            keccak256(multichainMessage),
            IReceiverHub.Disposition.Expired,
            relayer,
            address(decoder)
        );

        vm.prank(relayer);
        (bool success,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(success);
        assertEq(target.callCount(), 0);
    }

    function testFallbackNotToThisChainBeforePending() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: address(receiverHub),
                deadline: DEADLINE,
                action: MultichainAction({chainId: OTHER_CHAIN_ID, calls: calls})
            })
        );
        decoder.setReturnMultichainMessage(multichainMessage);
        decoder.setReady(false);

        vm.prank(relayer);
        (bool success, bytes memory returnData) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertFalse(success);
        assertEq(
            returnData, abi.encodeWithSelector(IReceiverHub.NotToThisChain.selector, OTHER_CHAIN_ID)
        );
    }

    function testFallbackNotToReceiverHubBeforePending() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: otherReceiverHub,
                deadline: DEADLINE,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );
        decoder.setReturnMultichainMessage(multichainMessage);
        decoder.setReady(false);

        vm.prank(relayer);
        (bool success, bytes memory returnData) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertFalse(success);
        assertEq(
            returnData,
            abi.encodeWithSelector(IReceiverHub.NotToReceiverHub.selector, otherReceiverHub)
        );
    }

    function testFallbackNotToThisChainBeforeExpired() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: address(receiverHub),
                deadline: DEADLINE,
                action: MultichainAction({chainId: OTHER_CHAIN_ID, calls: calls})
            })
        );
        decoder.setReturnMultichainMessage(multichainMessage);

        vm.warp(DEADLINE + 1);

        vm.prank(relayer);
        (bool success, bytes memory returnData) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertFalse(success);
        assertEq(
            returnData, abi.encodeWithSelector(IReceiverHub.NotToThisChain.selector, OTHER_CHAIN_ID)
        );
    }

    function testFallbackNotToReceiverHubBeforeExpired() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: otherReceiverHub,
                deadline: DEADLINE,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );
        decoder.setReturnMultichainMessage(multichainMessage);

        vm.warp(DEADLINE + 1);

        vm.prank(relayer);
        (bool success, bytes memory returnData) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertFalse(success);
        assertEq(
            returnData,
            abi.encodeWithSelector(IReceiverHub.NotToReceiverHub.selector, otherReceiverHub)
        );
    }

    function testFallbackAlreadyConsumed() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: address(receiverHub),
                deadline: DEADLINE,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );
        decoder.setReturnMultichainMessage(multichainMessage);

        vm.warp(DEADLINE);

        assertFalse(receiverHub.consumed(keccak256(multichainMessage)));

        vm.prank(relayer);
        (bool firstSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(firstSuccess);
        assertTrue(receiverHub.consumed(keccak256(multichainMessage)));
        assertEq(target.callCount(), 1);

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            keccak256(multichainMessage),
            IReceiverHub.Disposition.AlreadyConsumed,
            relayer,
            address(decoder)
        );

        vm.prank(relayer);
        (bool secondSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(secondSuccess);
        assertTrue(receiverHub.consumed(keccak256(multichainMessage)));
        assertEq(target.callCount(), 1);
    }

    function testFallbackAlreadyConsumedAfterOtherMessage() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        bytes memory firstMessage = abi.encode(
            MultichainMessage({
                messageId: 1,
                receiverHub: address(receiverHub),
                deadline: DEADLINE,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );
        bytes memory secondMessage = abi.encode(
            MultichainMessage({
                messageId: 2,
                receiverHub: address(receiverHub),
                deadline: DEADLINE,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );

        vm.warp(DEADLINE);

        decoder.setReturnMultichainMessage(firstMessage);

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            keccak256(firstMessage),
            IReceiverHub.Disposition.CallsMade,
            relayer,
            address(decoder)
        );

        vm.prank(relayer);
        (bool firstSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(firstSuccess);
        assertTrue(receiverHub.consumed(keccak256(firstMessage)));
        assertEq(target.callCount(), 1);

        decoder.setReturnMultichainMessage(secondMessage);

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            keccak256(secondMessage),
            IReceiverHub.Disposition.CallsMade,
            relayer,
            address(decoder)
        );

        vm.prank(relayer);
        (bool secondSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(secondSuccess);
        assertTrue(receiverHub.consumed(keccak256(secondMessage)));
        assertEq(target.callCount(), 2);
        assertTrue(receiverHub.consumed(keccak256(firstMessage)));

        decoder.setReturnMultichainMessage(firstMessage);

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            keccak256(firstMessage),
            IReceiverHub.Disposition.AlreadyConsumed,
            relayer,
            address(decoder)
        );

        vm.prank(relayer);
        (bool firstRepeatSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(firstRepeatSuccess);
        assertTrue(receiverHub.consumed(keccak256(firstMessage)));
        assertEq(target.callCount(), 2);

        decoder.setReturnMultichainMessage(secondMessage);

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            keccak256(secondMessage),
            IReceiverHub.Disposition.AlreadyConsumed,
            relayer,
            address(decoder)
        );

        vm.prank(relayer);
        (bool secondRepeatSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(secondRepeatSuccess);
        assertTrue(receiverHub.consumed(keccak256(secondMessage)));
        assertEq(target.callCount(), 2);
    }

    function testFallbackAlreadyConsumedEmptyCalls() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](0);
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: address(receiverHub),
                deadline: DEADLINE,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );
        decoder.setReturnMultichainMessage(multichainMessage);

        vm.warp(DEADLINE);

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            keccak256(multichainMessage),
            IReceiverHub.Disposition.CallsMade,
            relayer,
            address(decoder)
        );

        vm.prank(relayer);
        (bool firstSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(firstSuccess);
        assertTrue(receiverHub.consumed(keccak256(multichainMessage)));

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            keccak256(multichainMessage),
            IReceiverHub.Disposition.AlreadyConsumed,
            relayer,
            address(decoder)
        );

        vm.prank(relayer);
        (bool secondSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(secondSuccess);
        assertEq(target.callCount(), 0);
    }

    function testFallbackAlreadyConsumedThroughOtherDecoder() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        MockDecoder secondDecoder = new MockDecoder();

        vm.prank(admin);
        receiverHub.setDecoder(OTHER_SELECTOR, address(secondDecoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: address(receiverHub),
                deadline: DEADLINE,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );
        decoder.setReturnMultichainMessage(multichainMessage);
        secondDecoder.setReturnMultichainMessage(multichainMessage);

        vm.warp(DEADLINE);

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            keccak256(multichainMessage),
            IReceiverHub.Disposition.CallsMade,
            relayer,
            address(decoder)
        );

        vm.prank(relayer);
        (bool firstSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(firstSuccess);
        assertEq(target.callCount(), 1);

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            OTHER_SELECTOR,
            keccak256(multichainMessage),
            IReceiverHub.Disposition.AlreadyConsumed,
            relayer,
            address(secondDecoder)
        );

        vm.prank(relayer);
        (bool secondSuccess,) = address(receiverHub).call(abi.encodePacked(OTHER_SELECTOR));

        assertTrue(secondSuccess);
        assertEq(secondDecoder.decodeCount(), 1);
        assertEq(target.callCount(), 1);
    }

    function testFallbackAlreadyConsumedKeepsValue() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: CALL_VALUE, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: address(receiverHub),
                deadline: DEADLINE,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );
        decoder.setReturnMultichainMessage(multichainMessage);

        vm.deal(relayer, 2 * CALL_VALUE);

        vm.warp(DEADLINE);

        vm.prank(relayer);
        (bool firstSuccess,) = address(receiverHub).call{value: CALL_VALUE}(DISPATCH_CALLDATA);

        assertTrue(firstSuccess);
        assertEq(address(target).balance, CALL_VALUE);
        assertEq(address(receiverHub).balance, 0);

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            keccak256(multichainMessage),
            IReceiverHub.Disposition.AlreadyConsumed,
            relayer,
            address(decoder)
        );

        vm.prank(relayer);
        (bool secondSuccess,) = address(receiverHub).call{value: CALL_VALUE}(DISPATCH_CALLDATA);

        assertTrue(secondSuccess);
        assertEq(target.callCount(), 1);
        assertEq(address(target).balance, CALL_VALUE);
        assertEq(address(receiverHub).balance, CALL_VALUE);
    }

    function testFallbackAlreadyConsumedBeforeExpired() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: address(receiverHub),
                deadline: DEADLINE,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );
        decoder.setReturnMultichainMessage(multichainMessage);

        vm.warp(DEADLINE);

        vm.prank(relayer);
        (bool firstSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(firstSuccess);

        vm.warp(DEADLINE + 1);

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            keccak256(multichainMessage),
            IReceiverHub.Disposition.AlreadyConsumed,
            relayer,
            address(decoder)
        );

        vm.prank(relayer);
        (bool secondSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(secondSuccess);
        assertEq(target.callCount(), 1);
    }

    function testFallbackAlreadyConsumedBeforePending() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: address(receiverHub),
                deadline: DEADLINE,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );
        decoder.setReturnMultichainMessage(multichainMessage);

        vm.warp(DEADLINE);

        vm.prank(relayer);
        (bool firstSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(firstSuccess);

        decoder.setReady(false);

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            keccak256(multichainMessage),
            IReceiverHub.Disposition.AlreadyConsumed,
            relayer,
            address(decoder)
        );

        vm.prank(relayer);
        (bool secondSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(secondSuccess);
        assertEq(target.callCount(), 1);
    }

    function testFallbackCallRevertsNotConsumed() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: address(receiverHub),
                deadline: DEADLINE,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );
        decoder.setReturnMultichainMessage(multichainMessage);

        vm.warp(DEADLINE);

        target.setRevert(true);

        vm.prank(relayer);
        (bool firstSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertFalse(firstSuccess);
        assertFalse(receiverHub.consumed(keccak256(multichainMessage)));

        target.setRevert(false);

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            keccak256(multichainMessage),
            IReceiverHub.Disposition.CallsMade,
            relayer,
            address(decoder)
        );

        vm.prank(relayer);
        (bool secondSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(secondSuccess);
        assertTrue(receiverHub.consumed(keccak256(multichainMessage)));
        assertEq(target.callCount(), 1);
    }

    function testFallbackExpiredNotConsumed() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: address(receiverHub),
                deadline: DEADLINE,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );
        decoder.setReturnMultichainMessage(multichainMessage);

        vm.warp(DEADLINE + 1);

        vm.prank(relayer);
        (bool firstSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(firstSuccess);
        assertFalse(receiverHub.consumed(keccak256(multichainMessage)));

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            keccak256(multichainMessage),
            IReceiverHub.Disposition.Expired,
            relayer,
            address(decoder)
        );

        vm.prank(relayer);
        (bool secondSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(secondSuccess);
        assertFalse(receiverHub.consumed(keccak256(multichainMessage)));
        assertEq(target.callCount(), 0);
    }

    function testFallbackPendingNotConsumed() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: address(receiverHub),
                deadline: DEADLINE,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );
        decoder.setReturnMultichainMessage(multichainMessage);

        vm.warp(DEADLINE);

        decoder.setReady(false);

        vm.prank(relayer);
        (bool firstSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(firstSuccess);
        assertFalse(receiverHub.consumed(keccak256(multichainMessage)));
        assertEq(target.callCount(), 0);

        decoder.setReady(true);

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            keccak256(multichainMessage),
            IReceiverHub.Disposition.CallsMade,
            relayer,
            address(decoder)
        );

        vm.prank(relayer);
        (bool secondSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(secondSuccess);
        assertTrue(receiverHub.consumed(keccak256(multichainMessage)));
        assertEq(target.callCount(), 1);
    }

    function testFallbackIdenticalCallsDifferentMessageId() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        bytes memory firstMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: address(receiverHub),
                deadline: DEADLINE,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );
        bytes memory secondMessage = abi.encode(
            MultichainMessage({
                messageId: 1,
                receiverHub: address(receiverHub),
                deadline: DEADLINE,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );

        vm.warp(DEADLINE);

        decoder.setReturnMultichainMessage(firstMessage);

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            keccak256(firstMessage),
            IReceiverHub.Disposition.CallsMade,
            relayer,
            address(decoder)
        );

        vm.prank(relayer);
        (bool firstSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(firstSuccess);
        assertFalse(receiverHub.consumed(keccak256(secondMessage)));

        decoder.setReturnMultichainMessage(secondMessage);

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            keccak256(secondMessage),
            IReceiverHub.Disposition.CallsMade,
            relayer,
            address(decoder)
        );

        vm.prank(relayer);
        (bool secondSuccess,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(secondSuccess);
        assertEq(target.callCount(), 2);
    }

    function testFallbackMalformedMessage() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        decoder.setReturnMultichainMessage(MALFORMED_MESSAGE);

        vm.prank(relayer);
        (bool success, bytes memory returnData) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertFalse(success);
        assertEq(returnData.length, 0);
    }

    function testFallbackEmptyMessage() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        decoder.setReturnMultichainMessage("");

        vm.prank(relayer);
        (bool success, bytes memory returnData) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertFalse(success);
        assertEq(returnData.length, 0);
    }

    function testFallbackTruncatedMessage() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: address(receiverHub),
                deadline: type(uint256).max,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );
        assembly {
            mstore(multichainMessage, sub(mload(multichainMessage), 32))
        }
        decoder.setReturnMultichainMessage(multichainMessage);

        vm.prank(relayer);
        (bool success, bytes memory returnData) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertFalse(success);
        assertEq(returnData.length, 0);
    }

    function testFallbackDecoderReturnsNoData() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        vm.mockCall(address(decoder), abi.encodeWithSelector(IDecoder.decode.selector), "");

        vm.prank(relayer);
        (bool success, bytes memory returnData) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertFalse(success);
        assertEq(returnData.length, 0);
    }

    function testFallbackDecoderReturnsInvalidData() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        vm.mockCall(
            address(decoder),
            abi.encodeWithSelector(IDecoder.decode.selector),
            abi.encode(type(uint256).max)
        );

        vm.prank(relayer);
        (bool success, bytes memory returnData) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertFalse(success);
        assertEq(returnData.length, 0);
    }

    function testFallbackCallReverts() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        target.setRevert(true);

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        decoder.setReturnCalls(calls);

        vm.prank(relayer);
        (bool success, bytes memory returnData) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertFalse(success);
        assertEq(
            returnData,
            abi.encodeWithSelector(
                IReceiverHub.CallFail.selector,
                address(target),
                abi.encodeWithSelector(MockTarget.MockTargetRevert.selector, uint256(0))
            )
        );
    }

    function testFallbackCallRevertsSecondCall() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        MockTarget targetB = new MockTarget();
        MockTarget targetC = new MockTarget();
        targetB.setRevert(true);

        Call[] memory calls = new Call[](3);
        calls[0] = Call({target: address(target), value: 0, data: FIRST_DATA});
        calls[1] = Call({target: address(targetB), value: 0, data: SECOND_DATA});
        calls[2] = Call({target: address(targetC), value: 0, data: THIRD_DATA});
        decoder.setReturnCalls(calls);

        vm.prank(relayer);
        (bool success, bytes memory returnData) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertFalse(success);
        assertEq(
            returnData,
            abi.encodeWithSelector(
                IReceiverHub.CallFail.selector,
                address(targetB),
                abi.encodeWithSelector(MockTarget.MockTargetRevert.selector, uint256(0))
            )
        );
        assertEq(target.callCount(), 0);
        assertEq(targetC.callCount(), 0);
    }

    function testFallbackCallFailCarriesTargetRevertData() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        target.setRevert(true);

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        decoder.setReturnCalls(calls);

        bytes memory targetRevertData =
            abi.encodeWithSelector(MockTarget.MockTargetRevert.selector, uint256(0));

        vm.prank(relayer);
        (bool success, bytes memory returnData) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertFalse(success);
        assertEq(
            returnData,
            abi.encodeWithSelector(
                IReceiverHub.CallFail.selector, address(target), targetRevertData
            )
        );
        assertGt(targetRevertData.length, 0);
    }

    function testFallbackCallInsufficientBalance() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: CALL_VALUE, data: CALL_DATA});
        decoder.setReturnCalls(calls);

        assertEq(address(receiverHub).balance, 0);

        vm.prank(relayer);
        (bool success, bytes memory returnData) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertFalse(success);
        assertEq(
            returnData,
            abi.encodeWithSelector(IReceiverHub.CallFail.selector, address(target), bytes(""))
        );
        assertEq(target.callCount(), 0);
    }

    function testFallbackCallToNonContract() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: eoaTarget, value: 0, data: ""});
        decoder.setReturnCalls(calls);

        assertEq(eoaTarget.code.length, 0);

        bytes32 messageHash = keccak256(
            abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: address(receiverHub),
                    deadline: type(uint256).max,
                    action: MultichainAction({chainId: block.chainid, calls: calls})
                })
            )
        );

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            messageHash,
            IReceiverHub.Disposition.CallsMade,
            relayer,
            address(decoder)
        );

        vm.prank(relayer);
        (bool success,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(success);
    }

    function testFallbackReentrant() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: FIRST_DATA});
        decoder.setReturnCalls(calls);

        target.setReenter(address(receiverHub), DISPATCH_CALLDATA, 0);

        bytes32 messageHash = keccak256(
            abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: address(receiverHub),
                    deadline: type(uint256).max,
                    action: MultichainAction({chainId: block.chainid, calls: calls})
                })
            )
        );

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            messageHash,
            IReceiverHub.Disposition.AlreadyConsumed,
            address(target),
            address(decoder)
        );
        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            messageHash,
            IReceiverHub.Disposition.CallsMade,
            relayer,
            address(decoder)
        );

        vm.prank(relayer);
        (bool success,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(success);
        assertEq(decoder.decodeCount(), 2);
        assertEq(target.callCount(), 1);
    }

    function testReceive() public {
        vm.deal(relayer, CALL_VALUE);

        vm.prank(admin);
        receiverHub.setDecoder(ZERO_SELECTOR, address(decoder));

        decoder.setReturnCalls(new Call[](0));

        vm.recordLogs();

        vm.prank(relayer);
        (bool success, bytes memory returnData) = address(receiverHub).call{value: CALL_VALUE}("");

        assertTrue(success);
        assertEq(returnData.length, 0);
        assertEq(address(receiverHub).balance, CALL_VALUE);
        assertEq(decoder.decodeCount(), 0);
        assertEq(vm.getRecordedLogs().length, 0);
    }

    function testReceiveZeroValue() public {
        vm.recordLogs();

        vm.prank(relayer);
        (bool success, bytes memory returnData) = address(receiverHub).call{value: 0}("");

        assertTrue(success);
        assertEq(returnData.length, 0);
        assertEq(address(receiverHub).balance, 0);
        assertEq(vm.getRecordedLogs().length, 0);
    }

    function testWithdraw() public {
        vm.deal(address(receiverHub), CALL_VALUE);

        vm.prank(admin);
        receiverHub.withdraw(address(target));

        assertEq(address(receiverHub).balance, 0);
        assertEq(address(target).balance, CALL_VALUE);
        assertEq(target.callCount(), 1);
        assertEq(target.lastValue(), CALL_VALUE);
        assertEq(target.lastData(), "");
    }

    function testWithdrawNotOwner() public {
        vm.deal(address(receiverHub), CALL_VALUE);

        vm.prank(bob);
        vm.expectRevert("UNAUTHORIZED");
        receiverHub.withdraw(bob);

        assertEq(address(receiverHub).balance, CALL_VALUE);
        assertEq(bob.balance, 0);
    }

    function testWithdrawRecipientRejects() public {
        vm.deal(address(receiverHub), CALL_VALUE);

        vm.prank(admin);
        vm.expectRevert(IReceiverHub.WithdrawFail.selector);
        receiverHub.withdraw(address(decoder));

        assertEq(address(receiverHub).balance, CALL_VALUE);
        assertEq(address(decoder).balance, 0);
    }

    function testWithdrawZeroBalance() public {
        vm.prank(admin);
        receiverHub.withdraw(address(target));

        assertEq(address(receiverHub).balance, 0);
        assertEq(target.callCount(), 1);
        assertEq(target.lastValue(), 0);
    }

    function testWithdrawThroughMessage() public {
        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        vm.prank(admin);
        receiverHub.transferOwnership(address(receiverHub));

        vm.deal(address(receiverHub), CALL_VALUE);

        Call[] memory calls = new Call[](1);
        calls[0] = Call({
            target: address(receiverHub),
            value: 0,
            data: abi.encodeCall(IReceiverHub.withdraw, (address(target)))
        });
        decoder.setReturnCalls(calls);

        vm.prank(relayer);
        (bool success,) = address(receiverHub).call(DISPATCH_CALLDATA);

        assertTrue(success);
        assertEq(receiverHub.owner(), address(receiverHub));
        assertEq(address(receiverHub).balance, 0);
        assertEq(address(target).balance, CALL_VALUE);
        assertEq(target.callCount(), 1);
        assertEq(target.lastValue(), CALL_VALUE);
    }
}

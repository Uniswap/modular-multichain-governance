// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {Test, Vm} from "lib/forge-std/src/Test.sol";
import {ReceiverHub} from "src/ReceiverHub.sol";
import {IReceiverHub} from "src/interfaces/IReceiverHub.sol";
import {Call} from "src/types/Call.sol";
import {MultichainAction} from "src/types/MultichainAction.sol";
import {MultichainMessage} from "src/types/MultichainMessage.sol";
import {MockDecoder} from "test/mocks/MockDecoder.sol";
import {MockTarget} from "test/mocks/MockTarget.sol";

contract ReceiverHubFuzzTest is Test {
    address internal admin = vm.addr(100);
    address internal relayer = vm.addr(101);
    bytes4 internal constant DECODER_SELECTOR = 0x11223344;
    bytes4 internal constant OTHER_SELECTOR = 0xdeadbeef;
    uint256 internal constant MESSAGE_COUNT = 4;
    bytes4 internal constant ERC165_INTERFACE_ID = 0x01ffc9a7;

    // Shorter than a selector, so `MockTarget` always records the call in its `fallback`.
    bytes internal constant CALL_DATA = hex"c0ffee";

    function testFuzzSetDecoder(
        address owner,
        address caller,
        bool callerIsOwner,
        bytes4 selector,
        address decoder
    ) public {
        if (callerIsOwner) caller = owner;
        else if (caller == owner) caller = address(uint160(caller) ^ 1);

        vm.assume(owner != VM_ADDRESS && caller != VM_ADDRESS);

        vm.prank(owner);
        ReceiverHub receiverHub = new ReceiverHub();

        assertEq(receiverHub.owner(), owner);

        if (caller == owner) {
            vm.expectEmit(address(receiverHub));
            emit IReceiverHub.SetDecoder(selector, decoder);

            vm.prank(caller);
            receiverHub.setDecoder(selector, decoder);

            assertEq(receiverHub.decoders(selector), decoder);
        } else {
            vm.prank(caller);
            vm.expectRevert("UNAUTHORIZED");
            receiverHub.setDecoder(selector, decoder);

            assertEq(receiverHub.decoders(selector), address(0x00));
        }
    }

    function testFuzzSetSupportsInterface(
        address owner,
        address caller,
        bool callerIsOwner,
        bytes4 interfaceId,
        bool support
    ) public {
        if (callerIsOwner) caller = owner;
        else if (caller == owner) caller = address(uint160(caller) ^ 1);

        vm.assume(owner != VM_ADDRESS && caller != VM_ADDRESS);

        vm.prank(owner);
        ReceiverHub receiverHub = new ReceiverHub();

        if (caller == owner) {
            vm.expectEmit(address(receiverHub));
            emit IReceiverHub.SetSupportsInterface(interfaceId, support);

            vm.prank(caller);
            receiverHub.setSupportsInterface(interfaceId, support);

            assertEq(receiverHub.supportsInterface(interfaceId), support);
        } else {
            vm.prank(caller);
            vm.expectRevert("UNAUTHORIZED");
            receiverHub.setSupportsInterface(interfaceId, support);

            assertEq(receiverHub.supportsInterface(interfaceId), interfaceId == ERC165_INTERFACE_ID);
        }
    }

    function testFuzzSupportsInterfaceDefault(address owner, bytes4 interfaceId) public {
        vm.assume(owner != VM_ADDRESS);
        vm.assume(interfaceId != ERC165_INTERFACE_ID);

        vm.prank(owner);
        ReceiverHub receiverHub = new ReceiverHub();

        assertTrue(receiverHub.supportsInterface(ERC165_INTERFACE_ID));
        assertFalse(receiverHub.supportsInterface(interfaceId));
    }

    function testFuzzFallback(
        bytes4 selector,
        bytes calldata suffix,
        address caller,
        uint256 callCount
    ) public {
        vm.assume(
            selector != IReceiverHub.decoders.selector && selector != IReceiverHub.consumed.selector
                && selector != IReceiverHub.withdraw.selector
                && selector != IReceiverHub.supportsInterface.selector
                && selector != IReceiverHub.setDecoder.selector
                && selector != IReceiverHub.setSupportsInterface.selector
                && selector != bytes4(keccak256("owner()"))
                && selector != bytes4(keccak256("transferOwnership(address)"))
        );
        vm.assume(caller != VM_ADDRESS);

        callCount = bound(callCount, 0, 8);

        vm.prank(admin);
        ReceiverHub receiverHub = new ReceiverHub();

        MockDecoder decoder = new MockDecoder();
        MockTarget target = new MockTarget();

        vm.prank(admin);
        receiverHub.setDecoder(selector, address(decoder));

        Call[] memory calls = new Call[](callCount);
        for (uint256 i; i < callCount; i++) {
            calls[i] = Call({target: address(target), value: 0, data: abi.encode(i)});
        }
        decoder.setReturnCalls(calls);

        bytes memory payload = abi.encodePacked(selector, suffix);

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            selector,
            keccak256(
                abi.encode(
                    MultichainMessage({
                        messageId: 0,
                        receiverHub: address(receiverHub),
                        deadline: type(uint256).max,
                        action: MultichainAction({chainId: block.chainid, calls: calls})
                    })
                )
            ),
            IReceiverHub.Disposition.CallsMade,
            caller,
            address(decoder)
        );

        vm.prank(caller);
        (bool success,) = address(receiverHub).call(payload);

        assertTrue(success);
        assertEq(decoder.decodeCount(), 1);
        assertEq(decoder.lastCaller(), caller);
        assertEq(decoder.lastData(), payload);
        assertEq(target.callCount(), callCount);

        for (uint256 i; i < callCount; i++) {
            assertEq(target.dataAt(i), abi.encode(i));
        }
    }

    function testFuzzFallbackDeadline(uint256 deadline, uint256 timestamp) public {
        timestamp = bound(timestamp, 0, type(uint64).max);

        vm.prank(admin);
        ReceiverHub receiverHub = new ReceiverHub();

        MockDecoder decoder = new MockDecoder();
        MockTarget target = new MockTarget();

        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: address(receiverHub),
                deadline: deadline,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );
        decoder.setReturnMultichainMessage(multichainMessage);

        vm.warp(timestamp);

        bool expired = timestamp > deadline;

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            keccak256(multichainMessage),
            expired ? IReceiverHub.Disposition.Expired : IReceiverHub.Disposition.CallsMade,
            address(this),
            address(decoder)
        );

        (bool success,) = address(receiverHub).call(abi.encodePacked(DECODER_SELECTOR));

        assertTrue(success);
        assertEq(target.callCount(), expired ? 0 : 1);
    }

    function testFuzzFallbackReady(bool ready, uint256 deadline, uint256 timestamp) public {
        timestamp = bound(timestamp, 0, type(uint64).max);

        vm.prank(admin);
        ReceiverHub receiverHub = new ReceiverHub();

        MockDecoder decoder = new MockDecoder();
        MockTarget target = new MockTarget();

        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: address(receiverHub),
                deadline: deadline,
                action: MultichainAction({chainId: block.chainid, calls: calls})
            })
        );
        decoder.setReturnMultichainMessage(multichainMessage);
        decoder.setReady(ready);

        vm.warp(timestamp);

        IReceiverHub.Disposition disposition = IReceiverHub.Disposition.CallsMade;
        if (timestamp > deadline) disposition = IReceiverHub.Disposition.Expired;
        else if (!ready) disposition = IReceiverHub.Disposition.Pending;

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            DECODER_SELECTOR,
            keccak256(multichainMessage),
            disposition,
            address(this),
            address(decoder)
        );

        (bool success,) = address(receiverHub).call(abi.encodePacked(DECODER_SELECTOR));

        assertTrue(success);
        assertEq(target.callCount(), disposition == IReceiverHub.Disposition.CallsMade ? 1 : 0);
    }

    function testFuzzFallbackAtMostOnce(
        uint256 firstMessageId,
        uint256 callCount,
        uint256[16] calldata deliveries
    ) public {
        firstMessageId = bound(firstMessageId, 0, type(uint256).max - MESSAGE_COUNT);
        callCount = bound(callCount, 1, 3);

        vm.prank(admin);
        ReceiverHub receiverHub = new ReceiverHub();

        MockTarget target = new MockTarget();
        address firstDecoder = address(new MockDecoder());
        address secondDecoder = address(new MockDecoder());

        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, firstDecoder);

        vm.prank(admin);
        receiverHub.setDecoder(OTHER_SELECTOR, secondDecoder);

        bytes[] memory messages =
            _identicalMessages(address(receiverHub), address(target), firstMessageId, callCount);
        bool[] memory delivered = new bool[](MESSAGE_COUNT);
        uint256 deliveredCount;

        for (uint256 i; i < deliveries.length; i++) {
            uint256 index = deliveries[i] % MESSAGE_COUNT;

            _assertDelivery(
                receiverHub,
                (deliveries[i] >> 8) % 2 == 0 ? DECODER_SELECTOR : OTHER_SELECTOR,
                deliveries[i] >> 16,
                messages[index],
                delivered[index]
                    ? IReceiverHub.Disposition.AlreadyConsumed
                    : IReceiverHub.Disposition.CallsMade
            );

            if (!delivered[index]) {
                delivered[index] = true;
                deliveredCount += 1;
            }

            assertEq(target.callCount(), deliveredCount * callCount);
            for (uint256 j; j < MESSAGE_COUNT; j++) {
                assertEq(receiverHub.consumed(keccak256(messages[j])), delivered[j]);
            }
        }
    }

    function testFuzzFallbackDestination(
        uint64 localChainId,
        uint256 chainId,
        address boundReceiverHub,
        bool chainMatches,
        bool receiverHubMatches
    ) public {
        vm.chainId(bound(localChainId, 1, type(uint64).max));

        vm.prank(admin);
        ReceiverHub receiverHub = new ReceiverHub();

        MockDecoder decoder = new MockDecoder();
        MockTarget target = new MockTarget();

        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        if (chainMatches) chainId = block.chainid;
        else if (chainId == block.chainid) chainId ^= 1;

        if (receiverHubMatches) {
            boundReceiverHub = address(receiverHub);
        } else if (boundReceiverHub == address(receiverHub)) {
            boundReceiverHub = address(uint160(boundReceiverHub) ^ 1);
        }

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: abi.encode(chainId)});
        decoder.setReturnMultichainMessage(
            abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: boundReceiverHub,
                    deadline: type(uint256).max,
                    action: MultichainAction({chainId: chainId, calls: calls})
                })
            )
        );

        (bool success, bytes memory returnData) =
            address(receiverHub).call(abi.encodePacked(DECODER_SELECTOR));

        if (!chainMatches) {
            assertFalse(success);
            assertEq(
                returnData, abi.encodeWithSelector(IReceiverHub.NotToThisChain.selector, chainId)
            );
        } else if (!receiverHubMatches) {
            assertFalse(success);
            assertEq(
                returnData,
                abi.encodeWithSelector(IReceiverHub.NotToReceiverHub.selector, boundReceiverHub)
            );
        } else {
            assertTrue(success);
            assertEq(target.callCount(), 1);
        }
    }

    function testFuzzFallbackDecoderNotSet(bytes4 selector, bytes calldata suffix, address caller)
        public
    {
        vm.assume(
            selector != IReceiverHub.decoders.selector && selector != IReceiverHub.consumed.selector
                && selector != IReceiverHub.withdraw.selector
                && selector != IReceiverHub.supportsInterface.selector
                && selector != IReceiverHub.setDecoder.selector
                && selector != IReceiverHub.setSupportsInterface.selector
                && selector != bytes4(keccak256("owner()"))
                && selector != bytes4(keccak256("transferOwnership(address)"))
        );
        vm.assume(caller != VM_ADDRESS);

        vm.prank(admin);
        ReceiverHub receiverHub = new ReceiverHub();

        assertEq(receiverHub.decoders(selector), address(0x00));

        vm.prank(caller);
        (bool success, bytes memory returnData) =
            address(receiverHub).call(abi.encodePacked(selector, suffix));

        assertFalse(success);
        assertEq(
            returnData, abi.encodeWithSelector(IReceiverHub.NoDecoderForSelector.selector, selector)
        );
    }

    function testFuzzFallbackCallFail(address target, uint256 value, bytes calldata data) public {
        vm.assume(target != VM_ADDRESS);

        value = bound(value, 1, type(uint256).max);

        vm.prank(admin);
        ReceiverHub receiverHub = new ReceiverHub();

        MockDecoder decoder = new MockDecoder();

        vm.prank(admin);
        receiverHub.setDecoder(DECODER_SELECTOR, address(decoder));

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: target, value: value, data: data});
        decoder.setReturnCalls(calls);

        assertEq(address(receiverHub).balance, 0);

        vm.prank(relayer);
        (bool success, bytes memory returnData) =
            address(receiverHub).call(abi.encodePacked(DECODER_SELECTOR));

        assertFalse(success);
        assertEq(
            returnData, abi.encodeWithSelector(IReceiverHub.CallFail.selector, target, bytes(""))
        );
    }

    function testFuzzReceive(address sender, uint256 value) public {
        vm.assume(sender != VM_ADDRESS);

        value = bound(value, 0, 100 ether);

        vm.prank(admin);
        ReceiverHub receiverHub = new ReceiverHub();

        vm.assume(sender != address(receiverHub));

        vm.deal(sender, value);
        vm.deal(address(this), value);

        vm.recordLogs();

        vm.prank(sender);
        (bool success, bytes memory returnData) = address(receiverHub).call{value: value}("");

        assertTrue(success);
        assertEq(returnData.length, 0);
        assertEq(address(receiverHub).balance, value);
        assertEq(vm.getRecordedLogs().length, 0);
    }

    function testFuzzWithdraw(
        address owner,
        address caller,
        bool callerIsOwner,
        address recipient,
        uint256 balance
    ) public {
        if (callerIsOwner) caller = owner;
        else if (caller == owner) caller = address(uint160(caller) ^ 1);

        vm.assume(owner != VM_ADDRESS && caller != VM_ADDRESS);
        vm.assume(recipient.code.length == 0);
        assumeNotPrecompile(recipient);

        balance = bound(balance, 0, 100 ether);

        vm.prank(owner);
        ReceiverHub receiverHub = new ReceiverHub();

        vm.assume(recipient != address(receiverHub));

        vm.deal(address(receiverHub), balance);
        uint256 recipientBalanceBefore = recipient.balance;

        if (caller == owner) {
            vm.prank(caller);
            receiverHub.withdraw(recipient);

            assertEq(address(receiverHub).balance, 0);
            assertEq(recipient.balance, recipientBalanceBefore + balance);
        } else {
            vm.prank(caller);
            vm.expectRevert("UNAUTHORIZED");
            receiverHub.withdraw(recipient);

            assertEq(address(receiverHub).balance, balance);
            assertEq(recipient.balance, recipientBalanceBefore);
        }
    }

    function _identicalMessages(
        address receiverHub,
        address target,
        uint256 firstMessageId,
        uint256 callCount
    ) internal view returns (bytes[] memory messages) {
        Call[] memory calls = new Call[](callCount);
        for (uint256 i; i < callCount; i++) {
            calls[i] = Call({target: target, value: 0, data: CALL_DATA});
        }

        messages = new bytes[](MESSAGE_COUNT);
        for (uint256 i; i < MESSAGE_COUNT; i++) {
            messages[i] = abi.encode(
                MultichainMessage({
                    messageId: firstMessageId + i,
                    receiverHub: receiverHub,
                    deadline: type(uint256).max,
                    action: MultichainAction({chainId: block.chainid, calls: calls})
                })
            );
        }
    }

    function _assertDelivery(
        ReceiverHub receiverHub,
        bytes4 selector,
        uint256 callerSeed,
        bytes memory multichainMessage,
        IReceiverHub.Disposition disposition
    ) internal {
        MockDecoder(receiverHub.decoders(selector)).setReturnMultichainMessage(multichainMessage);

        address caller = vm.addr(bound(callerSeed, 1, 1000));

        vm.recordLogs();

        vm.prank(caller);
        (bool success,) = address(receiverHub).call(abi.encodePacked(selector));

        assertTrue(success);

        Vm.Log[] memory logs = vm.getRecordedLogs();

        assertEq(logs.length, 1);
        assertEq(logs[0].topics[2], keccak256(multichainMessage));
        assertEq(logs[0].topics[3], bytes32(uint256(disposition)));
    }
}

// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {Test} from "lib/forge-std/src/Test.sol";
import {ICrossDomainMessenger} from "src/interfaces/bridges/ICrossDomainMessenger.sol";
import {IEncoder} from "src/interfaces/modules/IEncoder.sol";
import {
    ICrossDomainMessengerCalls
} from "src/modules/optimism-messenger/ICrossDomainMessengerCalls.sol";
import {
    L1CrossDomainMessengerEncoder
} from "src/modules/optimism-messenger/L1CrossDomainMessengerEncoder.sol";
import {Call} from "src/types/Call.sol";
import {MultichainAction} from "src/types/MultichainAction.sol";
import {IOptimismCrossDomainMessenger} from "test/utils/IOptimismCrossDomainMessenger.sol";
import {MultichainMessages} from "test/utils/MultichainMessages.sol";

contract L1CrossDomainMessengerEncoderFuzzTest is Test {
    address internal admin = vm.addr(100);
    address internal fixedReceiverHub = vm.addr(101);
    address internal fixedMessenger = vm.addr(102);

    uint256 internal constant CHAIN_ID = 10;

    uint256 internal constant MAX_DEPOSIT_DATA_SIZE = 120_000;

    function testFuzzSetMinGasLimit(
        address owner,
        address caller,
        bool callerIsOwner,
        uint32 minGasLimit
    ) public {
        if (callerIsOwner) caller = owner;
        else if (caller == owner) caller = address(uint160(caller) ^ 1);

        vm.assume(owner != VM_ADDRESS && caller != VM_ADDRESS);

        vm.prank(owner);
        L1CrossDomainMessengerEncoder encoder = new L1CrossDomainMessengerEncoder();

        if (caller == owner) {
            vm.expectEmit(address(encoder));
            emit L1CrossDomainMessengerEncoder.SetMinGasLimit(minGasLimit);

            vm.prank(caller);
            encoder.setMinGasLimit(minGasLimit);

            assertEq(encoder.minGasLimit(), minGasLimit);
        } else {
            vm.prank(caller);
            vm.expectRevert("UNAUTHORIZED");
            encoder.setMinGasLimit(minGasLimit);

            assertEq(encoder.minGasLimit(), 0);
        }
    }

    function testFuzzSetMessenger(
        address owner,
        address caller,
        bool callerIsOwner,
        uint256 chainId,
        address messenger
    ) public {
        if (callerIsOwner) caller = owner;
        else if (caller == owner) caller = address(uint160(caller) ^ 1);

        vm.assume(owner != VM_ADDRESS && caller != VM_ADDRESS);

        vm.prank(owner);
        L1CrossDomainMessengerEncoder encoder = new L1CrossDomainMessengerEncoder();

        if (caller == owner) {
            vm.expectEmit(address(encoder));
            emit L1CrossDomainMessengerEncoder.SetMessenger(chainId, messenger);

            vm.prank(caller);
            encoder.setMessenger(chainId, messenger);

            assertEq(encoder.messengers(chainId), messenger);
        } else {
            vm.prank(caller);
            vm.expectRevert("UNAUTHORIZED");
            encoder.setMessenger(chainId, messenger);

            assertEq(encoder.messengers(chainId), address(0x00));
        }
    }

    function testFuzzEncode(
        address receiverHub,
        uint256 chainId,
        address messenger,
        uint32 minGasLimit,
        uint256[8] calldata callValues
    ) public {
        if (receiverHub == address(0x00)) receiverHub = fixedReceiverHub;
        if (messenger == address(0x00)) messenger = fixedMessenger;

        vm.prank(admin);
        L1CrossDomainMessengerEncoder encoder = new L1CrossDomainMessengerEncoder();

        vm.prank(admin);
        encoder.setMessenger(chainId, messenger);

        vm.prank(admin);
        encoder.setMinGasLimit(minGasLimit);

        Call[] memory calls = new Call[](8);

        uint256 value;
        for (uint256 i; i < 8; i++) {
            uint256 callValue = bound(callValues[i], 0, 10 ether);
            value += callValue;
            calls[i] = Call({target: vm.addr(i + 1), value: callValue, data: abi.encode(i)});
        }

        bytes memory multichainMessage = MultichainMessages.encode({
            messageId: 0,
            receiverHub: receiverHub,
            deadline: block.timestamp,
            action: MultichainAction({chainId: chainId, calls: calls})
        });

        Call[] memory bridgeCalls = encoder.encode(chainId, receiverHub, value, multichainMessage);

        assertEq(bridgeCalls.length, 1);
        assertEq(bridgeCalls[0].target, messenger);
        assertEq(bridgeCalls[0].value, value);
        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(
                ICrossDomainMessenger.sendMessage,
                (
                    receiverHub,
                    abi.encodeCall(
                        ICrossDomainMessengerCalls.crossDomainMessengerCall, (multichainMessage)
                    ),
                    minGasLimit
                )
            )
        );
    }

    function testFuzzEncodeCarriesMessageVerbatim(
        address receiverHub,
        uint256 chainId,
        address messenger,
        uint32 minGasLimit,
        uint256 value,
        bytes calldata multichainMessage
    ) public {
        if (receiverHub == address(0x00)) receiverHub = fixedReceiverHub;
        if (messenger == address(0x00)) messenger = fixedMessenger;

        vm.prank(admin);
        L1CrossDomainMessengerEncoder encoder = new L1CrossDomainMessengerEncoder();

        vm.prank(admin);
        encoder.setMessenger(chainId, messenger);

        vm.prank(admin);
        encoder.setMinGasLimit(minGasLimit);

        Call[] memory bridgeCalls = encoder.encode(chainId, receiverHub, value, multichainMessage);

        assertEq(bridgeCalls.length, 1);
        assertEq(bridgeCalls[0].target, messenger);
        assertEq(bridgeCalls[0].value, value);
        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(
                ICrossDomainMessenger.sendMessage,
                (
                    receiverHub,
                    abi.encodeCall(
                        ICrossDomainMessengerCalls.crossDomainMessengerCall, (multichainMessage)
                    ),
                    minGasLimit
                )
            )
        );
    }

    function testFuzzEncodeBridgeNotSet(
        address receiverHub,
        uint256 chainId,
        bytes calldata multichainMessage
    ) public {
        if (receiverHub == address(0x00)) receiverHub = fixedReceiverHub;

        vm.prank(admin);
        L1CrossDomainMessengerEncoder encoder = new L1CrossDomainMessengerEncoder();

        assertEq(encoder.messengers(chainId), address(0x00));

        vm.expectRevert(IEncoder.BridgeNotSet.selector);
        encoder.encode(chainId, receiverHub, 0, multichainMessage);
    }

    function testFuzzEncodeUnalignedMessageSize(uint256 messageLength) public {
        messageLength = bound(messageLength, MAX_DEPOSIT_DATA_SIZE - 600, MAX_DEPOSIT_DATA_SIZE);

        vm.prank(admin);
        L1CrossDomainMessengerEncoder encoder = new L1CrossDomainMessengerEncoder();

        vm.prank(admin);
        encoder.setMessenger(CHAIN_ID, fixedMessenger);

        bytes memory multichainMessage = new bytes(messageLength);
        bytes memory message = abi.encodeCall(
            ICrossDomainMessengerCalls.crossDomainMessengerCall, (multichainMessage)
        );
        uint256 depositDataSize =
            abi.encodeCall(
            IOptimismCrossDomainMessenger.relayMessage,
            (0, address(this), fixedReceiverHub, 0, 0, message)
        )
        .length;

        if (depositDataSize > MAX_DEPOSIT_DATA_SIZE) {
            vm.expectRevert(IEncoder.MessageTooLarge.selector);
            encoder.encode(CHAIN_ID, fixedReceiverHub, 0, multichainMessage);
        } else {
            Call[] memory bridgeCalls =
                encoder.encode(CHAIN_ID, fixedReceiverHub, 0, multichainMessage);

            assertEq(
                bridgeCalls[0].data,
                abi.encodeCall(ICrossDomainMessenger.sendMessage, (fixedReceiverHub, message, 0))
            );
        }
    }
}

// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {Test} from "lib/forge-std/src/Test.sol";
import {Owned} from "lib/solmate/src/auth/Owned.sol";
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

contract L1CrossDomainMessengerEncoderTest is Test {
    L1CrossDomainMessengerEncoder internal encoder;

    address internal admin = vm.addr(1);
    address internal bob = vm.addr(2);
    address internal receiverHub = vm.addr(3);
    address internal messenger = vm.addr(4);
    address internal otherMessenger = vm.addr(5);
    address internal callTargetA = vm.addr(6);
    address internal callTargetB = vm.addr(7);
    address internal callTargetC = vm.addr(8);

    uint256 internal constant CHAIN_ID = 10;
    uint256 internal constant OTHER_CHAIN_ID = 8453;

    uint32 internal constant MIN_GAS_LIMIT = 1_000_000;

    uint256 internal constant MAX_DEPOSIT_DATA_SIZE = 120_000;

    // Bytes around a message padded to a whole number of words: the `relayMessage` call before its
    // `message`, 228 bytes, and the `crossDomainMessengerCall` selector and the offset and length
    // of the message, padded to three words.
    uint256 internal constant DEPOSIT_OVERHEAD = 324;

    // Byte length of the deposit data for one call without data, and the longest data that keeps
    // the deposit data for one call within the maximum. Past the first 228 bytes a deposit's data
    // grows by whole words, the longest that fits is 119,972 bytes.
    uint256 internal constant EMPTY_CALL_DEPOSIT_DATA_SIZE = 708;
    uint256 internal constant MAX_CALL_DATA_LENGTH = 119_264;

    // Longest message, in bytes, whose padded deposit data fits: 119,972 bytes less the 324 bytes
    // around it.
    uint256 internal constant MAX_MESSAGE_LENGTH = 119_648;

    uint256 internal constant FIRST_VALUE = 1 ether;
    uint256 internal constant SECOND_VALUE = 2 ether;
    uint256 internal constant THIRD_VALUE = 3 ether;

    bytes internal constant FIRST_DATA = hex"01";
    bytes internal constant SECOND_DATA = hex"0202";
    bytes internal constant THIRD_DATA = hex"030303";
    bytes internal constant CALL_DATA = hex"dead";

    function setUp() public {
        vm.prank(admin);
        encoder = new L1CrossDomainMessengerEncoder();
    }

    function testConstructor() public {
        vm.expectEmit();
        emit Owned.OwnershipTransferred(address(0x00), admin);

        vm.prank(admin);
        L1CrossDomainMessengerEncoder fresh = new L1CrossDomainMessengerEncoder();

        assertEq(fresh.owner(), admin);
        assertEq(fresh.MAX_DEPOSIT_DATA_SIZE(), MAX_DEPOSIT_DATA_SIZE);
        assertEq(fresh.minGasLimit(), 0);
        assertEq(fresh.messengers(CHAIN_ID), address(0x00));
    }

    function testSetMinGasLimit() public {
        vm.expectEmit(address(encoder));
        emit L1CrossDomainMessengerEncoder.SetMinGasLimit(MIN_GAS_LIMIT);

        vm.prank(admin);
        encoder.setMinGasLimit(MIN_GAS_LIMIT);

        assertEq(encoder.minGasLimit(), MIN_GAS_LIMIT);
    }

    function testSetMinGasLimitZero() public {
        vm.prank(admin);
        encoder.setMinGasLimit(MIN_GAS_LIMIT);

        vm.expectEmit(address(encoder));
        emit L1CrossDomainMessengerEncoder.SetMinGasLimit(0);

        vm.prank(admin);
        encoder.setMinGasLimit(0);

        assertEq(encoder.minGasLimit(), 0);
    }

    function testSetMinGasLimitMax() public {
        vm.expectEmit(address(encoder));
        emit L1CrossDomainMessengerEncoder.SetMinGasLimit(type(uint32).max);

        vm.prank(admin);
        encoder.setMinGasLimit(type(uint32).max);

        assertEq(encoder.minGasLimit(), type(uint32).max);
    }

    function testSetMinGasLimitNotOwner() public {
        vm.prank(bob);
        vm.expectRevert("UNAUTHORIZED");
        encoder.setMinGasLimit(MIN_GAS_LIMIT);

        assertEq(encoder.minGasLimit(), 0);
    }

    function testSetMessenger() public {
        vm.expectEmit(address(encoder));
        emit L1CrossDomainMessengerEncoder.SetMessenger(CHAIN_ID, messenger);

        vm.prank(admin);
        encoder.setMessenger(CHAIN_ID, messenger);

        assertEq(encoder.messengers(CHAIN_ID), messenger);
    }

    function testSetMessengerOverwrite() public {
        vm.prank(admin);
        encoder.setMessenger(CHAIN_ID, messenger);

        vm.expectEmit(address(encoder));
        emit L1CrossDomainMessengerEncoder.SetMessenger(CHAIN_ID, otherMessenger);

        vm.prank(admin);
        encoder.setMessenger(CHAIN_ID, otherMessenger);

        assertEq(encoder.messengers(CHAIN_ID), otherMessenger);
    }

    function testSetMessengerZeroAddress() public {
        vm.prank(admin);
        encoder.setMessenger(CHAIN_ID, messenger);

        vm.expectEmit(address(encoder));
        emit L1CrossDomainMessengerEncoder.SetMessenger(CHAIN_ID, address(0x00));

        vm.prank(admin);
        encoder.setMessenger(CHAIN_ID, address(0x00));

        assertEq(encoder.messengers(CHAIN_ID), address(0x00));
    }

    function testSetMessengerNotOwner() public {
        vm.prank(bob);
        vm.expectRevert("UNAUTHORIZED");
        encoder.setMessenger(CHAIN_ID, messenger);

        assertEq(encoder.messengers(CHAIN_ID), address(0x00));
    }

    function testEncode() public {
        vm.prank(admin);
        encoder.setMessenger(CHAIN_ID, messenger);

        vm.prank(admin);
        encoder.setMinGasLimit(MIN_GAS_LIMIT);

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: callTargetA, value: THIRD_VALUE, data: CALL_DATA});
        bytes memory multichainMessage = MultichainMessages.encode({
            messageId: 0,
            receiverHub: receiverHub,
            deadline: block.timestamp,
            action: MultichainAction({chainId: CHAIN_ID, calls: calls})
        });

        Call[] memory bridgeCalls =
            encoder.encode(CHAIN_ID, receiverHub, THIRD_VALUE, multichainMessage);

        assertEq(bridgeCalls.length, 1);
        assertEq(bridgeCalls[0].target, messenger);
        assertEq(bridgeCalls[0].value, THIRD_VALUE);
        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(
                ICrossDomainMessenger.sendMessage,
                (
                    receiverHub,
                    abi.encodeCall(
                        ICrossDomainMessengerCalls.crossDomainMessengerCall, (multichainMessage)
                    ),
                    MIN_GAS_LIMIT
                )
            )
        );
    }

    function testEncodeBridgeNotSet() public {
        bytes memory multichainMessage = MultichainMessages.encode({
            messageId: 0,
            receiverHub: receiverHub,
            deadline: block.timestamp,
            action: MultichainAction({chainId: CHAIN_ID, calls: new Call[](0)})
        });

        assertEq(encoder.messengers(CHAIN_ID), address(0x00));

        vm.expectRevert(IEncoder.BridgeNotSet.selector);
        encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);
    }

    function testEncodeBridgeNotSetOtherChain() public {
        vm.prank(admin);
        encoder.setMessenger(OTHER_CHAIN_ID, messenger);

        bytes memory multichainMessage = MultichainMessages.encode({
            messageId: 0,
            receiverHub: receiverHub,
            deadline: block.timestamp,
            action: MultichainAction({chainId: CHAIN_ID, calls: new Call[](0)})
        });

        vm.expectRevert(IEncoder.BridgeNotSet.selector);
        encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);
    }

    function testEncodeBridgeUnset() public {
        vm.prank(admin);
        encoder.setMessenger(CHAIN_ID, messenger);

        vm.prank(admin);
        encoder.setMessenger(CHAIN_ID, address(0x00));

        bytes memory multichainMessage = MultichainMessages.encode({
            messageId: 0,
            receiverHub: receiverHub,
            deadline: block.timestamp,
            action: MultichainAction({chainId: CHAIN_ID, calls: new Call[](0)})
        });

        vm.expectRevert(IEncoder.BridgeNotSet.selector);
        encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);
    }

    function testEncodePerChainMessenger() public {
        vm.prank(admin);
        encoder.setMessenger(CHAIN_ID, messenger);

        vm.prank(admin);
        encoder.setMessenger(OTHER_CHAIN_ID, otherMessenger);

        bytes memory multichainMessage = MultichainMessages.encode({
            messageId: 0,
            receiverHub: receiverHub,
            deadline: block.timestamp,
            action: MultichainAction({chainId: CHAIN_ID, calls: new Call[](0)})
        });

        assertEq(encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage)[0].target, messenger);
        assertEq(
            encoder.encode(OTHER_CHAIN_ID, receiverHub, 0, multichainMessage)[0].target,
            otherMessenger
        );
    }

    function testEncodeEmptyCalls() public {
        vm.prank(admin);
        encoder.setMessenger(CHAIN_ID, messenger);

        vm.prank(admin);
        encoder.setMinGasLimit(MIN_GAS_LIMIT);

        bytes memory multichainMessage = MultichainMessages.encode({
            messageId: 0,
            receiverHub: receiverHub,
            deadline: block.timestamp,
            action: MultichainAction({chainId: CHAIN_ID, calls: new Call[](0)})
        });

        Call[] memory bridgeCalls = encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);

        assertEq(bridgeCalls[0].value, 0);
        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(
                ICrossDomainMessenger.sendMessage,
                (
                    receiverHub,
                    abi.encodeCall(
                        ICrossDomainMessengerCalls.crossDomainMessengerCall, (multichainMessage)
                    ),
                    MIN_GAS_LIMIT
                )
            )
        );
    }

    function testEncodeNoGasSurcharge() public {
        vm.prank(admin);
        encoder.setMessenger(CHAIN_ID, messenger);

        vm.prank(admin);
        encoder.setMinGasLimit(type(uint32).max);

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: callTargetA, value: SECOND_VALUE, data: CALL_DATA});
        bytes memory multichainMessage = MultichainMessages.encode({
            messageId: 0,
            receiverHub: receiverHub,
            deadline: block.timestamp,
            action: MultichainAction({chainId: CHAIN_ID, calls: calls})
        });

        Call[] memory bridgeCalls =
            encoder.encode(CHAIN_ID, receiverHub, SECOND_VALUE, multichainMessage);

        assertEq(bridgeCalls[0].value, SECOND_VALUE);
    }

    function testEncodeMinGasLimitNotSet() public {
        vm.prank(admin);
        encoder.setMessenger(CHAIN_ID, messenger);

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: callTargetA, value: THIRD_VALUE, data: CALL_DATA});
        bytes memory multichainMessage = MultichainMessages.encode({
            messageId: 0,
            receiverHub: receiverHub,
            deadline: block.timestamp,
            action: MultichainAction({chainId: CHAIN_ID, calls: calls})
        });

        Call[] memory bridgeCalls =
            encoder.encode(CHAIN_ID, receiverHub, THIRD_VALUE, multichainMessage);

        assertEq(encoder.minGasLimit(), 0);
        assertEq(bridgeCalls[0].value, THIRD_VALUE);
        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(
                ICrossDomainMessenger.sendMessage,
                (
                    receiverHub,
                    abi.encodeCall(
                        ICrossDomainMessengerCalls.crossDomainMessengerCall, (multichainMessage)
                    ),
                    0
                )
            )
        );
    }

    function testEncodeMultipleCalls() public {
        vm.prank(admin);
        encoder.setMessenger(CHAIN_ID, messenger);

        vm.prank(admin);
        encoder.setMinGasLimit(MIN_GAS_LIMIT);

        Call[] memory calls = new Call[](3);
        calls[0] = Call({target: callTargetA, value: FIRST_VALUE, data: FIRST_DATA});
        calls[1] = Call({target: callTargetB, value: SECOND_VALUE, data: SECOND_DATA});
        calls[2] = Call({target: callTargetC, value: THIRD_VALUE, data: THIRD_DATA});
        bytes memory multichainMessage = MultichainMessages.encode({
            messageId: 0,
            receiverHub: receiverHub,
            deadline: block.timestamp,
            action: MultichainAction({chainId: CHAIN_ID, calls: calls})
        });

        Call[] memory bridgeCalls = encoder.encode(
            CHAIN_ID, receiverHub, FIRST_VALUE + SECOND_VALUE + THIRD_VALUE, multichainMessage
        );

        assertEq(bridgeCalls[0].value, FIRST_VALUE + SECOND_VALUE + THIRD_VALUE);
        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(
                ICrossDomainMessenger.sendMessage,
                (
                    receiverHub,
                    abi.encodeCall(
                        ICrossDomainMessengerCalls.crossDomainMessengerCall, (multichainMessage)
                    ),
                    MIN_GAS_LIMIT
                )
            )
        );
    }

    function testEncodeCarriesMessageVerbatim() public {
        vm.prank(admin);
        encoder.setMessenger(CHAIN_ID, messenger);

        vm.prank(admin);
        encoder.setMinGasLimit(MIN_GAS_LIMIT);

        bytes memory multichainMessage = hex"deadbeefdeadbeefdeadbeefdeadbeefdeadbeef01";

        Call[] memory bridgeCalls =
            encoder.encode(CHAIN_ID, receiverHub, FIRST_VALUE, multichainMessage);

        assertEq(bridgeCalls[0].value, FIRST_VALUE);
        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(
                ICrossDomainMessenger.sendMessage,
                (
                    receiverHub,
                    abi.encodeCall(
                        ICrossDomainMessengerCalls.crossDomainMessengerCall, (multichainMessage)
                    ),
                    MIN_GAS_LIMIT
                )
            )
        );
    }

    function testEncodeAnyCaller() public {
        vm.prank(admin);
        encoder.setMessenger(CHAIN_ID, messenger);

        bytes memory multichainMessage = MultichainMessages.encode({
            messageId: 0,
            receiverHub: receiverHub,
            deadline: block.timestamp,
            action: MultichainAction({chainId: CHAIN_ID, calls: new Call[](0)})
        });

        vm.prank(bob);
        Call[] memory bridgeCalls = encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);

        assertEq(bridgeCalls[0].target, messenger);
    }

    function testEncodeDataAtMaximum() public {
        vm.prank(admin);
        encoder.setMessenger(CHAIN_ID, messenger);

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: callTargetA, value: 0, data: new bytes(MAX_CALL_DATA_LENGTH)});
        bytes memory multichainMessage = MultichainMessages.encode({
            messageId: 0,
            receiverHub: receiverHub,
            deadline: block.timestamp,
            action: MultichainAction({chainId: CHAIN_ID, calls: calls})
        });

        bytes memory message = abi.encodeCall(
            ICrossDomainMessengerCalls.crossDomainMessengerCall, (multichainMessage)
        );
        bytes memory depositData = abi.encodeCall(
            IOptimismCrossDomainMessenger.relayMessage,
            (0, address(this), receiverHub, 0, 0, message)
        );

        assertEq(depositData.length, EMPTY_CALL_DEPOSIT_DATA_SIZE + MAX_CALL_DATA_LENGTH);
        assertLe(depositData.length, MAX_DEPOSIT_DATA_SIZE);
        assertGt(depositData.length + 32, MAX_DEPOSIT_DATA_SIZE);

        Call[] memory bridgeCalls = encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);

        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(ICrossDomainMessenger.sendMessage, (receiverHub, message, 0))
        );
    }

    function testEncodeDataTooLarge() public {
        vm.prank(admin);
        encoder.setMessenger(CHAIN_ID, messenger);

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: callTargetA, value: 0, data: new bytes(MAX_CALL_DATA_LENGTH + 1)});
        bytes memory multichainMessage = MultichainMessages.encode({
            messageId: 0,
            receiverHub: receiverHub,
            deadline: block.timestamp,
            action: MultichainAction({chainId: CHAIN_ID, calls: calls})
        });

        bytes memory depositData = abi.encodeCall(
            IOptimismCrossDomainMessenger.relayMessage,
            (
                0,
                address(this),
                receiverHub,
                0,
                0,
                abi.encodeCall(
                    ICrossDomainMessengerCalls.crossDomainMessengerCall, (multichainMessage)
                )
            )
        );

        assertEq(depositData.length, EMPTY_CALL_DEPOSIT_DATA_SIZE + MAX_CALL_DATA_LENGTH + 32);
        assertGt(depositData.length, MAX_DEPOSIT_DATA_SIZE);

        vm.expectRevert(IEncoder.MessageTooLarge.selector);
        encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);
    }

    function testEncodeMessageAtMaximum() public {
        vm.prank(admin);
        encoder.setMessenger(CHAIN_ID, messenger);

        bytes memory multichainMessage = new bytes(MAX_MESSAGE_LENGTH);
        bytes memory message = abi.encodeCall(
            ICrossDomainMessengerCalls.crossDomainMessengerCall, (multichainMessage)
        );
        bytes memory depositData = abi.encodeCall(
            IOptimismCrossDomainMessenger.relayMessage,
            (0, address(this), receiverHub, 0, 0, message)
        );

        assertEq(depositData.length, DEPOSIT_OVERHEAD + MAX_MESSAGE_LENGTH);
        assertLe(depositData.length, MAX_DEPOSIT_DATA_SIZE);

        Call[] memory bridgeCalls = encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);

        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(ICrossDomainMessenger.sendMessage, (receiverHub, message, 0))
        );
    }

    function testEncodeUnalignedMessageAtMaximum() public {
        vm.prank(admin);
        encoder.setMessenger(CHAIN_ID, messenger);

        bytes memory multichainMessage = new bytes(MAX_MESSAGE_LENGTH - 1);
        bytes memory message = abi.encodeCall(
            ICrossDomainMessengerCalls.crossDomainMessengerCall, (multichainMessage)
        );
        bytes memory depositData = abi.encodeCall(
            IOptimismCrossDomainMessenger.relayMessage,
            (0, address(this), receiverHub, 0, 0, message)
        );

        assertLe(depositData.length, MAX_DEPOSIT_DATA_SIZE);

        Call[] memory bridgeCalls = encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);

        assertEq(
            bridgeCalls[0].data,
            abi.encodeCall(ICrossDomainMessenger.sendMessage, (receiverHub, message, 0))
        );
    }

    function testEncodeUnalignedMessageTooLarge() public {
        vm.prank(admin);
        encoder.setMessenger(CHAIN_ID, messenger);

        bytes memory multichainMessage = new bytes(MAX_MESSAGE_LENGTH + 1);
        bytes memory depositData = abi.encodeCall(
            IOptimismCrossDomainMessenger.relayMessage,
            (
                0,
                address(this),
                receiverHub,
                0,
                0,
                abi.encodeCall(
                    ICrossDomainMessengerCalls.crossDomainMessengerCall, (multichainMessage)
                )
            )
        );

        // The message alone would fit, the word it is padded to does not.
        assertGt(depositData.length, MAX_DEPOSIT_DATA_SIZE);
        assertLe(DEPOSIT_OVERHEAD + multichainMessage.length, MAX_DEPOSIT_DATA_SIZE);

        vm.expectRevert(IEncoder.MessageTooLarge.selector);
        encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);
    }

    function testEncodeDataTooLargeCheckOrder() public {
        bytes memory multichainMessage = new bytes(MAX_MESSAGE_LENGTH + 1);

        assertEq(encoder.messengers(CHAIN_ID), address(0x00));

        vm.expectRevert(IEncoder.BridgeNotSet.selector);
        encoder.encode(CHAIN_ID, receiverHub, 0, multichainMessage);
    }
}

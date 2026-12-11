// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {Test} from "lib/forge-std/src/Test.sol";
import {Signature, VerifiableMessage} from "src/interfaces/bridges/IWormhole.sol";
import {IDecoder} from "src/interfaces/modules/IDecoder.sol";
import {IWormholeCalls} from "src/modules/wormhole/IWormholeCalls.sol";
import {WormholeDecoder} from "src/modules/wormhole/WormholeDecoder.sol";
import {WormholeError} from "src/modules/wormhole/WormholeError.sol";
import {Call} from "src/types/Call.sol";
import {MultichainMessage} from "src/types/MultichainMessage.sol";
import {MockWormhole} from "test/mocks/MockWormhole.sol";

contract WormholeDecoderTest is Test {
    WormholeDecoder internal decoder;
    MockWormhole internal wormhole;

    address internal bob = vm.addr(1);
    address internal senderHub = vm.addr(2);
    address internal receiverHub = vm.addr(3);
    address internal otherReceiverHub = vm.addr(4);
    address internal callTargetA = vm.addr(5);

    uint256 internal constant MSG_TIMEOUT = 14 days;
    uint32 internal constant MESSAGE_TIMESTAMP = 1000;

    uint8 internal constant VERSION = 1;
    uint8 internal constant UNCHECKED_VERSION = 123;
    uint8 internal constant CONSISTENCY_LEVEL = 1;
    uint8 internal constant UNFINALIZED_CONSISTENCY_LEVEL = 0;

    uint16 internal constant ETH_WORMHOLE_CHAIN_ID = 2;
    uint16 internal constant WRONG_WORMHOLE_CHAIN_ID = 30;

    uint256 internal constant LARGE_CHAIN_ID = 81457;
    uint256 internal constant LEGACY_MESSAGE_ID = 1;
    uint256 internal constant DIRTY_BIT_POSITION = 200;

    uint256 internal constant FIRST_VALUE = 1 ether;

    string internal constant INVALID_REASON = "bad sig";

    bytes4 internal constant WRONG_SELECTOR = 0x11223344;

    bytes32 internal constant MESSAGE_HASH = keccak256("message");
    bytes32 internal constant NEXT_MESSAGE_HASH = keccak256("next message");
    bytes32 internal constant OTHER_MESSAGE_HASH = keccak256("other message");

    bytes internal constant ENCODED_VM = hex"deadbeef";
    bytes internal constant MULTICHAIN_MESSAGE = hex"1234abcd1234abcd1234abcd1234abcd1234abcd01";
    bytes internal constant CALL_DATA = hex"dead";
    bytes internal constant SHORT_PAYLOAD = hex"112233";
    bytes internal constant GARBAGE_PAYLOAD = hex"deadbeef";

    function setUp() public {
        wormhole = new MockWormhole();
        decoder = new WormholeDecoder(senderHub, receiverHub, address(wormhole));
    }

    function testConstructor() public {
        WormholeDecoder fresh = new WormholeDecoder(senderHub, receiverHub, address(wormhole));

        assertEq(fresh.SENDER_HUB(), senderHub);
        assertEq(fresh.RECEIVER_HUB(), receiverHub);
        assertEq(fresh.WORMHOLE(), address(wormhole));
        assertFalse(fresh.consumed(bytes32(0)));
        assertFalse(fresh.consumed(MESSAGE_HASH));
    }

    function testDecode() public {
        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: callTargetA, value: FIRST_VALUE, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(MultichainMessage({calls: calls}));

        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid, multichainMessage),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            true,
            ""
        );

        vm.prank(receiverHub);
        bytes memory decoded = decoder.decode(
            address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM))
        );

        assertEq(decoded, multichainMessage);
        assertTrue(decoder.consumed(MESSAGE_HASH));
        assertFalse(decoder.consumed(NEXT_MESSAGE_HASH));
    }

    function testDecodeEmptyMessage() public {
        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid, bytes("")),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            true,
            ""
        );

        vm.prank(receiverHub);
        bytes memory decoded = decoder.decode(
            address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM))
        );

        assertEq(decoded, "");
    }

    function testDecodeCallerNotReceiverHub() public {
        vm.prank(bob);
        vm.expectRevert(IDecoder.CallerNotReceiverHub.selector);
        decoder.decode(address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)));
    }

    function testDecodeCallerArgumentIgnored() public {
        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid, MULTICHAIN_MESSAGE),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            true,
            ""
        );

        vm.prank(receiverHub);
        decoder.decode(address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)));

        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid, MULTICHAIN_MESSAGE),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: NEXT_MESSAGE_HASH
            }),
            true,
            ""
        );

        vm.prank(receiverHub);
        decoder.decode(otherReceiverHub, abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)));
    }

    function testDecodeCalldataTooShort() public {
        vm.prank(receiverHub);
        vm.expectRevert(IDecoder.CalldataTooShort.selector);
        decoder.decode(address(0x00), SHORT_PAYLOAD);
    }

    function testDecodeExactlyFourBytes() public {
        vm.prank(receiverHub);
        (bool success, bytes memory returnData) = address(decoder)
            .call(
                abi.encodeCall(
                    IDecoder.decode,
                    (address(0x00), abi.encodePacked(IWormholeCalls.wormholeCall.selector))
                )
            );

        assertFalse(success);
        assertEq(returnData.length, 0);
    }

    function testDecodeInvalidSelector() public {
        vm.prank(receiverHub);
        vm.expectRevert(IDecoder.InvalidSelector.selector);
        decoder.decode(address(0x00), abi.encodeWithSelector(WRONG_SELECTOR, ENCODED_VM));
    }

    function testDecodeMalformedOuterBytes() public {
        vm.prank(receiverHub);
        (bool success, bytes memory returnData) = address(decoder)
            .call(
                abi.encodeCall(
                    IDecoder.decode,
                    (
                        address(0x00),
                        abi.encodePacked(IWormholeCalls.wormholeCall.selector, GARBAGE_PAYLOAD)
                    )
                )
            );

        assertFalse(success);
        assertEq(returnData.length, 0);
    }

    function testDecodeInvalidVm() public {
        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid, MULTICHAIN_MESSAGE),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            false,
            INVALID_REASON
        );

        vm.prank(receiverHub);
        vm.expectRevert(
            abi.encodeWithSelector(WormholeError.ParseVerifyVM.selector, INVALID_REASON)
        );
        decoder.decode(address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)));
    }

    function testDecodeNotFromSenderHub() public {
        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(bob))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid, MULTICHAIN_MESSAGE),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            true,
            ""
        );

        vm.prank(receiverHub);
        vm.expectRevert(IDecoder.NotFromSenderHub.selector);
        decoder.decode(address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)));
    }

    function testDecodeEmitterAddressDirtyBits() public {
        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(
                    uint256(uint160(senderHub)) | (uint256(1) << DIRTY_BIT_POSITION)
                ),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid, MULTICHAIN_MESSAGE),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            true,
            ""
        );

        vm.prank(receiverHub);
        bytes memory decoded = decoder.decode(
            address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM))
        );

        assertEq(decoded, MULTICHAIN_MESSAGE);
    }

    function testDecodeNotFromEthereum() public {
        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: WRONG_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid, MULTICHAIN_MESSAGE),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            true,
            ""
        );

        vm.prank(receiverHub);
        vm.expectRevert(WormholeError.NotFromEthereum.selector);
        decoder.decode(address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)));
    }

    function testDecodeExpired() public {
        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: MESSAGE_TIMESTAMP,
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid, MULTICHAIN_MESSAGE),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            true,
            ""
        );

        vm.warp(MESSAGE_TIMESTAMP + MSG_TIMEOUT + 1);

        vm.prank(receiverHub);
        vm.expectRevert(WormholeError.Expired.selector);
        decoder.decode(address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)));
    }

    function testDecodeExpiryBoundary() public {
        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: MESSAGE_TIMESTAMP,
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid, MULTICHAIN_MESSAGE),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            true,
            ""
        );

        vm.warp(MESSAGE_TIMESTAMP + MSG_TIMEOUT);

        vm.prank(receiverHub);
        bytes memory decoded = decoder.decode(
            address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM))
        );

        assertEq(decoded, MULTICHAIN_MESSAGE);
    }

    function testDecodeFutureTimestamp() public {
        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: type(uint32).max,
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid, MULTICHAIN_MESSAGE),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            true,
            ""
        );

        vm.prank(receiverHub);
        bytes memory decoded = decoder.decode(
            address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM))
        );

        assertEq(decoded, MULTICHAIN_MESSAGE);
    }

    function testDecodeSequenceIgnored() public {
        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid, MULTICHAIN_MESSAGE),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            true,
            ""
        );

        vm.prank(receiverHub);
        decoder.decode(address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)));

        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: type(uint64).max,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid, MULTICHAIN_MESSAGE),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: NEXT_MESSAGE_HASH
            }),
            true,
            ""
        );

        vm.prank(receiverHub);
        decoder.decode(address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)));
    }

    function testDecodeReplay() public {
        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid, MULTICHAIN_MESSAGE),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            true,
            ""
        );

        vm.prank(receiverHub);
        decoder.decode(address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)));

        assertTrue(decoder.consumed(MESSAGE_HASH));

        vm.prank(receiverHub);
        vm.expectRevert(WormholeError.AlreadyConsumed.selector);
        decoder.decode(address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)));

        assertTrue(decoder.consumed(MESSAGE_HASH));
    }

    function testDecodeReplayDifferentMessage() public {
        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: callTargetA, value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(MultichainMessage({calls: calls}));

        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid, MULTICHAIN_MESSAGE),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            true,
            ""
        );

        vm.prank(receiverHub);
        decoder.decode(address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)));

        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid, multichainMessage),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            true,
            ""
        );

        vm.prank(receiverHub);
        vm.expectRevert(WormholeError.AlreadyConsumed.selector);
        decoder.decode(address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)));
    }

    function testDecodeOutOfOrder() public {
        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid, MULTICHAIN_MESSAGE),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: OTHER_MESSAGE_HASH
            }),
            true,
            ""
        );

        vm.prank(receiverHub);
        decoder.decode(address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)));

        assertTrue(decoder.consumed(OTHER_MESSAGE_HASH));
        assertFalse(decoder.consumed(MESSAGE_HASH));

        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid, MULTICHAIN_MESSAGE),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            true,
            ""
        );

        vm.prank(receiverHub);
        decoder.decode(address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)));

        assertTrue(decoder.consumed(OTHER_MESSAGE_HASH));
        assertTrue(decoder.consumed(MESSAGE_HASH));
        assertFalse(decoder.consumed(NEXT_MESSAGE_HASH));
    }

    function testDecodeHashZero() public {
        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid, MULTICHAIN_MESSAGE),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: bytes32(0)
            }),
            true,
            ""
        );

        vm.prank(receiverHub);
        decoder.decode(address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)));

        assertTrue(decoder.consumed(bytes32(0)));

        vm.prank(receiverHub);
        vm.expectRevert(WormholeError.AlreadyConsumed.selector);
        decoder.decode(address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)));
    }

    function testDecodeHashMax() public {
        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid, MULTICHAIN_MESSAGE),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: bytes32(type(uint256).max)
            }),
            true,
            ""
        );

        vm.prank(receiverHub);
        decoder.decode(address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)));

        assertTrue(decoder.consumed(bytes32(type(uint256).max)));

        vm.prank(receiverHub);
        vm.expectRevert(WormholeError.AlreadyConsumed.selector);
        decoder.decode(address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)));
    }

    function testDecodeNotConsumedOnRevert() public {
        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid, MULTICHAIN_MESSAGE),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            false,
            INVALID_REASON
        );

        vm.prank(receiverHub);
        vm.expectRevert(
            abi.encodeWithSelector(WormholeError.ParseVerifyVM.selector, INVALID_REASON)
        );
        decoder.decode(address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)));

        assertFalse(decoder.consumed(MESSAGE_HASH));

        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid + 1, MULTICHAIN_MESSAGE),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            true,
            ""
        );

        vm.prank(receiverHub);
        vm.expectRevert(WormholeError.NotToThisChain.selector);
        decoder.decode(address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)));

        assertFalse(decoder.consumed(MESSAGE_HASH));

        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid, MULTICHAIN_MESSAGE),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            true,
            ""
        );

        vm.prank(receiverHub);
        decoder.decode(address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)));

        assertTrue(decoder.consumed(MESSAGE_HASH));
    }

    function testDecodeCheckOrderChainIdBeforeConsumed() public {
        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid, MULTICHAIN_MESSAGE),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            true,
            ""
        );

        vm.prank(receiverHub);
        decoder.decode(address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)));

        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid + 1, MULTICHAIN_MESSAGE),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            true,
            ""
        );

        vm.prank(receiverHub);
        vm.expectRevert(WormholeError.NotToThisChain.selector);
        decoder.decode(address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)));
    }

    function testDecodeNotToThisChain() public {
        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid + 1, MULTICHAIN_MESSAGE),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            true,
            ""
        );

        vm.prank(receiverHub);
        vm.expectRevert(WormholeError.NotToThisChain.selector);
        decoder.decode(address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)));
    }

    function testDecodeLargeChainId() public {
        vm.chainId(LARGE_CHAIN_ID);

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: callTargetA, value: 0, data: CALL_DATA});
        bytes memory multichainMessage = abi.encode(MultichainMessage({calls: calls}));

        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(LARGE_CHAIN_ID, multichainMessage),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            true,
            ""
        );

        assertTrue(block.chainid > type(uint16).max);

        vm.prank(receiverHub);
        bytes memory decoded = decoder.decode(
            address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM))
        );

        assertEq(decoded, multichainMessage);
    }

    function testDecodeMalformedPayload() public {
        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: GARBAGE_PAYLOAD,
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            true,
            ""
        );

        vm.prank(receiverHub);
        (bool success, bytes memory returnData) = address(decoder)
            .call(
                abi.encodeCall(
                    IDecoder.decode,
                    (address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)))
                )
            );

        assertFalse(success);
        assertEq(returnData.length, 0);
    }

    function testDecodeLegacyThreeElementPayload() public {
        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(LEGACY_MESSAGE_ID, block.chainid, new Call[](0)),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            true,
            ""
        );

        // The legacy `(uint256, uint256, Call[])` shape does not decode as `(uint256, bytes)`: the
        // message Id is read as the chain Id and the chain Id as an out of bounds bytes offset.
        vm.prank(receiverHub);
        (bool success, bytes memory returnData) = address(decoder)
            .call(
                abi.encodeCall(
                    IDecoder.decode,
                    (address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)))
                )
            );

        assertFalse(success);
        assertEq(returnData.length, 0);
        assertFalse(decoder.consumed(MESSAGE_HASH));
    }

    function testDecodePayloadMissingMessage() public {
        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            true,
            ""
        );

        vm.prank(receiverHub);
        (bool success, bytes memory returnData) = address(decoder)
            .call(
                abi.encodeCall(
                    IDecoder.decode,
                    (address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)))
                )
            );

        assertFalse(success);
        assertEq(returnData.length, 0);
    }

    function testDecodeCheckOrder() public {
        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: MESSAGE_TIMESTAMP,
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid, MULTICHAIN_MESSAGE),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            false,
            INVALID_REASON
        );

        vm.warp(MESSAGE_TIMESTAMP + MSG_TIMEOUT + 1);

        vm.prank(receiverHub);
        vm.expectRevert(
            abi.encodeWithSelector(WormholeError.ParseVerifyVM.selector, INVALID_REASON)
        );
        decoder.decode(address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM)));
    }

    function testDecodeVersionNotChecked() public {
        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: UNCHECKED_VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid, MULTICHAIN_MESSAGE),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            true,
            ""
        );

        vm.prank(receiverHub);
        bytes memory decoded = decoder.decode(
            address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM))
        );

        assertEq(decoded, MULTICHAIN_MESSAGE);
    }

    function testDecodeConsistencyLevelNotChecked() public {
        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: UNFINALIZED_CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid, MULTICHAIN_MESSAGE),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            true,
            ""
        );

        vm.prank(receiverHub);
        bytes memory decoded = decoder.decode(
            address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM))
        );

        assertEq(decoded, MULTICHAIN_MESSAGE);
    }

    function testDecodeReceiverHubNotChecked() public {
        WormholeDecoder otherHubDecoder =
            new WormholeDecoder(senderHub, otherReceiverHub, address(wormhole));

        wormhole.setParseAndVerifyVM(
            VerifiableMessage({
                version: VERSION,
                timestamp: uint32(block.timestamp),
                nonce: 0,
                emitterChainId: ETH_WORMHOLE_CHAIN_ID,
                emitterAddress: bytes32(uint256(uint160(senderHub))),
                sequence: 0,
                consistencyLevel: CONSISTENCY_LEVEL,
                payload: abi.encode(block.chainid, MULTICHAIN_MESSAGE),
                guardianSetIndex: 0,
                signatures: new Signature[](0),
                hash: MESSAGE_HASH
            }),
            true,
            ""
        );

        vm.prank(receiverHub);
        bytes memory decoded = decoder.decode(
            address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM))
        );

        vm.prank(otherReceiverHub);
        bytes memory otherDecoded = otherHubDecoder.decode(
            address(0x00), abi.encodeCall(IWormholeCalls.wormholeCall, (ENCODED_VM))
        );

        assertEq(decoded, MULTICHAIN_MESSAGE);
        assertEq(otherDecoded, MULTICHAIN_MESSAGE);
        assertTrue(decoder.consumed(MESSAGE_HASH));
        assertTrue(otherHubDecoder.consumed(MESSAGE_HASH));
    }
}

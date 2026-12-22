// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {Test} from "lib/forge-std/src/Test.sol";
import {ReceiverHub} from "src/ReceiverHub.sol";
import {SenderHub} from "src/SenderHub.sol";
import {IReceiverHub} from "src/interfaces/IReceiverHub.sol";
import {ISenderHub} from "src/interfaces/ISenderHub.sol";
import {IDecoder} from "src/interfaces/modules/IDecoder.sol";
import {IEncoder} from "src/interfaces/modules/IEncoder.sol";
import {CCIPDecoder} from "src/modules/ccip/CCIPDecoder.sol";
import {CCIPEncoder} from "src/modules/ccip/CCIPEncoder.sol";
import {CCIPError} from "src/modules/ccip/CCIPError.sol";
import {IAny2EVMMessageReceiver} from "src/modules/ccip/IAny2EVMMessageReceiver.sol";
import {
    Any2EVMMessage,
    EVM2AnyMessage,
    EVMTokenAmount,
    IRouterClient
} from "src/modules/ccip/IRouterClient.sol";
import {Call} from "src/types/Call.sol";
import {MultichainAction} from "src/types/MultichainAction.sol";
import {MultichainMessage} from "src/types/MultichainMessage.sol";
import {MockTarget} from "test/mocks/MockTarget.sol";
import {CCIPRelayer} from "test/utils/CCIPRelayer.sol";
import {ICCIPCommitteeVerifier} from "test/utils/ICCIPCommitteeVerifier.sol";
import {ICCIPOffRamp} from "test/utils/ICCIPOffRamp.sol";
import {ICCIPOnRamp} from "test/utils/ICCIPOnRamp.sol";
import {ICCIPRouter} from "test/utils/ICCIPRouter.sol";
import {IPoolManager} from "test/utils/IPoolManager.sol";

// Fork blocks are pinned so runs are reproducible and RPC responses are cached. The mainnet block
// is the one the other integration tests pin. The remote blocks are a few minutes younger, so
// that a message is relayed after the block that sent it. Bump them together.
//
// The selectors are the ids CCIP names chains by, see
// https://github.com/smartcontractkit/chain-selectors
uint256 constant MAINNET_BLOCK = 26_444_000;
address constant MAINNET_ROUTER = 0x80226fc0Ee2b096224EeAc085Bb9a8cba1146f7D;
uint64 constant MAINNET_SELECTOR = 5009297550715157269;

uint256 constant BNB_CHAIN_ID = 56;
uint256 constant BNB_BLOCK = 134_367_000;
address constant BNB_ROUTER = 0x34B03Cb9086d7D758AC55af71584F81A598759FE;
uint64 constant BNB_SELECTOR = 11344663589394136015;
address constant BNB_POOL_MANAGER = 0x28e2Ea090877bF75740558f6BFB36A5ffeE9e9dF;

uint256 constant AVALANCHE_CHAIN_ID = 43114;
uint256 constant AVALANCHE_BLOCK = 100_695_000;
address constant AVALANCHE_ROUTER = 0xF4c7E640EdA248ef95972845a62bdC74237805dB;
uint64 constant AVALANCHE_SELECTOR = 6433500567565415381;
address constant AVALANCHE_POOL_MANAGER = 0x06380C0e0912312B5150364B9DC4542BA0DbBc85;

/// @notice Sends multichain actions from a SenderHub on an Ethereum fork through the real CCIP
///         Router and OnRamp, then relays the message, signed by a stand-in committee, to the
///         real OffRamp on a fork of one remote chain, which verifies it and calls a ReceiverHub
///         through that chain's Router. Run once per chain by the contracts below.
abstract contract CCIPIntegrationTest is Test {
    uint256 internal constant MIN_MESSAGE_TIMEOUT = 7 days;
    uint256 internal constant MESSAGE_TIMEOUT = 14 days;

    uint256 internal deadline;
    SenderHub internal senderHub;
    CCIPEncoder internal encoder;
    ReceiverHub internal receiverHub;
    CCIPDecoder internal decoder;
    MockTarget internal target;

    uint256 internal l1Fork;
    uint256 internal l2Fork;

    string internal l2RpcAlias;
    uint256 internal immutable L2_CHAIN_ID;
    uint256 internal immutable L2_BLOCK;
    address internal immutable L2_ROUTER;
    uint64 internal immutable L2_SELECTOR;
    address internal immutable POOL_MANAGER;

    // The ramps of the lane from Ethereum to the remote chain, and the verifier its messages
    // default to: the address they name it by, the contract behind that on the remote chain and
    // the version tag its attestations carry.
    address internal onRamp;
    address internal offRamp;
    address internal ccv;
    address internal verifier;
    bytes4 internal versionTag;

    address internal admin = makeAddr("admin");
    address internal remoteAdmin = makeAddr("remoteAdmin");
    address internal bob = makeAddr("bob");
    address internal mallory = makeAddr("mallory");
    address internal recipient = makeAddr("recipient");
    address internal protocolFeeController = makeAddr("protocolFeeController");

    bytes4 internal constant ERC165_INTERFACE_ID = 0x01ffc9a7;
    bytes4 internal constant RECEIVER_INTERFACE_ID = type(IAny2EVMMessageReceiver).interfaceId;

    ICCIPOffRamp.MessageExecutionState internal constant UNTOUCHED =
    ICCIPOffRamp.MessageExecutionState.UNTOUCHED;
    ICCIPOffRamp.MessageExecutionState internal constant SUCCESS =
    ICCIPOffRamp.MessageExecutionState.SUCCESS;
    ICCIPOffRamp.MessageExecutionState internal constant FAILURE =
    ICCIPOffRamp.MessageExecutionState.FAILURE;

    bytes4 internal constant GENERIC_EXTRA_ARGS_V2 = 0x181dcf10;

    // Gas the encoder asks for the Receiver Hub to be called with, whatever the action.
    uint32 internal constant GAS_LIMIT = 2_000_000;
    uint32 internal constant HIGH_GAS_LIMIT = 4_000_000;
    uint256 internal constant LOW_EXECUTION_GAS = 1_000_000;

    // Calls that take the Receiver Hub more than `GAS_LIMIT` and less than `HIGH_GAS_LIMIT`.
    uint256 internal constant MANY_CALLS = 100;

    uint256 internal constant SIGNERS = 15;
    uint256 internal constant THRESHOLD = 9;

    // Bytes a message to the remote chain may take. Counted towards it are the message's data,
    // the rest of the encoded message and the committee's attestation, a version tag, a length
    // and a threshold of signatures.
    uint256 internal constant MAX_MESSAGE_SIZE = 32_000;
    uint256 internal constant MESSAGE_HEADER_LENGTH = 183;
    uint256 internal constant ATTESTATION_LENGTH = 4 + 2 + THRESHOLD * 64;

    // Calls are ABI encoded into the data in whole words, a single call without call data takes
    // `EMPTY_CALL_DATA_LENGTH` bytes. `MAX_CALL_DATA_LENGTH` is the most call data that single
    // call can have.
    uint256 internal constant EMPTY_CALL_DATA_LENGTH = 416;
    uint256 internal constant MAX_CALL_DATA_LENGTH = 30_816;

    uint256 internal constant FUNDING = 10 ether;
    uint256 internal constant FIRST_VALUE = 1 ether;
    uint256 internal constant EXCESS = 1 ether;

    bytes internal constant CALL_DATA = hex"dead";
    bytes internal constant FIRST_DATA = hex"01";
    bytes internal constant SECOND_DATA = hex"0202";
    bytes internal constant THIRD_DATA = hex"030303";

    constructor(
        string memory rpcAlias,
        uint256 chainId,
        uint256 blockNumber,
        address router,
        uint64 selector,
        address poolManager
    ) {
        l2RpcAlias = rpcAlias;
        L2_CHAIN_ID = chainId;
        L2_BLOCK = blockNumber;
        L2_ROUTER = router;
        L2_SELECTOR = selector;
        POOL_MANAGER = poolManager;
    }

    function setUp() public {
        l1Fork = vm.createFork("mainnet", MAINNET_BLOCK);
        l2Fork = vm.createFork(l2RpcAlias, L2_BLOCK);

        vm.selectFork(l1Fork);

        // Every message the tests send leaves at the pinned mainnet block, so it carries this
        // deadline.
        deadline = block.timestamp + MESSAGE_TIMEOUT;

        vm.startPrank(admin);
        senderHub = new SenderHub(MIN_MESSAGE_TIMEOUT, MESSAGE_TIMEOUT);
        encoder = new CCIPEncoder(MAINNET_ROUTER);
        vm.stopPrank();

        // The Router forwards the messages for the remote chain to an OnRamp, which names the
        // OffRamp that executes them and the verifier they default to.
        onRamp = ICCIPRouter(MAINNET_ROUTER).getOnRamp(L2_SELECTOR);

        ICCIPOnRamp.DestChainConfig memory lane =
            ICCIPOnRamp(onRamp).getDestChainConfig(L2_SELECTOR);

        assertEq(lane.router, MAINNET_ROUTER);
        assertEq(lane.defaultCCVs.length, 1);
        assertEq(lane.laneMandatedCCVs.length, 0);

        offRamp = address(bytes20(lane.offRamp));
        ccv = lane.defaultCCVs[0];

        vm.selectFork(l2Fork);

        vm.startPrank(remoteAdmin);
        receiverHub = new ReceiverHub();
        decoder = new CCIPDecoder(address(senderHub), address(receiverHub), L2_ROUTER);
        receiverHub.setDecoder(IAny2EVMMessageReceiver.ccipReceive.selector, address(decoder));

        // The OffRamp calls a receiver only if it declares, by ERC-165, that it takes CCIP
        // messages, see `testRelayWithoutReceiverInterfaceIsLost`. The hub declares ERC-165 itself
        // from its constructor, so we declare only the receiver interface.
        receiverHub.setSupportsInterface(RECEIVER_INTERFACE_ID, true);
        vm.stopPrank();

        target = new MockTarget();

        ICCIPOffRamp.SourceChainConfig memory remoteLane =
            ICCIPOffRamp(offRamp).getSourceChainConfig(MAINNET_SELECTOR);

        assertTrue(remoteLane.isEnabled);
        assertEq(remoteLane.router, L2_ROUTER);
        assertEq(remoteLane.onRamps.length, 1);
        assertEq(remoteLane.onRamps[0], abi.encode(onRamp));
        assertEq(remoteLane.defaultCCVs.length, 1);
        assertEq(remoteLane.defaultCCVs[0], ccv);
        assertEq(remoteLane.laneMandatedCCVs.length, 0);
        assertTrue(ICCIPRouter(L2_ROUTER).isOffRamp(MAINNET_SELECTOR, offRamp));

        // The committee's keys are not ours to sign with, so the verifier on the remote chain
        // gets signers the relayer holds the keys of. Nothing is replaced on Ethereum, where a
        // message is only sent.
        CCIPRelayer.replaceSigners(offRamp, MAINNET_SELECTOR, 0);

        address[] memory verifiers = CCIPRelayer.verifiers(offRamp, MAINNET_SELECTOR);

        assertEq(verifiers.length, 1);

        verifier = verifiers[0];
        versionTag = ICCIPCommitteeVerifier(verifier).versionTag();

        (address[] memory signers, uint8 threshold) =
            ICCIPCommitteeVerifier(verifier).getSignatureConfig(MAINNET_SELECTOR);

        assertEq(signers.length, SIGNERS);
        assertEq(threshold, THRESHOLD);

        vm.selectFork(l1Fork);

        vm.startPrank(admin);
        senderHub.setEncoder(L2_CHAIN_ID, address(encoder));
        senderHub.setReceiverHub(L2_CHAIN_ID, address(receiverHub));
        encoder.setCcipChainSelector(L2_CHAIN_ID, L2_SELECTOR);
        vm.stopPrank();

        vm.deal(admin, FUNDING);
    }

    function testSendSingleCall() public {
        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0] = MultichainAction({chainId: L2_CHAIN_ID, calls: calls});

        // Expect the Sender Hub and the Receiver Hub to log the same hash for the message.
        bytes32 messageHash = keccak256(
            abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: address(receiverHub),
                    deadline: deadline,
                    action: MultichainAction({chainId: L2_CHAIN_ID, calls: calls})
                })
            )
        );

        EVM2AnyMessage memory sent = EVM2AnyMessage({
            receiver: abi.encode(address(receiverHub)),
            data: abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: address(receiverHub),
                    deadline: deadline,
                    action: MultichainAction({chainId: L2_CHAIN_ID, calls: calls})
                })
            ),
            tokenAmounts: new EVMTokenAmount[](0),
            feeToken: address(0x00),
            extraArgs: abi.encodeWithSelector(GENERIC_EXTRA_ARGS_V2, uint256(GAS_LIMIT), true)
        });

        uint256 fee = IRouterClient(MAINNET_ROUTER).getFee(L2_SELECTOR, sent);
        uint64 messageNumber = ICCIPOnRamp(onRamp).getExpectedNextMessageNumber(L2_SELECTOR);

        assertGt(fee, 0);

        vm.recordLogs();

        vm.expectCall(
            MAINNET_ROUTER, fee, abi.encodeCall(IRouterClient.ccipSend, (L2_SELECTOR, sent)), 1
        );

        vm.expectEmit(address(senderHub));
        emit ISenderHub.MultichainMessageSent(
            L2_CHAIN_ID, MAINNET_ROUTER, messageHash, address(encoder)
        );

        vm.prank(admin);
        senderHub.sendMultichainActions{value: fee}(actions);

        CCIPRelayer.Message[] memory messages = CCIPRelayer.messages(vm.getRecordedLogs(), onRamp);

        assertEq(messages.length, 1);
        assertEq(messages[0].sourceChainSelector, MAINNET_SELECTOR);
        assertEq(messages[0].destChainSelector, L2_SELECTOR);
        assertEq(messages[0].messageNumber, messageNumber);
        assertEq(messages[0].ccipReceiveGasLimit, GAS_LIMIT);
        assertGt(messages[0].executionGasLimit, GAS_LIMIT);
        assertEq(messages[0].finality, bytes4(0x00));
        assertEq(messages[0].onRamp, abi.encode(onRamp));
        assertEq(messages[0].offRamp, abi.encodePacked(offRamp));
        assertEq(messages[0].sender, abi.encode(address(senderHub)));
        assertEq(messages[0].receiver, abi.encodePacked(address(receiverHub)));
        assertEq(messages[0].destBlob.length, 0);
        assertEq(messages[0].tokenTransfer.length, 0);
        assertEq(
            messages[0].data,
            abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: address(receiverHub),
                    deadline: deadline,
                    action: MultichainAction({chainId: L2_CHAIN_ID, calls: calls})
                })
            )
        );
        assertEq(messages[0].ccvs.length, 1);
        assertEq(messages[0].ccvs[0], ccv);
        assertEq(messages[0].verifierBlobs[0], abi.encodePacked(versionTag));
        assertEq(ICCIPOnRamp(onRamp).getExpectedNextMessageNumber(L2_SELECTOR), messageNumber + 1);
        assertEq(admin.balance, FUNDING - fee);
        assertEq(address(senderHub).balance, 0);

        vm.selectFork(l2Fork);

        bytes32 id = CCIPRelayer.id(messages[0]);
        CCIPRelayer.Attestation memory attestation = CCIPRelayer.attest(messages[0]);

        Any2EVMMessage memory received = Any2EVMMessage({
            messageId: id,
            sourceChainSelector: MAINNET_SELECTOR,
            sender: abi.encode(address(senderHub)),
            data: abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: address(receiverHub),
                    deadline: deadline,
                    action: MultichainAction({chainId: L2_CHAIN_ID, calls: calls})
                })
            ),
            destTokenAmounts: new EVMTokenAmount[](0)
        });

        // The OffRamp has never seen the message, all it knows is what the committee signed.
        assertEq(uint8(ICCIPOffRamp(offRamp).getExecutionState(id)), uint8(UNTOUCHED));

        vm.expectCall(
            address(receiverHub), abi.encodeCall(IAny2EVMMessageReceiver.ccipReceive, (received)), 1
        );
        vm.expectCall(address(target), 0, CALL_DATA, 1);

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            IAny2EVMMessageReceiver.ccipReceive.selector,
            messageHash,
            IReceiverHub.Disposition.CallsMade,
            L2_ROUTER,
            address(decoder)
        );

        vm.expectEmit(L2_ROUTER);
        emit ICCIPRouter.MessageExecuted(
            id,
            MAINNET_SELECTOR,
            offRamp,
            keccak256(abi.encodeCall(IAny2EVMMessageReceiver.ccipReceive, (received)))
        );

        vm.expectEmit(offRamp);
        emit ICCIPOffRamp.ExecutionStateChanged(MAINNET_SELECTOR, messageNumber, id, SUCCESS, "");

        // Anyone can submit it.
        vm.prank(bob);
        (bool success, bytes memory returnData) =
            CCIPRelayer.execute(offRamp, messages[0], attestation, 0);

        assertTrue(success);
        assertEq(returnData.length, 0);
        assertEq(uint8(ICCIPOffRamp(offRamp).getExecutionState(id)), uint8(SUCCESS));
        assertEq(target.callCount(), 1);
        assertEq(target.lastData(), CALL_DATA);
        assertEq(target.lastValue(), 0);
    }

    function testSendMultipleCalls() public {
        Call[] memory calls = new Call[](3);
        calls[0] = Call({target: address(target), value: 0, data: FIRST_DATA});
        calls[1] = Call({target: address(target), value: 0, data: SECOND_DATA});
        calls[2] = Call({target: address(target), value: 0, data: THIRD_DATA});

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0] = MultichainAction({chainId: L2_CHAIN_ID, calls: calls});

        uint256 fee =
            encoder.encode(
                actions[0].chainId,
                address(receiverHub),
                0,
                abi.encode(
                    MultichainMessage({
                        messageId: 0,
                        receiverHub: address(receiverHub),
                        deadline: deadline,
                        action: MultichainAction({chainId: L2_CHAIN_ID, calls: actions[0].calls})
                    })
                )
            )[0]
            .value;

        vm.recordLogs();

        vm.prank(admin);
        senderHub.sendMultichainActions{value: fee}(actions);

        CCIPRelayer.Message[] memory messages = CCIPRelayer.messages(vm.getRecordedLogs(), onRamp);

        assertEq(messages.length, 1);

        vm.selectFork(l2Fork);

        (bool success,) = CCIPRelayer.relay(offRamp, messages[0]);

        assertTrue(success);
        assertEq(
            uint8(ICCIPOffRamp(offRamp).getExecutionState(CCIPRelayer.id(messages[0]))),
            uint8(SUCCESS)
        );
        assertEq(target.callCount(), 3);
        assertEq(target.dataAt(0), FIRST_DATA);
        assertEq(target.dataAt(1), SECOND_DATA);
        assertEq(target.dataAt(2), THIRD_DATA);
    }

    function testSendWithValue() public {
        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: FIRST_VALUE, data: CALL_DATA});

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0] = MultichainAction({chainId: L2_CHAIN_ID, calls: calls});

        // A message carries no value to the receiver, so the encoder refuses the action before
        // the Router is called.
        vm.prank(admin);
        vm.expectRevert(IEncoder.InvalidCallValue.selector);
        senderHub.sendMultichainActions{value: FIRST_VALUE}(actions);
    }

    function testSendProtocolCall() public {
        IPoolManager poolManager = IPoolManager(POOL_MANAGER);

        vm.selectFork(l2Fork);

        vm.prank(poolManager.owner());
        poolManager.transferOwnership(address(receiverHub));

        assertNotEq(poolManager.protocolFeeController(), protocolFeeController);

        vm.selectFork(l1Fork);

        Call[] memory calls = new Call[](1);
        calls[0] = Call({
            target: POOL_MANAGER,
            value: 0,
            data: abi.encodeCall(IPoolManager.setProtocolFeeController, (protocolFeeController))
        });

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0] = MultichainAction({chainId: L2_CHAIN_ID, calls: calls});

        uint256 fee =
            encoder.encode(
                actions[0].chainId,
                address(receiverHub),
                0,
                abi.encode(
                    MultichainMessage({
                        messageId: 0,
                        receiverHub: address(receiverHub),
                        deadline: deadline,
                        action: MultichainAction({chainId: L2_CHAIN_ID, calls: actions[0].calls})
                    })
                )
            )[0]
            .value;

        vm.recordLogs();

        vm.prank(admin);
        senderHub.sendMultichainActions{value: fee}(actions);

        CCIPRelayer.Message[] memory messages = CCIPRelayer.messages(vm.getRecordedLogs(), onRamp);

        assertEq(messages.length, 1);

        vm.selectFork(l2Fork);

        (bool success,) = CCIPRelayer.relay(offRamp, messages[0]);

        assertTrue(success);
        assertEq(poolManager.protocolFeeController(), protocolFeeController);
    }

    function testSendUnfunded() public {
        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0] = MultichainAction({chainId: L2_CHAIN_ID, calls: calls});

        uint256 fee =
            encoder.encode(
                actions[0].chainId,
                address(receiverHub),
                0,
                abi.encode(
                    MultichainMessage({
                        messageId: 0,
                        receiverHub: address(receiverHub),
                        deadline: deadline,
                        action: MultichainAction({chainId: L2_CHAIN_ID, calls: actions[0].calls})
                    })
                )
            )[0]
            .value;

        // The encoder asks the Sender Hub to pay the Router's fee, which it does not hold unless
        // the caller sends it along, all of it.
        vm.prank(admin);
        vm.expectRevert(abi.encodeWithSelector(ISenderHub.CallFail.selector, MAINNET_ROUTER, ""));
        senderHub.sendMultichainActions(actions);

        vm.prank(admin);
        vm.expectRevert(abi.encodeWithSelector(ISenderHub.CallFail.selector, MAINNET_ROUTER, ""));
        senderHub.sendMultichainActions{value: fee - 1}(actions);
    }

    function testSendOverfunded() public {
        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0] = MultichainAction({chainId: L2_CHAIN_ID, calls: calls});

        uint256 fee =
            encoder.encode(
                actions[0].chainId,
                address(receiverHub),
                0,
                abi.encode(
                    MultichainMessage({
                        messageId: 0,
                        receiverHub: address(receiverHub),
                        deadline: deadline,
                        action: MultichainAction({chainId: L2_CHAIN_ID, calls: actions[0].calls})
                    })
                )
            )[0]
            .value;

        assertGt(EXCESS, fee);

        vm.recordLogs();

        vm.expectCall(MAINNET_ROUTER, fee, abi.encodeWithSelector(IRouterClient.ccipSend.selector));

        vm.prank(admin);
        senderHub.sendMultichainActions{value: fee + EXCESS}(actions);

        // The Router is paid the fee the encoder was quoted and nothing is refunded, what was
        // sent beyond the fee stays with the Sender Hub.
        assertEq(admin.balance, FUNDING - fee - EXCESS);
        assertEq(address(senderHub).balance, EXCESS);

        // Which pays for the next message.
        vm.prank(admin);
        senderHub.sendMultichainActions(actions);

        CCIPRelayer.Message[] memory messages = CCIPRelayer.messages(vm.getRecordedLogs(), onRamp);

        assertEq(messages.length, 2);
        assertEq(admin.balance, FUNDING - fee - EXCESS);
        assertEq(address(senderHub).balance, EXCESS - fee);
    }

    function testSendIdenticalActions() public {
        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});

        MultichainAction[] memory actions = new MultichainAction[](2);
        actions[0] = MultichainAction({chainId: L2_CHAIN_ID, calls: calls});
        actions[1] = MultichainAction({chainId: L2_CHAIN_ID, calls: calls});

        uint256 fee;
        for (uint256 i; i < 2; i++) {
            fee += encoder.encode(
                    L2_CHAIN_ID,
                    address(receiverHub),
                    0,
                    abi.encode(
                        MultichainMessage({
                            messageId: i,
                            receiverHub: address(receiverHub),
                            deadline: deadline,
                            action: MultichainAction({chainId: L2_CHAIN_ID, calls: calls})
                        })
                    )
                )[0]
                .value;
        }

        vm.recordLogs();

        vm.prank(admin);
        senderHub.sendMultichainActions{value: fee}(actions);

        CCIPRelayer.Message[] memory messages = CCIPRelayer.messages(vm.getRecordedLogs(), onRamp);

        // Sent in the same block with the same calls, the messages still differ by the message ID
        // the Sender Hub gave each, and by the number the OnRamp gave each.
        assertEq(messages.length, 2);
        for (uint256 i; i < 2; i++) {
            assertEq(
                messages[i].data,
                abi.encode(
                    MultichainMessage({
                        messageId: i,
                        receiverHub: address(receiverHub),
                        deadline: deadline,
                        action: MultichainAction({chainId: L2_CHAIN_ID, calls: calls})
                    })
                )
            );
        }
        assertEq(messages[0].messageNumber + 1, messages[1].messageNumber);
        assertNotEq(CCIPRelayer.id(messages[0]), CCIPRelayer.id(messages[1]));
        assertEq(address(senderHub).balance, 0);

        vm.selectFork(l2Fork);

        (bool success,) = CCIPRelayer.relay(offRamp, messages[0]);

        assertTrue(success);

        (success,) = CCIPRelayer.relay(offRamp, messages[1]);

        assertTrue(success);
        assertEq(
            uint8(ICCIPOffRamp(offRamp).getExecutionState(CCIPRelayer.id(messages[0]))),
            uint8(SUCCESS)
        );
        assertEq(
            uint8(ICCIPOffRamp(offRamp).getExecutionState(CCIPRelayer.id(messages[1]))),
            uint8(SUCCESS)
        );
        assertEq(target.callCount(), 2);
    }

    function testSendDataAtMaximum() public {
        vm.selectFork(l2Fork);

        // An account without code takes any call for next to no gas.
        assertEq(recipient.code.length, 0);

        vm.selectFork(l1Fork);

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: recipient, value: 0, data: new bytes(MAX_CALL_DATA_LENGTH)});

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0] = MultichainAction({chainId: L2_CHAIN_ID, calls: calls});

        uint256 size = abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: address(receiverHub),
                    deadline: deadline,
                    action: MultichainAction({chainId: L2_CHAIN_ID, calls: calls})
                })
            )
            .length + MESSAGE_HEADER_LENGTH + ATTESTATION_LENGTH;

        // Another word of call data would not fit.
        assertEq(
            abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: address(receiverHub),
                    deadline: deadline,
                    action: MultichainAction({chainId: L2_CHAIN_ID, calls: calls})
                })
            )
            .length,
            EMPTY_CALL_DATA_LENGTH + MAX_CALL_DATA_LENGTH
        );
        assertLe(size, MAX_MESSAGE_SIZE);
        assertGt(size + 32, MAX_MESSAGE_SIZE);

        uint256 fee =
            encoder.encode(
                actions[0].chainId,
                address(receiverHub),
                0,
                abi.encode(
                    MultichainMessage({
                        messageId: 0,
                        receiverHub: address(receiverHub),
                        deadline: deadline,
                        action: MultichainAction({chainId: L2_CHAIN_ID, calls: actions[0].calls})
                    })
                )
            )[0]
            .value;

        vm.recordLogs();

        vm.prank(admin);
        senderHub.sendMultichainActions{value: fee}(actions);

        CCIPRelayer.Message[] memory messages = CCIPRelayer.messages(vm.getRecordedLogs(), onRamp);

        assertEq(messages.length, 1);
        assertEq(
            messages[0].data,
            abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: address(receiverHub),
                    deadline: deadline,
                    action: MultichainAction({chainId: L2_CHAIN_ID, calls: calls})
                })
            )
        );

        vm.selectFork(l2Fork);

        CCIPRelayer.Attestation memory attestation = CCIPRelayer.attest(messages[0]);

        assertEq(
            CCIPRelayer.encode(messages[0]).length + attestation.verifierResults[0].length, size
        );

        vm.expectCall(recipient, 0, calls[0].data, 1);

        (bool success,) = CCIPRelayer.execute(offRamp, messages[0], attestation, 0);

        // Decoding the largest message and passing it on fits the gas the encoder asks for.
        assertTrue(success);
        assertEq(
            uint8(ICCIPOffRamp(offRamp).getExecutionState(CCIPRelayer.id(messages[0]))),
            uint8(SUCCESS)
        );
    }

    function testSendDataTooLarge() public {
        Call[] memory calls = new Call[](1);
        calls[0] =
            Call({target: address(target), value: 0, data: new bytes(MAX_CALL_DATA_LENGTH + 1)});

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0] = MultichainAction({chainId: L2_CHAIN_ID, calls: calls});

        uint256 size = abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: address(receiverHub),
                    deadline: deadline,
                    action: MultichainAction({chainId: L2_CHAIN_ID, calls: calls})
                })
            )
            .length + MESSAGE_HEADER_LENGTH + ATTESTATION_LENGTH;

        assertEq(
            abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: address(receiverHub),
                    deadline: deadline,
                    action: MultichainAction({chainId: L2_CHAIN_ID, calls: calls})
                })
            )
            .length,
            EMPTY_CALL_DATA_LENGTH + MAX_CALL_DATA_LENGTH + 32
        );

        // One byte more of call data takes the message a word further, past what the lane takes,
        // so the Router does not quote the encoder a fee for it.
        vm.prank(admin);
        vm.expectRevert(
            abi.encodeWithSelector(ICCIPOnRamp.MessageTooLarge.selector, MAX_MESSAGE_SIZE, size)
        );
        senderHub.sendMultichainActions{value: FIRST_VALUE}(actions);
    }

    function testRelayOutOfOrder() public {
        Call[] memory firstCalls = new Call[](1);
        firstCalls[0] = Call({target: address(target), value: 0, data: FIRST_DATA});

        Call[] memory secondCalls = new Call[](1);
        secondCalls[0] = Call({target: address(target), value: 0, data: SECOND_DATA});

        MultichainAction[] memory actions = new MultichainAction[](2);
        actions[0] = MultichainAction({chainId: L2_CHAIN_ID, calls: firstCalls});
        actions[1] = MultichainAction({chainId: L2_CHAIN_ID, calls: secondCalls});

        uint256 fee = encoder.encode(
                    actions[0].chainId,
                    address(receiverHub),
                    0,
                    abi.encode(
                        MultichainMessage({
                            messageId: 0,
                            receiverHub: address(receiverHub),
                            deadline: deadline,
                            action: MultichainAction({
                                chainId: L2_CHAIN_ID, calls: actions[0].calls
                            })
                        })
                    )
                )[0]
                .value
            + encoder.encode(
                    actions[1].chainId,
                    address(receiverHub),
                    0,
                    abi.encode(
                        MultichainMessage({
                            messageId: 1,
                            receiverHub: address(receiverHub),
                            deadline: deadline,
                            action: MultichainAction({
                                chainId: L2_CHAIN_ID, calls: actions[1].calls
                            })
                        })
                    )
                )[0]
                .value;

        vm.recordLogs();

        vm.prank(admin);
        senderHub.sendMultichainActions{value: fee}(actions);

        CCIPRelayer.Message[] memory messages = CCIPRelayer.messages(vm.getRecordedLogs(), onRamp);

        assertEq(messages.length, 2);
        assertEq(messages[0].messageNumber + 1, messages[1].messageNumber);

        vm.selectFork(l2Fork);

        // Relay the second message before the first. The ramps execute the Sender Hub's messages
        // in the order whoever submits them chooses, so both succeed.
        (bool success,) = CCIPRelayer.relay(offRamp, messages[1]);

        assertTrue(success);
        assertEq(target.callCount(), 1);
        assertEq(target.dataAt(0), SECOND_DATA);

        (success,) = CCIPRelayer.relay(offRamp, messages[0]);

        assertTrue(success);
        assertEq(target.callCount(), 2);
        assertEq(target.dataAt(1), FIRST_DATA);
    }

    function testRelayTwice() public {
        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0] = MultichainAction({chainId: L2_CHAIN_ID, calls: calls});

        uint256 fee =
            encoder.encode(
                actions[0].chainId,
                address(receiverHub),
                0,
                abi.encode(
                    MultichainMessage({
                        messageId: 0,
                        receiverHub: address(receiverHub),
                        deadline: deadline,
                        action: MultichainAction({chainId: L2_CHAIN_ID, calls: actions[0].calls})
                    })
                )
            )[0]
            .value;

        vm.recordLogs();

        vm.prank(admin);
        senderHub.sendMultichainActions{value: fee}(actions);

        CCIPRelayer.Message[] memory messages = CCIPRelayer.messages(vm.getRecordedLogs(), onRamp);

        assertEq(messages.length, 1);

        vm.selectFork(l2Fork);

        bytes32 id = CCIPRelayer.id(messages[0]);
        CCIPRelayer.Attestation memory attestation = CCIPRelayer.attest(messages[0]);

        (bool success, bytes memory returnData) =
            CCIPRelayer.execute(offRamp, messages[0], attestation, 0);

        assertTrue(success);
        assertEq(target.callCount(), 1);

        // The decoder keeps no record of what it decoded, the OffRamp does of what it executed.
        (success, returnData) = CCIPRelayer.execute(offRamp, messages[0], attestation, 0);

        assertFalse(success);
        assertEq(
            returnData,
            abi.encodeWithSelector(
                ICCIPOffRamp.SkippedAlreadyExecutedMessage.selector,
                id,
                MAINNET_SELECTOR,
                messages[0].messageNumber
            )
        );

        // Any threshold of the signers makes for a valid attestation, here the last nine rather
        // than the first. Its bytes differ, the message it is for does not.
        CCIPRelayer.Attestation memory resigned =
            CCIPRelayer.attest(messages[0], 0, SIGNERS - THRESHOLD, THRESHOLD);

        assertNotEq(
            keccak256(resigned.verifierResults[0]), keccak256(attestation.verifierResults[0])
        );

        (success, returnData) = CCIPRelayer.execute(offRamp, messages[0], resigned, 0);

        assertFalse(success);
        assertEq(
            returnData,
            abi.encodeWithSelector(
                ICCIPOffRamp.SkippedAlreadyExecutedMessage.selector,
                id,
                MAINNET_SELECTOR,
                messages[0].messageNumber
            )
        );
        assertEq(target.callCount(), 1);
    }

    function testRelayFailedCallIsRetryable() public {
        vm.selectFork(l2Fork);

        target.setRevert(true);

        vm.selectFork(l1Fork);

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0] = MultichainAction({chainId: L2_CHAIN_ID, calls: calls});

        bytes32 messageHash = keccak256(
            abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: address(receiverHub),
                    deadline: deadline,
                    action: MultichainAction({chainId: L2_CHAIN_ID, calls: calls})
                })
            )
        );

        uint256 fee =
            encoder.encode(
                actions[0].chainId,
                address(receiverHub),
                0,
                abi.encode(
                    MultichainMessage({
                        messageId: 0,
                        receiverHub: address(receiverHub),
                        deadline: deadline,
                        action: MultichainAction({chainId: L2_CHAIN_ID, calls: actions[0].calls})
                    })
                )
            )[0]
            .value;

        vm.recordLogs();

        vm.prank(admin);
        senderHub.sendMultichainActions{value: fee}(actions);

        CCIPRelayer.Message[] memory messages = CCIPRelayer.messages(vm.getRecordedLogs(), onRamp);

        assertEq(messages.length, 1);

        vm.selectFork(l2Fork);

        bytes32 id = CCIPRelayer.id(messages[0]);
        CCIPRelayer.Attestation memory attestation = CCIPRelayer.attest(messages[0]);

        // The OffRamp keeps 132 bytes of what the Receiver Hub reverted with, wrapped in an error
        // of its own. That is enough of the hub's error to tell which target failed, not what the
        // target reverted with.
        bytes memory failure = CCIPRelayer.receiverError(
            abi.encodeWithSelector(
                IReceiverHub.CallFail.selector,
                address(target),
                abi.encodeWithSelector(MockTarget.MockTargetRevert.selector, 0)
            )
        );

        vm.expectEmit(offRamp);
        emit ICCIPOffRamp.ExecutionStateChanged(
            MAINNET_SELECTOR, messages[0].messageNumber, id, FAILURE, failure
        );

        (bool success, bytes memory returnData) =
            CCIPRelayer.execute(offRamp, messages[0], attestation, 0);

        // A failed call does not revert the submission, the OffRamp records the failure and
        // keeps the message for anyone to submit again.
        assertTrue(success);
        assertEq(returnData.length, 0);
        assertEq(uint8(ICCIPOffRamp(offRamp).getExecutionState(id)), uint8(FAILURE));
        assertEq(target.callCount(), 0);

        (success, returnData) = CCIPRelayer.execute(offRamp, messages[0], attestation, 0);

        // Submitting it again reverts for as long as the call fails.
        assertFalse(success);
        assertEq(
            returnData,
            abi.encodeWithSelector(ICCIPOffRamp.NoStateProgressMade.selector, id, failure)
        );
        assertEq(uint8(ICCIPOffRamp(offRamp).getExecutionState(id)), uint8(FAILURE));
        assertEq(target.callCount(), 0);

        target.setRevert(false);

        vm.expectEmit(address(receiverHub));
        emit IReceiverHub.MultichainMessageReceived(
            IAny2EVMMessageReceiver.ccipReceive.selector,
            messageHash,
            IReceiverHub.Disposition.CallsMade,
            L2_ROUTER,
            address(decoder)
        );

        vm.expectEmit(offRamp);
        emit ICCIPOffRamp.ExecutionStateChanged(
            MAINNET_SELECTOR, messages[0].messageNumber, id, SUCCESS, ""
        );

        vm.prank(bob);
        (success, returnData) = CCIPRelayer.execute(offRamp, messages[0], attestation, 0);

        assertTrue(success);
        assertEq(returnData.length, 0);
        assertEq(uint8(ICCIPOffRamp(offRamp).getExecutionState(id)), uint8(SUCCESS));
        assertEq(target.callCount(), 1);
        assertEq(target.lastData(), CALL_DATA);

        // It cannot be submitted again once it has succeeded.
        (success, returnData) = CCIPRelayer.execute(offRamp, messages[0], attestation, 0);

        assertFalse(success);
        assertEq(
            returnData,
            abi.encodeWithSelector(
                ICCIPOffRamp.SkippedAlreadyExecutedMessage.selector,
                id,
                MAINNET_SELECTOR,
                messages[0].messageNumber
            )
        );
        assertEq(target.callCount(), 1);
    }

    function testRelayExceedsGasLimitIsRetryable() public {
        Call[] memory calls = new Call[](MANY_CALLS);

        for (uint256 i; i < MANY_CALLS; i++) {
            calls[i] = Call({target: address(target), value: 0, data: FIRST_DATA});
        }

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0] = MultichainAction({chainId: L2_CHAIN_ID, calls: calls});

        uint256 fee =
            encoder.encode(
                actions[0].chainId,
                address(receiverHub),
                0,
                abi.encode(
                    MultichainMessage({
                        messageId: 0,
                        receiverHub: address(receiverHub),
                        deadline: deadline,
                        action: MultichainAction({chainId: L2_CHAIN_ID, calls: actions[0].calls})
                    })
                )
            )[0]
            .value;

        vm.recordLogs();

        vm.prank(admin);
        senderHub.sendMultichainActions{value: fee}(actions);

        CCIPRelayer.Message[] memory messages = CCIPRelayer.messages(vm.getRecordedLogs(), onRamp);

        assertEq(messages.length, 1);
        assertEq(messages[0].ccipReceiveGasLimit, GAS_LIMIT);

        vm.selectFork(l2Fork);

        bytes32 id = CCIPRelayer.id(messages[0]);
        CCIPRelayer.Attestation memory attestation = CCIPRelayer.attest(messages[0]);

        // The encoder asks for the same gas whatever the action, and the Router calls the
        // Receiver Hub with exactly that. An action that takes more runs out of gas.
        vm.expectEmit(offRamp);
        emit ICCIPOffRamp.ExecutionStateChanged(
            MAINNET_SELECTOR, messages[0].messageNumber, id, FAILURE, CCIPRelayer.receiverError("")
        );

        (bool success, bytes memory returnData) =
            CCIPRelayer.execute(offRamp, messages[0], attestation, 0);

        assertTrue(success);
        assertEq(uint8(ICCIPOffRamp(offRamp).getExecutionState(id)), uint8(FAILURE));
        assertEq(target.callCount(), 0);

        // Whoever submits the message may raise its gas limit, not lower it.
        (success, returnData) =
            CCIPRelayer.execute(offRamp, messages[0], attestation, GAS_LIMIT - 1);

        assertFalse(success);
        assertEq(
            returnData,
            abi.encodeWithSelector(
                ICCIPOffRamp.InvalidGasLimitOverride.selector, GAS_LIMIT, GAS_LIMIT - 1
            )
        );

        vm.prank(bob);
        (success, returnData) =
            CCIPRelayer.execute(offRamp, messages[0], attestation, HIGH_GAS_LIMIT);

        assertTrue(success);
        assertEq(returnData.length, 0);
        assertEq(uint8(ICCIPOffRamp(offRamp).getExecutionState(id)), uint8(SUCCESS));
        assertEq(target.callCount(), MANY_CALLS);
    }

    function testRelayWithTooLittleGasIsRetryable() public {
        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0] = MultichainAction({chainId: L2_CHAIN_ID, calls: calls});

        uint256 fee =
            encoder.encode(
                actions[0].chainId,
                address(receiverHub),
                0,
                abi.encode(
                    MultichainMessage({
                        messageId: 0,
                        receiverHub: address(receiverHub),
                        deadline: deadline,
                        action: MultichainAction({chainId: L2_CHAIN_ID, calls: actions[0].calls})
                    })
                )
            )[0]
            .value;

        vm.recordLogs();

        vm.prank(admin);
        senderHub.sendMultichainActions{value: fee}(actions);

        CCIPRelayer.Message[] memory messages = CCIPRelayer.messages(vm.getRecordedLogs(), onRamp);

        assertEq(messages.length, 1);

        vm.selectFork(l2Fork);

        bytes32 id = CCIPRelayer.id(messages[0]);
        CCIPRelayer.Attestation memory attestation = CCIPRelayer.attest(messages[0]);

        // Submitted with less gas than the Receiver Hub is to be called with, the Router refuses
        // to call it at all.
        vm.expectEmit(offRamp);
        emit ICCIPOffRamp.ExecutionStateChanged(
            MAINNET_SELECTOR,
            messages[0].messageNumber,
            id,
            FAILURE,
            abi.encodeWithSelector(ICCIPRouter.NotEnoughGasForCall.selector)
        );

        vm.prank(mallory);
        (bool success,) =
            CCIPRelayer.execute(offRamp, messages[0], attestation, 0, LOW_EXECUTION_GAS);

        // Anyone can put a message into failure that way, the action itself has not failed and
        // runs once the message is submitted with enough gas.
        assertTrue(success);
        assertEq(uint8(ICCIPOffRamp(offRamp).getExecutionState(id)), uint8(FAILURE));
        assertEq(target.callCount(), 0);

        (success,) = CCIPRelayer.execute(offRamp, messages[0], attestation, 0);

        assertTrue(success);
        assertEq(uint8(ICCIPOffRamp(offRamp).getExecutionState(id)), uint8(SUCCESS));
        assertEq(target.callCount(), 1);
    }

    function testRelayWithoutReceiverInterfaceIsLost() public {
        vm.selectFork(l2Fork);

        vm.prank(remoteAdmin);
        receiverHub.setSupportsInterface(RECEIVER_INTERFACE_ID, false);

        vm.selectFork(l1Fork);

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0] = MultichainAction({chainId: L2_CHAIN_ID, calls: calls});

        uint256 fee =
            encoder.encode(
                actions[0].chainId,
                address(receiverHub),
                0,
                abi.encode(
                    MultichainMessage({
                        messageId: 0,
                        receiverHub: address(receiverHub),
                        deadline: deadline,
                        action: MultichainAction({chainId: L2_CHAIN_ID, calls: actions[0].calls})
                    })
                )
            )[0]
            .value;

        vm.recordLogs();

        vm.prank(admin);
        senderHub.sendMultichainActions{value: fee}(actions);

        CCIPRelayer.Message[] memory messages = CCIPRelayer.messages(vm.getRecordedLogs(), onRamp);

        assertEq(messages.length, 1);

        vm.selectFork(l2Fork);

        bytes32 id = CCIPRelayer.id(messages[0]);
        CCIPRelayer.Attestation memory attestation = CCIPRelayer.attest(messages[0]);

        // To the OffRamp a receiver that does not declare the interface is one to send tokens
        // to and not to call. A message without tokens is then done once it is verified.
        vm.expectCall(
            address(receiverHub),
            abi.encodeWithSelector(IAny2EVMMessageReceiver.ccipReceive.selector),
            0
        );

        vm.expectEmit(offRamp);
        emit ICCIPOffRamp.ExecutionStateChanged(
            MAINNET_SELECTOR, messages[0].messageNumber, id, SUCCESS, ""
        );

        (bool success, bytes memory returnData) =
            CCIPRelayer.execute(offRamp, messages[0], attestation, 0);

        assertTrue(success);
        assertEq(uint8(ICCIPOffRamp(offRamp).getExecutionState(id)), uint8(SUCCESS));
        assertEq(target.callCount(), 0);

        // Declaring the interface afterwards is too late, the message is spent and the action
        // has to be sent again.
        vm.prank(remoteAdmin);
        receiverHub.setSupportsInterface(RECEIVER_INTERFACE_ID, true);

        (success, returnData) = CCIPRelayer.execute(offRamp, messages[0], attestation, 0);

        assertFalse(success);
        assertEq(
            returnData,
            abi.encodeWithSelector(
                ICCIPOffRamp.SkippedAlreadyExecutedMessage.selector,
                id,
                MAINNET_SELECTOR,
                messages[0].messageNumber
            )
        );
        assertEq(target.callCount(), 0);
    }

    function testRelayWithoutERC165InterfaceIsLost() public {
        vm.selectFork(l2Fork);

        // Declaring the receiver interface alone does not do, the OffRamp also asks whether the
        // receiver supports ERC-165 itself.
        vm.prank(remoteAdmin);
        receiverHub.setSupportsInterface(ERC165_INTERFACE_ID, false);

        assertTrue(receiverHub.supportsInterface(RECEIVER_INTERFACE_ID));

        vm.selectFork(l1Fork);

        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0] = MultichainAction({chainId: L2_CHAIN_ID, calls: calls});

        uint256 fee =
            encoder.encode(
                actions[0].chainId,
                address(receiverHub),
                0,
                abi.encode(
                    MultichainMessage({
                        messageId: 0,
                        receiverHub: address(receiverHub),
                        deadline: deadline,
                        action: MultichainAction({chainId: L2_CHAIN_ID, calls: actions[0].calls})
                    })
                )
            )[0]
            .value;

        vm.recordLogs();

        vm.prank(admin);
        senderHub.sendMultichainActions{value: fee}(actions);

        CCIPRelayer.Message[] memory messages = CCIPRelayer.messages(vm.getRecordedLogs(), onRamp);

        assertEq(messages.length, 1);

        vm.selectFork(l2Fork);

        (bool success,) = CCIPRelayer.relay(offRamp, messages[0]);

        assertTrue(success);
        assertEq(
            uint8(ICCIPOffRamp(offRamp).getExecutionState(CCIPRelayer.id(messages[0]))),
            uint8(SUCCESS)
        );
        assertEq(target.callCount(), 0);
    }

    function testRelayFromOtherL1Contract() public {
        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});

        EVM2AnyMessage memory sent = EVM2AnyMessage({
            receiver: abi.encode(address(receiverHub)),
            data: abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: address(receiverHub),
                    deadline: deadline,
                    action: MultichainAction({chainId: L2_CHAIN_ID, calls: calls})
                })
            ),
            tokenAmounts: new EVMTokenAmount[](0),
            feeToken: address(0x00),
            extraArgs: abi.encodeWithSelector(GENERIC_EXTRA_ARGS_V2, uint256(GAS_LIMIT), true)
        });

        uint256 fee = IRouterClient(MAINNET_ROUTER).getFee(L2_SELECTOR, sent);

        MockTarget impostor = new MockTarget();
        impostor.setReenter(
            MAINNET_ROUTER, abi.encodeCall(IRouterClient.ccipSend, (L2_SELECTOR, sent)), fee
        );

        vm.deal(address(impostor), fee);

        vm.recordLogs();

        (bool sentByImpostor,) = address(impostor).call("");

        assertTrue(sentByImpostor);

        CCIPRelayer.Message[] memory messages = CCIPRelayer.messages(vm.getRecordedLogs(), onRamp);

        assertEq(messages.length, 1);
        assertEq(messages[0].sender, abi.encode(address(impostor)));
        assertEq(messages[0].receiver, abi.encodePacked(address(receiverHub)));
        assertEq(
            messages[0].data,
            abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: address(receiverHub),
                    deadline: deadline,
                    action: MultichainAction({chainId: L2_CHAIN_ID, calls: calls})
                })
            )
        );

        vm.selectFork(l2Fork);

        bytes32 id = CCIPRelayer.id(messages[0]);
        CCIPRelayer.Attestation memory attestation = CCIPRelayer.attest(messages[0]);

        // Anyone can send a message to the Receiver Hub and the committee signs whatever the
        // OnRamp logs, so the OffRamp delivers it. Who sent it is for the decoder to check.
        bytes memory failure =
            CCIPRelayer.receiverError(abi.encodeWithSelector(IDecoder.NotFromSenderHub.selector));

        vm.expectEmit(offRamp);
        emit ICCIPOffRamp.ExecutionStateChanged(
            MAINNET_SELECTOR, messages[0].messageNumber, id, FAILURE, failure
        );

        (bool success, bytes memory returnData) =
            CCIPRelayer.execute(offRamp, messages[0], attestation, 0);

        assertTrue(success);
        assertEq(uint8(ICCIPOffRamp(offRamp).getExecutionState(id)), uint8(FAILURE));
        assertEq(target.callCount(), 0);

        // The message stays in failure however often it is submitted.
        (success, returnData) = CCIPRelayer.execute(offRamp, messages[0], attestation, 0);

        assertFalse(success);
        assertEq(
            returnData,
            abi.encodeWithSelector(ICCIPOffRamp.NoStateProgressMade.selector, id, failure)
        );
        assertEq(target.callCount(), 0);
    }

    function testRelayFromEOA() public {
        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});

        EVM2AnyMessage memory sent = EVM2AnyMessage({
            receiver: abi.encode(address(receiverHub)),
            data: abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: address(receiverHub),
                    deadline: deadline,
                    action: MultichainAction({chainId: L2_CHAIN_ID, calls: calls})
                })
            ),
            tokenAmounts: new EVMTokenAmount[](0),
            feeToken: address(0x00),
            extraArgs: abi.encodeWithSelector(GENERIC_EXTRA_ARGS_V2, uint256(GAS_LIMIT), true)
        });

        uint256 fee = IRouterClient(MAINNET_ROUTER).getFee(L2_SELECTOR, sent);

        vm.deal(bob, fee);

        vm.recordLogs();

        vm.prank(bob, bob);
        IRouterClient(MAINNET_ROUTER).ccipSend{value: fee}(L2_SELECTOR, sent);

        CCIPRelayer.Message[] memory messages = CCIPRelayer.messages(vm.getRecordedLogs(), onRamp);

        assertEq(messages.length, 1);
        assertEq(messages[0].sender, abi.encode(bob));

        vm.selectFork(l2Fork);

        bytes32 id = CCIPRelayer.id(messages[0]);
        CCIPRelayer.Attestation memory attestation = CCIPRelayer.attest(messages[0]);

        vm.expectEmit(offRamp);
        emit ICCIPOffRamp.ExecutionStateChanged(
            MAINNET_SELECTOR,
            messages[0].messageNumber,
            id,
            FAILURE,
            CCIPRelayer.receiverError(abi.encodeWithSelector(IDecoder.NotFromSenderHub.selector))
        );

        (bool success,) = CCIPRelayer.execute(offRamp, messages[0], attestation, 0);

        assertTrue(success);
        assertEq(uint8(ICCIPOffRamp(offRamp).getExecutionState(id)), uint8(FAILURE));
        assertEq(target.callCount(), 0);
    }

    function testRelayNotFromRouter() public {
        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});

        vm.selectFork(l2Fork);

        // What the Router would call the Receiver Hub with for a message from the Sender Hub,
        // made up by the caller.
        Any2EVMMessage memory received = Any2EVMMessage({
            messageId: bytes32(0x00),
            sourceChainSelector: MAINNET_SELECTOR,
            sender: abi.encode(address(senderHub)),
            data: abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: address(receiverHub),
                    deadline: deadline,
                    action: MultichainAction({chainId: L2_CHAIN_ID, calls: calls})
                })
            ),
            destTokenAmounts: new EVMTokenAmount[](0)
        });

        vm.prank(bob);
        (bool success, bytes memory returnData) = address(receiverHub)
            .call(abi.encodeCall(IAny2EVMMessageReceiver.ccipReceive, (received)));

        assertFalse(success);
        assertEq(returnData, abi.encodeWithSelector(CCIPError.ReceiverHubCallerNotRouter.selector));

        // Nor is the OffRamp the Router.
        vm.prank(offRamp);
        (success, returnData) = address(receiverHub)
            .call(abi.encodeCall(IAny2EVMMessageReceiver.ccipReceive, (received)));

        assertFalse(success);
        assertEq(returnData, abi.encodeWithSelector(CCIPError.ReceiverHubCallerNotRouter.selector));
        assertEq(target.callCount(), 0);
    }

    function testRelayBelowThreshold() public {
        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0] = MultichainAction({chainId: L2_CHAIN_ID, calls: calls});

        uint256 fee =
            encoder.encode(
                actions[0].chainId,
                address(receiverHub),
                0,
                abi.encode(
                    MultichainMessage({
                        messageId: 0,
                        receiverHub: address(receiverHub),
                        deadline: deadline,
                        action: MultichainAction({chainId: L2_CHAIN_ID, calls: actions[0].calls})
                    })
                )
            )[0]
            .value;

        vm.recordLogs();

        vm.prank(admin);
        senderHub.sendMultichainActions{value: fee}(actions);

        CCIPRelayer.Message[] memory messages = CCIPRelayer.messages(vm.getRecordedLogs(), onRamp);

        assertEq(messages.length, 1);

        vm.selectFork(l2Fork);

        bytes32 id = CCIPRelayer.id(messages[0]);

        // One signer short of the threshold.
        CCIPRelayer.Attestation memory attestation =
            CCIPRelayer.attest(messages[0], 0, 0, THRESHOLD - 1);

        vm.expectEmit(offRamp);
        emit ICCIPOffRamp.ExecutionStateChanged(
            MAINNET_SELECTOR,
            messages[0].messageNumber,
            id,
            FAILURE,
            abi.encodeWithSelector(ICCIPCommitteeVerifier.WrongNumberOfSignatures.selector)
        );

        (bool success,) = CCIPRelayer.execute(offRamp, messages[0], attestation, 0);

        // A message the verifier turns down is in failure just like one whose action failed,
        // the state does not tell the two apart.
        assertTrue(success);
        assertEq(uint8(ICCIPOffRamp(offRamp).getExecutionState(id)), uint8(FAILURE));
        assertEq(target.callCount(), 0);

        (success,) = CCIPRelayer.execute(
            offRamp, messages[0], CCIPRelayer.attest(messages[0], 0, 0, THRESHOLD), 0
        );

        assertTrue(success);
        assertEq(uint8(ICCIPOffRamp(offRamp).getExecutionState(id)), uint8(SUCCESS));
        assertEq(target.callCount(), 1);
    }

    function testRelayNotSignedByCommittee() public {
        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});

        address[] memory ccvs = new address[](1);
        ccvs[0] = ccv;

        bytes[] memory verifierBlobs = new bytes[](1);
        verifierBlobs[0] = abi.encodePacked(versionTag);

        // A message the Sender Hub never sent, made up off chain.
        CCIPRelayer.Message memory message = CCIPRelayer.Message({
            sourceChainSelector: MAINNET_SELECTOR,
            destChainSelector: L2_SELECTOR,
            messageNumber: ICCIPOnRamp(onRamp).getExpectedNextMessageNumber(L2_SELECTOR),
            executionGasLimit: GAS_LIMIT,
            ccipReceiveGasLimit: GAS_LIMIT,
            finality: bytes4(0x00),
            ccvAndExecutorHash: bytes32(0x00),
            onRamp: abi.encode(onRamp),
            offRamp: abi.encodePacked(offRamp),
            sender: abi.encode(address(senderHub)),
            receiver: abi.encodePacked(address(receiverHub)),
            destBlob: "",
            tokenTransfer: "",
            data: abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: address(receiverHub),
                    deadline: deadline,
                    action: MultichainAction({chainId: L2_CHAIN_ID, calls: calls})
                })
            ),
            ccvs: ccvs,
            verifierBlobs: verifierBlobs
        });

        vm.selectFork(l2Fork);

        bytes32 id = CCIPRelayer.id(message);

        // A threshold of signatures by keys that are not the committee's, here those of a
        // committee the verifier does not have.
        vm.expectEmit(offRamp);
        emit ICCIPOffRamp.ExecutionStateChanged(
            MAINNET_SELECTOR,
            message.messageNumber,
            id,
            FAILURE,
            abi.encodeWithSelector(ICCIPCommitteeVerifier.UnauthorizedSigner.selector)
        );

        (bool success,) =
            CCIPRelayer.execute(offRamp, message, CCIPRelayer.attest(message, 1, 0, THRESHOLD), 0);

        assertTrue(success);
        assertEq(uint8(ICCIPOffRamp(offRamp).getExecutionState(id)), uint8(FAILURE));
        assertEq(target.callCount(), 0);

        // Signed by the committee, the same message would run. That it signs nothing the OnRamp
        // did not log is all that stands between the two.
        (success,) = CCIPRelayer.relay(offRamp, message);

        assertTrue(success);
        assertEq(uint8(ICCIPOffRamp(offRamp).getExecutionState(id)), uint8(SUCCESS));
        assertEq(target.callCount(), 1);
    }

    function testRelayForgedPayload() public {
        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0] = MultichainAction({chainId: L2_CHAIN_ID, calls: calls});

        uint256 fee =
            encoder.encode(
                actions[0].chainId,
                address(receiverHub),
                0,
                abi.encode(
                    MultichainMessage({
                        messageId: 0,
                        receiverHub: address(receiverHub),
                        deadline: deadline,
                        action: MultichainAction({chainId: L2_CHAIN_ID, calls: actions[0].calls})
                    })
                )
            )[0]
            .value;

        vm.recordLogs();

        vm.prank(admin);
        senderHub.sendMultichainActions{value: fee}(actions);

        CCIPRelayer.Message[] memory messages = CCIPRelayer.messages(vm.getRecordedLogs(), onRamp);

        assertEq(messages.length, 1);

        vm.selectFork(l2Fork);

        bytes32 id = CCIPRelayer.id(messages[0]);
        CCIPRelayer.Attestation memory attestation = CCIPRelayer.attest(messages[0]);

        Call[] memory forgedCalls = new Call[](1);
        forgedCalls[0] = Call({target: mallory, value: 0, data: CALL_DATA});

        // The committee's signatures over the Sender Hub's message, attached to that message
        // with other calls for its data.
        messages[0].data = abi.encode(
            MultichainMessage({
                messageId: 0,
                receiverHub: address(receiverHub),
                deadline: deadline,
                action: MultichainAction({chainId: L2_CHAIN_ID, calls: forgedCalls})
            })
        );

        bytes32 forgedId = CCIPRelayer.id(messages[0]);

        assertNotEq(forgedId, id);

        vm.expectCall(mallory, CALL_DATA, 0);

        vm.expectEmit(offRamp);
        emit ICCIPOffRamp.ExecutionStateChanged(
            MAINNET_SELECTOR,
            messages[0].messageNumber,
            forgedId,
            FAILURE,
            abi.encodeWithSelector(ICCIPCommitteeVerifier.UnauthorizedSigner.selector)
        );

        (bool success,) = CCIPRelayer.execute(offRamp, messages[0], attestation, 0);

        // What fails is a message of another id, the Sender Hub's is as it was.
        assertTrue(success);
        assertEq(uint8(ICCIPOffRamp(offRamp).getExecutionState(forgedId)), uint8(FAILURE));
        assertEq(uint8(ICCIPOffRamp(offRamp).getExecutionState(id)), uint8(UNTOUCHED));
    }

    function testRelayAfterSignerRotation() public {
        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(target), value: 0, data: CALL_DATA});

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0] = MultichainAction({chainId: L2_CHAIN_ID, calls: calls});

        uint256 fee =
            encoder.encode(
                actions[0].chainId,
                address(receiverHub),
                0,
                abi.encode(
                    MultichainMessage({
                        messageId: 0,
                        receiverHub: address(receiverHub),
                        deadline: deadline,
                        action: MultichainAction({chainId: L2_CHAIN_ID, calls: actions[0].calls})
                    })
                )
            )[0]
            .value;

        vm.recordLogs();

        vm.prank(admin);
        senderHub.sendMultichainActions{value: fee}(actions);

        CCIPRelayer.Message[] memory messages = CCIPRelayer.messages(vm.getRecordedLogs(), onRamp);

        assertEq(messages.length, 1);

        vm.selectFork(l2Fork);

        bytes32 id = CCIPRelayer.id(messages[0]);
        CCIPRelayer.Attestation memory attestation = CCIPRelayer.attest(messages[0]);

        // The committee is replaced before anyone has submitted the message.
        CCIPRelayer.replaceSigners(offRamp, MAINNET_SELECTOR, 1);

        vm.expectEmit(offRamp);
        emit ICCIPOffRamp.ExecutionStateChanged(
            MAINNET_SELECTOR,
            messages[0].messageNumber,
            id,
            FAILURE,
            abi.encodeWithSelector(ICCIPCommitteeVerifier.UnauthorizedSigner.selector)
        );

        (bool success,) = CCIPRelayer.execute(offRamp, messages[0], attestation, 0);

        // The replaced committee's attestation is void at once.
        assertTrue(success);
        assertEq(uint8(ICCIPOffRamp(offRamp).getExecutionState(id)), uint8(FAILURE));
        assertEq(target.callCount(), 0);

        // The message is not, the new committee can sign it, which changes the attestation but
        // not the id the OffRamp goes by.
        (success,) = CCIPRelayer.execute(
            offRamp, messages[0], CCIPRelayer.attest(messages[0], 1, 0, THRESHOLD), 0
        );

        assertTrue(success);
        assertEq(uint8(ICCIPOffRamp(offRamp).getExecutionState(id)), uint8(SUCCESS));
        assertEq(target.callCount(), 1);
    }
}

contract CCIPBnbTest is
    CCIPIntegrationTest("bnb", BNB_CHAIN_ID, BNB_BLOCK, BNB_ROUTER, BNB_SELECTOR, BNB_POOL_MANAGER)
{}

contract CCIPAvalancheTest is
    CCIPIntegrationTest(
        "avalanche",
        AVALANCHE_CHAIN_ID,
        AVALANCHE_BLOCK,
        AVALANCHE_ROUTER,
        AVALANCHE_SELECTOR,
        AVALANCHE_POOL_MANAGER
    )
{}

/// @notice Sends one batch of multichain actions to every remote chain at once, through the one
///         CCIP Router on Ethereum, and relays each chain's message to its own fork.
contract CCIPMultichainTest is Test {
    uint256 internal constant MIN_MESSAGE_TIMEOUT = 7 days;
    uint256 internal constant MESSAGE_TIMEOUT = 14 days;

    uint256 internal deadline;

    struct Remote {
        uint256 chainId;
        uint256 fork;
        address router;
        uint64 selector;
        address offRamp;
        ReceiverHub receiverHub;
        CCIPDecoder decoder;
        MockTarget target;
    }

    SenderHub internal senderHub;
    CCIPEncoder internal encoder;

    Remote[] internal remotes;

    uint256 internal l1Fork;

    // The one OnRamp that takes the messages from Ethereum to every remote chain.
    address internal onRamp;

    address internal admin = makeAddr("admin");
    address internal remoteAdmin = makeAddr("remoteAdmin");

    ICCIPOffRamp.MessageExecutionState internal constant UNTOUCHED =
    ICCIPOffRamp.MessageExecutionState.UNTOUCHED;
    ICCIPOffRamp.MessageExecutionState internal constant SUCCESS =
    ICCIPOffRamp.MessageExecutionState.SUCCESS;
    ICCIPOffRamp.MessageExecutionState internal constant FAILURE =
    ICCIPOffRamp.MessageExecutionState.FAILURE;

    bytes4 internal constant GENERIC_EXTRA_ARGS_V2 = 0x181dcf10;
    uint32 internal constant GAS_LIMIT = 2_000_000;

    uint256 internal constant FUNDING = 10 ether;

    bytes internal constant FIRST_DATA = hex"01";
    bytes internal constant SECOND_DATA = hex"0202";

    function setUp() public {
        l1Fork = vm.createSelectFork("mainnet", MAINNET_BLOCK);

        // Every message the tests send leaves at the pinned mainnet block, so it carries this
        // deadline.
        deadline = block.timestamp + MESSAGE_TIMEOUT;

        vm.startPrank(admin);
        senderHub = new SenderHub(MIN_MESSAGE_TIMEOUT, MESSAGE_TIMEOUT);
        encoder = new CCIPEncoder(MAINNET_ROUTER);
        vm.stopPrank();

        remotes.push();
        remotes[0].chainId = BNB_CHAIN_ID;
        remotes[0].fork = vm.createFork("bnb", BNB_BLOCK);
        remotes[0].router = BNB_ROUTER;
        remotes[0].selector = BNB_SELECTOR;

        remotes.push();
        remotes[1].chainId = AVALANCHE_CHAIN_ID;
        remotes[1].fork = vm.createFork("avalanche", AVALANCHE_BLOCK);
        remotes[1].router = AVALANCHE_ROUTER;
        remotes[1].selector = AVALANCHE_SELECTOR;

        onRamp = ICCIPRouter(MAINNET_ROUTER).getOnRamp(remotes[0].selector);

        for (uint256 i; i < remotes.length; i++) {
            assertEq(ICCIPRouter(MAINNET_ROUTER).getOnRamp(remotes[i].selector), onRamp);

            address offRamp = address(
                bytes20(ICCIPOnRamp(onRamp).getDestChainConfig(remotes[i].selector).offRamp)
            );

            vm.selectFork(remotes[i].fork);

            vm.startPrank(remoteAdmin);
            ReceiverHub receiverHub = new ReceiverHub();
            CCIPDecoder decoder =
                new CCIPDecoder(address(senderHub), address(receiverHub), remotes[i].router);
            receiverHub.setDecoder(IAny2EVMMessageReceiver.ccipReceive.selector, address(decoder));
            receiverHub.setSupportsInterface(type(IAny2EVMMessageReceiver).interfaceId, true);
            vm.stopPrank();

            remotes[i].offRamp = offRamp;
            remotes[i].receiverHub = receiverHub;
            remotes[i].decoder = decoder;
            remotes[i].target = new MockTarget();

            // The same committee signs for every chain, so every fork gets the same stand-ins.
            CCIPRelayer.replaceSigners(offRamp, MAINNET_SELECTOR, 0);

            vm.selectFork(l1Fork);

            vm.startPrank(admin);
            senderHub.setEncoder(remotes[i].chainId, address(encoder));
            senderHub.setReceiverHub(remotes[i].chainId, address(receiverHub));
            encoder.setCcipChainSelector(remotes[i].chainId, remotes[i].selector);
            vm.stopPrank();
        }

        vm.deal(admin, FUNDING);
    }

    function testSendMultipleChains() public {
        bytes[2] memory datas = [FIRST_DATA, SECOND_DATA];

        MultichainAction[] memory actions = new MultichainAction[](2);
        uint64[2] memory messageNumbers;
        uint256 fee;

        for (uint256 i; i < 2; i++) {
            Call[] memory calls = new Call[](1);
            calls[0] = Call({target: address(remotes[i].target), value: 0, data: datas[i]});

            actions[i] = MultichainAction({chainId: remotes[i].chainId, calls: calls});

            fee += encoder.encode(
                    actions[i].chainId,
                    address(remotes[i].receiverHub),
                    0,
                    abi.encode(
                        MultichainMessage({
                            messageId: i,
                            receiverHub: address(remotes[i].receiverHub),
                            deadline: deadline,
                            action: MultichainAction({
                                chainId: remotes[i].chainId, calls: actions[i].calls
                            })
                        })
                    )
                )[0]
                .value;
            messageNumbers[i] =
                ICCIPOnRamp(onRamp).getExpectedNextMessageNumber(remotes[i].selector);
        }

        vm.recordLogs();

        for (uint256 i; i < 2; i++) {
            vm.expectEmit(address(senderHub));
            emit ISenderHub.MultichainMessageSent(
                remotes[i].chainId,
                MAINNET_ROUTER,
                keccak256(
                    abi.encode(
                        MultichainMessage({
                            messageId: i,
                            receiverHub: address(remotes[i].receiverHub),
                            deadline: deadline,
                            action: MultichainAction({
                                chainId: remotes[i].chainId, calls: actions[i].calls
                            })
                        })
                    )
                ),
                address(encoder)
            );
        }

        vm.prank(admin);
        senderHub.sendMultichainActions{value: fee}(actions);

        CCIPRelayer.Message[] memory messages = CCIPRelayer.messages(vm.getRecordedLogs(), onRamp);

        // One Router and one OnRamp take the messages for every chain, each names its chain and
        // that chain's OffRamp, and is numbered among the messages to that chain.
        assertEq(messages.length, 2);
        assertEq(admin.balance, FUNDING - fee);
        assertEq(address(senderHub).balance, 0);

        for (uint256 i; i < 2; i++) {
            assertEq(messages[i].destChainSelector, remotes[i].selector);
            assertEq(messages[i].messageNumber, messageNumbers[i]);
            assertEq(messages[i].offRamp, abi.encodePacked(remotes[i].offRamp));
            assertEq(messages[i].receiver, abi.encodePacked(address(remotes[i].receiverHub)));
            assertEq(
                messages[i].data,
                abi.encode(
                    MultichainMessage({
                        messageId: i,
                        receiverHub: address(remotes[i].receiverHub),
                        deadline: deadline,
                        action: MultichainAction({
                            chainId: remotes[i].chainId, calls: actions[i].calls
                        })
                    })
                )
            );

            vm.selectFork(remotes[i].fork);

            assertEq(block.chainid, remotes[i].chainId);

            CCIPRelayer.Attestation memory attestation = CCIPRelayer.attest(messages[i]);

            vm.expectEmit(address(remotes[i].receiverHub));
            emit IReceiverHub.MultichainMessageReceived(
                IAny2EVMMessageReceiver.ccipReceive.selector,
                keccak256(
                    abi.encode(
                        MultichainMessage({
                            messageId: i,
                            receiverHub: address(remotes[i].receiverHub),
                            deadline: deadline,
                            action: MultichainAction({
                                chainId: remotes[i].chainId, calls: actions[i].calls
                            })
                        })
                    )
                ),
                IReceiverHub.Disposition.CallsMade,
                remotes[i].router,
                address(remotes[i].decoder)
            );

            (bool success,) = CCIPRelayer.execute(remotes[i].offRamp, messages[i], attestation, 0);

            assertTrue(success);
            assertEq(
                uint8(
                    ICCIPOffRamp(remotes[i].offRamp).getExecutionState(CCIPRelayer.id(messages[i]))
                ),
                uint8(SUCCESS)
            );
            assertEq(remotes[i].target.callCount(), 1);
            assertEq(remotes[i].target.lastData(), datas[i]);
        }
    }

    function testRelayToOtherChain() public {
        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(remotes[0].target), value: 0, data: FIRST_DATA});

        MultichainAction[] memory actions = new MultichainAction[](1);
        actions[0] = MultichainAction({chainId: remotes[0].chainId, calls: calls});

        uint256 fee =
            encoder.encode(
                actions[0].chainId,
                address(remotes[0].receiverHub),
                0,
                abi.encode(
                    MultichainMessage({
                        messageId: 0,
                        receiverHub: address(remotes[0].receiverHub),
                        deadline: deadline,
                        action: MultichainAction({
                            chainId: remotes[0].chainId, calls: actions[0].calls
                        })
                    })
                )
            )[0]
            .value;

        vm.recordLogs();

        vm.prank(admin);
        senderHub.sendMultichainActions{value: fee}(actions);

        CCIPRelayer.Message[] memory messages = CCIPRelayer.messages(vm.getRecordedLogs(), onRamp);

        assertEq(messages.length, 1);

        bytes32 id = CCIPRelayer.id(messages[0]);

        vm.selectFork(remotes[1].fork);

        // The same committee signs for both chains, so its attestation would verify on either.
        // The message names the OffRamp it is for, and another chain's turns it down unverified.
        CCIPRelayer.Attestation memory attestation = CCIPRelayer.attest(messages[0]);

        (bool success, bytes memory returnData) =
            CCIPRelayer.execute(remotes[1].offRamp, messages[0], attestation, 0);

        assertFalse(success);
        assertEq(
            returnData,
            abi.encodeWithSelector(
                ICCIPOffRamp.InvalidOffRamp.selector,
                remotes[1].offRamp,
                abi.encodePacked(remotes[0].offRamp)
            )
        );
        assertEq(uint8(ICCIPOffRamp(remotes[1].offRamp).getExecutionState(id)), uint8(UNTOUCHED));

        vm.selectFork(remotes[0].fork);

        // The very same message and attestation run on the chain they are for.
        (success,) = CCIPRelayer.execute(remotes[0].offRamp, messages[0], attestation, 0);

        assertTrue(success);
        assertEq(uint8(ICCIPOffRamp(remotes[0].offRamp).getExecutionState(id)), uint8(SUCCESS));
        assertEq(remotes[0].target.callCount(), 1);
        assertEq(remotes[0].target.lastData(), FIRST_DATA);
    }

    function testRelayFromOtherChain() public {
        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(remotes[0].target), value: 0, data: FIRST_DATA});

        EVM2AnyMessage memory sent = EVM2AnyMessage({
            receiver: abi.encode(address(remotes[0].receiverHub)),
            data: abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: address(remotes[0].receiverHub),
                    deadline: deadline,
                    action: MultichainAction({chainId: remotes[0].chainId, calls: calls})
                })
            ),
            tokenAmounts: new EVMTokenAmount[](0),
            feeToken: address(0x00),
            extraArgs: abi.encodeWithSelector(GENERIC_EXTRA_ARGS_V2, uint256(GAS_LIMIT), true)
        });

        vm.selectFork(remotes[1].fork);

        address otherOnRamp = ICCIPRouter(remotes[1].router).getOnRamp(remotes[0].selector);
        uint256 fee = IRouterClient(remotes[1].router).getFee(remotes[0].selector, sent);

        vm.deal(address(senderHub), fee);

        vm.recordLogs();

        // An account at the Sender Hub's address on another chain, here the second remote chain,
        // sends the first remote chain's Receiver Hub what the Sender Hub would, through that
        // chain's Router.
        vm.prank(address(senderHub));
        IRouterClient(remotes[1].router).ccipSend{value: fee}(remotes[0].selector, sent);

        CCIPRelayer.Message[] memory messages =
            CCIPRelayer.messages(vm.getRecordedLogs(), otherOnRamp);

        // Only the chain it was sent on tells the message from the Sender Hub's.
        assertEq(messages.length, 1);
        assertEq(messages[0].sender, abi.encode(address(senderHub)));
        assertEq(messages[0].receiver, abi.encodePacked(address(remotes[0].receiverHub)));
        assertEq(
            messages[0].data,
            abi.encode(
                MultichainMessage({
                    messageId: 0,
                    receiverHub: address(remotes[0].receiverHub),
                    deadline: deadline,
                    action: MultichainAction({chainId: remotes[0].chainId, calls: calls})
                })
            )
        );
        assertEq(messages[0].sourceChainSelector, remotes[1].selector);
        assertNotEq(messages[0].sourceChainSelector, MAINNET_SELECTOR);

        vm.selectFork(remotes[0].fork);

        // The committee signs for that lane as it does for the one from Ethereum.
        CCIPRelayer.replaceSigners(remotes[0].offRamp, remotes[1].selector, 0);

        bytes32 id = CCIPRelayer.id(messages[0]);
        CCIPRelayer.Attestation memory attestation = CCIPRelayer.attest(messages[0]);

        vm.expectEmit(remotes[0].offRamp);
        emit ICCIPOffRamp.ExecutionStateChanged(
            remotes[1].selector,
            messages[0].messageNumber,
            id,
            FAILURE,
            CCIPRelayer.receiverError(abi.encodeWithSelector(CCIPError.InvalidSourceChain.selector))
        );

        (bool success,) = CCIPRelayer.execute(remotes[0].offRamp, messages[0], attestation, 0);

        assertTrue(success);
        assertEq(uint8(ICCIPOffRamp(remotes[0].offRamp).getExecutionState(id)), uint8(FAILURE));
        assertEq(remotes[0].target.callCount(), 0);
    }
}

// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {Vm} from "lib/forge-std/src/Vm.sol";
import {ICCIPCommitteeVerifier} from "test/utils/ICCIPCommitteeVerifier.sol";
import {ICCIPOffRamp} from "test/utils/ICCIPOffRamp.sol";
import {ICCIPOnRamp} from "test/utils/ICCIPOnRamp.sol";
import {ICCIPVerifierResolver} from "test/utils/ICCIPVerifierResolver.sol";

/// @title CCIP Relayer
/// @notice Stands in for the off chain half of Chainlink CCIP 2.0 in fork tests: the committee
///         that attests to a message and the executor that submits it. Reads the messages an
///         OnRamp logged on the fork they were sent on, signs them as the committee and hands
///         them to the OffRamp on whichever fork is active.
/// @dev The Router, the OnRamp, the OffRamp and the committee verifier are deployed contracts
///      with real code on every fork, so pricing and sending a message, verifying it and calling
///      its receiver are the bridge's own doing. What is modelled is the part that happens off
///      chain:
///
///      - a message is identified by the hash of its encoding, which the OnRamp logs in full. It
///        names both chains, both ramps, the sender and the receiver, see `encode`
///      - each signer of the committee signs that hash together with the verifier's version tag,
///        an attestation carries the signatures of a threshold of the signers the verifier on
///        the destination chain has for the source chain, ordered by signer address
///      - anyone can hand message and attestation to the OffRamp, CCIP's own executor is one
///        such caller and has no privilege
///
///      The committee's keys are not ours to sign with, so `replaceSigners` has the verifier's
///      owner replace the signers for a source chain with ones derived here, as many as there
///      were and with the same threshold. That is the call a rotation of the real committee is
///      made with.
///
///      Where it departs from the real thing: a message is signed right away rather than once
///      its block is final on the source chain, by exactly the signers asked for, and it is
///      executed by the test rather than by an executor that was paid for it on the source chain.
///      Only messages without tokens whose verifiers are all committee verifiers are handled.
library CCIPRelayer {
    /// @dev Message derived from a `CCIPMessageSent` log. All but the last two fields make up the
    ///      encoded message, in this order.
    /// @param sourceChainSelector CCIP chain selector of the chain the message was sent on.
    /// @param destChainSelector CCIP chain selector of the chain the message is for.
    /// @param messageNumber Number the OnRamp gave the message, counted per destination chain.
    /// @param executionGasLimit Gas for the whole execution, verification included.
    /// @param ccipReceiveGasLimit Gas the receiver is called with.
    /// @param finality Finality the sender asked the verifiers to wait for, zero for full
    ///        finality.
    /// @param ccvAndExecutorHash Hash over the verifiers and the executor the sender was charged
    ///        for, meant for the off chain parties and not checked on the destination chain.
    /// @param onRamp OnRamp on the source chain, ABI encoded.
    /// @param offRamp OffRamp on the destination chain, unpadded.
    /// @param sender Caller of the Router on the source chain, ABI encoded.
    /// @param receiver Receiver on the destination chain, unpadded.
    /// @param destBlob Data for the executor, empty for an EVM chain.
    /// @param tokenTransfer Encoded token transfer, empty if no tokens are sent.
    /// @param data Data the sender passed for the receiver.
    /// @param ccvs Verifiers the sender was charged for, not part of the encoding.
    /// @param verifierBlobs What each of `ccvs` returned to the OnRamp, for a committee verifier
    ///        its version tag. Not part of the encoding.
    struct Message {
        uint64 sourceChainSelector;
        uint64 destChainSelector;
        uint64 messageNumber;
        uint32 executionGasLimit;
        uint32 ccipReceiveGasLimit;
        bytes4 finality;
        bytes32 ccvAndExecutorHash;
        bytes onRamp;
        bytes offRamp;
        bytes sender;
        bytes receiver;
        bytes destBlob;
        bytes tokenTransfer;
        bytes data;
        address[] ccvs;
        bytes[] verifierBlobs;
    }

    /// @dev What the OffRamp takes along with a message.
    /// @param ccvs Verifiers that attest to the message.
    /// @param verifierResults Attestation of each of `ccvs`.
    struct Attestation {
        address[] ccvs;
        bytes[] verifierResults;
    }

    /// @notice Thrown when a logged message does not encode back to what the OnRamp logged, which
    ///         is the case if the message format is not the one assumed here.
    error MessageNotDecoded(bytes32 messageId);

    /// @notice Thrown when the verifier does not report the signers it was given.
    error SignersNotReplaced(address verifier);

    Vm private constant VM = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    /// @dev Bytes of a revert the OffRamp keeps, of the receiver's as of its own.
    uint256 internal constant MAX_RETURN_BYTES = 132;

    /// @dev Version of the message format, the only one the OffRamp decodes.
    uint8 private constant VERSION = 1;

    /// @dev Order of the secp256k1 curve.
    uint256 private constant CURVE_ORDER =
        0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;

    /// @notice Extracts the messages `onRamp` logged, in order.
    /// @param logs Logs recorded with `vm.recordLogs`.
    /// @param onRamp OnRamp to read messages from, logs from other emitters are skipped.
    function messages(Vm.Log[] memory logs, address onRamp)
        internal
        pure
        returns (Message[] memory found)
    {
        found = new Message[](logs.length);
        uint256 count;

        for (uint256 i; i < logs.length; i++) {
            Vm.Log memory log = logs[i];

            if (log.emitter != onRamp) continue;
            if (log.topics[0] != ICCIPOnRamp.CCIPMessageSent.selector) continue;

            (
                ,,
                bytes memory encodedMessage,
                ICCIPOnRamp.Receipt[] memory receipts,
                bytes[] memory verifierBlobs
            ) = abi.decode(log.data, (address, uint256, bytes, ICCIPOnRamp.Receipt[], bytes[]));

            Message memory message = decode(encodedMessage);

            // The receipts start with one per verifier, in the order of the verifier blobs.
            message.ccvs = new address[](verifierBlobs.length);
            message.verifierBlobs = verifierBlobs;

            for (uint256 j; j < verifierBlobs.length; j++) {
                message.ccvs[j] = receipts[j].issuer;
            }

            // The id the OnRamp logged is the hash of the bytes it encoded, so this holds only if
            // the message encodes back to those bytes.
            require(id(message) == log.topics[3], MessageNotDecoded(log.topics[3]));

            found[count++] = message;
        }

        assembly ("memory-safe") {
            mstore(found, count)
        }
    }

    /// @notice Attests to a message as the relayer's first committee, with as many signatures as
    ///         each of the message's verifiers asks for on the active fork.
    /// @dev The verifiers' signers have to be the relayer's, see `replaceSigners`.
    function attest(Message memory message) internal view returns (Attestation memory attestation) {
        attestation.ccvs = message.ccvs;
        attestation.verifierResults = new bytes[](message.ccvs.length);

        for (uint256 i; i < message.ccvs.length; i++) {
            address verifier = ICCIPVerifierResolver(message.ccvs[i])
                .getInboundImplementation(message.verifierBlobs[i]);

            (, uint8 threshold) =
                ICCIPCommitteeVerifier(verifier).getSignatureConfig(message.sourceChainSelector);

            attestation.verifierResults[i] =
                verifierResults(message, bytes4(message.verifierBlobs[i]), 0, 0, threshold);
        }
    }

    /// @notice Attests to a message as `count` signers of the relayer's committee `committee`,
    ///         from signer `first` on, for each of the message's verifiers.
    function attest(Message memory message, uint256 committee, uint256 first, uint256 count)
        internal
        pure
        returns (Attestation memory attestation)
    {
        attestation.ccvs = message.ccvs;
        attestation.verifierResults = new bytes[](message.ccvs.length);

        for (uint256 i; i < message.ccvs.length; i++) {
            attestation.verifierResults[i] =
                verifierResults(message, bytes4(message.verifierBlobs[i]), committee, first, count);
        }
    }

    /// @notice Submits a message and its attestation to an OffRamp on the active fork, as anyone
    ///         can.
    /// @dev The OffRamp does not revert for a message it could not verify or whose receiver
    ///      reverted, it logs the failure and keeps the message for another attempt. Read the
    ///      outcome from `getExecutionState`.
    /// @param gasLimitOverride Gas to call the receiver with, zero for the message's gas limit.
    /// @return success False if the OffRamp reverted, which leaves the message's state as it was.
    /// @return returnData Data the OffRamp reverted with, empty if it did not.
    function execute(
        address offRamp,
        Message memory message,
        Attestation memory attestation,
        uint32 gasLimitOverride
    ) internal returns (bool success, bytes memory returnData) {
        (success, returnData) = offRamp.call(
            abi.encodeCall(
                ICCIPOffRamp.execute,
                (encode(message), attestation.ccvs, attestation.verifierResults, gasLimitOverride)
            )
        );
    }

    /// @notice Same as `execute`, with no more than `gas` gas, as an executor that set its
    ///         transaction's gas limit too low.
    function execute(
        address offRamp,
        Message memory message,
        Attestation memory attestation,
        uint32 gasLimitOverride,
        uint256 gas
    ) internal returns (bool success, bytes memory returnData) {
        (success, returnData) = offRamp.call{gas: gas}(
            abi.encodeCall(
                ICCIPOffRamp.execute,
                (encode(message), attestation.ccvs, attestation.verifierResults, gasLimitOverride)
            )
        );
    }

    /// @notice Attests to a message as the relayer's first committee and submits it to an OffRamp
    ///         on the active fork with the message's gas limit.
    /// @dev Reads the verifiers before it calls the OffRamp, so to expect the OffRamp's events
    ///      call `attest` first and then `execute`.
    function relay(address offRamp, Message memory message)
        internal
        returns (bool success, bytes memory returnData)
    {
        return execute(offRamp, message, attest(message), 0);
    }

    /// @notice Replaces the signers for a source chain with the relayer's committee `committee`,
    ///         on every committee verifier that the lane from that chain to `offRamp` on the
    ///         active fork defaults to or mandates.
    /// @dev Called as the verifier's owner, which is how the real committee is rotated. The
    ///      number of signers and the threshold stay as they are on the real chain.
    function replaceSigners(address offRamp, uint64 sourceChainSelector, uint256 committee)
        internal
    {
        address[] memory found = verifiers(offRamp, sourceChainSelector);

        for (uint256 i; i < found.length; i++) {
            ICCIPCommitteeVerifier verifier = ICCIPCommitteeVerifier(found[i]);

            (address[] memory replaced, uint8 threshold) =
                verifier.getSignatureConfig(sourceChainSelector);

            ICCIPCommitteeVerifier.SignatureConfig[] memory configs =
                new ICCIPCommitteeVerifier.SignatureConfig[](1);

            configs[0] = ICCIPCommitteeVerifier.SignatureConfig({
                sourceChainSelector: sourceChainSelector,
                threshold: threshold,
                signers: new address[](replaced.length)
            });

            for (uint256 j; j < replaced.length; j++) {
                configs[0].signers[j] = signer(committee, j);
            }

            VM.prank(verifier.owner());
            verifier.applySignatureConfigs(new uint64[](0), configs);

            (address[] memory signers, uint8 newThreshold) =
                verifier.getSignatureConfig(sourceChainSelector);

            require(newThreshold == threshold, SignersNotReplaced(found[i]));
            require(signers.length == replaced.length, SignersNotReplaced(found[i]));

            for (uint256 j; j < signers.length; j++) {
                require(signers[j] == signer(committee, j), SignersNotReplaced(found[i]));
            }
        }
    }

    /// @notice Committee verifiers behind the verifiers that the lane from a source chain to
    ///         `offRamp` on the active fork defaults to or mandates, one per version of each.
    function verifiers(address offRamp, uint64 sourceChainSelector)
        internal
        view
        returns (address[] memory found)
    {
        ICCIPOffRamp.SourceChainConfig memory config =
            ICCIPOffRamp(offRamp).getSourceChainConfig(sourceChainSelector);

        uint256 defaults = config.defaultCCVs.length;
        uint256 resolvers = defaults + config.laneMandatedCCVs.length;

        for (uint256 i; i < resolvers; i++) {
            address resolver =
                i < defaults ? config.defaultCCVs[i] : config.laneMandatedCCVs[i - defaults];

            ICCIPVerifierResolver.InboundImplementation[] memory implementations =
                ICCIPVerifierResolver(resolver).getAllInboundImplementations();

            for (uint256 j; j < implementations.length; j++) {
                found = _push(found, implementations[j].verifier);
            }
        }
    }

    /// @notice Id of a message, the hash of its encoding. The OnRamp logs it, the committee
    ///         signs it and the OffRamp keeps the message's state under it.
    function id(Message memory message) internal pure returns (bytes32) {
        return keccak256(encode(message));
    }

    /// @notice Encodes a message as the OnRamp logs it and the OffRamp takes it, packed as:
    ///
    ///         | version (1) | source chain (8) | destination chain (8) | message number (8) |
    ///         | execution gas limit (4) | receiver gas limit (4) | finality (4) |
    ///         | verifiers and executor hash (32) |
    ///         | length (1) | OnRamp | length (1) | OffRamp | length (1) | sender |
    ///         | length (1) | receiver | length (2) | executor data |
    ///         | length (2) | token transfer | length (2) | data |
    /// @dev The two byte length makes 65,535 bytes the most data a message can carry.
    function encode(Message memory message) internal pure returns (bytes memory) {
        return abi.encodePacked(
            abi.encodePacked(
                VERSION,
                message.sourceChainSelector,
                message.destChainSelector,
                message.messageNumber,
                message.executionGasLimit,
                message.ccipReceiveGasLimit,
                message.finality,
                message.ccvAndExecutorHash
            ),
            abi.encodePacked(
                uint8(message.onRamp.length),
                message.onRamp,
                uint8(message.offRamp.length),
                message.offRamp,
                uint8(message.sender.length),
                message.sender
            ),
            abi.encodePacked(
                uint8(message.receiver.length),
                message.receiver,
                uint16(message.destBlob.length),
                message.destBlob,
                uint16(message.tokenTransfer.length),
                message.tokenTransfer,
                uint16(message.data.length),
                message.data
            )
        );
    }

    /// @notice Decodes a message packed as `encode` packs it. The verifiers are not part of the
    ///         encoding and are left empty.
    function decode(bytes memory encoded) internal pure returns (Message memory message) {
        message.sourceChainSelector = uint64(_number(encoded, 1, 8));
        message.destChainSelector = uint64(_number(encoded, 9, 8));
        message.messageNumber = uint64(_number(encoded, 17, 8));
        message.executionGasLimit = uint32(_number(encoded, 25, 4));
        message.ccipReceiveGasLimit = uint32(_number(encoded, 29, 4));
        message.finality = bytes4(uint32(_number(encoded, 33, 4)));
        message.ccvAndExecutorHash = bytes32(_number(encoded, 37, 32));

        uint256 offset = 69;

        (message.onRamp, offset) = _field(encoded, offset, 1);
        (message.offRamp, offset) = _field(encoded, offset, 1);
        (message.sender, offset) = _field(encoded, offset, 1);
        (message.receiver, offset) = _field(encoded, offset, 1);
        (message.destBlob, offset) = _field(encoded, offset, 2);
        (message.tokenTransfer, offset) = _field(encoded, offset, 2);
        (message.data, offset) = _field(encoded, offset, 2);
    }

    /// @notice Attestation of a committee verifier for a message, signed by `count` signers of
    ///         the relayer's committee `committee`, from signer `first` on. Packed as:
    ///
    ///         | version tag (4) | byte length of the signatures (2) | signatures |
    function verifierResults(
        Message memory message,
        bytes4 versionTag,
        uint256 committee,
        uint256 first,
        uint256 count
    ) internal pure returns (bytes memory) {
        bytes memory packed = signatures(message, versionTag, committee, first, count);

        return abi.encodePacked(versionTag, uint16(packed.length), packed);
    }

    /// @notice Signatures over a message by `count` signers of the relayer's committee
    ///         `committee`, from signer `first` on, ordered by signer address as the verifier
    ///         asks, which is how it rules out counting a signer twice. Each is packed as:
    ///
    ///         | r (32) | s (32) |
    /// @dev The verifier recovers every signer with a recovery id of 27. A signature with the
    ///      other id is turned into its counterpart, which has the id of 27 and recovers the
    ///      same signer.
    function signatures(
        Message memory message,
        bytes4 versionTag,
        uint256 committee,
        uint256 first,
        uint256 count
    ) internal pure returns (bytes memory packed) {
        bytes32 digest = keccak256(abi.encodePacked(versionTag, id(message)));

        uint256[] memory keys = new uint256[](count);

        // Sorted by address as they are inserted.
        for (uint256 i; i < count; i++) {
            uint256 key = signerKey(committee, first + i);
            uint256 j = i;

            for (; j > 0 && VM.addr(keys[j - 1]) > VM.addr(key); j--) {
                keys[j] = keys[j - 1];
            }

            keys[j] = key;
        }

        for (uint256 i; i < count; i++) {
            (uint8 v, bytes32 r, bytes32 s) = VM.sign(keys[i], digest);

            if (v != 27) s = bytes32(CURVE_ORDER - uint256(s));

            packed = abi.encodePacked(packed, r, s);
        }
    }

    /// @notice What the OffRamp logs as the return data of a message whose receiver reverted
    ///         with `revertData`.
    /// @dev The Router keeps the first 132 bytes of the receiver's revert data. The OffRamp
    ///      wraps them in its `ReceiverError` and keeps the first 132 bytes of that, which leaves
    ///      64 bytes of the receiver's own.
    function receiverError(bytes memory revertData) internal pure returns (bytes memory) {
        return _truncate(
            abi.encodeWithSelector(
                ICCIPOffRamp.ReceiverError.selector, _truncate(revertData, MAX_RETURN_BYTES)
            ),
            MAX_RETURN_BYTES
        );
    }

    /// @notice Address of signer `index` of the relayer's committee `committee`.
    function signer(uint256 committee, uint256 index) internal pure returns (address) {
        return VM.addr(signerKey(committee, index));
    }

    /// @dev Key of signer `index` of the relayer's committee `committee`. Every committee has
    ///      keys of its own, as a rotation on the real chain may replace any signer.
    function signerKey(uint256 committee, uint256 index) private pure returns (uint256) {
        return uint256(keccak256(abi.encode("ccip committee signer", committee, index)));
    }

    /// @dev Reads the `length` bytes at `offset` as a big endian number.
    function _number(bytes memory data, uint256 offset, uint256 length)
        private
        pure
        returns (uint256 value)
    {
        require(offset + length <= data.length, MessageNotDecoded(keccak256(data)));

        assembly ("memory-safe") {
            value := shr(sub(256, mul(length, 8)), mload(add(add(data, 0x20), offset)))
        }
    }

    /// @dev Reads a field that is prefixed with its byte length, a number of `prefix` bytes.
    /// @return field The field without its prefix.
    /// @return next Offset of what follows the field.
    function _field(bytes memory data, uint256 offset, uint256 prefix)
        private
        pure
        returns (bytes memory field, uint256 next)
    {
        uint256 length = _number(data, offset, prefix);
        uint256 start = offset + prefix;

        next = start + length;

        require(next <= data.length, MessageNotDecoded(keccak256(data)));

        field = new bytes(length);

        assembly ("memory-safe") {
            mcopy(add(field, 0x20), add(add(data, 0x20), start), length)
        }
    }

    /// @dev Copy of the first `length` bytes of `data`, all of it if it is no longer.
    function _truncate(bytes memory data, uint256 length) private pure returns (bytes memory cut) {
        if (data.length < length) length = data.length;

        cut = new bytes(length);

        assembly ("memory-safe") {
            mcopy(add(cut, 0x20), add(data, 0x20), length)
        }
    }

    /// @dev Copy of `list` with `item` appended.
    function _push(address[] memory list, address item)
        private
        pure
        returns (address[] memory pushed)
    {
        pushed = new address[](list.length + 1);

        for (uint256 i; i < list.length; i++) {
            pushed[i] = list[i];
        }

        pushed[list.length] = item;
    }
}

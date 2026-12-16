## CCIP

Chainlink CCIP is an attestation bridge. A committee of offchain signers attests to each message
logged on the sending chain, and anyone may submit an attested message for execution on the target
chain. One `CCIPEncoder` on Ethereum serves every chain reached through CCIP, and each of those
chains has its own `CCIPDecoder`. Both are in `src/modules/ccip/`.

> The figures on this page are the ones the fork tests in `test/integration/CCIP.t.sol` observe at
> their pinned blocks (Ethereum block 26,444,000, with BNB and Avalanche as target chains), against
> version 2.0.0 of CCIP's ramps. CCIP is upgradeable, so read them as a snapshot.

## Message Flow

![CCIP message flow](assets/ccip.svg)

**Sending.** `CCIPEncoder.encode` builds the `EVM2AnyMessage` below, quotes its fee with
`Router.getFee`, and returns one bridge call: `Router.ccipSend(chainSelector, message)` with the fee
as its value. The `SenderHub` makes that call, so it is the sender CCIP records.

| Field          | Value                                                                      |
| -------------- | -------------------------------------------------------------------------- |
| `receiver`     | `abi.encode(receiverHub)`                                                  |
| `data`         | `multichainMessage`                                                        |
| `tokenAmounts` | Empty, no tokens are sent                                                  |
| `feeToken`     | `address(0)`, the fee is paid in Ether                                     |
| `extraArgs`    | `GenericExtraArgsV2`: gas limit `2_000_000`, out of order execution `true` |

**In transit.** The `OnRamp` logs the message, and the committee signs its id, the hash of the
logged message. Anyone, in practice CCIP's own executors, can then submit both to
`OffRamp.execute`, which verifies the signatures before the target chain's `Router` calls
`ccipReceive(Any2EVMMessage)` on the `ReceiverHub`.

**Receiving.** The `ReceiverHub` has no `ccipReceive` function. Its fallback passes the call to the
decoder registered under the `ccipReceive` selector, `0x85572ffb`. The `CCIPDecoder` runs the checks
below in order, then returns `message.data`, the message the `SenderHub` sent. The `ReceiverHub`
decodes it and makes each call in order, and the whole message reverts with `CallFail` if one fails.

| Check                                        | Error                                 |
| -------------------------------------------- | ------------------------------------- |
| `decode` was called by the `ReceiverHub`     | `CallerNotReceiverHub`                |
| The `ReceiverHub` was called by the `Router` | `ReceiverHubCallerNotRouter`          |
| The calldata's selector is `ccipReceive`     | `CalldataTooShort`, `InvalidSelector` |
| `message.sourceChainSelector` is Ethereum's  | `InvalidSourceChain`                  |
| `message.sender` is the `SenderHub`          | `NotFromSenderHub`                    |

## Bridge Abstraction

How CCIP handles each item in [Bridge Details](./bridge-details.md), and what the module does about
it. The sections below add only what the table cannot hold.

| Topic              | CCIP                                     | Module                                            |
| ------------------ | ---------------------------------------- | ------------------------------------------------- |
| Encoding Mechanism | `ccipSend` in, `ccipReceive` out         | Encoder wraps the message, decoder unwraps it     |
| Size limits        | `32_000` bytes, `765` of them overhead   | No check, `getFee` reverts with `MessageTooLarge` |
| Authentication     | `Router` calls, message names its sender | Decoder checks caller, source chain and sender    |
| Routing            | Chain selector passed to `ccipSend`      | Encoder maps EIP-155 chain ID's to selectors      |
| Fees               | One fee in Ether, paid on L1 send        | Encoder quotes it and sets it as the call value   |
| Value              | Not carried                              | Encoder reverts with `InvalidCallValue`           |
| Sequencing         | No sequence                              | Not enforced                                      |
| Replay Protection  | Yes, on message id                       | Decoder holds no state                            |
| Expiry             | Never                                    | `ReceiverHub` skips the calls after the deadline  |
| Retries            | Failure state in `OffRamp`               | Outside the module                                |

### Encoding Mechanism

CCIP calls `ccipReceive` on its receiver, so the message arrives with an intrinsic selector and the
module defines no `ccipCall()` wrapper.

The `OffRamp` only calls a receiver that declares, through ERC-165, that it accepts CCIP messages.
The `ReceiverHub` declares `0x01ffc9a7` (ERC-165) from its constructor. Before any message is sent,
it needs `setSupportsInterface(0x85572ffb, true)` for `IAny2EVMMessageReceiver`.

> Note: Without both, the `OffRamp` marks the message successful without calling the `ReceiverHub`.
> The message can never be retried, and the action has to be sent again from L1.

### Size limits

| Part                                                                   |    Bytes |
| ---------------------------------------------------------------------- | -------: |
| Header                                                                 |    `183` |
| Attestation (a version tag, a length, and nine 64 byte signatures)     |    `582` |
| Left for `data`, which is the encoded `MultichainMessage`              | `31_235` |
| ABI encoding of a `MultichainMessage` of one call, before its calldata |    `352` |
| Most calldata a single call can carry, padded to 32 byte words         | `30_880` |
| Total Message limit                                                    | `32_000` |

For an oversized message `getFee` reverts with `MessageTooLarge`, which reverts the whole
`sendMultichainActions` batch. Nothing is truncated.

### Authentication

Anyone can send a CCIP message to the `ReceiverHub`, and the committee attests to whatever an
`OnRamp` logs, so delivery by the `Router` proves nothing about the origin. The source chain and
sender checks do. The source chain must be Ethereum (selector `5009297550715157269`, a constant in
the decoder) because an account at the `SenderHub`'s address on another chain could otherwise send
the same message.

> Note: The module trusts the `Router` and the committee, which has 15 signers and a threshold of 9
> at the pinned blocks. A message the committee signs is executed whether or not an `OnRamp` logged
> it.

### Routing

CCIP names chains by its own 64 bit
[chain selectors](https://github.com/smartcontractkit/chain-selectors). The encoder's owner maps
each EIP-155 chain ID to its selector with `setCcipChainSelector`. The encoder does not check that a
chain ID has a selector, so it must be set before the `SenderHub` routes that chain ID to this
encoder.

### Fees

The fee covers the bridge and the full gas limit on the target chain, where nothing more is paid
and unused gas is not refunded. It is quoted in the same transaction as the send, so the quote
cannot go stale.

The `SenderHub` pays it from the Ether the `Timelock` sends with `sendMultichainActions`. Too little
reverts the whole batch with `CallFail`. Any excess stays on the `SenderHub`, where it pays toward
later bridge calls until the owner calls `withdraw`.

> Note: The value attached to a proposal is fixed when it is proposed, while the fee is quoted when
> it executes. The value needs a margin above the fee quoted at proposal time.

### Sequencing, Replay Protection and Expiry

- **Sequencing.** The `CCIPEncoder` sets `allowOutOfOrderExecution` to `true`, and version 2.0.0 of
  the ramps executes messages out of order whatever the flag says. Each `MultichainAction` is one
  message, so two actions for the same chain may execute in either order. Calls that depend on each
  other belong in one action, where they run in order and atomically. If the `ReceiverHub` has made
  the calls of a message sent in a later block, an earlier message that arrives after it makes no
  calls. The hub logs it `Stale` and succeeds, so the bridge closes the message. See [Reverts and
  dispositions](./receiver-hub.md#reverts-and-dispositions).
- **Replay.** The message id covers a number the `OnRamp` assigns per target chain, so two
  identical actions in one batch both execute.
- **Expiry.** A rotation of the committee voids the old signers' attestations but not the
  message, which can be executed once the new committee signs it. Executing it after its
  `deadline` succeeds without making the calls.

### Retries

`OffRamp.execute` does not revert when the `ReceiverHub` reverts. It records the message as failed,
and anyone can retry by calling `execute` again with the same message and attestation.

| Cause                                      | Retry                                      |
| ------------------------------------------ | ------------------------------------------ |
| A call in the action reverts               | `execute` once the call can succeed        |
| The action needs more than `2_000_000` gas | `execute` with a higher `gasLimitOverride` |
| `execute` is submitted with too little gas | `execute` with enough gas                  |
| The attestation does not verify            | `execute` with a valid attestation         |
| The message is not from the `SenderHub`    | None, the decoder rejects it every time    |

- A retry that fails again reverts with `NoStateProgressMade`.
- `gasLimitOverride` can raise the gas for `ccipReceive` but not lower it.
- `estimateGas` is a placeholder that returns `2_000_000` for every action. See
  [Gas Estimation](./gas-estimation.md) for sizing one.
- The failure state does not tell a failed action from a failed verification, and the `OffRamp` logs
  only the start of the revert data: enough to identify which target failed, but not what it
  reverted with.

## Failure Cases

**Sending.** Each of these reverts the whole `sendMultichainActions` batch.

- The chain has no `ReceiverHub` set on the `SenderHub` (`ReceiverHubNotSet`).
- A call carries value (`InvalidCallValue`).
- The chain ID has no chain selector set (`UnsupportedDestinationChain` from `getFee`).
- The message is over `32_000` bytes (`MessageTooLarge` from `getFee`).
- The `SenderHub` has too little Ether for the fee (`CallFail`).

**Receiving.** Each of these leaves the message in the `OffRamp`'s failure state, open to
[retry](#retries), unless it says otherwise.

- A call in the action reverts (`CallFail`).
- The action needs more than `2_000_000` gas.
- `execute` is submitted with too little gas.
- The attestation does not verify.
- The message is not from the `SenderHub` on Ethereum. No retry can succeed.
- The `ReceiverHub` lacks an ERC-165 interface. The message is marked successful, nothing is
  called, and the action must be sent again from L1.

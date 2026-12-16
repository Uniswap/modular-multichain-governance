## Wormhole

Wormhole is an attestation bridge. A set of offchain guardians signs each message the Wormhole core
logs on the sending chain, and anyone may submit a signed message to the `ReceiverHub` on the target
chain. One `WormholeEncoder` on Ethereum serves every chain reached through Wormhole, and each of
those chains has its own `WormholeDecoder`. Both are in `src/modules/wormhole/`.

> The figures on this page are the ones the fork tests in `test/integration/Wormhole.t.sol` observe
> at their pinned blocks (Ethereum block 26,444,000, with BNB and Avalanche as target chains). The
> core is upgradeable, and Wormhole governance sets its guardians and its fee, so read them as a
> snapshot.

## Message Flow

![Wormhole message flow](assets/wormhole.svg)

**Sending.** `WormholeEncoder.encode` reads the core's `messageFee` and returns one bridge call:
`publishMessage(nonce, payload, consistencyLevel)` on the core, with the fee as its value. The
`SenderHub` makes that call, so it is the emitter Wormhole records. `encode` ignores the
`ReceiverHub` address, because a published message is not addressed to anyone.

| Field              | Value                                                                  |
| ------------------ | ---------------------------------------------------------------------- |
| `nonce`            | `0`, not used                                                          |
| `payload`          | `multichainMessage`                                                    |
| `consistencyLevel` | `1`, which asks the guardians to wait for the block to finalize on L1  |

**In transit.** The core logs the message with a sequence number it counts per emitter. The
guardians sign the hash of the message body: the timestamp of the block that published it, the
nonce, Wormhole's id for Ethereum, the emitter, the sequence number, the consistency level and the
payload. The body and a quorum of signatures from one guardian set make a Verifiable Message.
Anyone can submit it by calling `wormholeCall(encodedMessage)` on the `ReceiverHub`.

**Receiving.** The `ReceiverHub` has no `wormholeCall` function. Its fallback passes the call to the
decoder registered under the `wormholeCall` selector, `0x310e5baa`. The `WormholeDecoder` runs the
checks below in order, marks the message's hash as consumed, then returns the payload, which is the
encoded `MultichainMessage`, unchanged. The `ReceiverHub` decodes it and makes each call in order,
and the whole transaction reverts with `CallFail` if one fails.

| Check                                     | Error                                 |
| ----------------------------------------- | ------------------------------------- |
| `decode` was called by the `ReceiverHub`  | `CallerNotReceiverHub`                |
| The calldata's selector is `wormholeCall` | `CalldataTooShort`, `InvalidSelector` |
| The core verifies the Verifiable Message  | `ParseVerifyVM`                       |
| `vm.emitterAddress` is the `SenderHub`    | `NotFromSenderHub`                    |
| `vm.emitterChainId` is Ethereum's         | `NotFromEthereum`                     |
| `vm.hash` has not been consumed           | `AlreadyConsumed`                     |

## Bridge Abstraction

How Wormhole handles each item in [Bridge Details](./bridge-details.md), and what the module does
about it. The sections below add only what the table cannot hold.

| Topic              | Wormhole                                  | Module                                             |
| ------------------ | ----------------------------------------- | -------------------------------------------------- |
| Encoding Mechanism | `publishMessage` in, signed bytes out     | Payload is the message, `wormholeCall` selector    |
| Size limits        | None                                      | No check                                           |
| Authentication     | Anyone relays, guardians sign the message | Decoder verifies it, checks chain and emitter      |
| Routing            | A message has no destination              | The `ReceiverHub` checks the message's destination |
| Fees               | `messageFee` in Ether, paid on L1 send    | Encoder reads it and sets it as the call value     |
| Value              | Not carried                               | Encoder reverts with `InvalidCallValue`            |
| Sequencing         | Sequence per emitter, not enforced        | Not enforced                                       |
| Replay Protection  | None                                      | Decoder consumes each message hash                 |
| Expiry             | Never                                     | `ReceiverHub` skips the calls after the deadline   |
| Retries            | None, a failed relay reverts              | Relay again, the hash is consumed only on success  |

### Encoding Mechanism

A Verifiable Message is a string of bytes with no selector, and the core never calls a receiver. The
module defines `wormholeCall(bytes encodedMessage)` in `IWormholeCalls`, so the relayer has a
function to call and the `ReceiverHub` has a selector to dispatch on.

Before any message is relayed, the `ReceiverHub` needs `setDecoder(0x310e5baa, decoder)`. Until
then a relay reverts with `NoDecoderForSelector`, and the message can be relayed once it is set.

The decoder does not parse the Verifiable Message. It passes the bytes to the core's
`parseAndVerifyVM` and reads the emitter, timestamp, payload and hash from what the core returns.

### Size limits

`publishMessage` checks no payload length, and neither does the module. The practical bound is gas,
on L1 for the send and on the target chain for the relay, where the relayer pays for these bytes
around the payload:

| Part                                                                                    | Bytes |
| --------------------------------------------------------------------------------------- | ----: |
| Header (a version, a guardian set index and a signature count)                          |   `6` |
| Signatures (thirteen, 66 bytes each)                                                    | `858` |
| Body before the payload                                                                 |  `51` |
| ABI encoding of a `MultichainMessage` of one call, before its calldata                  | `352` |

### Authentication

Anyone can publish through the core, and the guardians sign whatever it logs, so a Verifiable
Message that verifies proves nothing about the origin. The emitter and emitter chain checks do. The
emitter chain must be Ethereum (Wormhole chain id `2`, a constant in the decoder) because an account
at the `SenderHub`'s address on another chain could otherwise publish the same message.

The decoder ignores who called the `ReceiverHub`. A relayer cannot change a message, since the
signatures cover the whole body, and the core rejects one that does not match them with
`ParseVerifyVM`.

> Note: The module trusts the core and the guardians, 19 with a quorum of 13 at the pinned blocks. A
> message a quorum signs is executed whether or not the core on Ethereum logged it.

### Routing

Wormhole has its own 16 bit chain ids, which the module uses only to check that a message was
published on Ethereum. A published message names no target chain, and the same Verifiable Message
verifies on every chain whose core has that guardian set. A published message has no receiver
either, so the decoder of every `ReceiverHub` deployed for the same `SenderHub` accepts it.

The payload is the `MultichainMessage`, bound to an EIP-155 chain ID and a `ReceiverHub`. The
`ReceiverHub` reverts with `NotToThisChain` or `NotToReceiverHub` on a message bound elsewhere,
which also undoes the decoder's record of its hash there. The encoder needs no setup per chain.

### Fees

The `messageFee` is all that is paid on L1. It is `0` at the pinned block, and Wormhole governance
can change it. The encoder reads it in the same transaction as the send, so it cannot go stale.

The `SenderHub` pays it from the Ether the `Timelock` sends with `sendMultichainActions`. Too little
reverts the whole batch with `CallFail`. Any excess stays on the `SenderHub`, where it pays toward
later bridge calls until the owner calls `withdraw`.

Nothing is paid toward the target chain. Whoever relays pays the gas there and chooses how much to
send, as the message carries no gas limit. See [Gas Estimation](./gas-estimation.md) for sizing the
calls of an action.

> Note: The module does not use Wormhole's relayer contracts, so no one is paid to relay. A message
> waits until someone submits it, and after its `deadline` a relay makes none of its calls.

### Sequencing and Replay Protection

- **Sequencing.** The decoder ignores the sequence number, and each `MultichainAction` is one
  message, so two actions for the same chain may execute in either order. Calls that depend on each
  other belong in one action, where they run in order and atomically. If the `ReceiverHub` has made
  the calls of a message sent in a later block, an earlier message that arrives after it makes no
  calls. The hub logs it `Stale` and succeeds, so the bridge closes the message. See [Reverts and
  dispositions](./receiver-hub.md#reverts-and-dispositions).
- **Replay.** The core keeps no record of what it verified, so a Verifiable Message stays valid
  after it is used. The decoder records `vm.hash` in its `consumed` mapping and reverts with
  `AlreadyConsumed` the second time. The hash covers the sequence number, so two identical actions
  in one batch both execute. It does not cover the signatures, so the same message signed by
  other guardians is still a replay.

> Note: The `consumed` mapping lives in the decoder, and a new `WormholeDecoder` starts with it
> empty. Registering a replacement on the `ReceiverHub` lets anyone execute again every action sent
> to that `ReceiverHub` whose `deadline` has not passed.

### Expiry

The decoder sets no expiry. The `ReceiverHub` makes none of the calls of a message past its
`deadline`, which the `SenderHub` sets from the timestamp of the L1 block that sent it, and the
relay succeeds. The guardians sign the payload, which holds the deadline, so signing again does not
renew it. The decoder marks the message's hash as consumed, so it cannot be relayed again. An
expired action has to be sent again from L1.

A rotation of the guardian set can void a Verifiable Message before its `deadline`. The core
accepts the replaced set's signatures for another `86_400` seconds after the rotation, then rejects
them with `ParseVerifyVM("guardian set has expired")`. That comes before the `deadline` only if more
than `86_400` seconds remain until the `deadline` at the rotation. The message itself is not void.
Once the new set signs it, it has the same hash, and the `ReceiverHub` makes its calls if it is
relayed at or before the same `deadline`.

### Retries

A failed relay is a reverted transaction. The hash is not consumed, nothing on the target chain
records the failure, and anyone can retry by calling `wormholeCall` again.

| Cause                                         | Retry                                          |
| --------------------------------------------- | ---------------------------------------------- |
| A call in the action reverts                  | `wormholeCall` once the call can succeed       |
| The relay is submitted with too little gas    | `wormholeCall` with enough gas                 |
| The Verifiable Message does not verify        | `wormholeCall` with a valid Verifiable Message |
| The message is not from the `SenderHub` on L1 | None, the decoder rejects it every time        |
| The message is for another chain              | None on this chain                             |
| The message is for another `ReceiverHub`      | None at this `ReceiverHub`                     |

- A relay that fails on a call reverts with `CallFail`, which carries the target and its full
  revert data.
- The action succeeds or reverts as a whole, on the gas the relayer chose. If a target catches the
  failure of an inner call, anyone can relay the action with too little gas for that inner call,
  and the message is then consumed.

## Failure Cases

**Sending.** Each of these reverts the whole `sendMultichainActions` batch.

- The chain has no `ReceiverHub` set on the `SenderHub` (`ReceiverHubNotSet`).
- A call carries value (`InvalidCallValue`).
- The `SenderHub` has too little Ether for the `messageFee` (`CallFail`).

**Receiving.** Each of these reverts the relay. A message whose hash is not yet consumed stays open
to [retry](#retries), unless the item says otherwise.

- The `ReceiverHub` has no decoder for `wormholeCall` (`NoDecoderForSelector`).
- A call in the action reverts (`CallFail`).
- The relay is submitted with too little gas.
- The Verifiable Message does not verify (`ParseVerifyVM`). The tests observe `no quorum`,
  `VM signature invalid` and `guardian set has expired`.
- The message is not from the `SenderHub` (`NotFromSenderHub`) or not from Ethereum
  (`NotFromEthereum`). No retry can succeed.
- The message is for another chain (`NotToThisChain`) or another `ReceiverHub`
  (`NotToReceiverHub`). It can only be executed by the `ReceiverHub` it is bound to, on the chain
  it is bound to.
- The message was already relayed (`AlreadyConsumed`). Its hash stays consumed, so no retry can
  succeed.
- No one relays the message. Nothing is executed, and after its `deadline` nothing can be.

## OP Stack

The OP Stack bridge is the native bridge of each OP Stack chain. A message sent on Ethereum becomes
a deposit, a transaction the chain itself derives from L1, with no offchain signers. Each chain has
its own `L1CrossDomainMessenger` on Ethereum. One `L1CrossDomainMessengerEncoder` serves all of
them, and each chain has its own `L1CrossDomainMessengerDecoder`. Both are in
`src/modules/optimism-messenger/`.

> The figures on this page are the ones the fork tests in
> `test/integration/L1CrossDomainMessenger.t.sol` observe at their pinned blocks (Ethereum block
> 26,444,000, with Optimism, Base and Unichain as target chains), against version 2.13.0 of the
> `L1CrossDomainMessenger` and 6.1.0 of the `OptimismPortal2` (2.11.0 and 6.0.1 for Base). The
> bridge is upgradeable, so read them as a snapshot.

## Message Flow

![OP Stack message flow](assets/op-stack.svg)

**Sending.** `L1CrossDomainMessengerEncoder.encode` looks up the chain's `L1CrossDomainMessenger`
and returns one bridge call: `sendMessage(target, message, minGasLimit)` on it, built as below. The
`SenderHub` makes that call, so it is the sender the messenger records. `encode` reverts with
`BridgeNotSet` if the chain ID has no messenger, and with `MessageTooLarge` if the deposit's data
would be over the [size limit](#size-limits).

| Argument      | Value                                                                |
| ------------- | -------------------------------------------------------------------- |
| `target`      | `receiverHub`                                                        |
| `message`     | `abi.encodeCall(crossDomainMessengerCall, (multichainMessage))`      |
| `minGasLimit` | The encoder's `minGasLimit`, set by its owner                        |
| Call value    | `value`, the sum of the calls' values                                |

**In transit.** The `L1CrossDomainMessenger` gives the message a nonce and deposits a `relayMessage`
call on the chain's `OptimismPortal2`, with a gas limit of `minGasLimit` plus the messenger's own
overhead. The chain runs the deposit as a transaction from the alias of the
`L1CrossDomainMessenger` to the `L2CrossDomainMessenger`, which calls the `ReceiverHub` with
`message` and the Ether it carries.

**Receiving.** The `ReceiverHub` has no `crossDomainMessengerCall` function. Its fallback passes
the call to the decoder registered under the `crossDomainMessengerCall` selector, `0xfaf91e17`. The
`L1CrossDomainMessengerDecoder` runs the checks below in order, then returns the message,
`abi.decode(data[4:], (bytes))`. The `ReceiverHub` decodes it and makes each call in order, and the
whole message reverts with `CallFail` if one fails.

| Check                                                        | Error                                 |
| ------------------------------------------------------------ | ------------------------------------- |
| `decode` was called by the `ReceiverHub`                     | `CallerNotReceiverHub`                |
| The `ReceiverHub` was called by the `L2CrossDomainMessenger` | `InvalidReceiverHubCaller`            |
| The messenger's `xDomainMessageSender` is the `SenderHub`    | `NotFromSenderHub`                    |
| The calldata's selector is `crossDomainMessengerCall`        | `CalldataTooShort`, `InvalidSelector` |

## Bridge Abstraction

How the OP Stack handles each item in [Bridge Details](./bridge-details.md), and what the module
does about it. The sections below add only what the table cannot hold.

| Topic              | OP Stack                                | Module                                             |
| ------------------ | --------------------------------------- | -------------------------------------------------- |
| Encoding Mechanism | `sendMessage` in, `message` as is out   | Encoder adds a selector, decoder strips it         |
| Size limits        | `120_000` bytes, `228` of them overhead | Encoder reverts with `MessageTooLarge`             |
| Authentication     | L2 messenger calls, names the L1 sender | Decoder checks caller and sender                   |
| Routing            | One `L1CrossDomainMessenger` per chain  | Encoder maps EIP-155 chain ID's to messengers      |
| Fees               | No fee in Ether, L2 gas paid in L1 gas  | Encoder sets `minGasLimit`, adds no value for fees |
| Value              | Carried with the message                | Encoder sets the sum of call values as the value   |
| Sequencing         | L1 order at first, none on retries      | Not enforced                                       |
| Replay Protection  | Yes, on message hash                    | Decoder holds no state                             |
| Expiry             | Never                                   | `ReceiverHub` skips the calls after the deadline   |
| Retries            | `failedMessages` on the L2 messenger    | Outside the module                                 |

### Encoding Mechanism

The `L2CrossDomainMessenger` calls its target with `message` as is, so the message arrives with no
intrinsic selector. The module defines `crossDomainMessengerCall(bytes)` in
`ICrossDomainMessengerCalls`, and the encoder puts its selector in front of the message.

Before any message is sent, the `ReceiverHub` needs `setDecoder` for that selector.

> Note: Without it the `ReceiverHub` reverts with `NoDecoderForSelector`. The message is recorded
> as failed, and can be [retried](#retries) once the decoder is set.

### Size limits

The limit is the portal's, on the data of the deposit, which is the whole `relayMessage` call.

| Part                                                                  |     Bytes |
| --------------------------------------------------------------------- | --------: |
| `relayMessage` selector and arguments, before `message`               |     `228` |
| `crossDomainMessengerCall` selector, padded to a 32 byte word         |      `32` |
| Offset and length of the `multichainMessage` argument                 |      `64` |
| Left for the encoded multichain message                               | `119_648` |
| ABI encoding of a multichain message of one call, before its calldata |     `384` |
| Most calldata a single call can carry, padded to 32 byte words        | `119_264` |
| Total deposit data limit                                              | `120_000` |

Everything after the first `228` bytes is padded to 32 byte words, so the last `28` bytes under the
limit cannot be used.

The encoder reverts with `MessageTooLarge` if the deposit's data would be over
`MAX_DEPOSIT_DATA_SIZE`, `120_000` bytes, which reverts the whole `sendMultichainActions` batch. It
counts `324` bytes around the message, the first three rows above, and the message padded to 32
byte words.

`MAX_DEPOSIT_DATA_SIZE` is a constant on the encoder, the same as the portal's own. The portal
checks it too and reverts with `OptimismPortal_CalldataTooLarge`. Nothing is truncated.

### Authentication

Anyone can send a message to the `ReceiverHub` through the `L1CrossDomainMessenger`, and it arrives
from the `L2CrossDomainMessenger` like any other, so the caller check proves nothing about the
origin. The sender check does. The messenger reports the account that called `sendMessage` on L1,
without aliasing it, and the decoder requires the `SenderHub`.

The decoder accepts no other path. A deposit the `SenderHub` makes on the portal directly reaches
the `ReceiverHub` from the alias of the `SenderHub`, and reverts with `InvalidReceiverHubCaller`.

> Note: The module trusts the `L2CrossDomainMessenger` to relay only what was sent through its
> `L1CrossDomainMessenger` and to report the sender. The decoder checks no source chain.

### Routing

The encoder's owner maps each EIP-155 chain ID to that chain's `L1CrossDomainMessenger` with
`setMessenger`. A chain ID without one reverts with `BridgeNotSet`. The encoder cannot check that a
messenger belongs to the chain ID it is mapped to.

The `L2CrossDomainMessenger` is at `0x4200000000000000000000000000000000000007` on every OP Stack
chain. It is a constructor argument of the decoder.

### Fees

There is no fee in Ether. The messenger buys L2 gas for the deposit, and the portal collects by
burning L1 gas in the sending transaction. Whoever executes the proposal pays it as L1 gas, and the
`Timelock` sends no Ether for it. The gas is bought at send, so nothing is refunded for gas the
action does not use.

| `minGasLimit` | L2 gas bought | L1 gas used by `sendMessage` |
| ------------: | ------------: | ---------------------------: |
|           `0` |     `317_904` |                    `388_726` |
|   `1_000_000` |   `1_333_777` |                  `1_404_637` |

The rows are for an action of one call with 2 bytes of calldata. The L1 figure is `sendMessage`
called on Optimism's messenger directly, without the hubs.

- `minGasLimit` is the least gas the `ReceiverHub` is called with. It is one setting on the encoder,
  for every chain and every action, and its owner changes it with `setMinGasLimit`.
- At the pinned block each unit of L2 gas costs about one unit of L1 gas. The rate is the portal's
  own and moves with the L1 base fee and the demand for deposits.
- A large message buys more gas than its `minGasLimit` asks for. A single call at the size limit
  buys `4_820_040` L2 gas with a `minGasLimit` of `0` or of `1_000_000`.
- The portal sells at most `20_000_000` L2 gas per L1 block, across every deposit in that block and
  with the messenger's overhead counted. A send that asks for more than is left reverts with
  `OutOfGas`.

> Note: `minGasLimit` is `0` until the owner sets it. The messenger accepts that and buys only its
> own overhead, which an action of eight calls runs out of in the fork tests. The action is not
> lost, it fails on L2 and can be [retried](#retries).

### Value

The encoder sets the sum of the calls' values as the value of the bridge call. The `SenderHub` pays
it from the Ether the `Timelock` sends with `sendMultichainActions`. Too little reverts the whole
batch with `CallFail`. Any excess stays on the `SenderHub`, where it pays toward later bridge calls
until the owner calls `withdraw`.

The portal mints the Ether on L2. The `L2CrossDomainMessenger` passes all of it to the
`ReceiverHub` with the message, and the `ReceiverHub` passes each call its own value. While a
message is failed the `L2CrossDomainMessenger` holds its Ether, and a successful retry delivers it.
If the `ReceiverHub` makes the calls, none is left on it or on an alias. If the message is past its
`deadline` or already consumed, the `ReceiverHub` makes no calls and keeps all of the Ether.

On a chain with a custom gas token, such as X Layer, whose native asset is OKB, the portal reverts
on any deposit that carries Ether with `OptimismPortal_NotAllowedOnCGTMode()`. An action with call
value to such a chain reverts the whole batch with `CallFail`. Actions without call value reach it
as on any other chain.

### Sequencing, Replay Protection and Expiry

- **Sequencing.** Deposits run on L2 in the order they were made on L1, and each `MultichainAction`
  is one deposit. A failed message does not hold up the ones after it, and retries can come in any
  order. Calls that depend on each other belong in one action, where they run in order and
  atomically.
- **Replay.** The message hash is the hash of the `relayMessage` call, which includes the nonce, so
  two identical actions in one batch both execute. Once a message has succeeded the messenger
  refuses to relay it again.
- **Expiry.** A failed message never expires. The messenger holds it and its Ether until a retry
  succeeds. After the message's `deadline`, a retry succeeds without making the calls, and the
  Ether goes to the `ReceiverHub`.

### Retries

The deposit does not fail when the `ReceiverHub` reverts. The `L2CrossDomainMessenger` records the
message hash in `failedMessages`, logs `FailedRelayedMessage` and keeps the message's Ether. Anyone
can retry by calling `relayMessage` on the `L2CrossDomainMessenger` with the same arguments, which
are the data of the deposit, and no value.

| Cause                                             | Retry                                     |
| ------------------------------------------------- | ----------------------------------------- |
| A call in the action reverts                      | `relayMessage` once the call can succeed  |
| The action needs more gas than the message bought | `relayMessage` in a transaction with more |
| The message is not from the `SenderHub`           | None, the decoder rejects it every time   |

- A retry that fails again does not revert. The message stays failed and its Ether stays on the
  messenger.
- A retry runs on the gas of its own transaction, which the messenger does not cap.
- A retry sent with value reverts.
- `failedMessages` stays true after a retry succeeds. `successfulMessages` tells whether a message
  is done.

## Failure Cases

**Sending.** Each of these reverts the whole `sendMultichainActions` batch. The portal's errors
arrive as the data of the `SenderHub`'s `CallFail`.

- The chain has no `ReceiverHub` set on the `SenderHub` (`ReceiverHubNotSet`).
- The chain ID has no messenger set (`BridgeNotSet`).
- The deposit's data would be over `120_000` bytes (`MessageTooLarge`).
- The portal has too little L2 gas left to sell in the L1 block (`OutOfGas` from the portal).
- The `SenderHub` has too little Ether for the call values (`CallFail`).

**Receiving.** Each of these leaves the message in `failedMessages`, open to [retry](#retries),
unless it says otherwise.

- A call in the action reverts (`CallFail`).
- The action needs more gas than the message bought.
- The `ReceiverHub` has no decoder for the selector (`NoDecoderForSelector`).
- The message is not from the `SenderHub`. No retry can succeed.

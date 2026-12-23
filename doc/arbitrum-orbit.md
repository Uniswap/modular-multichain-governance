## Arbitrum Orbit

Arbitrum Orbit chains have a native bridge. A contract on Ethereum, the `Inbox`, takes each message
as a retryable ticket, and the chain itself submits the ticket and makes the first attempt at its
call. One `InboxEncoder` on Ethereum serves every Orbit chain, and each of those chains has its own
`Inbox` and its own `InboxDecoder`. Both modules are in `src/modules/arbitrum-orbit/`.

> The figures on this page are the ones the fork tests in `test/integration/Inbox.t.sol` observe at
> their pinned blocks (Ethereum block 26,444,000, with Arbitrum One at block 525,408,000 as the
> target chain). The `Inbox` in those tests is the deployed one. Foundry does not run ArbOS, so the
> L2 half of each test is a model of retryable tickets, `test/utils/ArbitrumRelayer.sol`. The bridge
> is upgradeable, so read them as a snapshot.

## Message Flow

![Arbitrum Orbit message flow](assets/arbitrum-orbit.svg)

**Sending.** `InboxEncoder.encode` takes the sum of the action's call values, adds the gas value
`gasLimit * maxFeePerGas + maxSubmissionCost`, and returns one bridge call:
`Inbox.createRetryableTicket` with the arguments below and that total as its value. The `SenderHub`
makes that call, so it is the sender the `Inbox` records. `encode` reverts with `BridgeNotSet` if
the chain ID has no `Inbox`, and with `MessageTooLarge` if the ticket would be over the
[size limit](#size-limits).

| Argument                 | Value                                                    |
| ------------------------ | -------------------------------------------------------- |
| `to`                     | `receiverHub`                                            |
| `l2CallValue`            | `value`, the sum of the calls' values                    |
| `maxSubmissionCost`      | `maxSubmissionCost`, set by the encoder's owner          |
| `excessFeeRefundAddress` | `TIMELOCK`, set when the encoder is deployed             |
| `callValueRefundAddress` | `TIMELOCK`                                               |
| `gasLimit`               | `gasLimit`, set by the encoder's owner                   |
| `maxFeePerGas`           | `maxFeePerGas`, set by the encoder's owner               |
| `data`                   | `abi.encodeCall(arbitrumCall, (multichainMessage))`      |

**In transit.** The `Inbox` adds the alias offset, `0x1111000000000000000000000000000000001111`, to
the `SenderHub`'s address and to both refund addresses, then enqueues the ticket on the chain's
`Bridge`. The Orbit chain submits the ticket and makes one attempt at its call: `data`, unchanged,
sent to the `ReceiverHub` from the `SenderHub`'s alias with the ticket's call value and gas limit.

**Receiving.** The `ReceiverHub` has no `arbitrumCall` function. Its fallback passes the call to the
decoder registered under the `arbitrumCall` selector, `0x33e52535`. The `InboxDecoder` runs the
checks below in order, then returns the message, `abi.decode(data[4:], (bytes))`. The `ReceiverHub`
decodes it and makes each call in order, and the whole message reverts with `CallFail` if one fails.

| Check                                                   | Error                                 |
| ------------------------------------------------------- | ------------------------------------- |
| `decode` was called by the `ReceiverHub`                | `CallerNotReceiverHub`                |
| The `ReceiverHub` was called by the `SenderHub`'s alias | `NotFromSenderHub`                    |
| The calldata's selector is `arbitrumCall`               | `CalldataTooShort`, `InvalidSelector` |

## Bridge Abstraction

How Arbitrum Orbit handles each item in [Bridge Details](./bridge-details.md), and what the module
does about it. The sections below add only what the table cannot hold.

| Topic              | Arbitrum Orbit                          | Module                                           |
| ------------------ | --------------------------------------- | ------------------------------------------------ |
| Encoding Mechanism | `createRetryableTicket` in, `data` out  | Encoder wraps the message, decoder unwraps it    |
| Size limits        | `117_964` bytes, `288` of them overhead | Encoder reverts with `MessageTooLarge`           |
| Authentication     | Caller on L2 is the L1 sender's alias   | Decoder removes the alias, checks the sender     |
| Routing            | One `Inbox` per chain                   | Encoder maps EIP-155 chain ID's to `Inbox`es     |
| Fees               | Submission fee and L2 gas, on L1 send   | Encoder adds its gas value to the call value     |
| Value              | Carried, in escrow while a ticket fails | Encoder carries the sum of the calls' values     |
| Sequencing         | In `Inbox` order, until a ticket fails  | Not enforced                                     |
| Replay Protection  | Yes, a ticket's call succeeds once      | Decoder holds no state                           |
| Expiry             | 7 days                                  | `ReceiverHub` skips the calls after the deadline |
| Retries            | Ticket stays live on L2                 | Outside the module                               |

### Encoding Mechanism

The Orbit chain sends `data` to the `ReceiverHub` as calldata with nothing added, so the message
has no intrinsic selector. The module defines `arbitrumCall(bytes)` in `IArbitrumCalls`, and the
encoder puts its selector in front of the message so the `ReceiverHub` can dispatch on it. No
contract implements the function.

Before any message is sent, the `ReceiverHub` needs `setDecoder(0x33e52535, decoder)`.

### Size limits

| Part                                                                  |     Bytes |
| --------------------------------------------------------------------- | --------: |
| Ticket header (nine 32 byte words)                                    |     `288` |
| Left for `data`                                                       | `117_676` |
| The `arbitrumCall` selector                                           |       `4` |
| Offset and length of the `multichainMessage` argument                 |      `64` |
| ABI encoding of a multichain message of one call, before its calldata |     `384` |
| Most calldata a single call can carry, padded to 32 byte words        | `117_216` |
| Total message limit (`Inbox.maxDataSize`)                             | `117_964` |

The encoder reverts with `MessageTooLarge` if the ticket would be over `MAX_DATA_SIZE`, `117_964`
bytes, which reverts the whole `sendMultichainActions` batch. It counts `356` bytes around the
message (the ticket header, the selector, and the offset and length) and the message padded to 32
byte words.

`MAX_DATA_SIZE` is a constant on the encoder, the same for every chain it serves. The `Inbox` checks
its own `maxDataSize` too and reverts with `DataTooLarge`, so an `Inbox` that takes less still
reverts the batch. Nothing is truncated.

### Authentication

Anyone on L1 can send a ticket to the `ReceiverHub` through the `Inbox`, so a call from the bridge
proves nothing about the origin. The caller does. A ticket's call comes from its L1 sender's
address plus the alias offset, and the `Inbox` applies the offset to every sender of a ticket,
contract or not. The decoder subtracts the offset from the `ReceiverHub`'s caller and requires the
result to be the `SenderHub`. A call from the `SenderHub`'s own, unaliased address on L2 is
rejected.

> Note: The module trusts the Orbit chain to make a call from the `SenderHub`'s alias only for a
> ticket the `SenderHub` sent through that chain's `Inbox`.

### Routing

Each Orbit chain has its own `Inbox` on Ethereum, and a ticket sent to it reaches only that chain.
The encoder's owner maps each EIP-155 chain ID to its `Inbox` with `setInbox`. The encoder cannot
check that an `Inbox` belongs to the chain ID it is set under.

An Orbit chain with a custom gas token takes tickets through an `ERC20Inbox`, whose
`createRetryableTicket` is not payable and takes an extra fee argument. The encoder encodes only the
`Inbox` call, so it does not support those chains.

### Fees

A ticket pays two fees, both in Ether and both on L1 send.

- **Submission fee.** `(1_400 + 6 * data.length) * block.basefee` at the L1 block of the send,
  which `Inbox.calculateRetryableSubmissionFee` quotes. `maxSubmissionCost` is the most the ticket
  will pay for it, and the `Inbox` reverts with `InsufficientSubmissionCost` if it is less than the
  fee.
- **L2 gas.** `gasLimit * maxFeePerGas`, for the first attempt at the call. The `Inbox` does not
  check either against what the action needs or against the L2 base fee.

The encoder does not quote anything. `gasLimit`, `maxFeePerGas` and `maxSubmissionCost` are storage
on the encoder, set by its owner with `setGasParameters`, and one set applies to every chain the
encoder serves.

The `SenderHub` pays the call values and the gas value from the Ether the `Timelock` sends with
`sendMultichainActions`. Too little reverts the whole batch with `CallFail`. Any excess stays on the
`SenderHub`, where it pays toward later bridge calls until the owner calls `withdraw`.

What a ticket does not spend is refunded on L2 to `excessFeeRefundAddress`: the part of
`maxSubmissionCost` above the submission fee, the part of `maxFeePerGas` above the L2 base fee on
every unit of `gasLimit`, and the gas the call did not use.

> Note: Refunds go to the `Timelock`'s alias on L2, not to the `Timelock` on L1 and not to the
> `SenderHub`. Only the `Timelock` can move them, by sending a ticket through the `Inbox` itself. A
> ticket sent through the `SenderHub` comes from the `SenderHub`'s alias.

> Note: `maxSubmissionCost` is fixed when the owner sets it, while the submission fee follows the L1
> base fee when a proposal executes. It needs a margin above the fee quoted when it is set. The
> value attached to a proposal must cover the gas value under the parameters in force when it
> executes.

### Value

The encoder sets `l2CallValue` to the sum of the calls' values and adds it to the value of the
bridge call. On L2 the value arrives with the call to the `ReceiverHub`. If the hub makes
the calls, it passes each call its own value and keeps none. If the message is past its `deadline`
or already consumed, the hub makes no calls and keeps all of the value.

While a ticket is live after a failed attempt, its call value is held in the ticket's escrow, not
on the `ReceiverHub` and not on the `SenderHub`'s alias. If the ticket is canceled or expires, the
value goes to `callValueRefundAddress`, the `Timelock`'s alias.

### Sequencing, Replay Protection and Expiry

- **Sequencing.** Each `MultichainAction` is one ticket, and the `Bridge` numbers tickets in the
  order the `Inbox` takes them. A ticket whose first attempt fails can be redeemed at any later
  time, so it may execute after tickets sent after it. Calls that depend on each other belong in
  one action, where they run in order and atomically.
- **Replay.** A ticket is closed once its call succeeds. Each ticket has its own number, so two
  identical actions in one batch are two tickets and both execute.
- **Expiry.** A ticket that is still live 7 days after it is submitted expires
  (`ArbRetryableTx.getLifetime()` returns `604_800` seconds on Arbitrum One at the pinned block).
  The action then has to be sent again from L1. If a ticket outlives the message's `deadline`,
  redeeming it succeeds without making the calls, and its call value goes to the `ReceiverHub`.

### Retries

A failed first attempt reverts the call alone. Nothing happens on L1, and the ticket stays live on
L2, where anyone can retry by calling `ArbRetryableTx.redeem` with gas of their own.

| Cause                                   | Retry                                   |
| --------------------------------------- | --------------------------------------- |
| A call in the action reverts            | `redeem` once the call can succeed      |
| The action needs more than `gasLimit`   | `redeem` with enough gas                |
| `maxFeePerGas` is below the L2 base fee | `redeem` with enough gas                |
| No decoder is set for `arbitrumCall`    | `redeem` after `setDecoder`             |
| The ticket is not from the `SenderHub`  | None, the decoder rejects it every time |

- A redeem makes the same call from the same alias, so the decoder's checks hold as they would
  have on the first attempt.
- When `maxFeePerGas` is below the L2 base fee, no attempt is made. Only the submission fee is
  spent, and the rest of the gas value is refunded to the `Timelock`'s alias.
- `gasLimit` has to cover the whole L2 transaction: its base cost and calldata, the `ReceiverHub`,
  the decoder and the calls.
- The `Timelock`'s alias, as `callValueRefundAddress`, can cancel a live ticket with
  `ArbRetryableTx.cancel`. A canceled ticket cannot be redeemed.

## Failure Cases

**Sending.** Each of these reverts the whole `sendMultichainActions` batch. The `Inbox`'s errors
arrive inside `CallFail`.

- The chain has no `ReceiverHub` set on the `SenderHub` (`ReceiverHubNotSet`).
- The chain ID has no `Inbox` set (`BridgeNotSet`).
- The `SenderHub` has too little Ether for the call values and the gas value (`CallFail`).
- `maxSubmissionCost` is below the submission fee, as it is when the gas parameters were never set
  (`InsufficientSubmissionCost` from the `Inbox`).
- `gasLimit` or `maxFeePerGas` is `1`, a value the `Inbox` reserves (`RetryableData` from the
  `Inbox`).
- `gasLimit` does not fit in 64 bits (`GasLimitTooLarge` from the `Inbox`).
- The ticket would be over `117_964` bytes (`MessageTooLarge`).

**Receiving.** Each of these leaves the ticket live on L2, open to [retry](#retries), unless it
says otherwise.

- A call in the action reverts (`CallFail`).
- The action needs more than `gasLimit`.
- `maxFeePerGas` is below the L2 base fee. No attempt is made.
- No decoder is set for `arbitrumCall` (`NoDecoderForSelector`).
- The ticket is not from the `SenderHub` (`NotFromSenderHub`). No retry can succeed.
- A live ticket is not redeemed within 7 days. It expires, its call value goes to the `Timelock`'s
  alias, and the action must be sent again from L1.

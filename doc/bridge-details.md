## Bridge Details

The `SenderHub` pass calls into `Encoder` modules which return opaque bridge calls to forward the
message to the `ReceiverHub`. The `ReceiverHub` passes encoded data by its selector to `Decoder`
modules which validate the message and return the originally sent multichain message, then
`ReceiverHub` makes its calls.

Bridge architectures vary widely, though these systems are abstracted entirely from the `SenderHub`
and `ReceiverHub` so any modules can be used and swapped. This document compares these architectural
differences at a high level, while each module's respective document covers how the details are
abstracted.

Modules must encapsulate the following:

<!-- no toc -->
- [Encoding Mechanism](#encoding-mechanism)
- [Size limits](#size-limits)
- [Authentication](#authentication)
- [Routing](#routing)
- [Fees](#fees)
- [Value](#value)
- [Refunds](#refunds)
- [Sequencing](#sequencing)
- [Replay Protection](#replay-protection)
- [Expiry](#expiry)
- [Retries](#retries)

> The figures on this page are the ones the fork tests in `test/integration/` observe at their
> pinned blocks (Ethereum block 26,444,000). The bridges are upgradeable and several of these
> values are set by a bridge's own governance, so read them as a snapshot.

## Bridges

Arbitrum Orbit, OP Stack (Optimism), and Polygon Fx are native bridges for their respective layer 2
chains. Wormhole and CCIP are attestation bridges using offchain signatures from nodes in their own
networks, which allows sending messages across unlinked chains, such as layer 1's to other layer
1's.

| Bridge                                | Module                            |
| ------------------------------------- | --------------------------------- |
| [CCIP](./ccip.md)                     | `src/modules/ccip/`               |
| [Wormhole](./wormhole.md)             | `src/modules/wormhole/`           |
| [Arbitrum Orbit](./arbitrum-orbit.md) | `src/modules/arbitrum-orbit/`     |
| [OP Stack](./op-stack.md)             | `src/modules/optimism-messenger/` |
| [Polygon Fx](./polygon-fx.md)         | `src/modules/fx/`                 |

### Encoding Mechanism

Each bridge has a unique function to call to bridge data. The `Encoder` modules on the `SenderHub`
handle this. Within each bridge function is a `data` parameter containing the encoded
multichain message.

> Note: Data sent to the bridge on L1 DOES NOT necessarily match data forwarded on L2.

| Bridge         | Function                | Data parameter name |
| -------------- | ----------------------- | ------------------- |
| CCIP           | `ccipSend`              | `message`           |
| Wormhole       | `publishMessage`        | `payload`           |
| Arbitrum Orbit | `createRetryableTicket` | `data`              |
| OP Stack       | `sendMessage`           | `message`           |
| Polygon Fx     | `sendMessageToChild`    | `data`              |


The data that each bridge forwards to the `ReceiverHub` is encoded in a unique way and not
necessarily in the way that the `SenderHub` sent. Some bridges call a specific function on the
`ReceiverHub`, while others forward raw data, requiring the user to have specified the function to
call from the sending chain's bridge.

| Bridge         | Calldata to `ReceiverHub`                                  |
| -------------- | ---------------------------------------------------------- |
| CCIP           | `ccipReceive(Any2EVMMessage)`                              |
| Wormhole       | `wormholeCall(bytes vm)` (Verifiable Message)              |
| Arbitrum Orbit | Directly forwards `data`                                   |
| OP Stack       | Directly forwards `message`                                |
| Polygon Fx     | `processMessageFromRoot(stateId, rootMessageSender, data)` |

Since some bridged messages have no intrinsic selector, we encapsulate those messages with its own
selector defined in the respective `Encoder`/`Decoder` pair. Pattern is `<bridgeName>Call()`.


### Size limits

In addition to unique encodings, some bridges have hard limits for payload size. This also includes
overhead, which may be required parameters or other header information passed along such as
attestor signatures for attestation bridges.

| Bridge         | Limit (bytes) | Overhead (bytes) | On overflow     |
| -------------- | ------------- | ---------------- | --------------- |
| CCIP           | `32_000`      | `765`            | Reverts         |
| Wormhole       | none          | -                | -               |
| Arbitrum Orbit | `117_964`     | `288`            | Reverts         |
| OP Stack       | `120_000`     | `228`            | Reverts         |
| Polygon Fx     | `30_000`      | `128`            | Data emptied    |

Uniquely, Polygon's Fx system does not revert on overflow. The message is delivered with its data
emptied, not truncated, and the action cannot be recovered.

Every `Encoder` reverts on a message its bridge would not carry, so an oversized message never
leaves Ethereum. The Arbitrum Orbit, OP Stack and Polygon Fx encoders check the size against a
constant and revert with `MessageTooLarge`. The CCIP encoder has no constant, since CCIP sets the
limit per lane: the `Router`'s `getFee`, which the encoder calls for the fee, guards the size and
reverts with the `Router`'s own `MessageTooLarge`.

### Authentication

Some bridges allow permissionless relay where the receiver validates the message internally. Because
of this, the `ReceiverHub` dispatches on calldata, not caller, but reports the caller to the
`Decoder`. The `Decoder` determines whether to authenticate the caller or the message.

Additionally, for some bridges, the original sender, `SenderHub`, must be validated.

| Bridge         | `ReceiverHub` caller     | Origin                                     |
| -------------- | ------------------------ | ------------------------------------------ |
| CCIP           | `Router`                 | `.sender` of the message                   |
| Wormhole       | Relayer (permissionless) | `.emitterAddress` of the message           |
| Arbitrum Orbit | `SenderHub` alias        | `msg.sender` de-aliased                    |
| OP Stack       | `L2CrossDomainMessenger` | `.xDomainMessageSender()` of the messenger |
| Polygon Fx     | `FxChild`                | `rootMessageSender` parameter              |

### Routing

Native L2 bridges can only route from L1 to its respective L2, though attestation bridges may route
to arbitrarily many chains, so the `Encoder` picks the bridge's route to the target chain.

Some bridges also use unique chain identifiers that are not EIP-155 chain ID's. The multichain
actions from `SenderHub` always use EIP-155 chain ID's so the details of chain identifiers are
abstracted away.

| Bridge         | Chain ID Type    | Routing mechanism      |
| -------------- | ---------------- | ---------------------- |
| CCIP           | "Chain Selector" | Sending side parameter |
| Wormhole       | EIP-155          | Not addressed          |
| Arbitrum Orbit | EIP-155          | Intrinsic              |
| OP Stack       | EIP-155          | Intrinsic              |
| Polygon Fx     | EIP-155          | Intrinsic              |

The `Encoder` only picks the route. The `ReceiverHub` checks that a message arrived where it was
sent: every multichain message is bound to an EIP-155 chain ID and a `ReceiverHub`, and the
`ReceiverHub` reverts on a message bound to another chain or another hub, whichever bridge and
`Decoder` carried it. A bridge that does not address its messages, such as Wormhole, needs no
routing of its own.

> Note: Wormhole has its own chain identifiers. The destination uses EIP-155 like every other
> bridge, and the `WormholeDecoder` uses Wormhole's identifier only to check that a message was
> published on Ethereum. See [Authentication](#authentication).

### Fees

Fees are composed of both protocol fees set by the bridge protocol's team and gas fees as determined
by both execution compute and the price at the time of execution.

Some bridges require gas estimation at execution time, while others do not. To avoid the ambiguity,
the `Encoder` handles gas estimation internally when applicable. However, it's worth noting that the
cost of gas may change between proposal time and execution time, which can cause failures. We lean
toward paying more for gas for low frequency, high impact transactions, but excess gas semantics
also vary.

> Note: `Timelock` refers to the governance contract. `Timelock` alias refers to the aliased
> contract on L2.

| Bridge         | Protocol Fee | Gas Payer                | Protocol Paid On | Gas Paid On  | Excess Gas To    |
| -------------- | ------------ | ------------------------ | ---------------- | ------------ | ---------------- |
| CCIP           | -            | `Timelock`               | -                | L1 send      | -                |
| Wormhole       | `messageFee` | Relayer (permissionless) | L1 send          | L2 execution | -                |
| Arbitrum Orbit | -            | `Timelock`               | -                | L1 send      | `Timelock` alias |
| OP Stack       | -            | Proposal executor        | -                | L1 send      | -                |
| Polygon Fx     | -            | None, replayer on retry  | -                | L2 retry     | -                |

> Note: The OP Stack charges for L2 gas by burning L1 gas in the sending transaction, so whoever
> executes the proposal pays it and nothing is refunded. Polygon Fx charges nothing. Polygon's
> validators make the first attempt with gas that Polygon sets (`160_000` at the pinned block), and
> a failed message is replayed on the replayer's gas.

### Value

Some bridges carry value, in Ether, with the message. For those that do, the table shows where the
value is held while the message is failed, and who receives it if the bridge expires the message.

The `Encoder` disallows non-zero value on bridges that do not allow it.

| Bridge         | Non-zero Value | Holder while failed      | Receiver on bridge expiry |
| -------------- | -------------- | ------------------------ | ------------------------- |
| CCIP           | No             | -                        | -                         |
| Wormhole       | No             | -                        | -                         |
| Arbitrum Orbit | Yes            | Ticket's escrow          | `Timelock` alias          |
| OP Stack       | Yes            | `L2CrossDomainMessenger` | -                         |
| Polygon Fx     | No             | -                        | -                         |

The last column is for a message the bridge itself expires. A message delivered past its `deadline`
leaves its value on the `ReceiverHub`, whichever bridge carried it.

> See [Expiry](#expiry) for more about expiry semantics.

### Refunds

No bridge refunds Ether to Ethereum. Only Arbitrum Orbit refunds at all, on L2, to the refund
addresses the `InboxEncoder` names. Both are the `Timelock`, which the `Inbox` aliases.

| Bridge         | Unused fee or gas          | Call value of a message that does not run                   |
| -------------- | -------------------------- | ----------------------------------------------------------- |
| CCIP           | Not refunded               | -                                                           |
| Wormhole       | None, the fee is exact     | -                                                           |
| Arbitrum Orbit | `Timelock` alias           | `Timelock` alias, when the ticket expires or is canceled    |
| OP Stack       | Not refunded               | Held by the `L2CrossDomainMessenger` until a retry succeeds |
| Polygon Fx     | None, nothing is paid      | -                                                           |

Ether also stays on the hubs, whichever bridge carries the message:

- **`SenderHub`.** Ether sent with `sendMultichainActions` beyond what the bridge calls take stays
  on the `SenderHub`, where it pays toward later sends until the owner calls `withdraw`. See
  [Withdrawing](./sender-hub.md#withdrawing).
- **`ReceiverHub`.** The call value delivered with a message that is past its `deadline` or already
  consumed stays on the `ReceiverHub` until `withdraw(recipient)`. See
  [Ether](./receiver-hub.md#ether).

> Note: Only the `Timelock` can move what is refunded to its alias, by sending a ticket through the
> `Inbox` itself. A ticket sent through the `SenderHub` comes from the `SenderHub`'s alias.

### Sequencing

Some chains intrinsically sequence actions, while others require the user to constrain this
externally to the bridge. Given the low frequency of actions, central authority (via `Timelock`),
and relative simplicity of actions, we do not enforce sequencing.

> Note: Sequencing often serves as a more constrained replay protection mechanism. Since we do not
> enforce sequencing, we also put [Replay Protection](#replay-protection) into its own scope.

| Bridge         | First Attempt      | On Failure  |
| -------------- | ------------------ | ----------- |
| CCIP           | No sequence (v2.0) | -           |
| Wormhole       | No sequence        | -           |
| Arbitrum Orbit | Sequenced          | No sequence |
| OP Stack       | Sequenced          | No sequence |
| Polygon Fx     | Sequenced          | No sequence |

### Replay Protection

Replay protection, generally enforced by sequencing, may be managed by the bridge or it may be
required to check by the user's receiver contract. No `Decoder` keeps a record of deliveries. A
bridge's own protection covers only that bridge's deliveries. The `ReceiverHub` makes the calls of
each message at most once, whichever bridges deliver it. See
[Consumption](./receiver-hub.md#consumption).

| Bridge         | Replay Protection        |
| -------------- | ------------------------ |
| CCIP           | Yes, on message hash     |
| Wormhole       | No                       |
| Arbitrum Orbit | Yes, intrinsic           |
| OP Stack       | Yes, intrinsic           |
| Polygon Fx     | Yes, intrinsic           |

### Expiry

Every message has a `deadline`, which the `SenderHub` sets to the timestamp of the block that sent
it plus `messageTimeout`. The `ReceiverHub` makes no calls for a message past its deadline
and succeeds, so the message closes and any Ether it carries reaches the hub. See
[Reverts and dispositions](./receiver-hub.md#reverts-and-dispositions).

Some bridges also expire messages themselves:

| Bridge         | A message expires |
| -------------- | ----------------- |
| CCIP           | Never             |
| Wormhole       | Never             |
| Arbitrum Orbit | 7 days            |
| OP Stack       | Never             |
| Polygon Fx     | Never             |

### Retries

Failures can happen on the L1 or the target chain. Retry-able failures are the result of either
sequencing or gas issues. Since sequencing is unlikely, given our governance model, the most
probable cause would be gas.

When an action fails to send from L1, the entire array of multichain actions fail and must be
retried. Since caching all of these on failure is expensive enough to be non-viable, we will have to
allow a second proposal to run to execute the actions, thus we focus on setting correct parameters
such that this rarely, if ever, happens.

When an action fails to finalize on the target chain, each bridge has a unique way to handle the
retry system; the `Decoder` is unaware of this system, as it only matters when the `ReceiverHub`
execution context fails. Nonetheless, we document the system.

| Bridge         | Failure Outcome                       | Retry                                         |
| -------------- | ------------------------------------- | --------------------------------------------- |
| CCIP           | Failure state in `OffRamp`            | `OffRamp.execute`                             |
| Wormhole       | Transaction revert.                   | `ReceiverHub.wormholeCall`                    |
| Arbitrum Orbit | Live ticket in escrow                 | `ArbRetryableTx.redeem`                       |
| OP Stack       | Hash added to `failedMessages`        | `L2CrossDomainMessenger.relayMessage`         |
| Polygon Fx     | Hash added to `failedStateSyncHashes` | `StateReceiver.replayFailedStateSyncWithData` |

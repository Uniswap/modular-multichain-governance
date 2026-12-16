## Polygon Fx

Polygon Fx is the native bridge for messages from Ethereum to Polygon. A message sent to the
`FxRoot` on Ethereum is logged as a state sync, which Polygon's validators commit on Polygon, where
the `FxChild` delivers it. One `FxEncoder` on Ethereum and one `FxDecoder` on Polygon serve the
bridge. Both are in `src/modules/fx/`.

> The figures on this page are the ones the fork tests in `test/integration/Fx.t.sol` observe at
> their pinned blocks (Ethereum block 26,444,000 and Polygon block 97,549,000). The contracts on
> both forks are Polygon's own, but its validators run off chain, and
> `test/utils/PolygonRelayer.sol` stands in for them. The gas a message runs with is set by
> Polygon's governance, so read the figures as a snapshot.

## Message Flow

![Polygon Fx message flow](assets/polygon-fx.svg)

**Sending.** `FxEncoder.encode` checks the message's value and size, then returns one bridge call:
`FxRoot.sendMessageToChild(target, data)` with no value. The `SenderHub` makes that call, so it is
the sender the `FxRoot` records.

| Argument | Value               |
| -------- | ------------------- |
| `target` | `receiverHub`       |
| `data`   | `multichainMessage` |

**In transit.** The `FxRoot` hands `abi.encode(msg.sender, target, data)` to the `StateSender`,
which logs it under the next state id as a state sync for the `FxChild`. Polygon's validators pick
up the log and commit it on Polygon by calling `StateReceiver.commitState` as the system address.
The `StateReceiver`, at `0x1001`, calls `FxChild.onStateReceive` with a fixed amount of gas, and
the `FxChild` calls `processMessageFromRoot(stateId, rootMessageSender, data)` on the
`ReceiverHub`.

**Receiving.** The `ReceiverHub` has no `processMessageFromRoot` function. Its fallback passes the
call to the decoder registered under the `processMessageFromRoot` selector, `0x9a7c4b71`. The
`FxDecoder` runs the checks below in order, then returns `data`, the message the `SenderHub` sent.
The `ReceiverHub` decodes it and makes each call in order, and the whole message reverts with
`CallFail` if one fails.

| Check                                               | Error                                 |
| --------------------------------------------------- | ------------------------------------- |
| `decode` was called by the `ReceiverHub`            | `CallerNotReceiverHub`                |
| The `ReceiverHub` was called by the `FxChild`       | `InvalidReceiverHubCaller`            |
| The calldata's selector is `processMessageFromRoot` | `CalldataTooShort`, `InvalidSelector` |
| `rootMessageSender` is the `SenderHub`              | `NotFromSenderHub`                    |

## Bridge Abstraction

How Polygon Fx handles each item in [Bridge Details](./bridge-details.md), and what the module does
about it. The sections below add only what the table cannot hold.

| Topic              | Polygon Fx                                            | Module                                           |
| ------------------ | ----------------------------------------------------- | ------------------------------------------------ |
| Encoding Mechanism | `sendMessageToChild` in, `processMessageFromRoot` out | Encoder wraps the message, decoder unwraps it    |
| Size limits        | `30_000` bytes, `128` of them overhead                | Encoder reverts with `StateSyncTooLarge`         |
| Authentication     | `FxChild` calls, message names its sender             | Decoder checks caller and sender                 |
| Routing            | Intrinsic, an `FxRoot` reaches one chain              | Encoder ignores the chain ID                     |
| Fees               | None, Polygon grants `160_000` gas                    | Nothing to quote, the call value is zero         |
| Value              | Not carried                                           | Encoder reverts with `InvalidCallValue`          |
| Sequencing         | First attempts in order, replays in any               | Not enforced                                     |
| Replay Protection  | Yes, on state id                                      | Decoder holds no state                           |
| Expiry             | Never                                                 | `ReceiverHub` skips the calls after the deadline |
| Retries            | Failed hash in `StateReceiver`                        | Outside the module                               |

### Encoding Mechanism

The `FxChild` calls `processMessageFromRoot` on its receiver, so the message arrives with an
intrinsic selector and the module defines no `fxCall()` wrapper.

### Size limits

| Part                                                                   |    Bytes |
| ---------------------------------------------------------------------- | -------: |
| Header (the `FxRoot`'s caller, the target, an offset, a length)        |    `128` |
| ABI encoding of a `MultichainMessage` of one call, before its calldata |    `352` |
| Most calldata a single call can carry, padded to 32 byte words         | `29_504` |
| Largest state sync the encoder sends, sizes being whole words          | `29_984` |
| State sync limit                                                       | `30_000` |

Neither the `FxRoot` nor the `StateSender` checks the size of a message. Polygon's validators do:
a state sync over `30_000` bytes is committed with empty data, which the `FxChild` cannot decode.
What is recorded as failed is the empty state sync, so no replay can recover the action. The
encoder reverts with `StateSyncTooLarge` instead, which reverts the whole `sendMultichainActions`
batch.

> Note: The limit is applied off chain. The fork tests model it in `PolygonRelayer`, they do not
> observe it.

### Authentication

Anyone can send a message to the `ReceiverHub` through the `FxRoot`, so delivery by the `FxChild`
proves nothing about the origin. The sender check does. The `FxRoot` records its caller without
aliasing it, contract or not, and the `FxChild` passes it on as `rootMessageSender`.

The decoder checks no source chain. At the pinned blocks the `FxChild` accepts calls only from the
`StateReceiver`, and the `StateSender` accepts state syncs for the `FxChild` only from the `FxRoot`.

> Note: The module trusts the `FxChild` and Polygon's validators, who decide which state syncs the
> `StateReceiver` commits and with what data.

### Routing

An `FxRoot` reaches one chain, Polygon (chain ID `137`) for the one in the fork tests. The encoder
does not read the action's chain ID, so the `SenderHub` must route only that chain ID to this
encoder.

### Fees

The bridge charges no fee. `sendMessageToChild` takes no Ether, so the bridge call has no value and
the `Timelock` sends none with `sendMultichainActions`. Nothing is prepaid for Polygon, and there
is no quote that could go stale.

On Polygon the first attempt is made by the validators, as the only caller `commitState` accepts,
and the `StateReceiver` decides its gas. It reads the amount from an oracle Polygon governs, the
same for every receiver, and caps it at `5_000_000`. At the pinned block the oracle reports
`160_000`. Neither the `FxRoot` nor the encoder has a say in it.

The `FxChild`, the `ReceiverHub` and the decoder spend about `30_500` of that on an action of one
small call. The `FxChild` also logs every message in full before it calls the `ReceiverHub`, so the
share grows with the size of the action. The table gives the gas `onStateReceive` uses in the
tests' traces, in the replay where the first attempt fails.

| Action in the fork tests                                     | Gas it needs | First attempt   |
| ------------------------------------------------------------ | -----------: | --------------- |
| `PoolManager.setProtocolFeeController`                       |     `39_648` | Succeeds        |
| One call that uses `96_092` gas                              |    `126_605` | Succeeds        |
| Three calls that use `148_876` gas between them              |    `189_432` | Runs out of gas |
| One call to an empty account with `29_504` bytes of calldata |    `495_042` | Runs out of gas |

> Note: An action that needs more than `160_000` gas is accepted on L1 and fails on Polygon with
> none of its calls made. It executes only when someone [replays](#retries) it. Size an action with
> [Gas Estimation](./gas-estimation.md), or plan for the replay.

### Sequencing, Replay Protection and Expiry

- **Sequencing.** The `StateSender` numbers state syncs and the `StateReceiver` commits them in that
  order, so two actions for Polygon are first attempted in the order they were sent. A failed one
  does not hold up those after it and can be replayed at any time, so a later action may execute
  first. Calls that depend on each other belong in one action, where they run in order and
  atomically. If the `ReceiverHub` has made the calls of a message sent in a later block, an earlier
  message that arrives after it makes no calls. The hub logs it `Stale` and succeeds, so the bridge
  closes the message. See [Reverts and dispositions](./receiver-hub.md#reverts-and-dispositions).
- **Replay.** A state sync is committed once, under its own id, and a failed one can be replayed
  only until a replay succeeds. Two identical actions in one batch are two state syncs, and both
  execute.
- **Expiry.** A failed state sync stays replayable until a replay succeeds. After the message's
  `deadline`, a replay succeeds without making the calls.

### Retries

`commitState` does not revert when the `ReceiverHub` reverts. The `StateReceiver` logs
`StateCommitted(stateId, false)` and stores `keccak256(abi.encode(fxChild, data))` under the state
id in `failedStateSyncHashes`. Anyone can retry by calling
`StateReceiver.replayFailedStateSyncWithData(stateId, fxChild, data)`, with the state sync's data
as the `StateSender` logged it on L1.

| Cause                                    | Retry                                   |
| ---------------------------------------- | --------------------------------------- |
| A call in the action reverts             | Replay once the call can succeed        |
| The action needs more than `160_000` gas | Replay with enough gas                  |
| The message is not from the `SenderHub`  | None, the decoder rejects it every time |

- A replay runs on the gas of whoever sends it, which the `StateReceiver` does not cap.
- A replay that fails reverts with the `ReceiverHub`'s revert data, and the state sync stays
  replayable.
- The first attempt drops that revert data. `StateCommitted` says only that it failed, so
  simulating a replay is the way to see why.
- A replay with data other than what was committed reverts with `!data`. Once a replay has
  succeeded, another reverts with `!found`.
- The encoder has no gas parameter to set and no `estimateGas`. See
  [Gas Estimation](./gas-estimation.md) for sizing an action against the gas Polygon grants.

## Failure Cases

**Sending.** Each of these reverts the whole `sendMultichainActions` batch.

- The chain has no `ReceiverHub` set on the `SenderHub` (`ReceiverHubNotSet`).
- A call carries value (`InvalidCallValue`).
- The state sync would be over `30_000` bytes (`StateSyncTooLarge`).

**Receiving.** Each of these leaves the state sync in `failedStateSyncHashes`, open to
[retry](#retries), unless it says otherwise.

- A call in the action reverts (`CallFail`).
- The action needs more than `160_000` gas.
- The message is not from the `SenderHub`. No replay can succeed.

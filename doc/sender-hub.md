# Sender Hub

The `SenderHub` is the single entry point on Ethereum. Its owner (governance) hands it a list of
multichain actions, and it turns each one into bridge calls and makes them. It knows nothing about
any particular bridge. That knowledge is in the `Encoder` modules.

## Configuration

The owner sets two addresses per target chain ID.

| Mapping        | Setter           | Holds                                              |
| -------------- | ---------------- | -------------------------------------------------- |
| `encoders`     | `setEncoder`     | The `Encoder` for the bridge that serves the chain |
| `receiverHubs` | `setReceiverHub` | The `ReceiverHub` on the chain                     |

Each chain ID has one encoder, so changing a chain's bridge means pointing it at a different one.

The `messageTimeout` is the shortest time a message stays executable after it is sent. It applies to
every chain. The deployer sets `MIN_MESSAGE_TIMEOUT` and the first `messageTimeout` as the
constructor's arguments, and the owner changes `messageTimeout` with `setMessageTimeout`. A change
applies only to messages sent after it, since the hub sets each message's `deadline` when it sends
the message.

`setMessageTimeout` and the constructor revert with `InvalidMessageTimeout` if the timeout is below
`MIN_MESSAGE_TIMEOUT` or above 365 days. The constructor also reverts with
`InvalidMinMessageTimeout` if `MIN_MESSAGE_TIMEOUT` is zero. The minimum stops the owner from
setting a timeout so short that messages expire before the bridges deliver them. The maximum keeps
`messageLifetimeZeroAt` small enough to fit in a `uint48`.

### How the hub sets each deadline

A message's deadline is normally its send time plus `messageTimeout`. An increase in the timeout
takes effect at once.

A decrease takes effect gradually. Otherwise, a message sent just after a decrease could get an
earlier deadline than one sent just before it. Deadlines must never go backward, since the
`ReceiverHub` uses deadlines to tell which of two messages was sent later. See
[Reverts and dispositions](./receiver-hub.md#reverts-and-dispositions).

After a `messageTimeout` decrease, message lifetimes shrink by 3/4 of a second for each second that
passes, until they reach the new timeout. A decrease of N days takes 4N/3 days to take full effect,
and no message gets less than the new timeout. For example, if the owner decreases the timeout from
30 days to 14 days on day 0:

| Sent on | Deadline | Lifetime  |
| ------- | -------- | --------- |
| Day 0   | Day 30   | 30 days   |
| Day 4   | Day 31   | 27 days   |
| Day 8   | Day 32   | 24 days   |
| Day 16  | Day 34   | 18 days   |
| Day 20  | Day 35   | 15 days   |
| Day 24  | Day 38   | 14 days   |

From day 21 and 8 hours on, every message gets a 14 day timeout.

`deadlineAt(sendTime)` returns the deadline of a message sent at `sendTime`. A proposal author can
call it with the time a proposal will execute. The answer is right as long as the owner does not
change the timeout before then.

`deadlineAt` returns the later of two values:

- `sendTime + messageTimeout`
- `(sendTime + 3 * messageLifetimeZeroAt) / 4`

The second value is the gradual one. It rises a quarter of a second for each second of send time.
When the owner changes the timeout, the hub sets `messageLifetimeZeroAt` so that, at that moment,
the second value equals the deadline a message would have gotten before the change. In the example
above, `messageLifetimeZeroAt` is day 40. Once the first value catches up, it is the later one.

Edge cases:

- A change made while an earlier decrease is still taking effect starts from the current lifetime,
  not the old timeout. So an increase during a decrease takes effect only once lifetimes have shrunk
  to the new timeout.
- Sends in the same block get the same deadline, unless the owner increases the timeout between
  them. Ethereum blocks are 12 seconds apart, so each block's deadline is later than the one before.

### Where the hub stores the timeout

`owner`, `messageTimeout` and `messageLifetimeZeroAt` fit in one storage slot: 20 bytes for `owner`
and 6 bytes for each `uint48`. `sendMultichainActions` already reads that slot to check the owner,
so reading the timeout values costs almost nothing. `SenderHub` declares the two values before its
mappings, so the compiler puts them in that slot. A `uint48` timestamp lasts about 8.9 million
years.

## Sending

`sendMultichainActions(actions)` is owner-only and payable. For each action it:

1. Looks up the encoder for `action.chainId`, and reverts with `EncoderNotSet` if there is none.
2. Looks up `receiverHubs[chainId]`, and reverts with `ReceiverHubNotSet` if there is none.
3. Encodes the action's calls once as a `MultichainMessage` bound to `chainId` and
   `receiverHubs[chainId]`, with `deadline` set to `deadlineAt(block.timestamp)`, and sums their
   values.
4. Calls `encoder.encode(chainId, receiverHubs[chainId], value, multichainMessage)`, which returns a
   list of `Call`s (`target`, `value`, `data`) addressed to the bridge. Encoders carry the message
   without reading the calls.
5. Makes each call with its value, and reverts with `CallFail(bridge, revertData)` if one fails.
6. Emits `MultichainMessageSent(chainId, bridge, messageHash, encoder)` for each call made, where
   `messageHash` is `keccak256` of the encoded `MultichainMessage`.

The hub makes the bridge calls itself instead of leaving them to the encoder, so the sender every
bridge records is the `SenderHub`. That is the address the decoders on the remote chains check.

The `deadline` also serves as a nonce. Two actions with the same chain ID and calls get different
deadlines, and so different message hashes, unless they are sent in the same block, such as in one
`sendMultichainActions` call. Identical actions sent in the same block share a message hash.

## Withdrawing

Bridge fees and call values are paid from the Ether sent with `sendMultichainActions`. The hub does
not compare `msg.value` to what the calls spend, so any excess stays in the hub, where a later send
can spend it.

`withdraw()` is owner-only and sends the hub's whole Ether balance to the owner. It reverts with
`WithdrawFail` if the owner does not accept the Ether. A proposal can call it straight after
`sendMultichainActions` to take back the excess in the same transaction.

Withdrawing does not affect retries. Every bridge retries a failed message on the target chain,
with Ether that left the hub when the message was sent. An action that failed to send from L1
reverted with its Ether, and is sent again with its own.

## Notes

- The batch is atomic. One failed encode or bridge call reverts every action in it.
- The hub checks that a `ReceiverHub` is set, because every message is bound to one. A message
  bound to the zero address could never run, and a Wormhole message would still be published and
  its fee paid.
- The hub has no `receive` function, so it takes Ether only through `sendMultichainActions`.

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

The `messageTimeout` is the time a message stays executable after it is sent. It applies to every
chain. The deployer sets `MIN_MESSAGE_TIMEOUT` and the first `messageTimeout` as the constructor's
arguments, and the owner changes `messageTimeout` with `setMessageTimeout`. A change applies only to
messages sent after it, since the hub sets each message's `deadline` when it sends the message.

`setMessageTimeout` and the constructor revert with `InvalidMessageTimeout` if the timeout is below
`MIN_MESSAGE_TIMEOUT` or above 365 days, and the constructor reverts with `InvalidMinMessageTimeout`
if `MIN_MESSAGE_TIMEOUT` is zero. The minimum keeps the owner from setting a timeout so short that
messages expire before the bridges deliver them. The maximum keeps
`block.timestamp + messageTimeout` from overflowing, which would make every send revert.

## Sending

`sendMultichainActions(actions)` is owner-only and payable. For each action it:

1. Looks up the encoder for `action.chainId`, and reverts with `EncoderNotSet` if there is none.
2. Looks up `receiverHubs[chainId]`, and reverts with `ReceiverHubNotSet` if there is none.
3. Encodes the action once as a [multichain message](./modules.md#interface), which adds a
   `messageId`, `receiverHubs[chainId]` and a `deadline` of `block.timestamp + messageTimeout` to
   it, and sums the values of its calls.
4. Calls `encoder.encode(chainId, receiverHubs[chainId], value, multichainMessage)`, which returns a
   list of `Call`s (`target`, `value`, `data`) addressed to the bridge. Encoders carry the message
   without reading the calls.
5. Makes each call with its value, and reverts with `CallFail(bridge, revertData)` if one fails.
6. Emits `MultichainMessageSent(chainId, bridge, messageHash, encoder)` for each call made, where
   `messageHash` is `keccak256` of the encoded multichain message.

The hub makes the bridge calls itself instead of leaving them to the encoder, so the sender every
bridge records is the `SenderHub`. That is the address the decoders on the remote chains check.

Every message a hub sends has a different `messageHash`, even if two messages carry the same calls
to the same chain in the same block. The `ReceiverHub` relies on this to make the calls of each
message at most once. The `messageId` makes the hash unique. The hub takes it from `nextMessageId`,
which starts at zero and which the hub increases by one for each message, whatever its chain.

A replacement `SenderHub` starts again at message ID zero. One of its messages shares a hash with a
message of the hub it replaced only if both have the same `messageId`, `ReceiverHub`, chain and
calls, and the same `deadline` to the second. The `ReceiverHub` would then make those calls once,
not twice.

A message has one `messageId` and one `messageHash` however many bridge calls send it. The
`messageId` does not order messages: the `ReceiverHub` makes their calls in whatever order the
messages arrive.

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

# Receiver Hub

The `ReceiverHub` is the single entry point on each target chain. It takes whatever a bridge or
relayer delivers, has a `Decoder` module turn it back into the `MultichainMessage` the `SenderHub`
sent, and makes the message's calls as the owner of the Uniswap protocol on that chain. It knows
nothing about any particular bridge. That knowledge is in the `Decoder` modules.

## Configuration

The owner sets two mappings. The owner is the deployer until it calls `transferOwnership`.

| Mapping             | Setter                 | Holds                                           |
| ------------------- | ---------------------- | ----------------------------------------------- |
| `decoders`          | `setDecoder`           | The `Decoder` for a function selector           |
| `supportsInterface` | `setSupportsInterface` | Whether the hub reports an ERC-165 interface ID |

Each selector has one decoder, and setting it to the zero address unsets the selector. Each bridge
delivers under its own selector, so a chain served by more than one bridge has one decoder per
bridge.

| Bridge                                | Selector     | Function                                        |
| ------------------------------------- | ------------ | ----------------------------------------------- |
| [CCIP](./ccip.md)                     | `0x85572ffb` | `ccipReceive(Any2EVMMessage)`                   |
| [Wormhole](./wormhole.md)             | `0x310e5baa` | `wormholeCall(bytes)`                           |
| [Arbitrum Orbit](./arbitrum-orbit.md) | `0x33e52535` | `arbitrumCall(bytes)`                           |
| [OP Stack](./op-stack.md)             | `0xfaf91e17` | `crossDomainMessengerCall(bytes)`               |
| [Polygon Fx](./polygon-fx.md)         | `0x9a7c4b71` | `processMessageFromRoot(uint256,address,bytes)` |

`supportsInterface` is for bridges that ask the receiver, through ERC-165, whether it accepts their
messages. The constructor declares `0x01ffc9a7` (ERC-165), and every other interface ID is
unsupported until the owner sets it. Only CCIP asks, and it also needs `0x85572ffb`
(`IAny2EVMMessageReceiver`).

## Receiving

The hub has no function for any bridge. Every message arrives at its `fallback`, which is payable
and open to any caller. For each message it:

1. Looks up the decoder for `msg.sig`, and reverts with `NoDecoderForSelector(selector)` if there is
   none.
2. Calls `decoder.decode(msg.sender, msg.data)`, which checks the message and returns the
   encoded `MultichainMessage`, whose `calls` are a list of `Call`s (`target`, `value`, `data`),
   and `ready`, whether the hub should make the calls now.
3. Reverts with `NotToThisChain(chainId)` unless the message's `chainId` is `block.chainid`, then
   with `NotToReceiverHub(receiverHub)` unless its `receiverHub` is this hub.
4. Records the message's `deadline` as `latestCallsMadeDeadline`, then makes each call in order
   with its value, and reverts with `CallFail(target, revertData)` if one fails. It skips this step
   if `block.timestamp` is past the message's `deadline`, if the `deadline` is earlier than
   `latestCallsMadeDeadline`, or if `ready` is false.
5. Emits `MultichainMessageReceived(selector, messageHash, disposition, caller, decoder)` once,
   where `messageHash` is `keccak256` of the encoded `MultichainMessage` and `disposition` says
   whether the hub made the calls. See [Reverts and dispositions](#reverts-and-dispositions).

The hub dispatches on the selector and not on the caller, because some bridges let anyone relay a
message. It hands the caller and the full calldata to the decoder, and the decoder decides what
proves the message came from the `SenderHub`. See
[Authentication](./bridge-details.md#authentication).

The hub itself checks where the message is going, whether it is past its deadline, and whether a
newer message has run. The `SenderHub` binds each message to a chain and a `ReceiverHub`, and the
hub reverts on a message bound to any other. This stops a Wormhole message, which anyone can relay
to any chain, from running on the wrong chain. It also stops a message sent to a replaced hub from
running on its replacement. The hub checks the chain first, since the same address on another chain
can be a different contract.

The hub makes the calls itself instead of leaving them to the decoder, so the caller every target
sees is the `ReceiverHub`. That is the address that must hold the roles governance uses on the
chain.

## Reverts and dispositions

The hub reverts when it should not act on a delivery, or when acting on it failed:

- No decoder is set for the selector (`NoDecoderForSelector`), or the decoder rejects the message
  or cannot decode it.
- The message is bound to another chain or another `ReceiverHub` (`NotToThisChain`,
  `NotToReceiverHub`). Reverting keeps anyone from relaying a Wormhole message to another chain or
  hub and making that hub log a receipt.
- A call fails (`CallFail`). Reverting lets the bridge record the message as failed, so it can be
  retried. See [Retries](./bridge-details.md#retries).

The hub succeeds without making the calls when the message is authentic and bound to this hub but
past its `deadline`. A revert would leave any Ether the message carries in the bridge, and every
retry would fail the same way: the OP Stack's `L2CrossDomainMessenger` would hold it for good, and
an Arbitrum ticket's escrow until the ticket expires. Succeeding moves the Ether to the hub and
closes the message. The hub checks the destination before the deadline, so an expired message
relayed to the wrong chain or hub still reverts.

The hub also succeeds without making the calls when a message is stale: its `deadline` is earlier
than `latestCallsMadeDeadline`, the deadline of the last message whose calls the hub made. A message
sent in a later block always has a later deadline, so a stale message was sent before one that has
already run. Running it could undo a newer decision with an older one. As with an expired message,
succeeding closes the message and leaves its Ether on the hub.

Actions sent in one `sendMultichainActions` call share a deadline, so they never make each other
stale. Messages from different proposals can. On a bridge where anyone can relay, a relayer can
deliver the newer message first, and the older one becomes stale. Governance then has to send the
older message's calls again.

The check does not cover two cases:

- If one of a message's calls delivers a newer message to the hub, the newer message runs in the
  middle, and the older message's remaining calls run after it.
- A replacement `SenderHub` sets its own deadlines, which can be earlier than the old hub's. Old and
  new messages can then run in the wrong order, or new ones can be stale. To avoid this, deploy the
  replacement with a timeout at least as long as the old hub's current lifetime,
  `deadlineAt(block.timestamp) - block.timestamp`, then decrease it.

The hub also succeeds without making the calls when the decoder returns `ready` false. The decoder
has accepted the message, but its calls wait for a later call to the hub. A revert would undo
whatever the decoder recorded about the delivery, such as a count of the bridges that have delivered
it. The hub checks for `Expired` first, then `Stale`, then `Pending`, so a message that can never
run logs `Expired` or `Stale`, whatever the decoder returns. See
[Pending messages](#pending-messages).

A successful message does not always mean the calls were made, so `MultichainMessageReceived`
carries a `disposition`:

| Disposition                 | The hub                                             |
| --------------------------- | --------------------------------------------------- |
| `CallsMade.selector`        | Made every call                                     |
| `bytes32(Expired.selector)` | Made no call, as the message was past its deadline  |
| `bytes32(Stale.selector)`   | Made no call, as a message sent later had run       |
| `bytes32(Pending.selector)` | Made no call, as the decoder returned `ready` false |

`CallsMade` is an event, and `Expired`, `Stale` and `Pending` are errors, all declared in
`IReceiverHub`, so the compiler derives each value and the ABI carries its name. The hub never logs
`CallsMade` on its own and never throws `Expired`, `Stale` or `Pending`.

## Pending messages

A decoder returns `ready` false when it accepts a message whose calls depend on something on this
chain that has not happened yet. None of the five bridge decoders does. It lets a decoder support:

- **M-of-N across bridges.** The decoder counts deliveries of the same message through different
  bridges and returns true on the M-th. In one variant, a message from a fast bridge runs only once
  a slower, more secure bridge delivers it too.
- **A delay or veto window.** The decoder records when the message arrived and returns false. Once
  the window has passed, anyone calls the hub again under a selector the decoder serves, and the
  decoder returns the stored message with true. A designated account on this chain could cancel
  the message during the window.
- **Ordering.** The decoder stores a message that arrives before the one it follows, and returns it
  with true once the earlier one has run.
- **Prerequisites.** The decoder waits for state on this chain, such as a deployment, before it
  returns the message with true.
- **A pause.** A designated account on this chain pauses execution, and the decoder returns the
  messages it accepted with true once the pause ends.

Each case needs a later call to the hub for the same message: another bridge's delivery, or a call
the decoder answers from its own storage. That call logs `Expired` if it comes after the message's
`deadline`, so a decoder's delay must end by that `deadline`, which the `SenderHub` set with
`deadlineAt` when it sent the message. It logs `Stale` if the hub has already made the calls of a
message sent in a later block. A decoder must return the whole message when it returns false, since
the hub checks the message's chain and `ReceiverHub` first, and must revert on a message it does not
accept.

## Ether

Call values are paid from the hub's Ether balance. That is the Ether delivered with the message,
which only Arbitrum Orbit and the OP Stack carry, plus anything the hub already holds. The hub does
not compare `msg.value` to what the calls spend. A call the balance cannot cover fails, and the
message reverts with `CallFail`. The Ether delivered with a message past its deadline stays in the
hub. So does the Ether delivered with a pending message, where the later call that makes the
message's calls can spend it.

The hub also has a `receive` function, so anyone can fund it with a plain transfer.

The `SenderHub` sends exactly the sum of a message's call values, so a message whose calls run on
its delivery never needs Ether the hub already holds. Governance takes that Ether out with
`withdraw(recipient)`, which sends the hub's whole balance to `recipient`. It is owner-only and
reverts with `WithdrawFail` if the recipient does not accept it. When the hub is its own owner,
governance calls it with an action whose call targets the hub. On a chain whose native asset is not
Ether, such as X Layer, `withdraw` sends that asset.

## Notes

- A message is atomic. One failed call, or a revert in the decoder, reverts all of it. What happens
  to a reverted message is up to the bridge, see [Retries](./bridge-details.md#retries).
- A decoder's revert passes through with the decoder's own error. Only a failed call is wrapped in
  `CallFail`.
- The hub's own functions take precedence over the `fallback`. A decoder set under the selector of
  `owner`, `transferOwnership`, `decoders`, `supportsInterface`, `setDecoder`,
  `setSupportsInterface` or `withdraw` is never reached.
- Calldata of one to three bytes is dispatched on those bytes padded with zeros. Empty calldata
  goes to `receive` and never reaches a decoder.
- `setDecoder` does not check that the decoder is a contract. A message under a selector whose
  decoder has no code reverts with no data.
- The setters are owner-only and every decoded call comes from the hub, so a bridged action can
  change the hub's configuration only if the hub is its own owner.
- The hub has no reentrancy guard. A target that calls back into the hub is dispatched like any
  other caller, and must pass the decoder's checks.

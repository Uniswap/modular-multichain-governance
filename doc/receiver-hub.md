# Receiver Hub

The `ReceiverHub` is the single entry point on each target chain. It takes whatever a bridge or
relayer delivers, has a `Decoder` module turn it back into the multichain message the `SenderHub`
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
   encoded multichain message, whose `action` holds the `chainId` and the `calls`, a list of
   `Call`s (`target`, `value`, `data`), and `ready`, whether the hub should make the calls now.
3. Reverts with `NotToThisChain(chainId)` unless the action's `chainId` is `block.chainid`, then
   with `NotToReceiverHub(receiverHub)` unless the message's `receiverHub` is this hub.
4. Makes each call in order with its value, and reverts with `CallFail(target, revertData)` if one
   fails. It skips this step if it has already made the message's calls, if `block.timestamp` is
   past the message's `deadline`, or if `ready` is false.
5. Emits `MultichainMessageReceived(selector, messageHash, disposition, caller, decoder)` once,
   where `messageHash` is `keccak256` of the encoded multichain message and `disposition` says
   whether the hub made the calls. See [Reverts and dispositions](#reverts-and-dispositions).

The hub dispatches on the selector and not on the caller, because some bridges let anyone relay a
message. It hands the caller and the full calldata to the decoder, and the decoder decides what
proves the message came from the `SenderHub`. See
[Authentication](./bridge-details.md#authentication).

The hub itself checks where the message is going, whether it has already made the message's calls,
and whether the message is past its deadline. The `SenderHub` binds each message to a
chain and a `ReceiverHub`, and the hub reverts on a message bound to any other. This stops a
Wormhole message, which anyone can relay to any chain, from running on the wrong chain. It also
stops a message sent to a replaced hub from running on its replacement. The hub checks the chain
first, since the same address on another chain can be a different contract.

The hub makes the calls itself instead of leaving them to the decoder, so the caller every target
sees is the `ReceiverHub`. That is the address that must hold the roles governance uses on the
chain.

## Consumption

The hub makes the calls of each message at most once. Before it makes them, it sets
`consumed[messageHash]` to true, and it makes no call for a message that is already consumed. Every
message has a different hash, so consuming one message never stops the calls of another, even if
both carry the same calls or different `SenderHub`s sent them. See
[Sending](./sender-hub.md#sending).

Consumption does not depend on which bridge or decoder delivers the message:

- One message can be sent through several bridges, so that it runs if any one of them delivers it.
  The first delivery makes the calls, and the others make none.
- Replacing a decoder does not let anyone repeat the calls of a message that already ran.

Only making the calls consumes a message. If a call fails, the revert also undoes the consumption,
so the message can be retried. A `Pending` or `Expired` delivery does not consume the message.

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

The hub also succeeds without making the calls when the message is already consumed. A revert would
leave the second delivery open in its bridge, along with any Ether it carries. The hub checks
consumption before the deadline, so a consumed message logs `AlreadyConsumed` even after its
`deadline`. If one of a message's calls delivers the message again, the hub logs `AlreadyConsumed`
for that delivery before it logs `CallsMade` for the first.

The hub also succeeds without making the calls when the decoder returns `ready` false. The decoder
has accepted the message, but its calls wait for a later call to the hub. A revert would undo
whatever the decoder recorded about the delivery, such as a count of the bridges that have delivered
it. The hub checks consumption and the deadline before `ready`, so a consumed message logs
`AlreadyConsumed`, and one past its deadline logs `Expired`, whatever the decoder returns. See
[Pending messages](#pending-messages).

A successful message does not always mean the calls were made, so `MultichainMessageReceived`
carries a `disposition`:

| Disposition       | Value | The hub                                                  |
| ----------------- | ----: | -------------------------------------------------------- |
| `CallsMade`       |   `0` | Made every call                                          |
| `Expired`         |   `1` | Made no call, as the message was past its deadline       |
| `Pending`         |   `2` | Made no call, as the decoder returned `ready` false      |
| `AlreadyConsumed` |   `3` | Made no call, as the message was already consumed        |

`disposition` is the `IReceiverHub.Disposition` enum, an indexed topic that holds the value.

## Pending messages

A decoder returns `ready` false when it accepts a message whose calls depend on something on this
chain that has not happened yet. None of the five bridge decoders does. It lets a decoder support:

- **M-of-N across bridges.** The decoder counts deliveries of the same message through different
  bridges and returns true from the M-th on. The hub makes the calls on the M-th delivery and logs
  any later one as `AlreadyConsumed`. In one variant, a message from a fast bridge runs only once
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
`deadline`, so a decoder's delay must end by that `deadline`, which the `SenderHub` set from its
`messageTimeout` when it sent the message. A decoder must return the whole message when it returns
false, since the hub checks the message's chain and `ReceiverHub` first, and must revert on a
message it does not accept. It must return the bytes the `SenderHub` encoded unchanged, since the
hub consumes a message by the hash of those bytes.

## Ether

Call values are paid from the hub's Ether balance. That is the Ether delivered with the message,
which only Arbitrum Orbit and the OP Stack carry, plus anything the hub already holds. The hub does
not compare `msg.value` to what the calls spend. A call the balance cannot cover fails, and the
message reverts with `CallFail`. The Ether delivered with a message that is already consumed or past
its deadline stays in the hub. So does the Ether delivered with a pending message, where the later
call that makes the message's calls can spend it.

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
  `owner`, `transferOwnership`, `decoders`, `supportsInterface`, `consumed`, `setDecoder`,
  `setSupportsInterface` or `withdraw` is never reached.
- Calldata of one to three bytes is dispatched on those bytes padded with zeros. Empty calldata
  goes to `receive` and never reaches a decoder.
- `setDecoder` does not check that the decoder is a contract. A message under a selector whose
  decoder has no code reverts with no data.
- The setters are owner-only and every decoded call comes from the hub, so a bridged action can
  change the hub's configuration only if the hub is its own owner.
- The hub has no reentrancy guard. A target that calls back into the hub is dispatched like any
  other caller, and must pass the decoder's checks. It cannot repeat the calls of the message being
  received, which the hub consumed before making them.

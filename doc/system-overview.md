## Modular Multichain Governance

Governance, Uniswap in particular, authorizes actions by a token vote snapshotted and tallied on
Ethereum L1 (mainnet). Taking governance-authorized actions on Ethereum is trivial, but actions on
arbitrary EVM-based blockchains are complex and depend on architectures of the networks & bridges
connecting them to mainnet.

Modular Multichain Governance addresses this by abstracting the bridge details such that a list of
"multichain actions", each of which is a list of calls scoped to a chain id, is sent through a
`SenderHub` on mainnet to a `ReceiverHub` on each chain in the multichain actions list.

Internally, we abstract bridge details by defining an `Encoder` and `Decoder` for each bridge. The
`SenderHub` uses a unique `Encoder` for each bridge type. The `Encoder` takes the encoded
`MultichainMessage` for an action and returns a list of calls to make to bridge it to the remote
network. The `ReceiverHub`
uses a unique `Decoder` for each bridge type on the remote chain. The `Decoder` takes arbitrary
bridged data, validates it, and returns the original `MultichainMessage`, whose calls the
`ReceiverHub` then makes.

![Architecture](assets/modgov.svg)

## System Components

- [`SenderHub`](./sender-hub.md)
- [`ReceiverHub`](./receiver-hub.md)
- [`Encoder` & `Decoder` modules](./modules.md)

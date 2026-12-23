# Modules

A module is an `Encoder` on Ethereum and a `Decoder` on the target chain, one pair per bridge. The
modules hold everything that is specific to a bridge. The hubs know only the two interfaces below,
so a bridge is added or swapped with `setEncoder` and `setDecoder`.

| Bridge                                | Encoder                         | Decoder                         |
| ------------------------------------- | ------------------------------- | ------------------------------- |
| [CCIP](./ccip.md)                     | `CCIPEncoder`                   | `CCIPDecoder`                   |
| [Wormhole](./wormhole.md)             | `WormholeEncoder`               | `WormholeDecoder`               |
| [Arbitrum Orbit](./arbitrum-orbit.md) | `InboxEncoder`                  | `InboxDecoder`                  |
| [OP Stack](./op-stack.md)             | `L1CrossDomainMessengerEncoder` | `L1CrossDomainMessengerDecoder` |
| [Polygon Fx](./polygon-fx.md)         | `FxEncoder`                     | `FxDecoder`                     |

## Interface

```solidity
struct Call {
    address target;
    uint256 value;
    bytes data;
}

struct MultichainAction {
    uint256 chainId;
    Call[] calls;
}

interface IEncoder {
    function encode(
        uint256 chainId,
        address receiverHub,
        uint256 value,
        bytes calldata multichainMessage
    ) external returns (Call[] memory);
}

interface IDecoder {
    function decode(address caller, bytes calldata data)
        external
        returns (bytes memory multichainMessage, bool ready);
}
```

Both interfaces carry the multichain message as the bytes the `SenderHub` encoded:

```solidity
abi.encode(messageId, receiverHub, deadline, action)
```

| Field         | Type               | Holds                                                                    |
| ------------- | ------------------ | ------------------------------------------------------------------------ |
| `messageId`   | `uint256`          | A number the `SenderHub` gives the message, which no other message has    |
| `receiverHub` | `address`          | The `ReceiverHub` the message targets                                    |
| `deadline`    | `uint256`          | The last timestamp at which the `ReceiverHub` makes the calls            |
| `action`      | `MultichainAction` | The chain the message targets, and the calls for the `ReceiverHub` there |

|           | `encode`                                           | `decode`                                         |
| --------- | -------------------------------------------------- | ------------------------------------------------ |
| Called by | `SenderHub`, once per action                       | `ReceiverHub`, once per delivery                 |
| Takes     | The chain ID, its `ReceiverHub`, the calls' total value and the encoded message | The `ReceiverHub`'s caller and its full calldata |
| Returns   | Calls to the bridge, with the Ether each one needs                              | The encoded message the `SenderHub` sent, and whether the hub should make the calls now |
| Reverts   | When the bridge cannot carry the message                                        | When the message is not from the `SenderHub`     |

Both interfaces also declare the errors every module shares. Errors only one bridge needs are in
that module's own `CCIPError`, `WormholeError` or `FxError`.

## Principles

- **Modules return calls, hubs make them.** Bridges see the `SenderHub` as the sender, and targets
  see the `ReceiverHub` as the caller.
- **The decoder is the only authentication.** The `ReceiverHub` accepts any caller, and the decoder
  proves the message came from the `SenderHub` through the bridge.
- **One decoder per selector.** A bridge that forwards raw data gets a `<bridge>Call` selector from
  its module.
- **Actions use EIP-155 chain IDs.** Modules map them to the bridge's own routing.
- **Encoders price the message.** A bridge call's value covers fees, gas and the Ether the action
  carries.
- **Fail on Ethereum.** Encoders revert on what the bridge would drop or cannot carry.
- **Modules keep no record of messages.** The `ReceiverHub` records which messages it has consumed.
- **One action is one message.** Its calls run in order and atomically. Ordering between messages
  and retries are left to the bridge.
- **Decoders are immutable.** Encoders have an owner only where routing or gas needs setting.

See [Bridge Details](./bridge-details.md) for how the bridges differ on each of these, and each
module's page for how it handles them.

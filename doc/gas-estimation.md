## Gas Estimation

Gas needed to execute each governance-gated function on the Uniswap contracts that governance
owns, for sizing the gas a `ReceiverHub` (or the Timelock on Ethereum) needs for a set of calls.

> Measured 2026-11-25 on a fork of each chain's head (forge 1.8.6), calling from the current
> holder of the gate. Contract addresses are the ones in govkit's `Uniswap.sol`. Ownership and
> stored state can change, so read the figures as a snapshot.

`script/GasEstimation.s.sol` measures every figure again, once with the slots a call writes empty
and once with them set, and fails if a call uses more than is stated here. Run it once per chain:

```sh
forge script script/GasEstimation.s.sol --fork-url <rpc url>
```

### Reading the numbers

- **Gas** is the execution gas of the call against cold state, before refunds. It excludes the
  21,000 base cost and calldata of a transaction.
- Each figure is the worst case across the standard EVM chains measured, with the write going to
  an empty slot where that is possible, rounded up to the next 100. A second figure in brackets
  is for the case named there.
- Budget for a batch: the sum of its calls, plus 2,600 per distinct target (cold account access),
  plus the hub and decoder's own cost, which is not measured here. A caller keeps 1/64 of its gas,
  so the limit has to sit above the sum.

### Who holds the gates

Every owner, fee setter and threshold setter role below is held by one address per chain.

| Holder                                   | Chains                                                         |
| ---------------------------------------- | -------------------------------------------------------------- |
| Timelock                                 | Ethereum                                                       |
| Timelock's L2 alias                      | Arbitrum, Robinhood, Unichain, Ink (V2 factory, PoolManager)   |
| `CrossChainAccount`                      | Base, Optimism, Celo, Soneium, World Chain, X Layer, Zora, Ink (V3 factory), Linea (own variant) |
| `UniswapWormholeMessageReceiver`         | Avalanche, BNB, MegaETH, Monad, Tempo                          |
| `EthereumProxy` (FxReceiver)             | Polygon                                                        |

Two gates sit behind another contract on some chains:

- `UniswapV3Factory.owner` is the `V3OpenFeeAdapter` on Ethereum, Arbitrum, Base, BNB, Celo,
  Optimism, Polygon, Robinhood, Soneium, World Chain, X Layer and Zora. Governance reaches the
  factory through the adapter there, and the pool functions are not callable by governance.
- `PoolManager.protocolFeeController` is the `V4FeeAdapter` on Ethereum, Arbitrum, Base, BNB,
  Optimism, Polygon and Robinhood. It is unset on the other chains.

Blast and Rootstock were not reachable and are not covered.

### Protocol

| Contract           | Function                    | Gate                    | Gas     |
| ------------------ | --------------------------- | ----------------------- | ------- |
| `UniswapV2Factory` | `setFeeTo`                  | `feeToSetter`           | 24,600  |
|                    | `setFeeToSetter`            | `feeToSetter`           | 5,500   |
| `UniswapV3Factory` | `setOwner`                  | `owner`                 | 7,100   |
|                    | `enableFeeAmount`           | `owner`                 | 26,500  |
| `UniswapV3Pool`    | `setFeeProtocol`            | factory `owner`         | 13,500  |
|                    | `collectProtocol`           | factory `owner`         | 97,400 (USDC/WETH, varies by token) |
| `PoolManager`      | `setProtocolFeeController`  | `owner`                 | 25,800 (8,700 if one is set) |
|                    | `transferOwnership`         | `owner`                 | 7,500   |
|                    | `setProtocolFee`            | `protocolFeeController` | 9,900   |
|                    | `collectProtocolFees`       | `protocolFeeController` | 42,700 native (17,700 if the recipient account exists), 41,200 WETH, 51,900 USDC |

The pool and fee controller rows were measured on Ethereum only.

### Protocol fees

| Contract           | Function                    | Gate              | Gas     |
| ------------------ | --------------------------- | ----------------- | ------- |
| `V3OpenFeeAdapter` | `enableFeeAmount`           | `owner`           | 46,600  |
|                    | `setFactoryOwner`           | `owner`           | 12,500  |
|                    | `setFeeSetter`              | `owner`           | 9,200   |
|                    | `transferOwnership`         | `owner`           | 7,200   |
|                    | `setDefaultFee`             | `feeSetter`       | 7,100   |
|                    | `setFeeTierDefault`         | `feeSetter`       | 32,200  |
|                    | `setDefaultFeeByFeeTier`    | `feeSetter`       | 32,200  |
|                    | `setPoolOverride`           | `feeSetter`       | 26,800  |
|                    | `clearFeeTierDefault`       | `feeSetter`       | 8,800   |
|                    | `clearPoolOverride`         | `feeSetter`       | 8,800   |
| `V4FeeAdapter`     | `setPolicy`                 | `owner`           | 26,300 (9,200 if one is set) |
|                    | `setFeeSetter`              | `owner`           | 9,300   |
|                    | `transferOwnership`         | `owner`           | 7,100   |
|                    | `setPoolOverride`           | `feeSetter`       | 26,400  |
|                    | `clearPoolOverride`         | `feeSetter`       | 9,000   |
| `V4FeePolicy`      | `setFeeSetter`              | `owner`           | 26,300 (9,200 if one is set) |
|                    | `transferOwnership`         | `owner`           | 7,100   |
|                    | `setDefaultFee`             | `feeSetter`       | 6,900   |
|                    | `clearDefaultFee`           | `feeSetter`       | 6,500   |
|                    | `setHookedNativeMathFeeOn`  | `feeSetter`       | 6,600   |
|                    | `setHookFamily`             | `feeSetter`       | 26,300  |
|                    | `batchSetHookFamily`        | `feeSetter`       | 26,900 + 24,100 per extra item |
|                    | `setFamilyDefault`          | `feeSetter`       | 26,500  |
|                    | `clearFamilyDefault`        | `feeSetter`       | 9,200   |
|                    | `setPairClassFee`           | `feeSetter`       | 27,400  |
|                    | `batchSetPairClassFee`      | `feeSetter`       | 27,900 + 25,300 per extra item |
|                    | `clearPairClassFee`         | `feeSetter`       | 10,000  |
|                    | `batchClearPairClassFee`    | `feeSetter`       | 10,600 + 7,900 per extra item |
|                    | `setFlagRules`              | `feeSetter`       | 71,200 + 45,200 per extra rule (max 32) + 10,100 per rule stored |
|                    | `clearFlagRules`            | `feeSetter`       | 8,600 + 10,100 per rule stored |
|                    | `setFeeBuckets`             | `feeSetter`       | 49,800 + 23,900 per extra bucket (max 16) + 5,100 per bucket stored |
|                    | `clearFeeBuckets`           | `feeSetter`       | 8,600 + 5,100 per bucket stored |
| `TokenJar`         | `setReleaser`               | `owner`           | 24,700 (7,600 if one is set) |
|                    | `transferOwnership`         | `owner`           | 7,100   |
| Releaser           | `setThresholdSetter`        | `owner`           | 24,700 (7,600 if one is set) |
|                    | `transferOwnership`         | `owner`           | 7,100   |
|                    | `setThreshold`              | `thresholdSetter` | 24,600  |

"Releaser" is the Firepit on Ethereum and the bridged-resource or Wormhole releaser elsewhere,
the gated functions are the same. The per-item figures are taken from two sizes and assume linear
growth. `setFlagRules` and `setFeeBuckets` clear the stored list first, and the figure for a stored
item is an upper bound.

### Governance and UNI (Ethereum)

| Contract                         | Function                | Gate           | Gas    |
| -------------------------------- | ----------------------- | -------------- | ------ |
| `Timelock`                       | `setDelay`              | itself         | 6,500  |
|                                  | `setPendingAdmin`       | itself         | 23,600 |
| `GovernorBravo`                  | `_setVotingDelay`       | `admin`        | 14,400 |
|                                  | `_setVotingPeriod`      | `admin`        | 14,500 |
|                                  | `_setProposalThreshold` | `admin`        | 14,400 |
|                                  | `_setPendingAdmin`      | `admin`        | 31,700 |
|                                  | `_setImplementation`    | `admin`        | 9,300  |
| `UNI`                            | `setMinter`             | `minter`       | 7,400  |
|                                  | `mint`                  | `minter`       | 40,600 (87,900 if the recipient has delegated) |
| `UNIVesting`                     | `updateVestingAmount`   | `owner`        | 35,200 (18,100 if the amount is not zero) |
|                                  | `updateRecipient`       | `owner`        | 8,900  |
|                                  | `transferOwnership`     | `owner`        | 7,000  |
| `ProxyAdmin` (V3 NFT descriptor) | `upgrade`               | `owner`        | 16,800 |
|                                  | `changeProxyAdmin`      | `owner`        | 12,500 |
|                                  | `transferOwnership`     | `owner`        | 7,400  |

### Bridge periphery

Governance's own contracts on the existing bridge paths.

| Contract                         | Function                | Gate                                         | Gas     |
| -------------------------------- | ----------------------- | -------------------------------------------- | ------- |
| `UniswapWormholeMessageSender`   | `sendMessage`           | `owner` (Timelock)                           | 44,200 + 7,100 per extra call |
|                                  | `setOwner`              | `owner` (Timelock)                           | 5,800   |
| `CrossChainAccount`              | `forward`               | L2 messenger, with the Timelock as L1 sender | 11,700 to 16,400 + the call |
| `EthereumProxy` (FxReceiver)     | `processMessageFromRoot`| FxChild, with the Timelock as root sender    | 6,600 + the calls |
| `UniswapWormholeMessageReceiver` | `receiveMessage`        | Anyone, with a message signed for the sender | 176,700 + the calls |
| `NttManager`                     | `setPeer`               | `owner`                                      | 59,800  |
|                                  | `setOutboundLimit`      | `owner`                                      | 12,000  |
|                                  | `setInboundLimit`       | `owner`                                      | 12,200  |
|                                  | `setThreshold`          | `owner`                                      | 14,000  |
|                                  | `pause`                 | `owner`                                      | 16,100  |
|                                  | `unpause`               | `owner`                                      | 13,700  |
|                                  | `transferPauserCapability` | `owner`                                   | 31,600  |
|                                  | `transferOwnership`     | `owner`                                      | 34,300  |
| `WormholeTransceiver`            | `setWormholePeer`       | `owner`                                      | 56,300  |
| `SyntheticNttUni`                | `setNtt`                | `owner`                                      | 8,800   |
|                                  | `transferOwnership`     | `owner`                                      | 7,200   |

- `receiveMessage` verifies 13 guardian signatures. The first message a receiver ever processes
  costs 17,000 more.
- The NTT contracts carry UNI between Ethereum, BNB and Polygon. `SyntheticNttUni` is on BNB and
  Polygon only. The managers run without rate limiting, so `setOutboundLimit` and
  `setInboundLimit` write nothing.

### Chains with different gas rules

The script runs each chain under forge's EVM for that chain. Two differ from the figures above.

- **Monad** charges more for cold access, 4,000 to 6,000 per storage slot touched: `setFeeTo`
  28,500, `setFeeToSetter` 11,400, `setOwner` 13,100, `enableFeeAmount` 38,400,
  `setProtocolFeeController` 29,700 (12,700 if one is set), `transferOwnership` 13,500.
- **Tempo** charges about 232,000 more to write a new storage slot: `setFeeTo` 256,800,
  `enableFeeAmount` 258,700, `setProtocolFeeController` 258,000. Calls that overwrite a slot
  match the tables.

A receiver's first `receiveMessage`, which no receiver on these two chains has processed yet,
costs 243,400 + the calls on Monad and 424,000 + the calls on Tempo. Later ones cost 226,400 +
the calls on Monad and match the table on Tempo.

MegaETH measured the same as the standard chains, this was not checked against its own storage
metering. On Arbitrum and Robinhood the figures are L2 execution gas, which is what a retryable
ticket's `gasLimit` buys.

### Not measured

- `upgrade` on the NTT contracts, and Linea's `CrossChainAccount` variant.
- `DecayingThresholdSetter.start`, which has no deployment in govkit.
- The legacy `V3FeeAdapter` on Ethereum, which the Timelock owns but which no longer owns the
  factory.

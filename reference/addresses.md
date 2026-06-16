# Production Contract Addresses

These are the live contract addresses for the **BDS DSV mainnet** deployment of the
Powerloom protocol. The protocol is now wound down (see the project notice), but the
contracts referenced here are immutable and remain readable on-chain.

> Always verify an address against a block explorer before relying on it. Addresses
> below are recorded for documentation and historical/audit purposes.

## Ethereum mainnet

| Contract | Address |
|----------|---------|
| POWER token (ERC-20) | Verify on a block explorer before use |

## Powerloom L2 (Arbitrum Nitro)

| Contract | Address |
|----------|---------|
| ProtocolState | `0x1d0e010Ff11b781CA1dE34BD25a0037203e25E2a` |
| DataMarket (BDS / Uniswap V3) | `0x26c44e5CcEB7Fe69Cffc933838CF40286b2dc01a` |
| ValidatorState ([source](../contracts/ValidatorState.sol)) | `0x85573B2CF313315364FB4332f8eabc55321F201A` |
| ValidatorPriorityAssigner / VPA ([source](../contracts/ValidatorPriorityAssigner.sol)) | Resolve on-chain via `ProtocolState.validatorPriorityAssigner()` |

## Gossipsub topic

- **Snapshot submissions prefix**: `/powerloom/dsv-mainnet-bds/snapshot-submissions`
  (full topics: `.../0` for discovery, `.../all` for submissions).

## Notes

- **Epoch**: On the BDS market, 1 epoch corresponds to 1 Ethereum mainnet block
  (~12s). Epoch IDs are sourced from `EpochReleased` on the data market.
- **Day boundaries**: Protocol "days" are delimited by `DayStartedEvent` emitted by
  the **DataMarket** contract (not `ProtocolState`). See
  [`../operations/validator-activity-and-rewards.md`](../operations/validator-activity-and-rewards.md).
- **`deploymentBlockNumber()`** on the DataMarket contract tracks Solidity
  `block.number` (parent-chain style on Arbitrum Nitro) and is **not** an
  `eth_getLogs` / `eth_blockNumber` L2 coordinate. Do not use it to seed log scans.

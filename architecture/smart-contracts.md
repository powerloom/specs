# Smart Contracts Architecture

**Purpose**: ProtocolState, DataMarket contracts, on-chain state.

---

## Overview

Powerloom uses two primary contract types plus the validator-coordination contracts:

1. **ProtocolState Contract**: Global protocol configuration, epoch management, validator coordination.
2. **DataMarket Contract**: Per-market configuration (epoch timing, slots, submission windows).
3. **ValidatorState / ValidatorPriorityAssigner (VPA)**: Validator node registry, signer authorization, and priority assignment. Solidity source: [`../contracts/`](../contracts/README.md).

---

## Production addresses

The live BDS DSV mainnet (Powerloom L2) addresses are listed in
[`../reference/addresses.md`](../reference/addresses.md). Always verify any address
against a block explorer before use; the VPA address is resolvable on-chain via
`ProtocolState.validatorPriorityAssigner()`.

---

## ProtocolState Contract

**Responsibilities**:

- Epoch lifecycle: `EpochReleased`, `DayStartedEvent`, `DailyTaskCompletedEvent`.
- Validator coordination: VPA address, priority assignment.
- Global protocol parameters.

**Key Functions** (conceptual):

- `releaseEpoch(dataMarket, epochId)`: Called when epoch is ready for release.
- `getPriorities(dataMarket, epochID)`: Returns validator priority mapping for on-chain submission.
- VPA contract address fetched via `getVPA()` or similar.

**Events**:

- `EpochReleased`: Snapshotter nodes listen for this to trigger snapshot computation.
- `DayStartedEvent`, `DailyTaskCompletedEvent`: Used for daily task gating (e.g., slot completion).

---

## DataMarket Contract

**Responsibilities**:

- Market-specific configuration.
- Total slots (e.g., 8192 for BDS).
- Submission window duration: `getDataMarketSubmissionWindowConfig(dataMarket)` → P1 window, PN window (e.g., 45s each).
- Legacy: `snapshotSubmissionWindow(dataMarket)` → 30s (original centralized sequencer window, repurposed when commit/reveal disabled).

---

## On-Chain Finalization

1. **VPA Client** checks `getPriorities(dataMarket, epochID)`.
2. Priority 1 validator submits first. Lower priorities wait for their windows.
3. **relayer-py** service receives HTTP POST with batch data.
4. relayer-py signs and submits transaction to ProtocolState/DataMarket contract.
5. Contract records finalized epoch, CID, and metadata.

---

## Epoch Definition (BDS)

- **1 epoch = 1 block** on Ethereum mainnet.
- Block time ~12 seconds.
- Epoch ID typically = block number or derived index.

---

## Configuration (Environment)

| Env Var | Description |
|---------|-------------|
| `PROTOCOL_STATE_CONTRACT` | ProtocolState address |
| `DATA_MARKET_CONTRACT` | DataMarket address (or `DATA_MARKET_IN_REQUEST` for dynamic) |
| `DATA_MARKET_ADDRESSES` | List for multi-market DSV nodes |

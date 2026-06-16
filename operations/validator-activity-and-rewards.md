# DSV Validator Activity & Rewards

**Purpose**: How DSV validator submission activity was measured on-chain and how
validator rewards were attributed and disbursed in production.

This document describes the operational tooling that ran against the live BDS DSV
mainnet (Powerloom L2, Arbitrum Nitro). It complements the architecture and consensus
specs by covering the **measurement and payout** side of the validator network.

Contract addresses are listed in [`../reference/addresses.md`](../reference/addresses.md).

---

## What is measured

The activity exporter reconstructs, from on-chain logs alone, **which validator signed
which batch submission on which protocol day**. It reads three log types and resolves
signers to validator node IDs:

| Source contract | Event / call | Use |
|-----------------|--------------|-----|
| DataMarket | `DayStartedEvent` | Day-boundary discovery (L2 `eth_getLogs`) |
| ValidatorPriorityAssigner (VPA) | `PrioritiesAssigned` | Epoch-level priority rotation per day |
| ProtocolState | `SnapshotBatchSubmitted` | Per-submission attribution (`from` = signer) |
| ProtocolState | `BatchSubmissionsCompleted` | Batch completion attribution (`from` = signer) |
| ValidatorState | `signerToNodeId(signer)` / `nodeIdToOwner(uint256)` | Map signer → node → owner |

**Day boundaries** are canonical from the **DataMarket** contract's `DayStartedEvent`,
not `ProtocolState`. Protocol days have irregular epoch counts (short genesis day,
`forceSkipEpoch` windows), so each day is defined by an inclusive L2 `block_start` /
`block_end` range derived from the day-start events.

> On Arbitrum Nitro, `DataMarket.deploymentBlockNumber()` follows Solidity
> `block.number` (parent-chain style) and is **not** the same coordinate as
> `eth_blockNumber` / `eth_getLogs`. Day-boundary scans start from L2 block `1` (or a
> seeded block near the previous window's end), never from `deploymentBlockNumber()`.

---

## On-chain field semantics

- **`signer_from`**: the address that sent the transaction
  (`eth_getTransaction.from`). For these flows it is the **authorized signer** for
  validator submissions, as enforced by `ValidatorPriorityAssigner.canValidatorSubmit`
  and `ValidatorState.signerToNodeId`.
- **`node_id`**: `signerToNodeId(signer)` on ValidatorState — links the signing key to
  a validator node for operator-level reporting. Multi-signer validators (see
  [`../vpa/multi-signer-integration.md`](../vpa/multi-signer-integration.md)) map
  several signers to one node.
- **`day_id`**: protocol data-market day, assigned by which inclusive L2 block range a
  transaction's block falls into.

**Out of scope**: snapshotter / slot daily rewards (`RewardsDistributedEvent` and the
`ProtocolState` slot accounting) are a separate on-chain path. This tooling covers
**DSV validator submission activity** only.

---

## Environment

| Variable | Description |
|----------|-------------|
| `POWERLOOM_RPC_URL` | **Required.** Archive-capable JSON-RPC for Powerloom L2 (Arbitrum Nitro). |
| `PROTOCOL_STATE_CONTRACT` | ProtocolState address (see reference/addresses.md). |
| `DATA_MARKET_CONTRACT` | DataMarket address. |
| `VALIDATOR_STATE_CONTRACT` | ValidatorState address; resolves `nodeIdToOwner(uint256)`. |
| `DISBURSER_PRIVATE_KEY` | Required by the disbursement tool (unless `--dry-run`). Hex private key of the funded payout signer. **Never logged.** |
| `CHAIN_ID` | Optional; compared to `eth_chainId` as a sanity check. |
| `DISCOVERY_FROM_BLOCK` | Optional L2 block to begin the `DayStartedEvent` scan (default `1`). |

> Provide secrets (`DISBURSER_PRIVATE_KEY`) only through environment variables or a
> secrets manager at runtime. Never commit them.

---

## Outputs

### Reward-attribution and audit artifacts

| File | Format | Contents |
|------|--------|----------|
| `addresses_resolved.json` | JSON | `chain_id`, resolved contract addresses, deployment block — for reproducibility. |
| `day_boundaries.json` | JSON | First L2 block per `dayId` and inclusive `block_start`/`block_end` per day. |
| `metrics_by_signer_day.csv` | CSV | **Main reward table.** One row per `(signer, day_id)`: `node_id`, `snapshot_batch_submitted`, `batch_submissions_completed`. |
| `metrics_summary.json` | JSON | Per-day VPA `PrioritiesAssigned` counts, unique signers, submission totals. |

### Raw event logs (one JSON object per line)

| File | Event |
|------|-------|
| `logs_priorities_assigned.jsonl` | VPA `PrioritiesAssigned` (epoch-level priority rotation; no signer). |
| `logs_snapshot_batch_submitted.jsonl` | ProtocolState `SnapshotBatchSubmitted` (`signer_from`, `batch_cid`). |
| `logs_batch_submissions_completed.jsonl` | ProtocolState `BatchSubmissionsCompleted` (`signer_from`). |

Long scans (millions of L2 blocks) are chunked, checkpointed (`export_state.json`),
and resumable (`--resume` / `--fresh`), with incremental fsync'd JSONL so memory stays
constant.

---

## From activity to payouts

The exporter produces **evidence and counts**, not a payout formula. Operators apply
their own policy on top:

1. **Start from `metrics_by_signer_day.csv`** — weight `snapshot_batch_submitted` and
   `batch_submissions_completed` per `node_id` / `signer`, per day or across the window.
2. **Use the JSONL logs for audits** — trace any row back to `tx_hash`, `block_number`,
   `day_id`; cross-check against `PrioritiesAssigned` for epoch-level VPA context.
3. **Sanity-check** `metrics_summary.json` totals against JSONL line counts, and verify
   observed signers against the known authorized signer set.

### Example payout policy

A reference policy splits a fixed daily pool evenly among the nodes active that
protocol day, then resolves each `node_id` to its on-chain owner via
`ValidatorState.nodeIdToOwner(uint256)`:

| Output | Contents |
|--------|----------|
| `validator_rewards.json` / `.csv` | `[{id, owner, daysActive, totalRewards}]` per node, owner resolved on-chain. |
| `daily_rewards.json` | `[{day, activeNodes, activeCount, rewardPerNode}]` per protocol day. |

This is an **example**, not the canonical formula — daily pool, weights, caps, and
inactive-day rules are all policy decisions made off-chain.

### Disbursement safety model

The one-off payout tool sends each owner their `totalRewards` as native currency on
Powerloom L2 from `DISBURSER_PRIVATE_KEY` (no distributor contract). Key safety
behaviors, useful as a template for any batch-payout script:

- **Pre-flight**: prints sender, balance, chain id, per-row `value_wei`, grand total,
  and gas budget; **aborts if `balance < total + gas_budget`**.
- **Interactive confirmation**: requires typing `yes` (bypass with `--yes`, skip with
  `--dry-run`).
- **Idempotent re-run**: every confirmed tx is appended to `disbursement_log.jsonl`
  with `fsync` immediately after the receipt. Re-running skips any `(id, owner)`
  already logged with `status: 1` — safely resumable after a crash or partial run.
- **No auto-retry**: stops immediately on revert, receipt timeout, or RPC error and
  prints a done-vs-remaining summary.
- Whole-token amounts are converted with `Decimal` → wei to avoid float drift; fresh
  `pending` nonce per iteration; `chainId` from `eth_chainId`.

---

## Production results

The DSV validator mesh ran on BDS DSV mainnet (Powerloom L2, chain id `7869`) with no
centralized sequencer. The figures below are reconstructed entirely from on-chain logs
and are reproducible from an archive RPC; the committed artifacts live in
[`reports/`](reports/).

**First 90 protocol days (published analysis window):**

| Metric | Value |
|--------|-------|
| Epochs assigned (`PrioritiesAssigned`) | **648,512** |
| Epochs with batch submissions | **627,143** |
| Batch-submission completion rate | **96.70%** |
| Missed epochs | 21,369 (3.30%) |
| Median submission latency | ~89–97 s (p95 ~138–160 s) |
| Peak daily priority assignments | 7,200 / day |
| Active validators | ~10 (independently operated) |

![DSV Network: protocol days 1–90 batch-submission completion rate](reports/charts/dsv_network_health_timeline_days_1_90.png)

**Per 30-day window:**

| Window | Epochs assigned | Completion | Median latency |
|--------|-----------------|------------|----------------|
| Days 1–30 | 217,295 | 97.70% | 89 s |
| Days 31–60 | 215,226 | 97.77% | 97 s |
| Days 61–90 | 215,991 | 94.64% | 97 s |

The days 61–90 dip was concentrated in the tail (days 83–90) and was traced to
**infrastructure, not the validator set** — a bootstrap-node memory leak plus a libp2p
host misconfiguration degraded gossipsub mesh stability, so connected validators could
not reliably propagate or receive finalization submissions. The remediation (memory-leak
fix + corrected libp2p host config) was deployed on 2026-06-04.

Activity was exported and analyzed in 30-day windows, merged into combined reliability
reports and visualizations ([`reports/charts/`](reports/charts/)), and used to drive the
per-day reward attribution described above. The mesh continued operating through the
day-104 epoch-release cutoff at wind-down.

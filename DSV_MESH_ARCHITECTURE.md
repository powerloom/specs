# The Powerloom DSV Mesh: Production Architecture

**Status**: Final summary of the architecture that ran in production (BDS DSV mainnet).
**Audience**: Engineers, researchers, and operators studying the shipped system.

This is a consolidated, narrative summary of the **Decentralized Sequencer-Validator
(DSV) mesh** as it actually ran in production. It ties together the detailed specs in
this repository:

- [`architecture/system-architecture.md`](architecture/system-architecture.md) — component map
- [`architecture/data-flow.md`](architecture/data-flow.md) — phased pipeline
- [`architecture/dsv-network.md`](architecture/dsv-network.md) — DSV node internals
- [`architecture/p2p-layer.md`](architecture/p2p-layer.md) — libp2p / gossipsub
- [`consensus/consensus-flow.md`](consensus/consensus-flow.md) and
  [`consensus/aggregator-workflow.md`](consensus/aggregator-workflow.md) — two-level consensus
- [`consensus/protocol-state-transitions.md`](consensus/protocol-state-transitions.md) — state machine
- [`vpa/multi-signer-integration.md`](vpa/multi-signer-integration.md) and
  [`vpa/vpa-as-sequencer.md`](vpa/vpa-as-sequencer.md) — on-chain proposer selection
- [`operations/validator-activity-and-rewards.md`](operations/validator-activity-and-rewards.md) — measurement & payouts

---

## 1. What the DSV mesh is

Powerloom turns epoch-based blockchain state into verifiable, time-series data
products. Snapshotter nodes compute per-epoch snapshots; a network of **DSV validators**
collects those submissions over a gossip mesh, reaches consensus on the canonical
result for each epoch, and commits a single aggregated batch on-chain.

The mesh is built from independent validator nodes that coordinate through three
substrates:

1. **A libp2p / gossipsub mesh** for propagating snapshot submissions and finalized
   batches between peers.
2. **Per-node Redis** as the local work queue, deduplication store, and aggregation
   state.
3. **On-chain contracts** (ProtocolState, DataMarket, ValidatorState, VPA) as the
   source of truth for epochs, submission windows, validator identity, and which
   validator is authorized to submit each epoch.

The design goal: deterministic, Byzantine-fault-tolerant consensus over off-chain data,
with exactly **one** on-chain submission per epoch and no centralized sequencer.

---

## 2. End-to-end pipeline

```
Blockchain ─▶ Snapshotter ─▶ Local Collector ─▶ gossipsub
                                                    │
                                          ┌─────────▼─────────┐
                                          │   DSV validator    │
                                          │  P2P Gateway       │
                                          │  Dequeuer          │
                                          │  Event Monitor     │
                                          │  Finalizer workers │
                                          │  Aggregator L1     │──┐ broadcast batch
                                          │  Aggregator L2     │◀─┘ (mesh, all peers)
                                          │  VPA client        │
                                          └─────────┬──────────┘
                                                    │ relayer-py
                                                    ▼
                                           ProtocolState / DataMarket
                                                    ▼
                                              Epoch finalized
```

The phases, in order:

1. **Snapshot submission.** Snapshotters monitor `EpochReleased`. Lite nodes compute
   one slot-selected pool; full nodes compute all pools and aggregates. Each snapshot is
   signed (EIP-712) by the Local Collector and published to gossipsub.
2. **Collection & validation.** Each validator's P2P Gateway subscribes to the
   submissions topic and queues raw messages to Redis. The Dequeuer verifies signatures,
   deduplicates by `(epoch, project, snapshotter)`, and stores submissions in
   deterministic epoch-keyed structures (a ZSET for ordering + a HASH for payloads).
3. **Level 1 (local) finalization.** The Event Monitor opens a submission window on
   `EpochReleased` (45s on BDS mainnet, from the contract's window config). When it
   closes, Finalizer workers count CID votes per project and produce batch parts; the
   Aggregator merges them into a single **local finalized batch**, stores it on IPFS,
   and broadcasts it to the mesh.
4. **Level 2 (network) consensus.** Every validator collects local + remote batches for
   an aggregation window (~30s). It then takes a per-project majority vote across
   validator batches to produce the **network consensus batch**.
5. **On-chain submission.** The VPA client reads the validator's assigned priority for
   the epoch, waits for its submission window, and (if still unclaimed) POSTs the
   consensus batch to relayer-py, which signs and submits the transaction.
6. **Consumption.** The backend API serves finalized epoch data from chain + IPFS to
   dashboards and other consumers.

Detail per phase: [`architecture/data-flow.md`](architecture/data-flow.md).

---

## 3. The DSV node

A single DSV validator is a set of cooperating roles around one Redis instance:

| Role | Responsibility |
|------|----------------|
| **P2P Gateway** | libp2p interface. Subscribes to snapshot submissions, publishes finalized batches, bridges gossipsub ↔ Redis. |
| **Dequeuer** | EIP-712 verification, deduplication, deterministic storage. |
| **Event Monitor** | Watches `EpochReleased`; opens/closes the submission window from contract config. |
| **Finalizer workers** | Parallel per-project vote counting → batch parts. |
| **Aggregator L1** | Merges parts into the local finalized batch; stores to IPFS; broadcasts. |
| **Aggregator L2** | Collects validator batches over the aggregation window; computes network consensus. |
| **VPA client** | Reads on-chain priority; submits via relayer-py within its window. |

All Redis keys are namespaced `{protocol}:{market}:{key}` so a single node can serve
multiple data markets in parallel. Collection uses `ZRANGE` + `HGETALL` (never `SCAN`),
which is what makes Level 1 deterministic. Full key list:
[`architecture/dsv-network.md`](architecture/dsv-network.md).

---

## 4. The gossip mesh

Validators and collectors communicate over **libp2p with gossipsub**, on a two-level
topic design:

- `{prefix}/snapshot-submissions/0` — discovery topic (peer/mesh formation).
- `{prefix}/snapshot-submissions/all` — all snapshot submissions.
- `/powerloom/finalized-batches/all` — validator → validator batch broadcasts that feed
  Level 2.

Peers find each other through static bootstrap nodes, a DHT rendezvous point, and
topic-join mesh formation. The Local Collector tracks mesh health (`healthy` ≥ 2 peers,
`degraded` = 1, `pruned` = 0) and auto-recovers, and rate-limits publishes with a token
bucket. Detail: [`architecture/p2p-layer.md`](architecture/p2p-layer.md).

---

## 5. Two-level consensus

Consensus is a **majority vote on content-addressed IDs (CIDs)**, applied twice:

- **Level 1 (within a validator).** For each project in the epoch, count CIDs across the
  snapshotter submissions collected during the window; the majority CID wins. Identical
  inputs always produce an identical local batch because submissions are collected in a
  deterministic order and self-voting is prevented by deduplication.
- **Level 2 (across validators).** For each project, count CIDs across all validators'
  Level 1 batches received during the aggregation window; the majority CID wins, subject
  to a threshold (≈51% for small validator sets, ≈2/3 for larger ones).

**Byzantine fault tolerance** comes from honest majorities at both levels: a malicious
snapshotter is outvoted at L1, a malicious validator batch is outvoted at L2, and a
single on-chain proposer per epoch (next section) prevents submission races. The
aggregation window doubles as the tolerance mechanism for network latency and partial
partitions — late-but-honest validators can still contribute within the window.

Algorithms, Redis keys, timings, and error/recovery states:
[`consensus/consensus-flow.md`](consensus/consensus-flow.md),
[`consensus/aggregator-workflow.md`](consensus/aggregator-workflow.md), and
[`consensus/protocol-state-transitions.md`](consensus/protocol-state-transitions.md).

---

## 6. On-chain submission: the VPA

Reaching consensus off-chain is not enough — exactly one validator must commit the
result on-chain per epoch, without a central sequencer. That coordination is the
**Validator Priority Assigner (VPA)**.

- For each epoch the VPA assigns each validator a **priority** (1, 2, 3, …). Priority 1
  submits first, immediately after the pre-submission window; priority N submits after a
  staggered delay, and lower priorities only act if higher ones miss their window. This
  yields a deterministic, contention-free proposer order with built-in fallback.
- Authorization is enforced on-chain: `ProtocolState.submitSubmissionBatch` calls
  `VPA.canValidatorSubmit(dataMarket, epochId, submitter)`, which resolves the submitter
  to a validator node and checks both priority and the timing window. The DataMarket's
  `submitSubmissionBatch` is `onlyProtocolState`, so all writes route through this check.
- **Multi-signer support** lets one validator authorize several signing addresses
  (non-custodial — each holds its own key), enabling parallel, higher-throughput
  submission and redundancy without changing any external interface. The signer→node
  mapping lives in `ValidatorState`.

Contract-level design: [`vpa/multi-signer-integration.md`](vpa/multi-signer-integration.md)
and [`vpa/vpa-as-sequencer.md`](vpa/vpa-as-sequencer.md). On-chain state:
[`architecture/smart-contracts.md`](architecture/smart-contracts.md). The Solidity source
for both validator contracts (`ValidatorState.sol`, `ValidatorPriorityAssigner.sol`) is
included under [`contracts/`](contracts/README.md).

---

## 7. Storage

Finalized and consensus batches are stored on **IPFS**; on-chain submissions carry the
batch CID. The IPFS client adapts its strategy automatically: a local in-cluster IPFS
node uses `Unixfs().Add()` with a mounted datastore, while an external IPFS host uses a
direct in-memory `multipart/form-data` HTTP POST to avoid temp-file disk pressure in the
aggregator container. Detail: [`consensus/ipfs-client.md`](consensus/ipfs-client.md).

---

## 8. What shipped vs. what didn't

The production consensus model is the **two-level CID majority vote + VPA priority
windows** described above. Earlier design explorations proposed a different model — VRF
based proposer selection with BLS vote aggregation and stake-weighted voting. **That
model did not ship**; the VPA priority-window mechanism is what ran in production. This
repository documents the shipped system and deliberately omits the unshipped proposal to
avoid confusion.

A commit/reveal voting extension was scaffolded in the timing logic (the windows
reference a future "validator vote commit/reveal" path) but production ran with
commit/reveal **disabled**, using the fixed submission and aggregation windows.

---

## 9. Measurement & rewards

Validator participation was measured purely from on-chain logs: day boundaries from the
DataMarket's `DayStartedEvent`, submission attribution from ProtocolState's
`SnapshotBatchSubmitted` / `BatchSubmissionsCompleted`, and signer→node→owner resolution
via ValidatorState. Per-day activity tables drove reward attribution and a one-off,
idempotent on-chain disbursement.

Over the first 90 protocol days, the mesh assigned **648,512** epochs and recorded batch
submissions for **627,143** of them — a **96.70%** completion rate across ~10
independently-operated validators with no centralized sequencer. Full operational detail,
per-window breakdown, and reproducible artifacts:
[`operations/validator-activity-and-rewards.md`](operations/validator-activity-and-rewards.md).

# DSV Network Architecture

**Purpose**: Sequencer-validator network, L1/L2 aggregation, VPA.  
**Source**: `decentralized-sequencer`. See also [../consensus/aggregator-workflow.md](../consensus/aggregator-workflow.md).

---

## Overview

The Decentralized Sequencer Validator (DSV) network consists of validator nodes that:

1. Receive snapshot submissions from snapshotter nodes via gossipsub.
2. Validate and deduplicate submissions.
3. Run two-level aggregation: Level 1 (local batch) and Level 2 (network consensus).
4. Submit consensus batch on-chain via VPA (Validator Priority Assignment).

---

## Components

### P2P Gateway

- **Role**: Libp2p network interface.
- **Subscribes**: `/powerloom/{prefix}/snapshot-submissions/all` (or market-specific topic).
- **Publishes**: `/powerloom/finalized-batches/all` (local batch broadcasts).
- **Flow**: Receives gossipsub messages → pushes to Redis `submissionQueue`. Receives local batch from Aggregator → publishes to finalized-batches topic.

### Dequeuer

- **Role**: Validates and processes submissions.
- **Input**: `submissionQueue` (LIST).
- **Actions**: Validates EIP-712 signatures, deduplicates by (epoch, project, snapshotter), stores in Redis.
- **Output**: `{protocol}:{market}:epoch:{epochId}:submissions:ids` (ZSET), `{protocol}:{market}:epoch:{epochId}:submissions:data` (HASH).

### Event Monitor

- **Role**: Epoch window management.
- **Actions**: Watches ProtocolState for EpochReleased. Queries `getDataMarketSubmissionWindowConfig(dataMarket)` for window duration (e.g., P1=45s, PN=45s). Opens submission window; after close, triggers Level 1 finalization.

### Finalizer Workers

- **Role**: Create batch parts from collected submissions.
- **Actions**: Process in parallel. For each project, count votes per CID, select consensus CID. Create batch parts.
- **Output**: `{protocol}:{market}:batch:part:{epoch}:{partID}`.

### Aggregator Level 1

- **Role**: Combine worker parts into local finalized batch.
- **Input**: Worker parts from Redis.
- **Output**: `{protocol}:{market}:finalized:{epochId}`, IPFS CID. Writes to aggregation stream.

### Aggregator Level 2

- **Role**: Network consensus.
- **Input**: Stream `{protocol}:{market}:stream:aggregation:notifications` (local + remote batch notifications).
- **Window**: `AGGREGATION_WINDOW_SECONDS` (default 30s). First batch arrival starts timer.
- **Actions**: Collect batches during window. After expiry, compute consensus (majority vote per project). Store aggregated batch in IPFS.
- **Output**: `{protocol}:{market}:batch:aggregated:{epochId}`.

### VPA Client

- **Role**: On-chain proposer selection.
- **Actions**: Calls `getPriorities(dataMarket, epochID)` to get validator priority. Priority 1 submits first. Waits for submission window. Submits via relayer-py HTTP API (`/submitSubmissionBatch`).
- **Code**: `decentralized-sequencer/pkgs/vpa/client.go`.

---

## Redis Key Patterns

| Key Pattern | Purpose |
|-------------|---------|
| `submissionQueue` | Raw submissions from P2P Gateway |
| `{protocol}:{market}:epoch:{id}:submissions:ids` | ZSET of submission IDs (deterministic order) |
| `{protocol}:{market}:epoch:{id}:submissions:data` | HASH of submission payloads |
| `{protocol}:{market}:batch:part:{epoch}:{partID}` | Finalizer worker output |
| `{protocol}:{market}:finalized:{epochId}` | Level 1 batch CID |
| `{protocol}:{market}:stream:aggregation:notifications` | Level 2 trigger stream |
| `{protocol}:{market}:incoming:batch:{epochId}:{validatorId}` | Remote validator batches |
| `{protocol}:{market}:batch:aggregated:{epochId}` | Level 2 consensus batch CID |

---

## Multi-Market Support

- **DATA_MARKET_ADDRESSES**: List of data market contract addresses.
- Each market is namespaced: `{protocol}:{market}:{key}`. Market = checksummed contract address or config alias.
- VPA client, aggregator, event monitor all support multiple markets in parallel.

---

## Code References

- Aggregator: `decentralized-sequencer/cmd/aggregator/main.go`
- VPA: `decentralized-sequencer/pkgs/vpa/client.go`
- Dequeuer: `decentralized-sequencer/pkgs/submissions/dequeuer.go`
- Redis Keys: `decentralized-sequencer/pkgs/redis/keys.go`

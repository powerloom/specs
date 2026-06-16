# Powerloom Data Flow

**Purpose**: Complete data pipeline from blockchain to on-chain finalization and consumption.  
**Source**: `decentralized-sequencer`, `snapshotter-core-edge`.

---

## Phase 1: Snapshot Submission

```
Snapshotter Node (Computes State)
    ↓
Local Collector (Signs with EIP-712)
    ↓
P2P Gossipsub: /powerloom/{prefix}/snapshot-submissions/0 (discovery)
              /powerloom/{prefix}/snapshot-submissions/all (submissions)
```

- **Snapshotter**: Monitors ProtocolState for `EpochReleased`. For lite nodes, slot selection determines if this node computes this epoch. Compute module produces `(project_data_source, snapshot)` tuples.
- **Local Collector**: Receives via gRPC (`SubmitSnapshot`), applies EIP-712 signature, publishes to gossipsub. Two-level topic: discovery (epoch 0) and submissions (all epochs).
- **BDS Mainnet**: Prefix `dsv-mainnet-alpha`, topic `/powerloom/dsv-mainnet-alpha/snapshot-submissions`.

**Code**: `snapshotter-core-edge/snapshotter-lite-local-collector/pkgs/service/msg_server.go` — `SubmitSnapshot`, `broadcastToGossipsub`, `publishToMesh`.

---

## Phase 2: Collection & Validation

```
P2P Gateway (Receives submissions)
    ↓
Redis: submissionQueue (LIST)
    ↓
Dequeuer (Validates EIP-712, deduplicates)
    ↓
Redis: {protocol}:{market}:epoch:{epochId}:submissions:ids (ZSET)
Redis: {protocol}:{market}:epoch:{epochId}:submissions:data (HASH)
```

- **P2P Gateway**: Subscribes to gossipsub topic, pushes raw messages to `submissionQueue`.
- **Dequeuer**: Validates EIP-712 signatures, extracts snapshotter address, deduplicates by (epoch, project, snapshotter). Stores deterministically in ZSET (for ordering) and HASH (for payload).
- **Redis Keys**: Namespaced `{protocol}:{market}:...`. Example: `powerloom:BDS_MAINNET_ALPHA_UNISWAPV3:epoch:12345:submissions:ids`.

**Code**: `decentralized-sequencer/pkgs/submissions/dequeuer.go`.

---

## Phase 3: Local Finalization (Level 1)

```
Event Monitor detects EpochReleased
    ↓
Submission window opens (e.g., 45s for BDS mainnet)
    ↓
Window closes → Level 1 finalization begins
    ↓
Finalizer Workers (Process in parallel)
    ↓
Redis: {protocol}:{market}:batch:part:{epoch}:{partID}
    ↓
Aggregator Level 1 (Combines worker parts)
    ↓
Redis: {protocol}:{market}:finalized:{epochId}
IPFS: /ipfs/{cid}
    ↓
Writes to aggregation stream
```

- **Event Monitor**: Queries contract for `getDataMarketSubmissionWindowConfig` (e.g., P1=45s). Opens window when EpochReleased; closes after duration.
- **Finalizer**: Reads collected submissions, creates batch parts in parallel. Each part has consensus CID per project (vote counting). Aggregator L1 combines parts into single batch, stores in IPFS, writes to stream.
- **Stream**: `{protocol}:{market}:stream:aggregation:notifications` — triggers Level 2.

**Code**: `decentralized-sequencer/cmd/unified/main.go` (finalizer), `cmd/aggregator/main.go` (L1).

---

## Phase 4: Network Consensus (Level 2)

```
Aggregator L1 completes → Writes to stream
    ↓
P2P Gateway broadcasts local finalized batch
    ↓
Gossipsub: /powerloom/finalized-batches/all
    ↓
Other validators receive → Write to stream
    ↓
Stream Consumer (Aggregator) receives messages
    ↓
Aggregation window (30s default) collects batches
    ↓
Window expires → Level 2 computes consensus
    ↓
Redis: {protocol}:{market}:batch:aggregated:{epochId}
IPFS: /ipfs/{consensus_cid}
```

- **Level 2**: Stream consumer receives local + remote batch notifications. Starts aggregation window (e.g., 30s). Collects batches from all validators. After window, computes consensus (majority vote per project CID). Stores aggregated batch in IPFS.

**Code**: `decentralized-sequencer/cmd/aggregator/main.go` — Level 2 logic, `AGGREGATION_WINDOW_SECONDS`.

---

## Phase 5: On-Chain Submission

```
Level 2 Aggregation Completes
    ↓
VPA Client checks priority (getPriorities(dataMarket, epochID))
    ↓
Waits for submission window if needed
    ↓
Submits via relayer-py HTTP API
    ↓
relayer-py queues and submits transaction
    ↓
On-Chain: Protocol State Contract (via VPA)
    ↓
Epoch Finalized
```

- **VPA**: `getPriorities(dataMarket, epochID)` returns priority per validator. Priority 1 submits first. VPA client checks `canValidatorSubmit`, waits for window, then POSTs to relayer-py `/submitSubmissionBatch`.
- **relayer-py**: Signs and submits transaction to ProtocolState/DataMarket contract.

**Code**: `decentralized-sequencer/pkgs/vpa/client.go`, relayer-py service.

---

## Phase 6: Consumption

```
Backend API
    ↓
Reads finalized epochs from chain/IPFS
    ↓
Serves: /api/last_finalized_epoch/{PROJECT_ID}
        /api/data/{epochId}/{PROJECT_ID}/
        /api/cid/{epochId}/{PROJECT_ID}/
    ↓
pooler-frontend-v3 (or other clients)
```

- **API**: Fetches last finalized epoch and snapshot data by project ID. Project ID format: `{PROJECT_TYPE}:{NAMESPACE}` (e.g., `24h_stats:UNISWAPV3`).
- **Dashboard**: Calls `getLastFinalizedEpoch`, then `getOverallStats(epochId)`, `get24hTopPairs(epochId)`, etc.

**Code**: `pooler-frontend-v3/src/api/api.ts`, `src/config/config.ts`.

# Powerloom System Architecture

**Purpose**: End-to-end system diagram and component responsibilities.  
**Source**: `decentralized-sequencer`, `snapshotter-core-edge`, `snapshotter-lite-v2`, `pooler-frontend-v3`.

---

## System Diagram

```mermaid
flowchart TB
    subgraph BlockchainLayer [Blockchain Layer]
        ETH[Ethereum Mainnet]
        PSC[ProtocolState Contract]
        DMC[DataMarket Contract]
    end

    subgraph SnapshotterLayer [Snapshotter Layer]
        LiteNode["Lite Node (snapshotter-lite-v2)\nSlot-based, 1 pool/epoch"]
        FullNode["Full Node (snapshotter-core-edge)\nAll pools, aggregation"]
        Computes["Compute Modules\n(computes/ repo)"]
        Collector["Local Collector (Go)\nlibp2p + gossipsub"]
    end

    subgraph DSVNetwork [DSV Network]
        P2PGateway["P2P Gateway\ngossipsub subscriber"]
        Dequeuer["Dequeuer\nvalidation + dedup"]
        EventMon["Event Monitor\nEpochReleased tracking"]
        Finalizer["Finalizer Workers\nbatch parts + consensus CID"]
        AggL1["Aggregator Level 1\nlocal batch finalization"]
        AggL2["Aggregator Level 2\nnetwork consensus"]
        VPA["VPA Client\npriority-based on-chain submission"]
    end

    subgraph ConsumptionLayer [Consumption Layer]
        API["Backend API\n/api/data/{epochId}/{projectId}"]
        Dashboard["pooler-frontend-v3\nUniswap analytics dashboard"]
        IPFS["IPFS\nfinalized snapshots + batches"]
    end

    ETH -->|"blocks + events"| LiteNode
    ETH -->|"blocks + events"| FullNode
    PSC -->|"EpochReleased"| LiteNode
    PSC -->|"EpochReleased"| FullNode
    Computes -->|"loaded dynamically"| LiteNode
    Computes -->|"loaded dynamically"| FullNode
    LiteNode -->|"gRPC"| Collector
    FullNode -->|"gRPC"| Collector
    Collector -->|"gossipsub publish"| P2PGateway
    P2PGateway -->|"Redis queue"| Dequeuer
    Dequeuer -->|"epoch submissions"| EventMon
    EventMon -->|"window close"| Finalizer
    Finalizer -->|"batch parts"| AggL1
    AggL1 -->|"stream"| AggL2
    AggL2 -->|"consensus batch"| VPA
    VPA -->|"relayer-py"| DMC
    AggL1 -->|"store"| IPFS
    AggL2 -->|"store"| IPFS
    IPFS -->|"fetch"| API
    API -->|"REST"| Dashboard
```

---

## Component Summary

| Component | Role | Key Inputs | Key Outputs |
|-----------|------|------------|-------------|
| **Lite Node** | Slot-based snapshot computation | EpochReleased, `SLOT_ID`, block data | gRPC snapshots to collector |
| **Full Node** | All-pools snapshot + aggregation | EpochReleased, blocks, transactions | gRPC snapshots to collector |
| **Local Collector** | P2P relay | gRPC from snapshotter | Gossipsub publish |
| **P2P Gateway** | Network interface | Gossipsub messages | Redis `submissionQueue` |
| **Dequeuer** | Validation | `submissionQueue` | Redis epoch submissions (ZSET/HASH) |
| **Event Monitor** | Window management | EpochReleased, contract config | Submission window open/close |
| **Finalizer** | Batch creation | Collected submissions | Redis batch parts |
| **Aggregator L1** | Local batch | Worker parts | IPFS CID, stream |
| **Aggregator L2** | Network consensus | Stream (local + remote) | IPFS CID, consensus batch |
| **VPA Client** | On-chain proposer | Priority from contract | relayer-py submission |

---

## Data Flow Summary

1. **Snapshotter** computes snapshots from blockchain state (per epoch).
2. **Collector** receives via gRPC, publishes to gossipsub topic.
3. **P2P Gateway** receives from gossipsub, queues to Redis.
4. **Dequeuer** validates EIP-712, deduplicates, stores in epoch-keyed Redis.
5. **Event Monitor** closes submission window after duration (e.g., 45s).
6. **Finalizer** creates batch parts from submissions; **Aggregator L1** combines into local batch.
7. **Aggregator L2** collects batches from all validators, computes consensus.
8. **VPA Client** submits consensus batch on-chain via relayer-py.
9. **API** serves finalized data from IPFS; **Dashboard** consumes via REST.

---

## Code References

- Lite Node: `snapshotter-lite-v2/snapshotter/system_event_detector.py`
- Collector: `snapshotter-core-edge/snapshotter-lite-local-collector/pkgs/service/msg_server.go`
- Aggregator: `decentralized-sequencer/cmd/aggregator/main.go`
- VPA: `decentralized-sequencer/pkgs/vpa/client.go`
- Dashboard API: `pooler-frontend-v3/src/api/api.ts`

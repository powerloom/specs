# Architecture

Ground-truth documentation of the Powerloom protocol architecture as it ran in
production. Powerloom produces verifiable, epoch-based blockchain data through a
pipeline: snapshotters compute snapshots → a Local Collector publishes them to a
gossip mesh → DSV validators run two-level aggregation → the VPA selects one validator
to submit the consensus batch on-chain → an API serves the finalized data.

| Document | Description |
|----------|-------------|
| [system-architecture.md](system-architecture.md) | End-to-end component map and responsibilities |
| [data-flow.md](data-flow.md) | Complete pipeline from blockchain to on-chain finalization |
| [dsv-network.md](dsv-network.md) | DSV node internals, roles, Redis key patterns |
| [p2p-layer.md](p2p-layer.md) | libp2p, gossipsub topics, discovery, mesh health |
| [lite-node.md](lite-node.md) | Lite node internals, slot selection, compute loading |
| [full-node.md](full-node.md) | Full node, distributed workers, aggregation |
| [smart-contracts.md](smart-contracts.md) | ProtocolState, DataMarket, ValidatorState, VPA |

For a single consolidated narrative, see
[`../DSV_MESH_ARCHITECTURE.md`](../DSV_MESH_ARCHITECTURE.md).

## Key repositories

| Component | Repo | Entry point |
|-----------|------|-------------|
| Lite node | snapshotter-lite-v2 | `snapshotter/system_event_detector.py` |
| Full node | snapshotter-core-edge | `snapshotter/processor_distributor.py` |
| Local collector | snapshotter-core-edge | `snapshotter-lite-local-collector/cmd/main.go` |
| Compute modules | snapshotter-core-edge/computes | `pair_total_reserves.py` (BDS reference) |
| DSV | decentralized-sequencer | `cmd/aggregator/main.go`, `cmd/unified/main.go` |

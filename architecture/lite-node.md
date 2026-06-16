# Lite Node Architecture

**Purpose**: Lite node internals, slot selection, compute loading.  
**Source**: `snapshotter-lite-v2`, `snapshotter-core-edge/computes`.

---

## Overview

The lite node (`snapshotter-lite-v2`) is a **slot-based** snapshotter: each node has a `SLOT_ID` (0..8191). Per epoch, deterministic slot selection assigns one pool (or entity) per slot. The node computes only when its slot is selected, reducing compute and RPC load by ~87.8% (1000 selected / 8192 total per epoch).

---

## Architecture

```
System Event Detector (monitors EpochReleased)
    ↓
Processor Distributor (loads projects from config)
    ↓
Snapshot Worker (loads compute module, checks slot selection)
    ↓
PairTotalReservesProcessor.compute() [if slot selected]
    ↓
GenericAsyncWorker._commit_payload() → gRPC to Local Collector
```

**Entry Point**: `snapshotter/system_event_detector.py` — `EventDetectorProcess.run()` polls ProtocolState for `EpochReleased`, `DayStartedEvent`, `DailyTaskCompletedEvent`.

**Compute Loading**: `config/projects.json` specifies `processor.module` and `processor.class_name`. Dynamic import: `importlib.import_module(module)` → `getattr(module, class_name)()`.

---

## Slot Selection

- **Total Slots**: 8192 (configurable via contract).
- **Selection Algorithm**: Fisher-Yates shuffle. Seed = `hash(epoch_end_block_hash + epoch_id)`. From sorted active pools, select 1000 slots (or `min(1000, len(pools))`).
- **Probability**: ~12.2% per epoch that a given slot is selected.
- **Genesis (epoch 0)**: All nodes process one deterministic random pool (no slot selection).

**Code**: `snapshotter-core-edge/computes/utils/slot_selection.py` — `SlotSelectionManager.get_pool_for_slot()`.

---

## Compute Module Interface (Lite Node)

Lite node processors use a simplified interface (from `snapshotter.utils.callback_helpers` or computes package):

```python
async def compute(
    self,
    msg_obj: SnapshotProcessMessage,
    rpc_helper: RpcHelper,
    anchor_rpc_helper: RpcHelper,
    ipfs_reader: AsyncIPFSClient,
    protocol_state_contract,
    preloader_results: dict,
    slot_tracker=None,
) -> List[Tuple[str, BaseSnapshot]]:
```

- **msg_obj**: Epoch ID, begin/end blocks, day counter.
- **preloader_results**: Shared data from preloaders (block details, etc.).
- **slot_tracker**: Reports selection status for health monitoring (`report_selection(epoch_id, was_selected, slot_id)`).
- **Returns**: List of `(project_data_source, snapshot)` tuples. Empty if slot not selected.

**Reference**: `snapshotter-core-edge/computes/pair_total_reserves.py` — `PairTotalReservesProcessor`.

---

## Epoch Context (Shared Primitives)

The BDS compute module delegates to `computes.utils.epoch_context`:

- **prepare_epoch()**: Fetches block hash, total slots, active pools (from BDS API), block details.
- **compute_pool_snapshot()**: Computes `UniswapBaseSnapshot` for a single pool (reserves, prices, volumes, fees). Slot-agnostic — reusable by bulk snapshotter.

**Code**: `snapshotter-core-edge/computes/utils/epoch_context.py`, `utils/core.py`.

---

## Submission Flow

1. Compute module returns `[(pool_address, UniswapBaseSnapshot)]`.
2. `GenericAsyncWorker._commit_payload()`: Uploads snapshot to IPFS, generates EIP-712 signature.
3. gRPC call to Local Collector: `SubmitSnapshot(epoch_id, submissions)`.
4. Collector publishes to gossipsub.

**Code**: `snapshotter-lite-v2/snapshotter/utils/generic_worker.py` — `_send_submission_to_collector()`.

---

## Configuration

| Env Var | Description |
|---------|-------------|
| `SLOT_ID` | Slot assignment (0..8191) |
| `SIGNER_ACCOUNT_ADDRESS` | EIP-712 signer |
| `LOCAL_COLLECTOR_PORT` | gRPC port (default 50051) |
| `SNAPSHOTTER_COMPUTE_REPO` | Compute repo URL |
| `SNAPSHOTTER_COMPUTE_REPO_BRANCH` | Branch (e.g., `bds_eth_uniswapv3_core`) |
| `DATA_MARKET_CONTRACT` | Data market address |
| `PROTOCOL_STATE_CONTRACT` | Protocol state address |

---

## Reserves Cache (Optional)

`ReservesCache` enables incremental computation: caches per-pool reserves across epochs, replays event deltas (Mint/Burn/Swap) instead of full recomputation. Reduces RPC usage.

**Code**: `snapshotter-core-edge/computes/utils/reserves_cache.py`.

**Also used by**: The bulk snapshotter shares the same `compute_pool_snapshot()` path.

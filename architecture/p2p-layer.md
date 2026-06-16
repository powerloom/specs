# P2P Layer Architecture

**Purpose**: libp2p, gossipsub, DHT, mesh health.  
**Source**: `snapshotter-core-edge/snapshotter-lite-local-collector`, `decentralized-sequencer`.

---

## Overview

Powerloom uses **libp2p** with **Gossipsub** for P2P communication:

- **Snapshotter → DSV**: Local Collector publishes snapshots to gossipsub. DSV P2P Gateway subscribes.
- **Validator → Validator**: DSV nodes publish finalized batches to gossipsub. Other validators subscribe for Level 2 aggregation.

---

## Topic Architecture (Local Collector)

Two-level topic design:

| Topic | Purpose |
|-------|---------|
| `{prefix}/snapshot-submissions/0` | Discovery topic (epoch 0). Peer discovery, mesh formation. |
| `{prefix}/snapshot-submissions/all` | Submissions topic. All snapshot submissions. |

**BDS Mainnet**: `GOSSIPSUB_SNAPSHOT_SUBMISSION_PREFIX=/powerloom/dsv-mainnet-alpha/snapshot-submissions`. Full topics: `.../0`, `.../all`.

**Code**: `snapshotter-core-edge/snapshotter-lite-local-collector/pkgs/service/msg_server.go` — `discoveryTopic`, `submissionsTopic`.

---

## Peer Discovery

- **Bootstrap Nodes**: `BOOTSTRAP_NODE_ADDRS` — static peer addresses for initial connection.
- **Rendezvous Point**: `RENDEZVOUS_POINT` (e.g., `powerloom-dsv-mainnet-alpha`) — DHT rendezvous for discovery.
- **DSV Rendezvous**: Optional HTTP endpoint to fetch sequencer peer addresses.
- **Topic-based**: Joining topics triggers mesh formation; peers discover each other via gossipsub.

**Code**: `snapshotter-core-edge/snapshotter-lite-local-collector/pkgs/service/discovery.go`.

---

## Mesh Health

Local Collector tracks mesh state:

| State | Condition |
|-------|-----------|
| `healthy` | 2+ peers in mesh |
| `degraded` | 1 peer |
| `pruned` | 0 peers |

- **Recovery**: Automatic when pruned. Re-joins topics, refreshes discovery.
- **Heartbeat**: Periodic messages (e.g., every 10s) to maintain mesh presence.
- **Health Endpoints**: `/health`, `/ready` for orchestration.

**Code**: `snapshotter-core-edge/snapshotter-lite-local-collector/pkgs/service/msg_server.go` — `MeshState`, `MeshHealthMetrics`, `meshLifecycleHooks`.

---

## Rate Limiting (Local Collector)

- **MESH_SUBMISSION_RATE_LIMIT**: Token bucket rate (e.g., 500/s).
- **MESH_SUBMISSION_BURST_SIZE**: Burst capacity (e.g., 800).
- **MAX_CONCURRENT_WRITES**: Semaphore for concurrent gossipsub publishes.
- **MESH_PUBLISH_QUEUE_SIZE**: Queue when rate limited. Drops if full.

**Code**: `msg_server.go` — `meshRateLimiter`, `meshPublishSemaphore`, `meshPublishQueue`.

---

## Submission Flow (Collector)

1. gRPC `SubmitSnapshot` received.
2. `broadcastToGossipsub()`: Rate limiter check. If limited → queue to `meshPublishQueue`.
3. `publishToMesh()`: Acquire semaphore. Select topic (epoch 0 → discovery, else submissions). Marshal `P2PSnapshotSubmission`. `topic.Publish()`.

---

## Configuration (Local Collector)

| Env Var | Description |
|---------|-------------|
| `GOSSIPSUB_SNAPSHOT_SUBMISSION_PREFIX` | Topic prefix |
| `RENDEZVOUS_POINT` | DHT rendezvous |
| `BOOTSTRAP_NODE_ADDRS` | Bootstrap peers (comma-separated) |
| `PUBLIC_IP` | Public IP for P2P |
| `LOCAL_COLLECTOR_P2P_PORT` | P2P port (default 8001) |
| `MESH_SUBMISSION_RATE_LIMIT` | Rate limit |
| `MAX_CONCURRENT_WRITES` | Publish concurrency |

# Powerloom DSV Protocol Specs

Public technical specifications for the **Powerloom Decentralized Sequencer-Validator
(DSV) mesh** — the architecture that ran in production on the BDS DSV mainnet.

Powerloom turned epoch-based blockchain state into verifiable, time-series data
products: snapshotter nodes computed per-epoch snapshots, a network of DSV validators
reached Byzantine-fault-tolerant consensus over a gossip mesh, and exactly one validator
per epoch committed the consensus result on-chain via the Validator Priority Assigner.

> **Project status: wound down.** Powerloom protocol operations have ended. These
> documents are published as a permanent technical record. The on-chain contracts
> referenced here are immutable and remain readable on-chain; off-chain services
> (APIs, indexers, dashboards) have been sunset.

## By the numbers

Over the first 90 protocol days on BDS DSV mainnet, the independently-operated validator
mesh — with **no centralized sequencer** — recorded, fully verifiable on-chain:

- **648,512** epochs assigned, **627,143** with batch submissions → **96.70%** completion
- ~10 independent validators, up to **7,200** priority assignments per day
- ~89–97 s median submission latency

Full breakdown and reproducible artifacts:
[operations/validator-activity-and-rewards.md](operations/validator-activity-and-rewards.md).

## Start here

- **[DSV_MESH_ARCHITECTURE.md](DSV_MESH_ARCHITECTURE.md)** — the consolidated, narrative
  summary of the production system. Read this first.

## Contents

| Area | Documents |
|------|-----------|
| **Architecture** | [system map](architecture/system-architecture.md) · [data flow](architecture/data-flow.md) · [DSV node](architecture/dsv-network.md) · [P2P layer](architecture/p2p-layer.md) · [lite node](architecture/lite-node.md) · [full node](architecture/full-node.md) · [smart contracts](architecture/smart-contracts.md) |
| **Consensus** | [consensus flow](consensus/consensus-flow.md) · [aggregator workflow](consensus/aggregator-workflow.md) · [state transitions](consensus/protocol-state-transitions.md) · [IPFS client](consensus/ipfs-client.md) |
| **VPA** | [multi-signer integration](vpa/multi-signer-integration.md) · [VPA as sequencer](vpa/vpa-as-sequencer.md) |
| **Contracts** | [validator contracts (Solidity source)](contracts/README.md) — `ValidatorState.sol`, `ValidatorPriorityAssigner.sol` |
| **Operations** | [validator activity & rewards](operations/validator-activity-and-rewards.md) |
| **Reference** | [contract addresses](reference/addresses.md) |

## Conventions

- Specs reference source files by repository-relative path (e.g.
  `decentralized-sequencer/cmd/aggregator/main.go`) for provenance. The public source
  repositories live under [github.com/powerloom](https://github.com/powerloom).
- Contract addresses are recorded in [reference/addresses.md](reference/addresses.md);
  always verify against a block explorer before relying on any address.

## License

Prose documentation in this repository is released under
[Creative Commons Attribution 4.0 International (CC BY 4.0)](LICENSE). You are free to
share and adapt the material, including commercially, provided you give appropriate
credit to Powerloom and indicate any changes.

The Solidity source files under [`contracts/`](contracts/) retain their own
`SPDX-License-Identifier: MIT` as declared in each file.

## Links

- Powerloom on GitHub: https://github.com/powerloom
- Powerloom on X: https://x.com/powerloom

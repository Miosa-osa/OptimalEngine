# Optimal Engine documentation

[Engine overview](../README.md) · [Source contract](../engine-contract.json) · [HTTP API](reference/api.md) · [CLI and MCP](guides/cli.md) · [Benchmark results](../benchmarks/RESULTS.md)

Optimal Engine is the governed data layer behind MIOSA.
Connect an existing application, add a mobile interface or give an agent read-only access to the same records.
Your server handles sign-in and business rules.
The Engine checks each authenticated request against the caller’s permissions.
Run it on MIOSA or your own infrastructure.

## Start here

| I want to… | Follow this path | How to check the result |
| --- | --- | --- |
| Run the Engine on my machine | [Local check](../GETTING_STARTED.md) | Reopen a citation and compare it with the original note. |
| Connect multiple interfaces | [One delivery, three interfaces](guides/multiple-organizations.md#one-delivery-three-interfaces) | Update a record from a driver’s app and check what the dashboard and assistant can do. |
| Support several businesses | [Two organizations in one Engine](guides/multiple-organizations.md) | Store the same record ID twice and verify what each key can read. |
| Use the Engine as an app database | [App data API](guides/app-data-api.md) | Define a collection, write a record and follow the change feed. |
| Keep a workspace | [Source or Docker quickstart](guides/quickstart.md) | Create a scoped workspace and retrieve its first source. |
| See what happens when instructions change | [Playbook walkthrough](guides/library-walkthrough.md) | Approve an edit, move the reference and open both versions. |
| Check the architecture against working code | [Implementation map](architecture/ARCHITECTURE-COVERAGE-MATRIX.md) · [Library tables](reference/data-model.md#project-library-tables) | Trace a name, a relationship and its evidence through the access checks. |
| Bring in my own work | [First workspace](guides/first-workspace-story.md) · [Imports](guides/integrations-and-imports.md) | Inspect proposed structure and the source behind each change. |
| Build an app or agent | [Recipes](guides/recipes.md) · [API grants](guides/interfaces-and-publishing.md#api-grants-and-identity) | Check the caller, workspace and allowed operations. |
| Operate a service | [Deployment options](guides/installation-and-deployment.md) · [Release identity](guides/versioning-and-releases.md) | Verify the running build, authentication and backup. |

## Where does a record belong?

The key identifies the tenant.
An organization groups workspaces within that tenant.
Each workspace contains nodes for the work it tracks.
Use the IDs the server returns, even when two teams use the same display name.

![Northline Freight and Northline Supply each have an Operations workspace. Freight runs Dispatch and Supply runs Purchasing.](assets/organization-map.png)

Northline Freight binds its Dispatch project to an existing operation node.
A binding keeps the node's type.
A project grant allows access within that scope.
A private library also checks the owner.

- [Naming and aliases](guides/naming-and-aliases.md) covers stable keys, display names and ambiguity.
- [Switching scope](guides/scope-switching.md) explains when to change workspace, node or task.
- [Scope and portability](guides/scope-and-portability.md) covers workspace IDs, moves, repairs and exports.
- [Project libraries](guides/governed-library.md) covers access, source identity, revision history, review and controlled transfer.

## What changed, and who decided?

A searchable source, an accepted claim and a current document answer different questions.

| Question | Look at | What to verify |
| --- | --- | --- |
| What did someone say? | [Source and signal](concepts/signal-theory.md) | Open the original text, file or transcript. |
| What did we accept? | [Claims, facts and reconstruction](guides/reconstructive-memory-and-optimality.md) | Check the decision, its support and when it applied. |
| Which instructions are current? | [Change Agent and reference selection](guides/governed-library.md#follow-a-change-from-evidence-to-reference) | Check the selected revision and the history of earlier choices. |
| What does this term mean? | [Taxonomy and ontology](guides/governed-library.md#name-the-facts-and-check-them) | Resolve a label to its term and check allowed relationships. |
| Who owns the process? | [Knowledge graph](guides/library-walkthrough.md#record-who-owns-sign-off) | Follow the edge to the exact revision and section. |
| What may the caller do? | [Authority](guides/optimal-authority.md) · [Project grants](guides/governed-library.md#set-up-a-project) | Check identity, operation, workspace, classification and project access. |

## What runs where?

A file, message or tool result enters as a source.
The Engine classifies its signals, indexes the evidence and places new claims in review.
Text, vector and graph retrieval bring the permitted evidence and accepted facts together for a person, application or agent.
A proposed correction returns to intake with its own sources.

![A Dispatch note can be found through search before a reviewer accepts the claim it contains.](assets/evidence-flow.png)

Search can return evidence while a claim is pending.
Open the citation before acting.
A project library uses its own review and reference history.

| Layer | Default ownership | Read more |
| --- | --- | --- |
| Storage | SQLite holds local records, full-text indexes, vectors and the `graph_edges` table used by retrieval. Files hold assets. | [Storage map](architecture/STORAGE-AND-PROJECTION-MAP.md) · [Store inventory](guides/store-and-layer-reality.md) |
| Graph mirror | Bare Mix and the release image default to ETS. The development launcher requests RocksDB and can fall back to ETS. | [Graph backends](guides/installation-and-deployment.md#graph-and-its-mirror) |
| Domain logic | Topology owns structure. Memory Core owns claims and facts. Retrieval builds context. Workflows coordinate actions. | [Engine structure](architecture/ENGINE-STRUCTURE.md) · [Search](reference/search-architecture.md) |
| Views | Markdown, wiki pages, APIs, tools and apps expose scoped records. | [Workspace files](guides/workspace-filesystem.md) · [Wiki](architecture/WIKI-LAYER.md) · [Packages and exports](guides/packages-and-exports.md) |

## Guides by task

### Connect an app or agent

- [Client setup](guides/cli.md) · [Library commands and MCP tools](guides/cli.md#project-libraries) · [HTTP routes and required scopes](reference/api.md)
- [App data API](guides/app-data-api.md) · [Chat memory](guides/chat-memory.md) · [Connectors](guides/connectors.md) · [Notion import](guides/notion-import.md)
- [Agent operating procedure](guides/agent-cli-sop.md) · [Operating routes](guides/operating-layer.md) · [Agent loops](guides/agentic-loops.md) · [Tool selection](guides/tool-surfaces-and-loops.md)
- [Agent hooks](reference/hooks.md) · [Session lifecycle](reference/session-lifecycle.md) · [Interfaces and publishing](guides/interfaces-and-publishing.md)

### Run and recover a deployment

- [Sizing and presets](guides/sizing-and-presets.md) · [MIOSA-managed Engine](guides/miosa-managed-engine.md) · [Storage providers](guides/storage-providers.md) · [PostgreSQL](guides/postgres-provider.md)
- [Backup and restore](guides/installation-and-deployment.md#backup-and-restore) · [Replication](guides/replication.md) · [Erasure and retention](guides/erasure-and-retention.md)
- [Operating specification](reference/operations-spec.md) · [Failure modes](concepts/failure-modes.md) · [Viability checks](guides/viability.md) · [Benchmark protocol](guides/BENCHMARKING.md)

### Work on the Engine

- [Developer setup](guides/getting-started.md) · [Mix tasks](guides/mix-tasks.md) · [Contributor guide](../CONTRIBUTING.md) · [Agent boot instructions](../AGENTS.md)
- [Data model](reference/data-model.md) · [Component map](reference/components.md) · [Workspace architecture](architecture/WORKSPACE.md) · [Node template](reference/node-template.md)
- [Storage capabilities](architecture/STORAGE-CAPABILITIES-AND-WORKSPACE-FLOW.md) · [Multimodal evidence](architecture/DATA-ANATOMY-AND-MULTIMODALITY.md) · [Extraction tools](reference/multimodal-open-source-stack.md)
- [Vocabulary](reference/vocabulary.md) · [Writing guide](guides/writing-guide.md) · [Roadmap](ROADMAP.md) · [Readiness](reference/backend-readiness.md) · [Build goals](reference/build-goal-alignment.md)

## Verify the documentation

The [authority registry](../agent-authority.json) identifies the owner of each contract and marks references and historical material.
The [control plane checks](guides/agent-control-plane.md) validate this structure.
Use the running build, tests and source to verify behavior.

```bash
python3 scripts/agent_control_plane.py
python3 -m unittest discover -s scripts/tests -p 'test_agent_control_plane.py'
```

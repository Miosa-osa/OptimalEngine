# Engine Structure

Optimal Engine is a governed data layer that stores application records, sources, decisions and relationships across organizations.
People and agents can trace a decision back to the exact evidence they were allowed to use.

- [Run the local example](../../GETTING_STARTED.md) to verify a citation.
- [Follow an edit through review](../guides/library-walkthrough.md) to check what changes and what stays available.
- [Inspect the implementation map](ARCHITECTURE-COVERAGE-MATRIX.md) to find the responsible modules and tests.

## Product Definition

MIOSA provides the infrastructure for a [managed Engine](../guides/miosa-managed-engine.md).
Teams can also [operate their own deployment](../guides/installation-and-deployment.md).
Both use the same Engine interfaces for [application data](../guides/app-data-api.md), search, project libraries and workflows.
Use the [running build’s capabilities](../guides/versioning-and-releases.md) to check which interfaces it offers.

## Where an application connects

![A web dashboard, mobile app and AI assistant use one application server. The Engine enforces data access when the server calls it.](../assets/application-layer.png)

An interface can change without moving the records or creating a new permissions system for each screen.
The application signs users in, selects credentials and defines its business operations.
For example, its server can expose a single action to mark a delivery complete.
Optimal Engine checks the caller’s scope and validates the write against the collection schema.
When the caller supplies a version, the Engine can reject stale updates.

[Run the three-interface example](../guides/multiple-organizations.md#one-delivery-three-interfaces) to see one driver update the record and two readers retrieve it.
[Data keys](../guides/app-data-api.md#data-keys) are confined to application data.
To let the assistant cite a delivery policy, give its retrieval tool a separate credential with the necessary [library grants](../guides/governed-library.md#set-up-a-project).

## Hierarchy

The authenticated tenant is the outer access boundary.
An organization groups workspaces inside that tenant.
A workspace contains a graph of nodes for the people, projects and activities it tracks.

![One tenant contains two organizations with separate Operations workspaces and distinct projects.](../assets/organization-map.png)

The [two-organization walkthrough](../guides/multiple-organizations.md) uses two records with the same ID to demonstrate workspace access.
A project can have a team history for granted members and a private history for each owner.

Search, claim review and document review answer different questions.
Finding a source tells you what someone said.
A fact records what a reviewer or policy accepted.
Adopting a document revision tells the next reader which instructions to use.

A project library binds to an active node without changing its kind.
In the [dispatch example](WORKSPACE.md#hierarchy), the node remains an `operation`.
The library checks project access separately for the caller.
Use [stable names](../guides/naming-and-aliases.md) and the [scope guide](../guides/scope-switching.md) to resolve ambiguous labels.

## Layer Stack

```text
User / Agent / App / Connector
  -> Command and Query Gateway
  -> Workspace / Topology
  -> Source Intake
  -> Signal Pipeline
  -> Memory Core
  -> Retrieval / Context
  -> Active Memory Pools
  -> Workflow / Skill Runtime
  -> Tool / Model Governance
  -> Wiki / Export
  -> Evaluation / Recovery
```

## Layer Responsibilities

| Layer | Owns | Does not own |
| --- | --- | --- |
| Workspace / Topology | workspaces, nodes, node types, relationships, members, routing rules, pending topology changes | Claims, Facts, model outputs |
| Source Intake | raw evidence preservation, source package creation, hashes, source metadata | truth decisions |
| Signal Pipeline | classification, parsing, modalities, compatibility search rows | accepted knowledge |
| Project libraries | project bindings, document history, Change Agent proposals, reviewed revisions, terms, assertions and releases | workspace structure or another Engine’s access rules |
| Memory Core | Claims, Facts, Memory Objects, evidence edges, lineage, temporal validity, supersession | UI layout, raw tool execution |
| Retrieval / Context | query planning, authorization envelope, Context Package assembly, stale package refresh | source preservation or truth promotion |
| Active Memory Pools | task-scoped working memory, loaded context, observations, pending Claims from work | permanent workspace topology |
| Workflow / Skill Runtime | workflow traces, generalized workflows, procedural memory, skill packages | arbitrary ungoverned prompts |
| Tool / Model Governance | registered tools, schemas, grants, model/tool call records, audit | final truth |
| Wiki / Export | markdown/wiki/HTML/report/API projections and projection revisions | canonical truth unless re-ingested |
| Evaluation / Recovery | benchmark runs, cases, reality checks, rebuild checks | production user workflow decisions |

## Data Lifecycle

A claim can reach an agent through the following steps when review accepts it.

```text
Input
  -> Source Package
  -> Signal
  -> Claim
  -> Fact
  -> Memory Object
  -> Context Package
  -> Active Memory Pool
  -> Observation
  -> Pending Claim
```

Promotion rules:

```text
Source Package preserves what arrived.
Signal classifies what kind of thing it is.
Claim records what a source appears to say.
Fact records what review/policy accepts as true.
Memory Object records why that accepted truth matters.
Context Package packages authorized context for a task.
Active Memory Pool holds temporary working context.
Observation records what happened during work.
Pending Claim waits for review before becoming truth.
```

## Storage Model

One physical database can hold many logical layers. That does not mean every
module can write every table.

```text
Same physical store is allowed.
Lifecycle ownership is separate.
Only the owning layer writes durable lifecycle state.
Other layers read through interfaces or projections.
```

### General Stores

| Store | Use |
| --- | --- |
| SQLite | Local default canonical runtime store. |
| Postgres | Optional provider for scale, wired (`OPTIMAL_STORE=postgres` at boot): the whole canonical store, replication and the NATS flows included. |
| Raw artifact storage | Preserved files, uploads, attachments, media, and raw source evidence. |

### Specific Stores And Projections

| Store/projection | Use |
| --- | --- |
| FTS tables | Lexical search acceleration. |
| Vector/chunk tables | Semantic retrieval and chunk-level context. |
| Cache directories | Parse/model/index acceleration; rebuildable. |
| ETS | Fast in-memory graph/knowledge backend. |
| RocksDB | Optional persistent graph/triple-store backend for specialized workloads. |
| Mnesia/Riak-style backends | Optional distributed graph/knowledge experiments. |
| Markdown files | Human-operable projection/editing surface. |
| Wiki/HTML/API/app views | Display/control projections over engine state. |

## Surface Model

Humans and agents should not have separate memory systems. They use different
surfaces over the same backend state.

| Surface | Human use | Agent/tool use |
| --- | --- | --- |
| Markdown | inspect and edit workspace files directly | read/write projection files when allowed |
| CLI | setup, initiate, inspect, search, render, verify | deterministic local control surface |
| API | dashboards, apps, services | programmatic access |
| MCP/tools | agent-safe commands | governed tool calls |
| A2A agents | rarely direct; configured as collaborators | delegated agent work and returned artifacts |
| Wiki/export | browse and share readable state | load curated/cited pages |
| Context Packages | rarely inspected directly | primary task context for agents |
| Active Memory Pools | task collaboration view | task-local working memory |

## Setup Flow

There are two setup paths.

Use `optimal.initiate` when the user starts with messy context:

```text
messy dump
  -> Source Package
  -> setup Claim
  -> conservative Node candidates
  -> applied workspace Nodes by default
  -> proposed integrations remain disabled
  -> optional review-only topology requests
```

Use `optimal.setup` when the user already knows the structure:

```text
workspace slug/name
  -> standard Node Types
  -> starter Nodes or provided Nodes
  -> rhythm files
  -> AGENTS.md projection
  -> workspace export records
```

## Integration Flow

External systems do not become trusted memory automatically.

```text
MCP / connector / API / script / cron / tool call / A2A delegation
  -> registered tool or connector definition
  -> credentials/scopes/partition policy
  -> governed execution
  -> raw output preserved as Source Package or observation
  -> pending Claim
  -> review/policy promotion
```

The integration surface can be general or specific:

| Integration type | General or specific? | Example use |
| --- | --- | --- |
| MCP server | General tool protocol | calendar, docs, repo, task manager access |
| Connector | Product-specific sync adapter | mail, tickets, CRM, source control |
| API adapter | Specific integration | a custom internal service |
| A2A agent | Agent collaboration | specialist review, partner/supplier agent, delegated long-running task |
| Script/cron | Specific local automation | daily import, report generation, backup |
| Model call | Governed model operation | classification, extraction, summarization, judging |

## Self-Learning Loop

The engine learns through governed loops, not by silently mutating truth.

```text
work happens
  -> observation
  -> pending Claim
  -> reviewed Fact
  -> Memory Object update
  -> repeated Episodes / Details
  -> Workflow Trace
  -> Generalized Workflow
  -> Procedural Memory Object
  -> Skill Package
```

This lets agents improve the workspace without bypassing human or policy review.

## What Good Looks Like

A reader can trace an answer to the original section, see who approved a change and check which version is in effect.
A second caller can only follow that link if they have the relevant grants.
An operator can identify which records to restore and which indexes to rebuild.

[Compare the stores](STORAGE-AND-PROJECTION-MAP.md) and [rehearse a restore](../guides/installation-and-deployment.md#backup-and-restore) on an isolated copy.
The [disposable fixture recipe](../guides/installation-and-deployment.md#isolated-fixture-verification) writes test records.
Keep those tests away from live workspaces.

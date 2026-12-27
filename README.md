# Optimal Engine

[![Release v0.6.0](https://img.shields.io/badge/release-v0.6.0-2563eb.svg)](https://github.com/Miosa-osa/OptimalEngine/releases/tag/v0.6.0)
[![API v1](https://img.shields.io/badge/API-v1-315da8.svg)](docs/reference/api.md)
[![Elixir 1.17+](https://img.shields.io/badge/Elixir-1.17%2B-6946a0.svg)](GETTING_STARTED.md#build-tools)
[![MIOSA CI](https://img.shields.io/badge/CI-MIOSA-2b3e59.svg)](.miosa/automations.yml)
[![Apache 2.0](https://img.shields.io/badge/license-Apache_2.0-087e68.svg)](LICENSE)

**One governed data layer for every application.**

Optimal Engine is the data and knowledge layer behind [MIOSA](https://miosa.ai).
Connect it to the software you already use or build a new interface on top of it.
It gives people, apps and AI agents a shared brain across organizations, workspaces and projects.
Your web, mobile and desktop interfaces can use one source of truth for data and decisions, with different permissions for each caller.

[Run it](#quick-start) · [Connect an app](docs/guides/multiple-organizations.md#one-delivery-three-interfaces) · [MIOSA and self-hosting](#where-it-runs) · [Architecture](#architecture) · [Developer guides](#choose-an-interface) · [Benchmarks](#benchmarks)

## One delivery, three interfaces

A driver marks delivery `D42` as delivered on a phone.
Dispatch sees the new status on its dashboard, and an AI assistant can answer “Has D42 arrived?”
All three read the same record.
Only the driver’s key can update it.

![The dashboard, driver app and assistant use separate permissions through an application server. Optimal Engine checks each request against the same delivery record.](docs/assets/application-layer.png)

**Your application** handles sign-in, presentation and business rules.
Its server chooses a key for each caller and decides which fields a user can change.

**Optimal Engine** checks the caller’s tenant, workspace, collection and allowed operations on authenticated app data requests.
Bind a key to an owner and set the collection’s owner field to restrict a driver to their own deliveries.
The Engine records the identity behind each write and rejects stale edits when you supply a record version.

[Run the example](docs/guides/multiple-organizations.md#check-the-boundary-yourself) to verify that both readers see the change and that the Engine rejects an unauthorized write and a stale edit.
[See the app data API](docs/guides/app-data-api.md) for schemas, keys and change feeds.

## What can you build with it?

- **An application database.** Define [typed collections](docs/guides/app-data-api.md), query records, attach files, apply schema migrations and commit related changes in a transaction.
  Apps can follow a change feed to keep other systems in sync.
- **A knowledge base for multiple businesses.** Organize [documents and conversations](docs/guides/integrations-and-imports.md) by owner and project.
  Connect people, processes and decisions in a graph that points back to the evidence.
- **A shared record of decisions.** Preserve the original source, review claims and track when an accepted fact changes.
  A citation can still open the exact revision that informed an earlier decision.
- **Context for AI agents.** Combine [text, vector and graph retrieval](docs/reference/search-architecture.md) to assemble relevant sources under the caller’s permissions.
  Agents can retrieve context over HTTP or MCP and record the result of their work.
- **Workflows with a history.** Track [commitments, owners and follow-ups](docs/guides/operating-layer.md).
  An authorized tool can act on a decision and return its receipt as evidence.

## Where it runs

The Engine owns the records, knowledge and access rules.
The deployment determines who runs the infrastructure.

**MIOSA Cloud.** MIOSA offers Optimal Engine as a [managed database](docs/guides/miosa-managed-engine.md).
The platform provides the durable volume, credentials and backups.
Your applications and agents connect over the Engine API.
The current managed template starts a workspace-scoped Engine.

**MIOSA Desktop.** A local Engine runs on your computer.
Check the installed version before using a new capability, since Desktop updates have a separate release schedule.

**Self-hosted.** Run the open-source Engine on your laptop, your own servers or your cloud.
You control storage, network access, keys, backups and upgrades.
The [installation guide](docs/guides/installation-and-deployment.md) covers source, container and server deployments.

## What’s new in v0.6.0

[Version 0.6.0](https://github.com/Miosa-osa/OptimalEngine/releases/tag/v0.6.0) adds project libraries with private and shared histories.
Change Agent can propose an edit with a reason, a diff and citations.
Reviewers choose when the approved version becomes the reference.
[Follow an example](#project-libraries) or [compare the changes](https://github.com/Miosa-osa/OptimalEngine/compare/v0.5.0...v0.6.0).

Upgrading from 0.5.0 runs migrations 95 through 99.
[Back up the store and read the upgrade notes](docs/guides/versioning-and-releases.md#upgrade-notes) before first boot.

## Quick start

**Want a prebuilt server?**
Download [a server for Apple silicon or Linux x86-64](https://github.com/Miosa-osa/OptimalEngine/releases/tag/v0.6.0) and [verify its signature](docs/guides/versioning-and-releases.md#verify-a-download) before extracting it.
[Start the downloaded server](docs/guides/versioning-and-releases.md#start-a-downloaded-server) with a temporary store on your machine.

**Working from source?**
From the root of this checkout, run one complete check with sample data.
You need the [build tools](GETTING_STARTED.md#build-tools), a free loopback port and a clean shell without production settings.

```bash
proof_dir=$(mktemp -d)
DATA="${proof_dir:?}" PORT=4211 \
  scripts/proof-engine-only.sh
```

The script fetches dependencies, starts an authenticated local Engine, creates a workspace and saves a supplier note.
It compares the search result with the answer's citation, reopens the original text and stops the server.

```text
TOPOLOGY_MATCH=true
CITATION_MATCH=true
AUTHORITY_STATUS=200
...
PASS engine-only quickstart
```

The temporary data stays on disk.
See [setup and cleanup](GETTING_STARTED.md) to inspect the results in `$proof_dir` and remove the sample store.

**Want to keep the server running?**
Follow the [source or Docker quickstart](docs/guides/quickstart.md) to create a key and workspace, search by hand and inspect the citation.

**Already have a server?**
With a [configured client](docs/guides/cli.md), check which Engine and identity you are using before importing data.

```bash
apps/cli/optimal doctor
apps/cli/optimal version
apps/cli/optimal whoami
```

This checkout targets application `0.6.0`, API `v1`, contract schema `1` and migration `99`.
Desktop, managed and self-hosted builds can differ.
Look for `governed_library_v1` in the running server's capabilities before using project libraries.

## Architecture

### Multiple organizations in one Engine

Suppose Northline Group runs a freight carrier and a supply company.
Both call a workspace “Operations.”
A dispatcher asking about deliveries should get the carrier’s playbook, even when the supply company has a document with the same title.

![Northline Group contains two organizations. Each has an Operations workspace with a separate project, Dispatch or Purchasing.](docs/assets/organization-map.png)

1. **Tenant.** The authenticated key identifies the outer data boundary.
   Use distinct tenants for businesses that require independent isolation.
2. **Organization.** A tenant can represent [multiple companies, divisions or ventures](lib/optimal_engine/organization.ex).
   Each organization groups its own workspaces.
3. **Workspace.** Applications, people and agents work with the records and sources their keys permit.
   Use the returned IDs when display names repeat.
4. **Node and project.** A node represents something the workspace tracks, such as a team, process or product.
   A project library binds to a node and checks an explicit project grant.
   A private library also checks its owner.

[Try the two-organization example](docs/guides/multiple-organizations.md) to create the same delivery ID in both workspaces and verify that a Freight key cannot open the Supply record.

An operator can run the Engine in [organization or single-workspace mode](docs/guides/scope-and-portability.md).
Size a deployment for its data, traffic and write volume using the [sizing guide](docs/guides/sizing-and-presets.md).

### What counts as true?

A dispatcher writes, “Scheduling signs off deliveries.”
Search can find the note immediately.
An agent can quote who said it and when.
The operating policy stays in effect until an authorized reviewer adopts a change.

![The original note is searchable. A separate review determines whether to accept the claim. The caller sees only permitted context.](docs/assets/evidence-flow.png)

- **Sources and signals** preserve the original input and [classify what it contains](docs/concepts/signal-theory.md).
- **Claims and facts** record what a person or policy [accepted as true](docs/guides/reconstructive-memory-and-optimality.md), the evidence and when it applied.
- **Taxonomy** gives the team a [common vocabulary](docs/guides/naming-and-aliases.md), including aliases such as “night crew” and “night shift.”
- **Ontology** defines which kinds of things a relationship can connect.
  For example, a team can own a process.
- **The knowledge graph** records a specific relationship, such as Scheduling owning sign-off, and [links it to the cited section](docs/guides/library-walkthrough.md#record-who-owns-sign-off).
- **Guardrails** determine [which records a caller can use](docs/guides/interfaces-and-publishing.md#api-grants-and-identity), who can review a claim and who can adopt a new reference.

### How the data is stored

The default SQLite store holds application records, sources, full-text indexes, vectors and the graph edges used for retrieval.
The filesystem holds assets and workspace views.
The Engine can rebuild caches and the graph mirror.
[PostgreSQL](docs/guides/postgres-provider.md) is an alternative storage provider for deployments that need more concurrent writers.

[Data flow and storage](docs/architecture/STORAGE-AND-PROJECTION-MAP.md) · [Architecture and tests](docs/architecture/ARCHITECTURE-COVERAGE-MATRIX.md) · [Data model](docs/reference/data-model.md)

## Project libraries

The night shift still sees Dispatch listed as the approver.
Scheduling is taking over.
Here is how the team changes the playbook without rewriting the record of earlier deliveries.

| Step | What happens | Current reference |
| --- | --- | --- |
| Capture | Save the playbook and the dispatcher's note separately. | Dispatch |
| Propose | Change Agent records the edit, reason and evidence. | Dispatch |
| Review | A human approves the exact proposal. | Dispatch |
| Adopt | A reviewer selects the approved revision as the reference. | Scheduling |

An earlier citation still opens the revision it quoted.
A private draft stays with its owner.
To share across Engines, a publisher selects the approved content and the recipient verifies the transfer.

[Walk through a change](docs/guides/library-walkthrough.md) · [Set up a project](docs/guides/governed-library.md) · [Move an approved copy](docs/guides/governed-library.md#transfer-an-approved-copy)

## Choose an interface

| For | Start with |
| --- | --- |
| A person or script calling a running Engine | [HTTP client and MCP server](docs/guides/cli.md) · [API reference](docs/reference/api.md) |
| A coding agent in a checkout | [Agent instructions](AGENTS.md) · [Local wrapper](docs/guides/agent-cli-sop.md) |
| An application developer | [TypeScript SDK](sdks/typescript/README.md) · [Python SDK](sdks/python/README.md) · [Example app](sdks/typescript/examples/todo-app.ts) |
| A system integrator | [Connectors](docs/guides/connectors.md) · [Replication](docs/guides/replication.md) · [Exports](docs/guides/packages-and-exports.md) |
| A team operating a service | [Installation, backups and upgrades](docs/guides/installation-and-deployment.md) · [MIOSA-managed Engine](docs/guides/miosa-managed-engine.md) |

For a shared service, require authentication, give each caller explicit scopes and restrict workspace access.
Local operators with direct store access have broader privileges.
Keep keys and runtime data out of Git.

[All documentation](docs/README.md) · [Agent and tool boundaries](docs/guides/tool-surfaces-and-loops.md) · [Backup and recovery](docs/guides/installation-and-deployment.md)

## Benchmarks

**Do organizations stay separate?**

We ran the [two-organization example](docs/guides/multiple-organizations.md) at a larger scale on the [published v0.6.0 server](https://github.com/Miosa-osa/OptimalEngine/releases/tag/v0.6.0).
One tenant held 100 synthetic organizations, each with an Operations workspace and the same 100 delivery IDs.
All 10,000 records matched before and after a restart.
All 200 attempts to read a neighboring workspace with the wrong key returned HTTP 403.
This checks isolation on a single SQLite store with one client.
It does not measure maximum capacity.

**How well does retrieval work?**

In a recorded LoCoMo run, the opt-in Candidate Portfolio found at least one labeled source in the first 100 results for **1,476 of 1,536 scorable questions** (96.094%).
Four of the 1,540 questions had no labeled source.

That run measures retrieval.
Answer accuracy for this configuration remains unmeasured.
[Check the counts and latency](benchmarks/RESULTS.md) or [run the benchmarks](benchmarks/README.md) on your own hardware.

The [project isolation test](benchmarks/scripts/library_isolation_load.py) checks a different question.
Can 25 owners search one shared project and open the right private document every time?
In the [0.6.0 release run](https://github.com/Miosa-osa/OptimalEngine/releases/tag/v0.6.0), all 10,000 search and open pairs returned the expected citation, with zero results belonging to another owner.
The test used 100 synthetic documents per owner on SQLite.

## Development

Read [the build contract](engine-contract.json) and [release guide](docs/guides/versioning-and-releases.md) before comparing builds.
[MIOSA CI](.miosa/automations.yml) defines the checks for Forge pushes.

```bash
python3 scripts/agent_control_plane.py
mix format --check-formatted
MIX_ENV=test mix compile --warnings-as-errors
mix test
```

[Contributing](CONTRIBUTING.md) · [Docs site](apps/docs/README.md) · [Roadmap](docs/ROADMAP.md) · [Releases](https://github.com/Miosa-osa/OptimalEngine/releases) · [Tags](https://github.com/Miosa-osa/OptimalEngine/tags) · [Changelog](CHANGELOG.md) · [Report an issue](https://github.com/Miosa-osa/OptimalEngine/issues)

## License

[Apache License 2.0](LICENSE).

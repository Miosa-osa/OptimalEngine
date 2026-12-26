# Optimal Engine

**Self-hosted memory for people, applications and AI agents.**
Bring notes, files, messages and tool results into a workspace.
Ask a question, open the exact text behind the answer and check whether a later decision changed it.

[Quick start](#quick-start) · [Project libraries](#project-libraries) · [Architecture](#architecture) · [Benchmarks](#benchmarks) · [Documentation](docs/README.md)

## What does the agent know?

> “Renewal call with the supplier moved to the 14th.
> The contract review is still open.”

A week later someone asks, “Did we approve the contract?”
Search can surface the note and cite it.
The note establishes that review was open at the time.
Approval would need its own evidence.

That distinction matters when different teams, tools and agents work from the same records.
Optimal Engine keeps the source, tracks decisions separately and lets a reader check what changed.

## Quick start

**Want a prebuilt server?**
Get the [latest release](https://github.com/Miosa-osa/OptimalEngine/releases/latest) and [verify its signature](docs/guides/versioning-and-releases.md#verify-a-download) before extracting it.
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

## Project libraries

A dispatcher records a correction to the night shift playbook.
The old playbook says Dispatch signs off deliveries.
Scheduling now owns that step.
When should the next shift see the change?

| Step | What happens | Current reference |
| --- | --- | --- |
| Capture | Save the playbook and the dispatcher's note separately. | Dispatch |
| Propose | Supply the edit and cite the note. Change Agent records the reason, evidence and diff. | Dispatch |
| Review | A human approves the exact proposal. | Dispatch |
| Adopt | A reviewer selects the approved revision as the reference. | Scheduling |

An earlier citation still opens the revision it quoted.
A private draft stays with its owner.
To share across Engines, a publisher selects the approved content and the recipient verifies the transfer.

[Walk through a change](docs/guides/library-walkthrough.md) · [Set up a project](docs/guides/governed-library.md) · [Move an approved copy](docs/guides/governed-library.md#transfer-an-approved-copy)

## Architecture

**Scope comes first.**
The key identifies the tenant.
An organization groups workspaces.
A project library binds to an existing node in a workspace and requires an explicit project grant.
Private and team libraries have separate histories.
[See the hierarchy](docs/README.md#where-does-a-record-belong) and [choose stable names](docs/guides/naming-and-aliases.md).

**Two paths from the same note.**
A search can find the original immediately.
An agent assembling reviewed context can use the facts the team has accepted.

```mermaid
flowchart LR
  note["Supplier note"] --> search["Search the workspace"]
  search --> cite["Open the citation"]
  note --> claim["Propose a claim"]
  claim --> review{"Accepted?"}
  review -->|Yes| fact["Fact with history"]
  fact --> context["Agent context"]
  review -->|Pending or declined| evidence["Keep the evidence"]
```

| Question | How the Engine handles it |
| --- | --- |
| What did someone say? | A [source and its signal](docs/concepts/signal-theory.md) preserve the input and describe how to process it. |
| What have we accepted? | A [claim](docs/guides/reconstructive-memory-and-optimality.md) can become a fact through review. Corrections leave a history. |
| What does “night crew” mean? | The [taxonomy](docs/guides/governed-library.md#name-the-facts-and-check-them) records preferred terms and aliases. The ontology defines which kinds of things can be linked. |
| Who owns the handoff? | A [graph assertion](lib/optimal_engine/library/graph.ex) connects two specific term versions to a section of evidence. |
| What can this agent use? | [Permissions](docs/guides/interfaces-and-publishing.md#api-grants-and-identity) limit access. A context package assembles relevant material for the task. |

The default local store is SQLite.
It holds the records, full-text index, vectors and graph edges used in retrieval.
Files hold assets and workspace views.
The graph mirror and caches can be rebuilt.

[Implementation map and tests](docs/architecture/ARCHITECTURE-COVERAGE-MATRIX.md) · [Data flow and storage](docs/architecture/STORAGE-AND-PROJECTION-MAP.md) · [Retrieval pipeline](docs/reference/search-architecture.md) · [Scope and portability](docs/guides/scope-and-portability.md)

## Choose an interface

| For | Start with |
| --- | --- |
| A person or script calling a running Engine | [HTTP client and MCP server](docs/guides/cli.md) · [API reference](docs/reference/api.md) |
| A coding agent in a checkout | [Agent instructions](AGENTS.md) · [Local wrapper](docs/guides/agent-cli-sop.md) |
| A product embedding the Engine | [App data API](docs/guides/app-data-api.md) · [Connectors](docs/guides/connectors.md) |
| A team operating a service | [Installation, backups and upgrades](docs/guides/installation-and-deployment.md) · [MIOSA-managed Engine](docs/guides/miosa-managed-engine.md) |

For a shared service, require authentication, give each caller explicit scopes and restrict workspace access.
Local operators with direct store access have broader privileges.
Keep keys and runtime data out of Git.

## Benchmarks

In a recorded LoCoMo run, the opt-in Candidate Portfolio found at least one labeled source in the first 100 results for **1,476 of 1,536 scorable questions** (96.094%).
Four of the 1,540 questions had no labeled source.

That run measures retrieval.
Answer accuracy for this configuration remains unmeasured.
[Check the counts and latency](benchmarks/RESULTS.md) or [run the benchmarks](benchmarks/README.md) on your own hardware.

## Development

Read [the build contract](engine-contract.json) and [release guide](docs/guides/versioning-and-releases.md) before comparing builds.
[MIOSA CI](.miosa/automations.yml) defines the checks for Forge pushes.

```bash
python3 scripts/agent_control_plane.py
mix format --check-formatted
MIX_ENV=test mix compile --warnings-as-errors
mix test
```

[Contributing](CONTRIBUTING.md) · [Docs site](apps/docs/README.md) · [Roadmap](docs/ROADMAP.md) · [Release history](CHANGELOG.md) · [Forge](https://forge.miosa.ai/osa/optimal-engine) · [GitHub](https://github.com/Miosa-osa/OptimalEngine)

## License

[Apache License 2.0](LICENSE).

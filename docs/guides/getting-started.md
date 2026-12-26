# Develop in a local checkout

Use this guide to create a sample workspace, inspect its files and render a wiki page with the native tools.
For a running HTTP service, follow the [authenticated quickstart](quickstart.md).
For a single automated check, [start here](../../GETTING_STARTED.md).

## 1. Prerequisites

Install the [build tools](../../GETTING_STARTED.md#build-tools).
Use a dedicated checkout and a fresh shell with no credentials or remote provider settings.
Native tasks can write directly to the local store.

Optional tools include Node for app development, Ollama for local models and [media extractors](../reference/multimodal-open-source-stack.md) for OCR, audio or video.

## 2. Clone and compile

```bash
git clone https://github.com/Miosa-osa/OptimalEngine.git
cd OptimalEngine
export OPTIMAL_ENGINE_ROOT="$PWD/.optimal/workspaces"
mkdir -p "$OPTIMAL_ENGINE_ROOT"
make install
```

Keep this shell for the remaining commands.
The explicit root keeps local workspace views separate from tracked source files.

## 3. Bootstrap the sample

```bash
make bootstrap
```

This starts a temporary runtime, applies migrations to the development database and ingests the sample workspace.
When the command returns, continue with the native tasks below.

## 4. Verify an HTTP server separately

Skip this step when you only need the native commands.
To inspect the HTTP API, run `make dev` in the same shell on a free port.
In another terminal on the same machine, check the development service.

```bash
curl -fsS http://127.0.0.1:4200/api/health
curl -fsS http://127.0.0.1:4200/api/stores
```

The standard launcher defaults to port 4200.
It creates `.optimal/connector_key` when `CONNECTOR_KEY` is unset.
The HTTP examples assume trusted local development mode.
For shared environments, [configure authentication and grants](interfaces-and-publishing.md#api-grants-and-identity).

[Audit the store and verify a backup](quickstart.md#verify-a-backup) with an authorized client.
Use [a disposable environment](installation-and-deployment.md#isolated-fixture-verification) for probes that write diagnostic fixtures.
Stop `make dev` before using the native Mix tasks below against the same database.

## 5. Understand Signals Before Dumping Data

Optimal Engine does not treat every input as generic text. It classifies input
as a Signal:

```text
Signal = Mode + Genre + Type + Format + Structure
```

That breakdown tells the engine how to route, parse, review, package, and
retrieve the input. Read [Signal theory](../concepts/signal-theory.md) before
building serious workspaces.

## 6. Choose A Workspace Setup Path

Choose one path.
For existing notes, prepare a local `setup.md` with sample text and run the initiation command.

```bash
mix optimal.initiate my-workspace --name "My Workspace" --dump setup.md
```

This creates the workspace, preserves the dump as evidence, applies
conservative Node candidates, writes markdown projections, and leaves detected
integration/tool surfaces disabled until the user scopes credentials and
permissions. For stricter environments, add `--review-only` and approve
individual topology requests later with `mix optimal.topology approve <id>
--workspace <workspace-id> --apply`.

If the user needs help creating that dump, use the starter prompts:

```text
templates/starter-prompts/workspace-initiation.md
templates/starter-prompts/company-wiki-import.md
templates/starter-prompts/package-inventory.md
templates/starter-prompts/agentic-loop-design.md
templates/starter-prompts/youtube-learning-import.md
templates/starter-prompts/interface-and-publishing-plan.md
```

Use setup when the user already knows the initial structure:

```bash
mix optimal.setup my-workspace --name "My Workspace"
```

Add explicit Nodes:

```bash
mix optimal.setup my-workspace \
  --node project:launch-plan:"Launch Plan" \
  --node person:founder:"Founder" \
  --node operation:weekly-review:"Weekly Review"
```

## 7. Understand What Was Created

The hierarchy is:

```text
Tenant
  -> Organization
    -> Workspace
      -> Node graph
```

A workspace holds typed nodes.
A [library binding](governed-library.md#set-up-a-project) can attach a project to an existing operation such as `weekly-review` without changing its type.

```text
Workspace
  -> Project Node
  -> Person Node
  -> Product Node
  -> Operational Node
  -> Context Node
  -> Learning Node
```

Inspect topology:

```bash
mix optimal.topology --workspace default:my-workspace
```

## 8. Know Where Data Lives

Local default runtime state:

```text
.optimal/index.db
.optimal/cache/
.optimal/connector_key
```

These files are created locally and ignored by git.
They are not part of the repository and should not be copied into public setup docs, commits, Source Packages, Context Packages, or markdown workspaces.

Workspace projection files:

```text
my-workspace/
  AGENTS.md
  rhythm/
  nodes/
    first-project/
      context.md
      signal.md
      packages/
```

Important distinction:

```text
SQLite/Postgres = canonical runtime state
raw artifacts   = preserved source evidence
indexes/caches  = rebuildable acceleration
markdown/wiki   = projection and editing surface
```

See [Storage and projection map](../architecture/STORAGE-AND-PROJECTION-MAP.md)
for the full storage map.

For local, Docker, team, enterprise, and multimodal setup options, read
[Installation and deployment](installation-and-deployment.md).

## 9. Ingest Or Search

Ingest a quick text Signal:

```bash
mix optimal.ingest "Customer asked about pricing and wants a follow-up" --genre note --workspace default:my-workspace
```

Search:

```bash
mix optimal.search "pricing" --workspace default:my-workspace
```

Ask:

```bash
mix optimal.rag "what changed about pricing?" --workspace default:my-workspace
```

## 10. Render Human-Facing Projections

Render a workspace tree:

```bash
mix optimal.wiki render-tree --workspace default:my-workspace
```

Render the starter node page using the slug from the default setup.

```bash
mix optimal.wiki render-node first-project --workspace default:my-workspace
```

Check a page:

```bash
mix optimal.wiki check node-first-project --workspace default:my-workspace
```

## 11. Use With Agents

For Codex, Claude Code, MCP clients, scripts, or app agents, use this sequence:

```text
inspect topology
  -> retrieve governed context
  -> work inside task scope
  -> use registered tools
  -> record observations
  -> create pending Claims
  -> let review/policy promote Facts
  -> render projections from engine state
```

Read [Agent and CLI SOP](agent-cli-sop.md) before wiring agents to tools,
connectors, scripts, or APIs.

## 12. What To Read Next

- [Engine structure](../architecture/ENGINE-STRUCTURE.md)
- [Storage and projection map](../architecture/STORAGE-AND-PROJECTION-MAP.md)
- [Installation and deployment](installation-and-deployment.md)
- [First workspace story](first-workspace-story.md)
- [Signal theory](../concepts/signal-theory.md)
- [Integrations and imports](integrations-and-imports.md)
- [Interfaces and publishing](interfaces-and-publishing.md)
- [Tool surfaces and loops](tool-surfaces-and-loops.md)
- [Agentic loops](agentic-loops.md)
- [Packages and exports](packages-and-exports.md)
- [Agent and CLI SOP](agent-cli-sop.md)
- [Mix tasks](mix-tasks.md)
- [Build goal alignment](../reference/build-goal-alignment.md)

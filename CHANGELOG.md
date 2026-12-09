# Changelog

All notable changes to the Optimal Engine are documented here.
Format follows [Keep a Changelog](https://keepachangelog.com/).

## [0.5.0] - 2026-12-09

### Added
- **Forge CI automations**: `.miosa/automations.yml` defining 6 parallel CI checks (2-partition Elixir suite with PostgreSQL and DuckDB, pinned Elixir 1.19.5 format/compile/version/API-reference check, Client CLI and MCP release archives, MCP server tests, and Agent Control Plane integrity).
- **Async storage audits and workspace controls**: `POST /api/stores/audit/jobs` and `GET /api/stores/audit/jobs/:id` for non-blocking deep audits, `POST /api/signals/:id/node` for signal filing, `PUT /api/workspaces/:id/data-class` for workspace data-class policy, and `GET /api/graph/daily-counts` plus newest-first `GET /api/graph` pagination (`limit` up to 1000, `sort`, `group_by=day`) with node kinds included.
- **Per-signal restricted data-class safety**: `PUT /api/signals/:id/data-class`, ingest security labels, and per-signal restricted sync exclusion (holding restricted signals and lineage-derived `derivation_ledger`, `relationship_edges`, and `claims` rows even when the sync ceiling is raised to `restricted`).
- **Replication ledger redaction on erasure (migration 94)**: erased content leaves `sync_mutations`, unsealed `sync_capture`, and `sync_conflicts` inside the erasure transaction (`OptimalEngine.Sync.Redaction`), peers redact their copies via replicated `ledger_redactions` requests, NATS ledger subjects are purged, `mix optimal.ledger.redact` provides an idempotent backfill for prior erasures, and migration 94 stays sync-bridgeable across migration 93 peers.
- **Author provenance**: `author`, `created_by`, and `updated_by` fields across ingest, memories, reads, and the replication ledger.
- **Confidential workspace member policy and 143 canonical genres**: confidential member policy with distinct share enforcement, visible `authority_mode` in `/api/health`, and taxonomy alignment across `priv/genres.exs` and `GenreRegistry`.
- **Prebuilt signed Desktop OTP release bundles**: self-contained `darwin-arm64` and `linux-x64` OTP release tarballs with bundled native libraries and Ed25519-signed `SHA256SUMS` for 1-click Local Engine install in MIOSA Desktop.

### Changed
- **Search and graph performance**: parallel search execution, single-pass graph boost edge reads, lexical memory mode, connector activity log weighting, mailbox connector IDs, and embedder health timeout reporting.
- **Unregistered workspace write guard**: `WorkspaceAuthPlug` now defaults to denying HTTP writes targeting unregistered workspaces.

### Fixed
- **Busy-store background guard**: `OptimalEngine.Background` catches busy SQLite store timeouts in background timers instead of crashing the supervision tree.
- **Graph, capture, and entity extraction**: derived capture titles for untitled ingests, stop-word entity filtering, HTTP 413/503 responses on oversized or busy ingests, PostgreSQL entity insert node-kind lookups, deterministic ordered `LIMIT` queries, and fast-CPU calibration for the quadratic classification cost self-test.

## [0.4.0] - 2026-11-26

### Added
- **Multi-provider storage architecture**: PostgreSQL canonical store (`OPTIMAL_STORE=postgres`) alongside SQLite with verified SQLite-to-PostgreSQL migration and offsite backups, plus optional adapters for Qdrant vectors, Valkey cache, NATS JetStream queues, OpenBao secrets and transit sealing, and DuckDB/Parquet workspace analytics.
- **Replication and multi-org local Engine**: local-to-cloud replication with multi-organization tenant isolation on a single local Engine, home-ordered conflict resolution, additive cross-schema syncing, large-delete holds with payload digests and undo, and workspace bundle transfer.
- **App Data layer and typed SDKs**: collections, records, full-text and structured queries, transactions, change feeds, file attachments, data keys, and typed TypeScript and Python App Data clients.
- **Packaged client CLI and MCP server**: POSIX `optimal` (`oe`) client CLI and `@optimal-engine/mcp` server with bearer authentication, profile and waking-Engine handling, and single-step machine installer (`install-client.sh`).
- **Optimal Authority and VSM viability**: policy packs, scoped API keys and grants, evidence chains, VSM systems, Signal Theory proxy metrics, variety ratio, trajectory alerts, and System 3* audits.
- **Schema migrations through migration 93**: full append-only migration parity across SQLite and PostgreSQL.

### Changed
- Relicensed Optimal Engine under the Apache 2.0 license.
- Standardized the release toolchain on Elixir 1.19.5 and Erlang/OTP 28.5.0.5.

## [0.3.0] — 2026-06-11

### Added
- **Workspace initiation** — local CLI setup path for creating a workspace from
  messy context while preserving the setup dump as evidence.
- **Workspace topology spine** — canonical organization/workspace/Node model with
  standard Node Types, relationships, memberships, aliases, lifecycle state, and
  topology review paths.
- **Source-first Memory Core** — Source Packages, Claims, Facts, Memory Objects,
  Relationship Edges, and Derivation Ledger records now form the governed truth
  lifecycle.
- **Claim promotion gate** — observations and extracted assertions become pending
  Claims first; they cannot silently become Facts without review/policy.
- **Scope envelope** — intake, assets, connectors, retrieval, and API paths carry
  tenant/workspace/Node scope instead of relying on loose defaults.
- **Governed Context Packages** — retrieval now assembles structured context with
  authorization envelopes, evidence links, memory objects, asset projections, and
  refresh metadata.
- **Active Memory Pool spine** — task-scoped working state for human/agent work,
  loaded context, observations, stale-context refresh, and auditable closure.
- **Agent observation loop** — tool/model/agent outputs are captured as evidence
  and pending Claims before promotion into durable memory.
- **Governed connector execution** — connector runs can preserve raw payloads and
  attachments while recording governance and scope.
- **Multimodal asset spine** — raw assets, adapter runs, typed extraction
  projections, and adapter-derived Claims are stored under governed scope.
- **Wiki/export projection service** — markdown/wiki/HTML/API surfaces are treated
  as projections over engine state instead of the only source of truth.
- **Backend verification harness** — reality checks now cover topology, memory,
  retrieval/context, active pools, workflow/skills, governance, connectors,
  assets, evaluation, wiki/export, and compliance probes.

### Changed
- Public documentation now frames Optimal Engine as a backend operating engine
  for workspaces, agents, memory, retrieval, and projections rather than a
  desktop-first or wiki-only product.
- Projects are documented and modeled as one Node type inside a Workspace, not a
  peer of Workspace.
- Markdown is documented as a human/agent-operable projection and editing
  surface backed by database-owned runtime state.
- The old generic memory path is demoted behind the Memory Core lifecycle so
  durable truth flows through Source Package -> Claim -> Fact -> Memory Object.

### Fixed
- Workspace isolation leaks in graph/API/retrieval paths.
- Fact promotion lineage holes that could create source-less Facts.
- Stale Context Package refresh behavior.
- Public sample names and generated/local artifacts in public-facing docs.

## [0.2.0] — 2026-04-30

### Added
- **Multi-workspace isolation** — organizations contain workspaces; each workspace gets its own filesystem, wiki, config, and scoped queries
- **Memory primitive** — versioned memories with 5 typed relations (updates / extends / derives / contradicts / cites), soft-forget with reason, content-hash dedup, citation_uri on every memory
- **Proactive surfacing** — background Surfacer GenServer with 14-category subscription model, SSE push channel, webhook callbacks
- **Memory ↔ Wiki bridge** — bidirectional integration: memories promote to wiki, wiki claims extract as memories
- **API authentication** — bearer-token API keys with bcrypt-hashed secrets, scoped permissions
- **Rate limiting** — ETS-backed token bucket per API key/IP, X-RateLimit-* headers
- **Semantic grep** — `mix optimal.grep` + `GET /api/grep` with intent/scale/modality filters
- **4-tier workspace profile** — `GET /api/profile` returns static + dynamic + curated + activity in one call
- **5 typed recall endpoints** — `GET /api/recall/{actions,who,when,where,owns}` for cued memory recovery
- **Streaming RAG** — `GET /api/rag/stream` SSE endpoint streaming pipeline stages
- **Wiki contradiction detection** — 3 policies: flag_for_review / silent_resolve / reject
- **Per-workspace YAML config** — `.optimal/config.yaml` with visualizations, profile, grep, contradictions, memory, rate_limit sections
- **TypeScript SDK** — `@optimal-engine/client` with Vercel AI SDK + OpenAI Agents adapters
- **Python SDK** — `optimal-engine` with sync/async clients, LangChain + OpenAI Agents adapters
- **MCP server** — first-party stdio server with 9 tools for Claude Desktop / Cursor / Windsurf
- **Chrome browser extension** — MV3 web clipper with popup, options, context menu
- **Raycast extension** — 3 commands: search-memory, add-memory, ask-engine
- **Claude Code Skill** — `skills/optimal-engine/` with SKILL.md + 6 references + bootstrap.sh
- **Docs site** — SvelteKit static docs at `apps/docs/` with 21 pages
- **Docker deployment** — `deploy/` with multi-stage Dockerfiles + compose + prod overlay + auto-TLS
- **Desktop UI** — Foundation tokens, Org/Workspace switcher, 12 routes including /memory, /surface, /timeline, /heatmap
- **Marketing site** — landing with onion visualization, capabilities matrix, memory-failure section, on-disk convention
- **Schema migrations 026–030** — workspaces, surfacing, memories, content_hash, api_keys

### Changed
- Module rename: `OptimalEngine.Workspace` (nodes/skills) → `OptimalEngine.Topology`
- Module rename: `OptimalEngine.Topology` (YAML routing) → `OptimalEngine.Routing`
- `OptimalEngine.Workspace` now refers to the knowledge-base layer (multi-workspace)
- CI workflow optimized: paths-ignore for non-Elixir files, concurrency groups, single matrix entry

### Fixed
- FTS search workspace_id scoping (rows without workspace_id in SELECT caused MatchError)
- Grep SQL placeholder numbering bug (?1 then ?3 skipping ?2)

## [0.1.0] — 2026-04-18

### Added
- Initial public import: pipeline, memory, connector, wiki, API, and workspace
  foundations.

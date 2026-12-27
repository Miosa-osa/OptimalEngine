# Optimal Engine Notes

- 2026-07-08: The repo-native `bin/optimal` wrapper is the standard agent-facing command surface for this checkout.
- 2026-07-08: Direct `mix optimal.*` is appropriate for engine development, but product/agent memory operations should use `bin/optimal` when available.
- 2026-07-08: SQLite is the durable local runtime store today.
- 2026-07-08: RocksDB is the default persistent local knowledge graph backend when the NIF is installed.
- 2026-07-08: ETS and Mnesia are fallback or alternate graph backends, not the default source of truth.
- 2026-07-08: BusinessOS must store app state in BusinessOS and knowledge/memory in Optimal Engine.
- 2026-07-08: Every integration must preserve tenant, organization, workspace, Node, and policy scope.
- 2026-07-08: Public defaults must be repo-relative or environment-driven.
- 2026-07-08: Private machine paths, connector keys, runtime stores, and user data do not belong in public commits.
- 2026-07-09: `CLAUDE.md`, `BOOT.md`, `OPTIONS.md`, and `SYSTEM.md` are public entry docs for agents and users.
- 2026-07-09: Claude users should get the same `bin/optimal boot/find/capture/aware/close` memory loop from repo docs without relying on a private checkout.
- 2026-07-09: Explicit `optimal.remember` CLI writes must use governed Memory Core intake, not only the older insight observation loop.
- 2026-07-09: CLI retrieval commands must pass workspace scope through to the retrieval layer so local source-checkout behavior matches API behavior.
- 2026-07-09: Blank embedding input is rejected before Ollama, absent optional routing YAML loads empty defaults without warning, and exhaustive connector/context assembly call sites no longer retain impossible error branches.
- 2026-07-09: Release runtime configuration must re-read database, cache, workspace, topology, RocksDB, and Ollama environment values because config.exs is evaluated when the release is built, not when a downloaded app starts it.
- 2026-07-09: Runtime environment overrides must preserve values already selected by environment-specific config when an override is absent, especially isolated test storage.
- 2026-07-20: Every workspace starts with an explicit `desktop_local` storage policy, and optional providers require configuration plus a successful health probe before they are reported as available.
- 2026-07-20: BusinessOS modules use scoped APIs and logical store contracts instead of physical databases, so local, self-hosted, cloud, and Fractal enterprise providers can change without creating a second product data model.
- 2026-07-20: Fractal Computing is an enterprise partner substrate for governed AI against a synchronized digital twin and is never a default local dependency or an unreviewed write path.
- 2026-08-13: Natural-language memory queries must normalize stop words and use ranked discriminating-term matches because raw FTS5 whitespace semantics require every token and silently miss otherwise valid memories.
- 2026-08-13: Unanchored Claims cannot participate in global conflict matching because missing subject, action, and object anchors otherwise make every accepted Fact appear contradictory.
- 2026-08-13: Updating a versioned Memory must create a new review-required Claim, and promotion must explicitly supersede the prior accepted Fact.
- 2026-08-13: Reconstructive recall must preserve traversal rank, prioritize distinctive cues, and reserve Context Package budget for canonical Facts so graph expansion cannot crowd correct evidence out.
- 2026-08-13: Behavioral benchmark seeding must honor API rate limits and support recorded-run resume because governed promotion creates several writes per case.
- 2026-08-13: Release benchmark reports must distinguish executed regressions, public data contracts, paced smoke measurements, and production qualification so a green harness cannot overstate coverage.
- 2026-08-13: Every benchmark history row carries the Engine commit and dataset SHA-256 hashes, and pass-to-fail changes are first-class regressions.
- Authenticated endpoint benchmarks require both `--authenticated` and a scoped `OPTIMAL_BENCH_KEY`.
  A successful response measures the read path, while ranking and citation checks require fixtures with known answers.
- The schedule cost tests retire their synthetic workspaces on exit.
  Leaving 1,599 active fixtures made an unrelated scheduler test exceed its 60-second limit on PostgreSQL when it ran late in the suite.
- 2026-08-13: Semantic embedding hashes must cover the exact searchable representation, including contextual metadata and task prefixes, rather than canonical Memory content alone.
- 2026-08-13: Benchmark evidence addresses and gold labels are evaluation metadata, not retrieval features, and contextual retrieval projections must exclude them.
- 2026-08-13: Named Memory embedding projections require `(memory_id, model)` identity; keying only by Memory silently replaces earlier projections and makes ensemble results invalid.
- 2026-08-13: LoCoMo multimodal preparation preserves source captions but excludes generated image queries, URLs, evidence addresses, answers, and gold labels from Retrieval Documents.
- 2026-08-13: Compatible semantic projections use max-similarity fusion because rank-agreement fusion suppresses unique modality evidence by rewarding redundant hits.
- 2026-08-13: Semantic profile routing is deterministic from the Evidence Plan intent; inference uses contextual Retrieval Documents while other intents retain text-plus-multimodal fusion.

- 2026-09-08: Agent authority now has an explicit registry and adversarial structural validator.
Historical architecture reports remain evidence and cannot own current concepts.
Cross-repo execution compatibility and governed API authorization require runtime tests, not documentation assertions alone.

- 2026-09-08: Current setup docs now separate read-only live health/storage audit from fixture-writing reality checks, with a single disposable verification recipe.
- 2026-09-08: The authority index classifies historical evidence explicitly; directory membership and index links do not independently grant normative authority.
- 2026-09-08: Canopy checkout preflight validates the source/task contract and does not attest a separately running Engine HTTP process or sandbox trusted local execution.
- 2026-09-08: Reproduced and fixed the advertised OPTIMAL_AUTH_REQUIRED flag being ignored at runtime; literal true/false now override the configured auth setting, absence preserves it, and invalid values fail configuration.
- 2026-09-08: Report fixtures A-G have distinct structural, runtime, and administrative evidence; natural-language contradictions, historical retrieval poisoning, and universal independent red-team closure are not established by the structural validator.
- 2026-09-08: The wrapper health probe now forwards bearer credentials and refuses local-store fallback after a reachable HTTP failure; black-box tests cover authentication failures, denied writes, and intentional unconfigured default-local no-response fallback without using a real database.
- 2026-09-08: CODEOWNERS now covers Markdown at every directory depth, including deployment guidance, so newly registered nested documents retain independent owner-review coverage.
- 2026-09-08: Candidate-owned permissive validators and all-success tests reproduced a false green; the trusted harness now runs prior validator/test expectations and preserves exact hashed positive/negative evidence with additive supersession.
- 2026-09-08: Initial ledger installation remains explicitly pending independent bootstrap review; existing base validator/tests still execute, while subsequent installed-baseline runs reject missing or rewritten evidence.

- 2026-09-08: Real fresh-agent missing-authority reviews correctly stopped with validator exit 1, but the initial evaluator rejected Codex's terminal `status=failed` event.
The exact event and causal lesson are retained under scripts/fixtures/fresh-agent, and a regression now verifies expected nonzero tool execution without changing the required permission or authority decisions.
- 2026-10-20: Graph edges moved to `graph_edges` (a new migration), unique per tenant and workspace; the baseline `edges` table kept one edge per endpoint pair and relation across all workspaces and never wrote `tenant_id`.
SQLite cannot widen a UNIQUE constraint in place and migrations must stay additive, so `edges` stays in the store unread for one release (`Store.Migrations.superseded_tables/0`); bundles and replicated changes that still name it are written to `graph_edges`.
An edge's tenant is its workspace's tenant, derived in the insert itself as `Store.insert_context` does for contexts; reads take the requester's tenant (API routes) or the workspace's own (`Graph.scope/1`).
- 2026-10-20: Rows written under a bare unregistered workspace id take tenant `default` (contexts and graph edges), so another tenant writing there lands in the default tenant's rows.
A 404 for other tenants' keys on bare ids was tried in #65 and dropped: the steward, entity, relationship and graph routes (#79, #92, #97, #99) let tenants share a bare id and filter each row by tenant, so the fix belongs at the writers.
- 2026-10-21: The upgrade's graph backfill state is a row per completed run in `graph_backfills` (engine state, never replicated), read per workspace by `Graph.backfill_status/1` and `GET /api/maintenance/graph`, because migration numbers float until merge and an automation cannot key on "after migration N".
A full run records a row with no workspace; a workspace run records that workspace.
`OptimalEngine.Release.graph_backfill/1` is the entry point on a release build, which has no mix.
An unregistered `<tenant>:<slug>` id now gives its contexts and edges the tenant its prefix names, when that tenant exists, instead of `default`.
- 2026-10-20: Intake classification costs about 100 ms for a 24 KB page and `Intake.process/2` runs one call at a time, so a bulk importer classifies ahead in parallel with `Intake.classify/2` and `Intake.known_entities/0` and passes `:classified`; the Notion importer measured 104.5 MB of Markdown and CSV (5,400 contexts) searchable in 280 s on an 8-core gate this way, against 695 s classifying inside intake.
- 2026-10-21: A graph backfill is recorded only when the claim pass ran and every edge write succeeded (`failed_edges` 0); the edge writers now build edge lists and one writer counts failed Store writes, so a partial run can never clear `backfill_needed`.
`Workspace.tenant_of/1` is the one Elixir-side rule for the tenant of a workspace id (row, then `<tenant>:` prefix, then default); the SQL inserts derive the same COALESCE.
The release and mix backfill boot the full application (HTTP listener, triple store), so the upgrade note says to stop the service first rather than adding a second maintenance route beside #56's job.
- 2026-10-20: The PostgreSQL store derives its schema from the SQLite migrations (run in memory and read back through SQLite's catalog), so the migrations stay the only schema definition and a type or default the derivation cannot map fails a test.
- 2026-10-20: The PostgreSQL store runs every connection at SERIALIZABLE and re-runs a transaction fun on a serialization failure instead of per-call-site row locks, because eight of the 51 transaction call sites check for an absent row before inserting and a row lock cannot protect a row that does not exist.
- 2026-10-20: PostgreSQL text columns use the C collation so ordering and comparison match SQLite's BINARY collation regardless of the database locale.
- 2026-10-20: PostgreSQL store indexes and constraints are named with a hash of their definition, the sync drops checks, foreign keys and unique indexes the plan does not have, and then compares the live catalog with the plan; a name kept across a changed definition would otherwise hide schema drift.
- 2026-10-20: A migration above the PostgreSQL baseline that moves or changes data needs a declared step in Store.Postgres.Steps, and seed rows reach a PostgreSQL database only when it is created. Until the first PostgreSQL store is deployed the baseline is the newest migration, so other PRs' migrations need nothing; the release that deploys one sets @frozen_baseline.
- 2026-10-20: PostgreSQL store statements inside a transaction run without a savepoint unless the caller passes recoverable: true, because more than 64 subtransactions per transaction overflow the per-backend cache and slow every snapshot on the server.
- 2026-10-20: The canonical store is chosen when the engine is compiled (OPTIMAL_STORE=postgres), and the provider inventory reports `selected` for sqlite and postgres, so a healthy PostgreSQL provider in a SQLite build is never mistaken for the engine's store.
- 2026-11-08: The canonical store is chosen when the Engine boots (OPTIMAL_STORE, read by config/runtime.exs) instead of when it is compiled; one build runs either store, and OptimalEngine.Store dispatches through a :persistent_term.
- 2026-10-20: The PostgreSQL store sends BEGIN and COMMIT as ordinary statements, because Postgrex closes the connection when a COMMIT issued through DBConnection's transaction callbacks fails, and SERIALIZABLE commits fail routinely under contention.
- 2026-10-20: Replication change capture is made of SQLite triggers; on a PostgreSQL store the sync scheduler says so once instead of retrying the install every 30 seconds. (Superseded: replication runs on PostgreSQL with PL/pgSQL capture triggers; see docs/guides/postgres-provider.md.)
- 2026-10-20: A PostgreSQL store refuses each feature it does not have by name (replication, app data collections, full-text search, and the SQLite-only statements), and does not start when its database holds replication or app data collection data, so an engine never runs on silently without them. (Superseded: every store feature but the ETS hot cache now works on PostgreSQL; see docs/guides/postgres-provider.md.)
- 2026-10-20: The SQL census runs in CI: every statement shape the suite runs that PostgreSQL refuses, rejects or leaves unordered must be on test/support/sql_census_allowlist.txt, so a new SQLite-only statement fails review instead of a PostgreSQL store.
- 2026-10-20: The SQL census classifies every statement shape but lists a statement the code runs on every table once (an allowlist line leaves quoted identifiers out), does not count an existence probe (SELECT 1 ... LIMIT 1) as unordered, and its write mode merges into the list instead of replacing it, because runs reach different statements; removing a line is a reviewed manual step.
- 2026-10-20: The PostgreSQL inventory (Storage.Postgres.unavailable/0) is checked both ways against the dialect: every refusal of Dialect.refusals/0 sits under a feature, and every name a feature lists is a refusal the dialect or the store makes.
- 2026-10-21: A graph edge records one asserter (`graph_edges.asserted_by`), and an edge two writers assert is recorded as asserted by nobody in particular, so an importer retracts only edges it holds alone; the insert is an upsert whose update runs only when a recorded asserter differs, so a repeat assertion, and any assertion of an edge already nobody's (all of intake's), writes nothing and captures no sync change.
- 2026-11-24: App data replicates as its change feed (`data_changes`), never as rows: the receiver replays each change through `AppData.Replication` into collections with tables of its own, checks the record against its schema and the change's base against its version, and records `version_conflict` or `schema_invalid` instead of writing; collection table names never travel, in sync or in a bundle, because they are interpolated into SQL.
- 2026-12-25 - The governed library stores each accepted text, reference choice, approval, and event together by scoped project.
  Section search is a projection that can be rebuilt without changing a citation.
  A controlled release carries selected text and an independently verifiable fingerprint, while private history stays local.
  Operators can use asynchronous backup status to wait for a large verified snapshot without retaining the initiating HTTP connection.
- 2026-12-25 - Project grants for the governed library are explicit on local and authenticated Engines, even when older resources allow access without an ACL.
  Multi-project questions reopen each reported citation under its own project grant and verify the exact section bytes.
  The lifecycle benchmark separates the time to record a proposal, approve a revision and make its citation searchable.

## Bounded SQLite readers for short library queries

An isolated 25-owner workload showed SQLite repeatedly opening the schema while answering short reads.
Two supervised read-only connections now start a new deferred transaction per checkout so permission checks and returned rows agree within a request.
Long reads retain independent connections, and PostgreSQL retains its repeatable-read pool.
Replay the burst and full workloads with `benchmarks/scripts/library_isolation_load.py` on disposable Engines before promotion.

## Intake and review consistency

Indexing, proposal review and enrollment must agree on the 1,024-section boundary, including the initial text before a heading.
An oversized document is rejected during intake without consuming its request ID or leaving a proposal that cannot be approved.
The SQL census checks fixture statements against a real PostgreSQL schema, so the snapshot test uses a unique, temporary row in a shared table and runs on both adapters.
Run `benchmarks/scripts/library_vocabulary.py` to verify scoped aliases, pinned citations and retractions across all five origin values.

## Scope and version history

Two workspaces can each have a page called `workspace-tree` in the same tenant.
Migration 97 includes workspace in the page key, so upgrade both ends before resuming sync.
The upgrade repairs citations whose page and source chunk agree on the workspace and leaves ambiguous links in place.
Use the migration fixture and the read gate tests when changing page keys, citation paths, history, or re-curation.
A write with no read grant must never recover prior content by repeating it or promoting it to a page.

## Imported source identity

Importing identical content in two tenants with the same workspace name used to leave the second tenant without its own source package.
Migration 98 adds tenant to the uniqueness rule and preserves existing source row IDs, dependent records, indexes and triggers.
Re-import affected sources with the original files to recover missing evidence.
The regression fixture checks this path with a second Notion import and verifies the source links in each tenant.

## Finding a granted library

A project grant can exist before its first capture, so project selection starts with the actor's grants.
The picker, CLI and MCP client all call the same read-only endpoint.
The workspace, visibility and key must still be checked when opening a project because permission can change after discovery.
A project bound to an archived node must disappear from discovery for that library.

## Snapshot verification

SQLite can return a clean integrity check for a zero-byte file.
An initialized Engine backup must contain data, and a failed step cannot certify a partially read result.
The optional large import fixture can leave a database over a gigabyte in size for later tests.
The asynchronous backup test must observe the terminal job response before deleting its directory.

## Tenant embedding windows

With the large import fixture present, an unrelated tenant's two-row window used to walk every imported chunk before discarding it.
Migration 99 and the maintenance queries use (tenant_id, workspace_id, id) for tenant-scoped work, including the first workspace and the cursor after a pause.
When both identifiers are supplied, they must match the chunk together.
The globally scoped maintenance command can still walk all workspaces.

## Subscription ownership and delivery

For API subscriptions, the issuing key owns the feed.
Two keys belonging to the same person can carry different grants.
Creating a subscription requires both read and write access.
Use the returned id for the event stream, pause, resume and delete requests, and supply the same workspace and key on each request.
When rotating a key, recreate its subscriptions with the new key.
Delivery checks the active key, workspace, reader grants and source citations before sending a real event.
The test endpoint exercises delivery with a synthetic slug only.
Legacy local subscriptions have no key owner, so keyed streams cannot attach to them.

## Restore retries

A second restore in the same second used to overwrite the first rollback file.
Each restore now uses a distinct suffix for the archive and its matching SQLite sidecars.
The offsite test checks the previous copy as well as the replacement after a second download.

## Disposable verification stores

Running the 100 MB import in the suite database made later backup duration depend on test order.
The scale test and standalone store proof now use the same per-run directory and a separate schema when PostgreSQL is selected.
Both wait for the child and remove their temporary data, including when a command exits with a failure.
PostgreSQL cleanup starts its own driver when launched from a cold CLI.
The ten-minute search and citation budget still starts at the import request.

## Tenant embedding query plans

The SQLite planner test uses EXPLAIN QUERY PLAN, a diagnostic that PostgreSQL rejects.
The SQL census generator recorded the three new diagnostic statements for the workspace and tenant windows.
A native PostgreSQL planner test now checks both predicates on the two indexed reads against data with competing tenants and workspaces.

## API key usage during concurrent reads

The key store records last use to the second.
A burst of 600 authenticated reads used to update the same row 600 times.
The verified row now avoids redundant tasks and a conditional write handles concurrent requests at the second boundary.
A temporary PostgreSQL counter measured two updates during the repeat run.
Each request still verifies the key and its revocation state.

## Outage simulation

A connecting socket could answer a PING after the test server went down.
The acceptor checked availability and registered its handler in separate calls, leaving a window in which the outage missed the handler.
Recording the handler and checking the mode now happen in the same call.
The socket regression sends its request only after the simulated outage begins.

## PostgreSQL deadline coverage

The retry limit and time budget are independent.
Short random delays can fit 25 conflicts inside 300 ms, as both a hosted test and a local replay showed.
The deadline regression now allows the initial attempt and no room for a retry, then checks the public error and retry telemetry.
The separate long-budget test still requires all 25 attempts.

## Key activity under long imports

One PostgreSQL 100 MB import made five background activity writes use up their retry budgets.
The timestamp update now runs alone at READ COMMITTED and locks the matching row with a conditional update.
The database rechecks revocation and the previous timestamp when a concurrent edit finishes.
This transaction only records usage.
It cannot grant a request or change the isolation level of the import.
The same import completed with all sampled citations and no exhausted activity retries.
A row contention regression waits for an actual blocked write and verifies the edit, timestamp and retry count.

## Recovery tests on busy machines

The scheduler test now finishes the boot install before removing its trigger and releases the writer after the blocked install returns.
The injected timeout ends before the recovery probe.
The installer test releases the held lock at the first wait, so archive verification time cannot preempt the check.

## Quality snapshots

A workspace score only counts as recorded after its snapshot insert succeeds.
An insert failure returns an error for that workspace and the rest of the scheduled pass continues.
The test suite runs the pass explicitly against both stores so its timer cannot race the tests that simulate an unavailable store.

## Startup and text search

The HTTP listener starts only after authentication has registered or rotated the configured key.
The first authenticated request must succeed on a fresh store without a retry.
A lexical search across all record types inherits lexical memory search unless the caller explicitly requests hybrid memory search.
A request for matching text should still finish when the embedding service is offline.

## Installed release checks

Use the registered workspace ID from the creation response for the whole conformance run, including scoped reads, operating-loop writes and cleanup.
A missing ID must never cause a write or archive against a guessed slug.
Validate the pre-send report fields even on HTTP 200.
An installed release can ship Mix modules without a running Mix application, so the checkout verifies the generated API reference and the installed checker reports that repository-only check as skipped.

## First-run verification

A new workspace returns a tenant-qualified ID, even when the operator supplies a short slug.
The Engine-only proof uses that ID from creation through capture, answer, cited read and assembly.
Read the full tier to compare source text after a summary has been generated.
The Docker image starts the store before the operator mints a key through the running release.
The probe uses a separate read-only key.
Leave the runtime channel unset in the image so the compiled channel survives an ordinary container start.

## Documentation checks

Use `operation` as the node kind when creating a recurring process.
A verified backup is a separate storage audit check on a new authenticated store.
The playbook walkthrough starts with a labeled grant issuer because an operator with broad operation scopes can still lack permission to issue an internal label.
Verify the server archive with the Desktop public key and boot it once without a channel override to check the compiled default.
A docs build must include a pre-rendered `index.html` that serves the guide directory without JavaScript.
Pin review builds to a published commit with `VITE_DOCS_REF`.
The project library keeps the active revision in `library_documents.reference_id`.
Check the data model against the migrated schema when adding tables or linking new architecture pages.

## Interactive retrieval under model load

Optional intent expansion uses a 200 ms availability probe and an 800 ms generation deadline, capped by the configured model timeout.
A slow response falls back to the original query so retrieval can proceed.
A failed short probe must not suppress a longer check or a check against another host.

## Packaged Engine startup

The release environment hook runs before Mix reads the cookie bundled in the public archive.
It defaults to a standalone node and checks for an operator-supplied cookie when distribution is enabled.
The Docker quickstart explicitly enables short names for its local RPC step.

## Reading the architecture on mobile

The repository overview, documentation index and Engine structure guide use PNG diagrams with text equivalents.
GitHub clients without a diagram renderer otherwise show readers the source code.
Keep the SVG sources beside the PNGs in `docs/assets` and export at twice the source dimensions with `rsvg-convert -z 2`.
The multiple-organization example uses an organization-scoped Engine and distinct workspace IDs, even when the workspace names match.

## Application interfaces and data access

The delivery example in [Two organizations in one Engine](docs/guides/multiple-organizations.md) exercises the HTTP requests behind three interfaces with separate data keys.
Keep the distinction between record access and field-level business rules visible in examples.
The Engine checks workspace, collection, operation and configured owner access.
The application server constrains the fields and transitions it exposes to a caller.
A data key cannot open a project library.

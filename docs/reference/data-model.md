# Data Model

A source, the instructions a team currently uses and the evidence for changing them can have different lifetimes.
This page maps those records to their owners and to selected tables in the default SQLite store.
For the complete definitions see the [store migrations](../../lib/optimal_engine/store/migrations.ex) and [library schema](../../lib/optimal_engine/library/schema.ex).

## Hierarchy

The authenticated key identifies the tenant.
An organization groups workspaces in that tenant.
A node represents an area of work inside one workspace.

```text
Tenant
  └─ Organization
       └─ Workspace · default:field
            └─ Operation node · dispatch
                 └─ Project binding · dispatch
                      ├─ Private library · owner A
                      ├─ Private library · owner B
                      └─ Team library · members with access
```

The diagram shows three possible spaces for the same node.
Each one has independent documents, terms, references and history.
Changing visibility selects a different space.
[Publishing a copy](../guides/governed-library.md#transfer-an-approved-copy) requires a separate decision.

A workspace can also hold sources outside project libraries.
The [first local check](../../GETTING_STARTED.md) searches a workspace signal.
The [library walkthrough](../guides/library-walkthrough.md) opens a particular document revision and section.

## Core Lifecycle Objects

| Object | Meaning | Owner |
| --- | --- | --- |
| Source Package | Preserved raw input and metadata. | Source Intake / Memory Core |
| Asset | File, attachment, media, or raw artifact linked to a Source Package. | Memory Core |
| Signal | Classified interpretation of a source. | Signal Pipeline |
| Claim | Unaccepted assertion extracted from a source or observation. | Memory Core |
| Fact | Reviewed/policy-accepted assertion with validity and evidence. | Memory Core |
| Memory Object | Source-backed institutional meaning around Facts, Claims, and context. | Memory Core |
| Relationship Edge | Typed link among objects or nodes. | Memory Core / Topology |
| Derivation Ledger Entry | Lineage record for generated or transformed objects. | Memory Core / Audit |
| Context Package | Authorized context assembled for a query/task. | Retrieval / Context |
| Associative Projection | Rebuildable Cue-Tag-Content paths over governed objects. | Retrieval / Context |
| Reconstruction Run | Audited bounded traversal linked to a Context Package. | Retrieval / Evaluation |
| Consolidation Proposal | Review-required recurring path proposal. | Memory Core / Review |
| Optimality Assessment | Evidence-based readiness classification. | Evaluation / Recovery |
| Active Memory Pool | Task-scoped working state for humans and agents. | Active Collaboration |
| Workflow Trace | Evidence-linked record of work that happened. | Workflow |
| Skill Package | Governed reusable procedure with policy, tools, checks, and audit. | Workflow / Skill Runtime |

## Workspace Tables

| Question | Selected tables |
| --- | --- |
| Which organization owns this workspace? | `tenants`, `organizations`, `workspaces` |
| What can identify or relate units of work? | `nodes`, `node_types`, `node_relationships` |
| Who is the caller and which grants apply? | `api_keys`, `principals`, `principal_groups`, `workspace_members`, `node_members`, `acls` |
| What governs placement and structural changes? | `routing_rules`, `topology_change_requests` |

An authenticated library request still needs the relevant operation scopes, workspace access, classification clearance and a project grant.
The [access checks](../../lib/optimal_engine/library/access.ex) derive the private owner from the caller.

## Project Library Tables

Consider the instruction “Dispatch signs off the last delivery.”
A supervisor records that Scheduling now owns the step.
The editor saves the correction as evidence and proposes a change to the playbook.

| What the user does | Where to look | What stays stable |
| --- | --- | --- |
| Bind the project | `library_spaces` | Tenant, organization, workspace, project, visibility and owner identify the space. The binding records the node ID. |
| Save the playbook and the correction | `library_documents`, `library_revisions` | Each source gets its own document. The first revision remains the master. |
| Ask Change Agent to prepare an edit | `library_proposals`, `library_events` | The proposal records the proposed change and digest. The current reference still points to Dispatch. |
| Approve the proposal, then adopt it | `library_revisions`, `library_documents`, `library_events` | Approval creates a revision. Adoption moves `reference_id`. The old revision still opens. |
| Name the team and process | `library_terms`, `library_labels` | “Night crew” resolves to the `scheduling` key. An updated definition gets a new version. |
| Record who owns sign-off | `library_facts` | The relationship pins both term versions, the revision, the section number and its digest. Retraction preserves the earlier assertion. |
| Search and reopen a citation | `library_sections`, `library_fts`, `library_embeddings` | Search finds a section. Open its revision to verify the original wording. Embeddings are optional. |
| Prepare an approved transfer | `library_releases` | A release identifies the selected revision, approval, package and digest. The receiver keeps its own history. |

The [ontology](../../lib/optimal_engine/library/graph.ex) decides which term types can participate in each relationship.
Here a `team` can own a `process`.
These library assertions and the workspace retrieval graph have different records and access paths.
A library fact has its own evidence and history, separate from a claim promoted through Memory Core.

[Run the example](../guides/library-walkthrough.md#review-the-change) · [Inspect the API tests](../../test/api/library_test.exs) · [Compare storage providers](../guides/postgres-provider.md)

## Memory Tables

```text
source_packages
assets
asset_adapter_runs
asset_extractions
asset_transcripts
asset_ocr_spans
asset_visual_observations
asset_embedding_refs
claims
facts
memory_objects
relationship_edges
derivation_ledger
```

## Retrieval And Work Tables

```text
contexts
chunks
contexts_fts
memories_fts
graph_edges
context_packages
memory_associations
memory_reconstruction_runs
memory_reconstruction_steps
memory_association_paths
memory_path_priors
memory_consolidation_proposals
active_memory_pools
observations
workflow_traces
generalized_workflows
procedural_memory_objects
skill_packages
```

## Governance Tables

```text
model_call_operations
mcp_tool_definitions
tool_call_runs
model_call_runs
authority_policies
authority_requests
authority_evidence
retention_policies
evaluation_runs
evaluation_cases
optimality_assessments
export_records
projection_revisions
```

## Required Fields For Durable Objects

Durable governed objects should carry these fields or links when applicable:

```text
id
tenant_id
organization_id
workspace_id
node_id / scope
lifecycle_state
valid_time_start / valid_time_end
transaction_time_start / transaction_time_end
confidence
precision
security_labels
partition_ids
source_package_links
derivation_ledger_links
created_by
policy_version
audit_event_links
```

## Storage Rule

A local Engine uses SQLite by default.
An Engine configured with `OPTIMAL_STORE=postgres` uses PostgreSQL for the canonical database.
The [storage map](../architecture/STORAGE-AND-PROJECTION-MAP.md) distinguishes original assets and durable records from indexes and projections.
Back up the original files as well as the database and protect the recovery keys separately.
Rehearse the [restore procedure](../guides/installation-and-deployment.md#backup-and-restore) on an isolated copy.

## Enterprise Rule

Use the full workspace ID returned by the server.
An active workspace ID has the form `<tenant_id>:<slug>`.
The `hierarchy` audit checks organization ownership, workspace IDs, node parents, types and relationships.

For a shared integration, check the caller, effective workspace, affected object, authorization decision and supporting source.
Preserve the request ID when retrying the same library operation.
When a client changes the desired action, read the current state and use a fresh request ID.

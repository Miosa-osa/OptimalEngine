# Workspace Architecture

A warehouse has two teams called Dispatch.
One handles deliveries and the other handles returns.
A label tells people what to look for.
The workspace and node IDs tell the Engine which records to open.

## Hierarchy

The authenticated key supplies the tenant.
The Engine looks up the organization that owns the requested workspace and verifies it belongs to the same tenant.
Workspaces contain nodes, including ongoing operations and time-limited projects.

```text
Tenant · default
  └─ Organization
       ├─ Workspace · default:field
       │    └─ Node · dispatch (operation)
       │         └─ Project library · dispatch
       │              ├─ Private history per owner
       │              └─ Team history
       └─ Workspace · default:returns
            └─ Node · dispatch (operation)
```

These nodes can share a slug and have different owners, instructions and access lists.
Always use the full workspace ID and the node ID returned by the server.
The [library walkthrough](../guides/library-walkthrough.md#bind-a-project-and-grant-access) creates the field operation and demonstrates what a user can do before and after a project grant.

## Core Objects

| Object | What it identifies | Example |
| --- | --- | --- |
| Tenant | The outer access boundary for the authenticated identity | `default` in the local example |
| Organization | A business identity that groups workspaces within the tenant | The warehouse operator |
| Workspace | An operating area with its own node graph and access rules | `default:field` |
| Node | A unit of work or context | The Dispatch desk |
| Kind | A value accepted by the node API | `operation` |
| Node type | A separate workspace record, linked by `node_type_id` when supplied | A workspace-specific type for a delivery desk |
| Parent | A node higher in the same workspace hierarchy | The shipping department |
| Relationship | A typed connection between nodes | A project depends on another project |
| Project binding | Connection between a library project and an active node with the same slug | `dispatch` |

For `POST /api/nodes`, choose a [supported kind](../../lib/optimal_engine/topology/node.ex).
A display label, department name or [workspace type](../../lib/optimal_engine/topology/node_type.ex) can be more specific than the API kind.

| Work to represent | Example `kind` |
| --- | --- |
| Launch a returns portal | `project` |
| Sign off deliveries every night | `operation` |
| Operate the portal after launch | `product` |
| Track a customer or a partner organization | `entity` |
| Track a department, team or individual | `department`, `team` or `person` |
| Keep reference material | `context` or `learning` |
| Group responsibilities such as finance | `domain` |

A workspace can have any combination of these nodes.
A library can bind to a `project`, `domain`, `context`, `product`, `operation` or `learning` node.
The [binding check](../../lib/optimal_engine/library/repository.ex) verifies the tenant, workspace, ID, slug and active state.
A binding preserves the kind and gives the project a place to store documents.
A grant controls who can work with them.

## Node Lifecycle

The node model separates `status` from `lifecycle_state`.
For library binding, both must be `active`.
When attaching a child, use a parent in the same tenant and workspace.
The [node writer](../../lib/optimal_engine/topology/node.ex) checks the parent and rejects cycles.
If the node is unavailable, check the current workspace and node state before creating anything.

## Node Anatomy

The [node design](NODE-ONTOLOGY.md) describes useful sections for a workspace view.
For Dispatch, the identity includes its owner and purpose.
Relationships show the teams Dispatch works with.
Current instructions link to a reviewed revision.
A reader can follow an earlier citation to see the wording in effect when a decision was made.

## Storage

Topology uses `organizations`, `workspaces`, `nodes`, `node_types` and `node_relationships`.
A library stores its binding in `library_spaces` and its history in [separate tables](../reference/data-model.md#project-library-tables).
The [filesystem layout](../guides/workspace-filesystem.md) gives people a way to browse the workspace.
A directory name alone conveys no grant.

## Write Rules

1. Confirm the Engine identity, authenticated caller and full workspace ID.
2. Resolve the node ID in that workspace.
   If several objects match a label, ask the caller which one they mean.
3. For library work, verify the project grant, visibility and binding.
   A private space also checks the owner.
4. Use the intended API operation and save the returned identifiers.
   Retry the same library request with the same request ID.
   Recheck the latest state before changing the action.

## Scope Switching

Moving from deliveries to returns changes the workspace, even though each team calls itself Dispatch.
Select the new workspace and resolve the node and project grant again.
Keep earlier citations attached to their original workspace.
The [scope guide](../guides/scope-switching.md) covers changes of tenant, organization, workspace and task.

## Naming And Aliases

Use a human name for display and a stable ID for writes.
Within a library, a term can have a preferred name and several aliases.
Changing the label leaves older evidence attached to its original term version.
See [naming and aliases](../guides/naming-and-aliases.md#project-library-names).

## Human And Agent Setup

An operator can grant project access to a registered principal.
A human with the required grants can bind the library and review proposed changes.
An agent can prepare an edit with supporting evidence within its permissions.
The reviewer decides whether to approve it and when to select it for readers.

[Check the access rules](../guides/governed-library.md#set-up-a-project) · [Run the example](../guides/library-walkthrough.md) · [Inspect the tests](../../test/api/library_test.exs)

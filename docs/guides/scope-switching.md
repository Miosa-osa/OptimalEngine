# Scope switching

A user asks an agent to update the Dispatch playbook.
Deliveries and returns both have a Dispatch desk.
The agent needs to identify the right workspace, the project in it and the copy the user can change.

## Scope Levels

| Scope | What it selects | Example |
| --- | --- | --- |
| Tenant | The access boundary of the authenticated credential | The tenant that issued the API key |
| Organization | The owner of a set of workspaces within that tenant | The warehouse operator |
| Workspace | A graph of work and a set of access rules | `default:field` |
| Node | One unit of context in the workspace | An operation called Dispatch |
| Project library | A project, visibility and owner within the workspace | The caller’s private Dispatch playbook |
| Active Memory Pool | Working context for one task | Reviewing the sign-off change |

A library and a pool serve different purposes.
A library keeps revisions and decisions.
A pool holds material for the current task.

## What Switching Changes

When a client switches workspaces, clear its project selection and resolve the new IDs before the next write.
A familiar label can have a different meaning in the new workspace.
Keep an existing citation in its original scope and check access again when opening it.

## Switching Diagram

```mermaid
flowchart TD
  key[Authenticated tenant] --> org[Organization]
  org --> field[Field workspace]
  org --> returns[Returns workspace]
  field --> dispatch[Field Dispatch]
  returns --> other[Returns Dispatch]
  dispatch --> grant{Project grant?}
  grant -->|Absent or denied| stop[Stop]
  grant -->|Allowed| visibility{Which copy?}
  visibility -->|Private| own[History for this owner]
  visibility -->|Team| team[Shared history]
```

The diagram focuses on selecting a library.
The [access checks](../../lib/optimal_engine/library/access.ex) also require a valid operation, workspace scope and data classification.

## Practical Rules

### Switch Organization

If the owner changes, identify the destination organization and select a workspace it owns.
When the tenant changes, use a credential issued for that tenant.
A caller cannot switch tenants by supplying a different ID in a request body.

### Switch Workspace

Use `apps/cli/optimal workspaces` with a [configured client](cli.md#configure) to see the workspaces available to the current identity.
Use the full ID returned by the server.
For example, moving from deliveries to returns changes `default:field` to `default:returns`.

### Switch Node

Use the node ID inside the selected workspace.
Moving from the Dispatch operation to a portal launch changes the node.
It can leave the workspace unchanged.

### Switch library

Check the project grant and choose `private` or `team` explicitly.
The two spaces have separate histories.
A private draft stays with the authenticated owner.
To give another Engine an approved copy, follow the [transfer procedure](governed-library.md#transfer-an-approved-copy).

### Open Active Memory Pool

Use a pool to assemble context, observations and pending claims for a bounded task.
Opening a task gives the user no additional permission to approve a change or publish a document.

## Command Shape

After the [project setup](library-walkthrough.md#bind-a-project-and-grant-access), use the editor’s key to inspect the selection.
These commands use the same Bash session as the walkthrough.

```bash
dispatch_editor library projects --workspace default:field --visibility private
dispatch_editor library status --workspace default:field --project dispatch --visibility private
```

Check the workspace, project, visibility, node and permissions before continuing.
An empty project can be visible before a library is bound.
If access fails, check the credentials and grants with the operator.

## Scope Resolution Order

1. Confirm the active Engine and authenticated identity.
2. Select an authorized workspace using its full ID.
3. Look up the exact node or project within that workspace.
4. If the user provided a name, resolve it locally and confirm ambiguous matches.
5. Choose the intended visibility, read the current revision and prepare the requested change.

## Example

“Update the Dispatch playbook” leaves two questions open.
The first is whether the request concerns deliveries or returns.
The second is whether the user wants a private draft or a change for the team.

Once the user chooses the private field copy, prepare the change there.
Show the proposed wording and evidence.
Approval and selection of the current reference are [separate decisions](library-walkthrough.md#review-the-change).

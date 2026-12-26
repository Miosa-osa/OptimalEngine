# Governed project libraries

A library keeps the source someone supplied, the versions people worked on and the copy the team is allowed to use.
For example, a dispatcher can dictate a change to the night shift checklist, see the original alongside the suggestion and send one approved version to the next team.
The receiving team gets its own history.
The sender keeps the evidence, rejected drafts and original.

[Run a worked example](library-walkthrough.md) · [CLI and MCP commands](cli.md#project-libraries) · [HTTP reference](../reference/api.md) · [Operations and recovery](#operate-and-recover)

## Find the right Engine first

1. In Desktop, distinguish the active workspace from the inventory on this computer.
   Check the loopback port of the local process that owns the files.
   A shell inside WSL, a bundled desktop process and a managed Engine can point at three separate stores.
2. Check `GET /api/version` for the exact build, API v1, migration 99 or later and the `governed_library_v1` capability.
   An older desktop bundle needs an upgrade even if a different server already has the feature.
3. Check `GET /api/auth/whoami` with the intended personal key.
   A 401 means the local process needs a valid credential.
   A 403 calls for a check of workspace membership, classification, operation scopes and project grants.
   A project under a different person can legitimately appear empty.
4. Open [the local library](http://127.0.0.1:4200/library) on the same computer, adjusting the port if needed.
   Enter the workspace ID, visibility and key.
   Select **Find projects** and choose a project, or enter its slug directly.
   The page uses an in-memory key and rejects parameters in its URL.
   Closing the page clears the session in the browser.
   Revoke a key to end its authority on the server.

Chat history and workspace sync are independent of this library.
A transcript becomes a source when you save it here.
The local interface works with OS dictation or pasted text.
It does not record microphone audio.

## Set up a project

| Level | Meaning and naming |
| --- | --- |
| Tenant | The Engine's access boundary, taken from the authenticated key. |
| Organization | A business identity registered under that tenant. |
| Workspace | An active work context under that organization. Use its returned ID. |
| Node | An existing project, domain, context, product, operation or learning node. Keep its kind. |
| Project | Match the node slug exactly. Use up to 96 lowercase ASCII letters, digits and single internal hyphens. |
| Visibility | Private data belongs to the principal. A team library is shared among those granted access to that project. |
| Source | A stable origin and ID independent of the location on disk. Use a new ID for a different source. |
| Document | The stable identity and its immutable first revision, or master. |
| Revision and section | Cite the returned revision ID and section number. A selected reference may move while that citation remains fixed. |

The following is an example for an empty test organization.
Use existing identities when present and substitute the actual returned IDs for every placeholder.
Keep personal credentials in a protected file or a secret store.

Check the issuing key before creating the editor.
The example assumes a workspace classified `internal` and an issuer authorized to grant that label.
A local `mix optimal.auth mint` key with `*` operation scope alone cannot issue the illustrated label grant.
The server may return HTTP 403 with `allowed_security_labels_exceeds_minter`.
Use an authorized issuer for that workspace.
The [disposable example](library-walkthrough.md#start-a-disposable-engine) sets up its own isolated issuer.

| Caller | API operation | Example body |
| --- | --- | --- |
| Operator | `POST /api/workspaces` | `{"slug":"field","name":"Field operations"}` |
| Operator | `POST /api/principals` | `{"kind":"user","id":"user:operator","display_name":"Duty operator"}` |
| Topology manager | `POST /api/nodes` | `{"workspace":"default:field","slug":"dispatch","name":"Dispatch","kind":"operation"}` |
| Administrator | `POST /api/library/access` | `{"workspace":"default:field","project":"dispatch","principal_id":"user:operator","permission":"write","expected_permission":"absent","request_id":"grant-1","reason":"Maintain dispatch instructions"}` |
| Key issuer | `POST /api/auth/keys` | `{"name":"Dispatch editor","principal_id":"user:operator","workspace_scope":["default:field"],"allowed_security_labels":["internal"],"scopes":["read","write","library:manage","library:review"]}` |
| Editor | `POST /api/library/bind` | `{"workspace":"default:field","project":"dispatch","node_id":"<returned-node-id>","request_id":"bind-1"}` |

Choose an expiry and only the scopes needed for each key.
Use `read` for readers, add `write` for capture and proposals, and assign the human grants individually.
`library:manage` controls binding, vocabulary, facts and destructive project management.
`library:review` permits decisions and selecting a reference.
`library:publish` permits preparing, approving and receiving transfers.
An agent principal cannot act as the human reviewer or publisher.
Every library requires an explicit project grant, including on a local Engine that allows older resources without ACLs.
The project grant applies to the project, while each private library remains owner-specific.
A group deny takes precedence.
Require authentication on shared deployments.
The [API grant guide](interfaces-and-publishing.md#api-grants-and-identity) covers key issuance and revocation.

## Find a project

Run `apps/cli/optimal library projects --workspace default:field` or call `library_projects` over MCP.
The HTTP equivalent is `GET /api/library/projects?workspace=default:field&visibility=private`.
A page contains up to 50 readable project slugs and a `next` value to pass as `after` until it is null.
An empty project appears as soon as the administrator grants access.
Discovery returns no document data and creates no library.
Choose `team` to check shared project bindings.

Include the workspace, project and intended visibility in each subsequent operation.
An ordinary write uses a unique `request_id` for the intended action.
Reuse it only with the exact same input after an uncertain response.
A conflict requires a fresh read and decision.

## Enroll only reviewed files

Use Python 3 on macOS or Linux, including WSL when the target is reachable on its loopback interface.
The credential belongs to that Engine.
The inventory lists immediate directory names and active, authorized project nodes.
It does not open the source files.
A matching directory name is a suggestion to inspect, never authorization to import.
Review unmatched folders, denied scopes, unresolved bindings and projects with pending indexes before proceeding.

```sh
export OPTIMAL_ENGINE_API_KEY_FILE="$HOME/.config/optimal/dispatch.key"
python3 scripts/library_enroll.py --port 4200 --inventory ./collection --organization default
```

Save a manifest as `collection/inventory.json`.
Only entries in this manifest are candidates.
Each relative folder is resolved under the manifest directory.
The file must contain original UTF-8 Markdown or plain text.
Symlinks, hard links, traversal, hidden paths and generated overview files are rejected.
Use up to 1,000,000 bytes per source and 128,000,000 per batch.
Each source or proposed edit can have up to 1,024 sections.
Lines beginning with one to six number signs followed by a space or tab start a section, and text before the first such line counts as one section.
Split a longer file before enrollment or review.

```json
{
  "version": 1,
  "tenant_id": "default",
  "organization_id": "default",
  "principal_id": "user:operator",
  "entries": [{
    "workspace": "default:field",
    "slug": "field",
    "project": "dispatch",
    "node_id": "<returned-node-id>",
    "classification": "internal",
    "folder": "field",
    "sources": [
      {"id":"night-log","path":"night.md","title":"Night log","type":"note"}
    ]
  }]
}
```

```sh
python3 scripts/library_enroll.py collection/inventory.json
python3 scripts/library_enroll.py collection/inventory.json --apply "$REVIEWED_SHA256"
python3 scripts/library_enroll.py collection/inventory.json --ask "Who signs off the last delivery?"
```

Set REVIEWED_SHA256 to the approved plan digest before running the second command.
Review the target, source hashes and planned actions before applying.
The client recomputes the plan, verifies workspace identity, registration, owner, label and sync settings, then sends only reviewed bytes.
Each document commits separately.
If interrupted, run the read-only plan again, reconcile receipts and approve the new digest.
Unchanged files are skipped.
Changed notes, conversations and source records append to their existing source history.
Changes to authored documents require a proposal.
The command does not enable syncing or automatically release content.
The `--ask` command searches each authorized project listed in the manifest and reopens every cited section in its original scope.
It checks the document, revision, quoted prefix and exact section bytes before printing results grouped by workspace.
Use `--mode hybrid` or `--mode semantic` with `--ask` to request local embeddings and check each result for a fallback.
The default is lexical.

## Follow a change from evidence to reference

1. Capture a voice transcript, file, conversation or other text source in the private library.
   Save a playbook separately as the work product.
   The first revision remains available as the master.
2. Open the relevant section of the evidence.
   Prepare a named variation from an exact parent revision.
   Supply the expected reference, trigger, reason, new text or restoration target and one to 32 evidence pointers.
   Reserve `master` and `source` for the Engine.
3. Change Agent records the proposal, its inputs and the comparison.
   The caller supplies the proposed edit.
   A reviewer checks the diff and the pinned evidence, then approves or rejects the exact digest.
   A stale review must be reconciled with the new state.
4. A separate decision selects the current reference using the expected prior revision.
   A draft can be approved without immediately changing the answer everyone sees.
   A correction or restoration creates new history.
5. Reopen the old and new citations.
   Check the actor, reason, input, effective time, recorded order and outcome in history.
   Search returns matching source sections.
   Read the cited text before drawing conclusions.

```sh
optimal library status --workspace default:field --project dispatch
optimal library list --workspace default:field --project dispatch
optimal library search "last delivery" --workspace default:field --project dispatch --mode lexical
optimal library open REVISION_ID --section 1 --workspace default:field --project dispatch
optimal library history DOCUMENT_ID --workspace default:field --project dispatch
```

These examples use the installed HTTP client.
From the checkout use `apps/cli/optimal` in its place.
The CLI, scoped MCP tools, browser and importer use the same library API.
The [executable cross-Engine walkthrough](../../benchmarks/scripts/library_acceptance.py) shows the HTTP requests with synthetic data.
Run it only against disposable stores.

## Name the facts and check them

The [worked graph example](library-walkthrough.md#record-who-owns-sign-off) defines terms, checks the allowed relationship and follows the recorded fact to one exact section.

Create a term for the dispatch team and another for the handoff process.
Give each a stable key, type, preferred label and definition.
An alias such as “night crew” can resolve the team without renaming it.
A label cannot silently move to a different term.
Store a fact by its two term version IDs, relation and exact evidence section.
For example, a team can own a process, and a process can use a system.
A system cannot be a person's manager.
The [relationship rules](../../lib/optimal_engine/library/graph.ex) constrain both endpoints and prevent cycles in reporting and containment hierarchies.
Retract an incorrect assertion with a reason, then add the supported one.
Definitions and old assertions remain traceable.
The vocabulary and graph are local to that library.

## Transfer an approved copy

1. On the receiving Engine, select the team project and get its destination identity.
   Verify its fingerprint with the recipient through a trusted channel.
2. On the private Engine, select a playbook, report, action item or reference and up to eight individually selected attachments of those types.
   Inspect every byte of the preview, including titles and any sensitive information in the selected text.
   The destination classification must be at least as restrictive as the source.
   The selected canonical content is limited to 1,500,000 bytes.
3. Confirm the digest of that selection and destination.
   Export the signed package and send it over an approved confidential channel.
   A signature establishes integrity and origin.
   The package is readable by anyone holding the file.
4. The recipient independently verifies the issuer fingerprint and approved digest before accepting.
   Open the new team citations, check the attachment list, then create any team variation there.
   The source master, private notes, proposal history and unselected files stay with the original Engine.
   Revoking access or deleting the original cannot recall a copy already delivered.

## Operate and recover

- Keep lexical retrieval available even if embedding services are offline.
  Optional semantic and hybrid search uses a loopback `nomic-embed-text` endpoint set with `OPTIMAL_LIBRARY_EMBED_PORT`.
  Index a revision in batches of up to 16 sections using the returned continuation.
  The versioned projection uses 768 dimensions and up to 6,000 characters per section.
  A query compares up to 8,192 sections, then falls back to lexical results with an explicit reason if the scope exceeds the budget.
  Check the actual returned mode.
- Check `GET /api/library/status` for the owner, binding, classification, revision count, indexing backlog, permissions and sync state.
  Rebuild a missing text projection from the revision.
  Check the same citation after the rebuild.
- Before upgrading, take a backup and test a restore in an isolated location with the required signing and encryption keys.
  Large backups support `POST /api/backup` with `{"async":true,"name":"before-upgrade.db"}` on this version.
  Follow the returned job until verification completes.
  A successful HTTP submission alone does not establish a usable backup.
- Before a rollback, quiesce writers and retain the latest store.
  Restore the pre-upgrade snapshot with its matching build in isolation and reconcile later changes before switching traffic.
  Follow the [versioning and rollback guide](versioning-and-releases.md).

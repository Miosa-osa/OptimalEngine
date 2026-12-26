# Vocabulary

Use product terms consistently.

| Term | Meaning |
| --- | --- |
| Tenant | Outer access boundary derived from the authenticated identity. |
| Organization | Business identity that groups workspaces within a tenant. |
| Workspace | Bounded operating area inside an organization. |
| Node | Governed unit of context, purpose, relationships, state, and activity. |
| Project node | A unit of work with a specific end, such as an implementation. |
| Project library | A collection of documents and evidence bound to an eligible workspace node. Access requires a project grant. |
| Source Package | Preserved raw input with metadata, hash, scope, and policy. |
| Signal | Classified interpretation of source material. |
| Claim | Unaccepted assertion extracted from a source or observation. |
| Fact | Reviewed/policy-accepted assertion. |
| Memory Object | Source-backed meaning around Facts, Claims, sources, and relationships. |
| Context Package | Authorized bundle of context for a query or task. |
| Memory Reconstruction | Bounded assembly of task context through authorized Association Paths. |
| Reconstruction Run | Audited reconstruction execution linked to one Context Package. |
| Association Path | Ordered cue-to-object links used during reconstruction. |
| Associative Projection | Rebuildable Cue-Tag-Content projection derived from governed objects. |
| Consolidation Proposal | Review-required proposal derived from recurring successful Association Paths. |
| Optimality Assessment | Versioned classification against explicit architecture or whole-system gates. |
| Active Memory Pool | Task-scoped working memory shared by humans and agents. |
| Workflow Trace | Evidence-linked trace of repeated or meaningful work. |
| Skill Package | Governed reusable procedure with policy, tools, checks, and audit. |
| Delivery Package | Receiver/channel bundle assembled from multiple files or objects, often zipped for delivery. |
| Projection | Rebuildable surface such as markdown, wiki, HTML, app view, API response, or agent prompt. |
| Alias | Scoped user-facing name that resolves to a canonical engine object. |
| Display Label | User or domain wording for a canonical type, such as calling a Project Node an initiative, campaign, deal, or case. |
| Stable ID | Machine-readable identity that survives renames and alias changes. |

## Project library vocabulary

In the [night shift playbook](../guides/library-walkthrough.md), Scheduling takes over the last delivery from Dispatch.

| Term | Meaning in the example |
| --- | --- |
| Master | The first, preserved revision of the playbook. |
| Evidence | A specific section of the supervisor’s correction that explains the edit. |
| Change Agent | Records the submitted change, its reason, evidence and diff for a reviewer. |
| Approval | Accepts the proposal and creates a revision. |
| Reference | The revision selected for readers. It changes separately from approval. |
| Taxonomy | The preferred term “Scheduling”, its definition and the alias “Night crew”. |
| Ontology | The rule that a team can own a process. |
| Knowledge graph | The assertion that Scheduling owns delivery sign-off, linked to the exact section and term versions. |
| Release | An authorized copy prepared for a named destination. The receiver has its own history. |

[Look up the records](data-model.md#project-library-tables) · [See the access checks](../guides/governed-library.md#set-up-a-project)

## Domain Translation

Different users may prefer different surface words:

| Engine term | Business-facing wording | Personal-facing wording | Technical wording |
| --- | --- | --- | --- |
| Node | team, project, account, function | life area, project, person | namespace, module, scope |
| Signal | update, note, event | thought, note, observation | event, payload |
| Memory Object | company memory | remembered context | durable context object |
| Context Package | briefing packet | prep packet | authorized context bundle |
| Skill Package | SOP/playbook | routine | executable procedure |
| Delivery Package | client packet, handoff, board packet | trip packet, prep bundle | export bundle, zip artifact |

The engine can render friendly language, but internal architecture should use
the canonical terms above.

## Naming Rules

```text
Tenant sets the access boundary.
Organization groups workspaces.
Workspace owns an operating context.
Node owns a unit of context/activity inside a workspace.
Project is a node kind.
A library project can also use another eligible kind.
Folder is a projection of a Node.
```

Different users can use different labels:

| User word | Canonical engine mapping |
| --- | --- |
| initiative | Project Node, unless the workspace defines a more specific type. |
| campaign | Project Node or custom campaign subtype. |
| deal | Project Node, account Node, or opportunity subtype depending on workspace vocabulary. |
| case | Project Node, support Node, legal Node, or custom subtype depending on workspace vocabulary. |
| account | Customer/account Node, or Project Node when the workspace defines accounts as project-like. |
| area | Workspace or Node depending on whether it has its own node graph and policy boundary. |

These are examples of business language.
Use the [supported node kinds](../architecture/WORKSPACE.md#core-objects) in API calls and keep display labels separate from identifiers.

## Terms To Keep Separate

| Pair | Distinction |
| --- | --- |
| Source Package / Signal | Source is preserved evidence. Signal is classification and interpretation. |
| Claim / Fact | Claim is unaccepted. Fact is reviewed or policy-accepted. |
| Memory Object / Context Package | Memory is durable meaning. Context Package is task/query packaging. |
| Genre / Format | Genre is the expected kind of communication. Format is the container. |
| Format / Structure | Format carries content. Structure is the internal skeleton. |
| Active Memory Pool / Workspace | Pool is temporary task working state. Workspace is durable operating topology. |
| Associative Projection / Memory Object | Associative Projection is rebuildable retrieval acceleration. Memory Object is durable governed meaning. |
| Reconstruction Run / Context Package | Reconstruction Run is execution and audit state. Context Package is the authorized answer surface. |
| Delivery Package / Skill Package | Delivery Package is sent to a receiver/channel. Skill Package is an approved reusable procedure. |

# Architecture coverage matrix

When a delivery is late, two questions come up.
Who signs off tonight, and what did the instructions say last week?
The current reference answers the first question.
A citation to the earlier revision answers the second.

Use this map to find the implementation and a way to test each part of that example.
The [original build sequence](OPTIMIZED-BUILD-PHASES.md) explains the order of development.
For a running Engine, verify its [version and capabilities](../guides/versioning-and-releases.md) before using these features.

## Coverage verdict

| What to verify | How to check it |
| --- | --- |
| A caller can only select an authorized workspace and project. | [Project discovery and access tests](../../test/api/library_test.exs) exercise missing grants, group denials, private owners, workspace boundaries and classification. |
| A source stays available after interpretation. | [Run the supplier example](../../GETTING_STARTED.md). Reopen the cited signal and compare it with the original text. |
| A claim needs a decision before it becomes a fact. | [Claim review tests](../../test/memory_core/claim_review_test.exs) exercise approval, rejection, stale evidence and supersession. |
| A playbook can change while old citations still work. | [Run the two-revision example](../guides/library-walkthrough.md#check-both-versions). Check the old text, new text and reference ID. |
| A team can receive a selected copy while private work stays private. | [Run the transfer check](../../benchmarks/README.md#governed-library-measurements) with two disposable Engines and separate keys. |
| A task has its own working context. | [Pool ownership tests](../../test/api/active_pool_ownership_test.exs) exercise the access boundary for a caller opening a pool. |
| An operator can recover the records. | [Backup tests](../../test/ops/backup_test.exs) verify snapshots and rejected restores. Rehearse the [full recovery procedure](../guides/installation-and-deployment.md#backup-and-restore) with assets and keys. |

## From a name to a supported fact

The dispatcher says “Night crew handles sign-off now.”
The team needs to agree on what the words mean, which relationship is valid and which document proves it.

```mermaid
flowchart TD
  grant{Access to this project?} -->|Denied| stop[Stop]
  grant -->|Allowed| label[Alias · Night crew]
  label --> team[Team · Scheduling]
  team --> rule{Can a team own a process?}
  process[Process · Delivery sign-off] --> rule
  rule -->|Allowed| fact[Scheduling owns delivery sign-off]
  text[Adopted playbook · section 1] --> fact
  fact --> read[Open that section with the reader's grants]
```

| Layer | What the Engine records or checks | Implementation |
| --- | --- | --- |
| Taxonomy | A term key, type, preferred label, definition, aliases and version. “Night crew” resolves to Scheduling in this library. | [Term handling](../../lib/optimal_engine/library/taxonomy.ex) |
| Ontology | The permitted types at both ends of each relationship. A team can own a process. Reversing that edge changes its meaning and fails validation. | [Relationship rules](../../lib/optimal_engine/library/graph.ex) |
| Knowledge graph | A particular assertion links two term versions to a revision, section and digest. A retraction preserves the earlier record. | [Graph example](../guides/library-walkthrough.md#record-who-owns-sign-off) |
| Guardrails | The Engine checks identity, workspace, project permissions and classification. Restricted operations also check the caller’s kind and scope. | [Access checks](../../lib/optimal_engine/library/access.ex) and [transaction checks](../../lib/optimal_engine/library/repository.ex) |

Resolving an alias alone grants no access and creates no fact.
An authorized user supplies the assertion and its evidence.
The [data model](../reference/data-model.md#project-library-tables) lists the tables behind each step.

## Who changes the instructions?

| Stage | Decision | Code |
| --- | --- | --- |
| Capture | Save the original playbook and the supervisor’s correction as separate sources. | [Documents](../../lib/optimal_engine/library/documents.ex) |
| Propose | The caller supplies the intended wording and supporting section. Change Agent records the proposal and prepares the comparison. | [Change Agent](../../lib/optimal_engine/library/change_agent.ex) |
| Review | A human checks the evidence and approves or rejects that exact proposal. | [Review example](../guides/library-walkthrough.md#review-the-change) |
| Adopt | A reviewer selects the new revision, checking the previous reference first. | [Reference selection](../../lib/optimal_engine/library/change_agent.ex) · [History](../../lib/optimal_engine/library/history.ex) |
| Share | A publisher selects what goes to another Engine. The recipient checks the package and records its own history. | [Release handling](../../lib/optimal_engine/library/release.ex) |

## What still needs a local check?

A checkout can demonstrate behavior with synthetic data.
Before relying on a deployment, verify the active build, project grants and denied reads, the identities behind connections and the ability to recover after a restart.
A verified database backup covers only part of the recovery plan.

For retrieval, test questions from the intended workload with known supporting evidence.
Record the store, search mode, concurrency, latency, wrong-scope results, missing citations and retries.
[Published benchmark results](../../benchmarks/RESULTS.md) explain which measurements cover retrieval and which questions remain open.

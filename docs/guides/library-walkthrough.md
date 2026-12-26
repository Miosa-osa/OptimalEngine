# Change a playbook and check the old citation

The night shift follows a playbook that says Dispatch signs off the last delivery.
A dispatcher records a correction.
Scheduling now owns sign-off.

When can the team rely on that change?
Follow one document from capture to review, then compare the previous and current instructions.

[Setup](#start-a-disposable-engine) · [Evidence](#save-the-two-sources) · [Review](#review-the-change) · [History](#check-both-versions) · [Graph](#record-who-owns-sign-off) · [Cleanup](#clean-up)

## Start a disposable Engine

Use a clean checkout with the [build tools](../../GETTING_STARTED.md), Bash, jq and a free port 4212.
Run the blocks in order from the repository root in one Bash session.
Use a fresh shell without deployment variables, service credentials or a profile pointing at real data.

The example creates an operator with administrative access to a temporary store and a user limited to one workspace.
Keep the operator key out of apps, model inputs and chat.
For an existing installation, follow [project setup](governed-library.md#set-up-a-project) instead.

```bash
mix deps.get
mix compile
umask 077
lab=$(mktemp -d)
printf 'oe_%s_%s\n' "$(openssl rand -hex 12)" "$(openssl rand -hex 32)" > "${lab:?}/operator.key"
url=http://127.0.0.1:4212
OPTIMAL_ENGINE_ROOT="$lab/files" OPTIMAL_ENGINE_DB="$lab/index.db" \
OPTIMAL_ENGINE_CACHE="$lab/cache" OPTIMAL_API_INTERFACE=127.0.0.1 \
OPTIMAL_AUTH_REQUIRED=true OPTIMAL_API_ENABLED=true OPTIMAL_API_PORT=4212 \
OPTIMAL_BOOTSTRAP_KEY="$(cat "$lab/operator.key")" \
OPTIMAL_BOOTSTRAP_SCOPES=admin,read,write,topology:write,library:manage,library:review \
mix run --no-halt > "$lab/server.log" 2>&1 &
engine_pid=$!
```

Wait for startup before proceeding.
Check that the returned capabilities include `governed_library_v1` and that the operator is authenticated.
If either command fails, inspect `"$lab/server.log"` and stop here.

```bash
engine_operator() {
  apps/cli/optimal --api "$url" --key-file "$lab/operator.key" "$@"
}
engine_operator version --field engine.capabilities
engine_operator whoami
```

## Bind a project and grant access

The example starts with the default tenant and organization.
The workspace is `default:field` and the operation node has the slug `dispatch`.
The library uses that exact slug and the node ID returned by the Engine.

```bash
engine_operator api POST /api/workspaces '{"slug":"field","name":"Field operations"}' --field id
engine_operator api POST /api/principals \
  '{"kind":"user","id":"user:operator","display_name":"Duty operator"}'
node=$(engine_operator api POST /api/nodes \
  '{"workspace":"default:field","kind":"operation","slug":"dispatch","name":"Dispatch"}' --field id)
engine_operator api POST /api/auth/keys '{
  "name":"Dispatch editor","principal_id":"user:operator",
  "workspace_scope":["default:field"],"allowed_security_labels":["internal"],
  "scopes":["read","write","library:manage","library:review"]
}' --field key > "$lab/editor.key"
dispatch_editor() {
  apps/cli/optimal --api "$url" --key-file "$lab/editor.key" "$@"
}
dispatch_library() {
  dispatch_editor library "$@" --workspace default:field --project dispatch --visibility private
}
dispatch_editor whoami
```

The user has a key with operation scopes.
They also need a project grant.
At this point `dispatch_library status` should return HTTP 403.
The operator grants access, then the user binds their own private library.

```bash
engine_operator api POST /api/library/access '{
  "workspace":"default:field","project":"dispatch","principal_id":"user:operator",
  "permission":"write","expected_permission":"absent","request_id":"grant-1",
  "reason":"Maintain dispatch instructions"
}'
dispatch_write() {
  jq -e --arg workspace default:field --arg project dispatch \
    '. + {workspace:$workspace,project:$project,visibility:"private"}' |
    dispatch_editor api POST "/api/library/$1" -
}
jq -n --arg node "${node:?}" '{node_id:$node,request_id:"bind-1"}' | dispatch_write bind
dispatch_library status
```

Check the node ID, private visibility and permissions.
Use a new request ID for each intended write.
Reuse it only to retry the exact same request.

## Save the two sources

Keep the instructions and the evidence for changing them in separate documents.
The CLI returns a document ID for history and a revision ID for citations.

```bash
guide=$(dispatch_library capture 'Dispatch signs off the last delivery.' \
  --type playbook --title 'Night shift' --source 'manual:handoff' --request-id guide-1)
note=$(dispatch_library capture 'Scheduling now owns sign-off for the last delivery.' \
  --origin voice --type note --title 'Dispatch update' --source 'voice:update' --request-id note-1)
document=$(jq -er '.id' <<< "$guide")
original=$(jq -er '.revision_id' <<< "$guide")
evidence=$(jq -er '.revision_id' <<< "$note")
dispatch_library open "$evidence" --section 1
dispatch_library history "$document" --field reference_id
```

The current reference equals `$original`.
Saving a note has no effect on the instructions.

## Review the change

Supply the proposed text and identify the section that justifies it.
Change Agent records the input, proposed edit and comparison.
Check the diff, the cited note and the person who requested the change before approving anything.

```bash
proposal=$(jq -n --arg parent "$original" --arg note "$evidence" '{
  parent_id:$parent,expected_reference:$parent,branch:"Night shift update",
  content:"Scheduling signs off the last delivery.",trigger:"voice",
  reason:"Duty reassigned",request_id:"propose-1",
  evidence:[{revision_id:$note,section:1}]
}' | dispatch_write proposals)
proposal_id=$(jq -er '.proposal_id' <<< "$proposal")
preview=$(dispatch_library preview "$proposal_id")
jq '{content,diff,evidence,run,digest}' <<< "$preview"
```

Only proceed if the preview matches the change above.
This exercise uses one human with both permissions.
A production team can give writing and review to different people.

```bash
digest=$(jq -er '.digest' <<< "$preview")
approved=$(jq -n --arg id "$proposal_id" --arg digest "$digest" '{
  proposal_id:$id,digest:$digest,decision:"approve",request_id:"review-1"
}' | dispatch_write review)
revised=$(jq -er '.revision_id' <<< "$approved")
dispatch_library history "$document" --field reference_id
```

The new revision is approved.
The reference still equals `$original`.
To adopt the change, select `$revised` while checking the previous reference.
If another reviewer has changed it, read the history and reconcile the decision before continuing.

```bash
jq -n --arg old "$original" --arg new "$revised" '{
  expected_reference:$old,revision_id:$new,request_id:"select-1",
  reason:"Use the approved sign-off procedure"
}' | dispatch_write reference
```

## Check both versions

```bash
dispatch_library search 'last delivery' --mode lexical
dispatch_library open "$original" --section 1
dispatch_library open "$revised" --section 1
dispatch_library history "$document"
```

The old citation still says **Dispatch**.
The current reference points to `$revised` and its citation says **Scheduling**.
Both are in the same private library.
[Transfer an approved copy](governed-library.md#transfer-an-approved-copy) to share it with a different Engine.

## Record who owns sign-off

Now give the same decision a form that a program can query.

| Layer | What it means here |
| --- | --- |
| Taxonomy | `scheduling` is a stable team key. “Night crew” is an alias for the same team. |
| Ontology | The `owns` relation allows a team to own a process. Reversing the relation would be invalid. |
| Knowledge graph | The ownership assertion links specific versions of the team and process to section 1 of the adopted revision. |
| Guardrails | Identity, classification, project access and operation grants apply throughout. The editor also needs `library:manage` to define terms or assert a fact. |

```bash
team=$(dispatch_write terms <<'JSON'
{"request_id":"team-1","key":"scheduling","type":"team","label":"Scheduling",
 "aliases":["Night crew"],"definition":"Team on duty for final deliveries","expected_version":0}
JSON
)
process=$(dispatch_write terms <<'JSON'
{"request_id":"process-1","key":"sign-off","type":"process","label":"Delivery sign-off",
 "definition":"Confirm the last delivery of the shift","expected_version":0}
JSON
)
team_id=$(jq -er '.id' <<< "$team")
process_id=$(jq -er '.id' <<< "$process")
dispatch_library terms 'Night crew'
dispatch_library graph --field relationships.owns
```

Register the fact with its evidence.
An edit to the playbook does not create this assertion automatically.

```bash
jq -n --arg team "$team_id" --arg process "$process_id" --arg rev "$revised" '{
  subject:$team,predicate:"owns",object:$process,request_id:"ownership-1",
  evidence:{revision_id:$rev,section:1}
}' | dispatch_write facts
dispatch_library graph "$team_id" | jq '{nodes,edges}'
```

The graph should show two nodes and one `owns` edge.
Compare the edge's `evidence.revision_id` with `$revised`.
If responsibility changes later, [retract the old assertion](governed-library.md#name-the-facts-and-check-them) and record the new one with fresh evidence.

## Clean up

Stop only the Engine started above.
Inspect the temporary directory before deleting it.
It contains the keys, database, sample files and log.

```bash
kill "$engine_pid"
wait "$engine_pid" || true
printf 'Disposable directory: %s\n' "$lab"
```

Once you have confirmed the path, remove that directory and close the shell.

For a larger check, [the two-Engine test](../../benchmarks/scripts/library_acceptance.py) exercises stale approvals, scoped access, transfer and citation integrity.
See the [benchmark instructions](../../benchmarks/README.md#governed-library-measurements) for the required isolated environments.

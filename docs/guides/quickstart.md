# Run an authenticated Engine

Save a note about a supplier renewal, ask what still needs review, then open the original note to check the answer.
The exercise runs on one machine with no hosted account.
Use a fresh checkout and local data volume for these examples.

This path uses an operator key with broad permissions on a fresh test store.
For a shared server use [scoped credentials](interfaces-and-publishing.md#api-grants-and-identity).
For a project library, follow the [separate walkthrough](library-walkthrough.md) with an authorized label issuer and a registered user.

Need a one-command check instead?
[Run the sample](../../GETTING_STARTED.md#run-the-local-check) and inspect the saved response.

## 1. Choose a way to run the Engine

### Option A. Build from a checkout

Use the [source prerequisites](../../GETTING_STARTED.md#build-tools).
Start in a fresh shell on a machine where loopback port 4200 is free.
If you already have the intended checkout, skip the clone and run `mix deps.get` from its root.

```bash
git clone https://github.com/Miosa-osa/OptimalEngine.git
cd OptimalEngine
cat engine-contract.json
mix deps.get
```

The clone follows `main`.
If you need a feature from a review branch, select that revision before continuing.

Mint the first key before the server starts.
It must use the same database as the server.
Store the one-time token in a secret manager and keep it out of shell history.

```bash
export OPTIMAL_ENGINE_ROOT="$PWD/.optimal/workspaces"
mkdir -p "$OPTIMAL_ENGINE_ROOT"
mix optimal.auth mint --name "quickstart" --workspace '*'
```

Start the Engine in the same terminal.

```bash
OPTIMAL_API_INTERFACE=127.0.0.1 OPTIMAL_API_ENABLED=true OPTIMAL_AUTH_REQUIRED=true mix run --no-halt
```

This example keeps the database in `.optimal/index.db`, the cache in `.optimal/cache` and workspace files under `.optimal/workspaces`.
Use `OPTIMAL_ENGINE_DB`, `OPTIMAL_ENGINE_CACHE` and `OPTIMAL_API_PORT` to override those defaults.
[Deployment options](installation-and-deployment.md) cover other layouts.

Leave that process running.
In a second terminal in the checkout, use Bash or Zsh and paste the key at the hidden prompt.

```bash
printf 'Engine API key (input hidden) '
read -rs OPTIMAL_ENGINE_API_KEY
echo
export OPTIMAL_ENGINE_API_KEY
```

### Option B. Run a release image

For this option, run the following commands from the repository root with Docker and OpenSSL installed.
The image runs as a non-root user and stores its data on a named volume.

```bash
docker build -f deploy/Dockerfile.engine \
  --build-arg OPTIMAL_ENGINE_GIT_SHA="$(git rev-parse HEAD)" \
  -t optimal-engine:quickstart .
```

Generate the encryption keys once and give the container health check its own read-only key.
Store this file outside the checkout and keep a secure backup.
The same keys are needed to reopen connector credentials, signing keys and encrypted backups.

```bash
mkdir -p ~/.optimal-engine && chmod 700 ~/.optimal-engine
[ -f ~/.optimal-engine/quickstart.env ] || (set -e; umask 077; {
  echo "CONNECTOR_KEY=$(openssl rand -hex 32)"
  echo "OPTIMAL_AUTHORITY_KEY=$(openssl rand -hex 32)"
  echo "OPTIMAL_BACKUP_KEY=$(openssl rand -hex 32)"
  probe="oe_$(openssl rand -hex 12)_$(openssl rand -hex 32)"
  echo "OPTIMAL_BOOTSTRAP_KEY=$probe"
  echo "OPTIMAL_BOOTSTRAP_SCOPES=read"
  echo "OPTIMAL_BOOTSTRAP_WORKSPACES=default:health"
  echo "OPTIMAL_ENGINE_API_KEY=$probe"
} > ~/.optimal-engine/quickstart.env)
```

Start the Engine on loopback.
This example enables Erlang distribution inside the container for the `rpc` command in the next step.
Docker passes a new cookie to the container and its `docker exec` processes.
Only the HTTP port is published.
For a deployment that only uses HTTP and local maintenance, leave [distribution disabled](versioning-and-releases.md#erlang-distribution).
Wait for `docker ps` to show `healthy` before minting the operator key.

```bash
RELEASE_COOKIE="$(openssl rand -hex 32)" docker run -d --name optimal-engine -p 127.0.0.1:4200:4200 \
  -v optimal-quickstart:/data \
  --env-file ~/.optimal-engine/quickstart.env \
  -e RELEASE_DISTRIBUTION=sname -e RELEASE_COOKIE \
  -e OPTIMAL_AUTH_REQUIRED=true \
  optimal-engine:quickstart
docker ps --filter name=optimal-engine
```

Mint the operator key through the running Engine so it uses the open store.
This sets the key in the current shell without printing it.
Save it in a secret manager and use scoped keys for regular clients.

```bash
OPTIMAL_ENGINE_API_KEY=$(docker exec optimal-engine /app/bin/optimal rpc '
  {:ok, %{key: key}} = OptimalEngine.Auth.ApiKey.mint(%{
    tenant_id: "default", name: "quickstart", scopes: ["*"], workspace_scope: ["*"]
  })
  IO.puts(key)
')
export OPTIMAL_ENGINE_API_KEY
```

Reuse the same volume and environment file when replacing the container.

## 2. Connect the client

`optimal` is the client CLI at [apps/cli/optimal](../../apps/cli/optimal), and `oe` is the same program under another name.
It needs only `sh`, `curl`, and `awk`, so it runs anywhere the Engine does.
It never prints the key and never puts it in a process list.

```bash
export OPTIMAL_ENGINE_URL=http://127.0.0.1:4200
apps/cli/optimal --version
apps/cli/optimal doctor
apps/cli/optimal whoami
apps/cli/optimal version --field engine.version
```

`doctor` reports where each setting came from and whether the Engine answers.
To save your connection settings for later sessions, follow the [client CLI and MCP guide](cli.md#configure).

## 3. Create a workspace

A workspace groups the nodes, signals and memories for one area of work.
Use its full ID in the commands that follow.

```bash
workspace=$(apps/cli/optimal api POST /api/workspaces '{"slug":"personal","name":"Personal Brain"}' --field id)
printf 'Workspace ID: %s\n' "$workspace"
apps/cli/optimal workspaces
```

Keep this shell open for the remaining steps.
The server adds the tenant to the slug `personal`, so the workspace ID on a fresh default installation is `default:personal`.
If the workspace already exists, run `apps/cli/optimal workspaces` and set `workspace` to the full ID shown for your workspace.

## 4. Store a source

Ingest keeps the source text and the structured signal the Engine derived from it.

```bash
signal=$(apps/cli/optimal capture "Renewal call with the supplier moved to the 14th. The contract review is still open." "${workspace:?Set the workspace ID first}" --title "Supplier renewal call" --field signal_id)
printf 'Signal ID: %s\n' "$signal"
```

The CLI saves the returned signal ID in `$signal` so you can reopen the exact note later.
You can search the note immediately.
The search hit identifies a source.
The [claim review policy](reconstructive-memory-and-optimality.md) determines what becomes an accepted fact.

## 5. Check the citation

```bash
apps/cli/optimal search "supplier renewal" "$workspace" --mode lexical
apps/cli/optimal ask "what is open with the supplier?" "$workspace"
apps/cli/optimal read "${signal:?Capture the note first}" "$workspace" --tier full
apps/cli/optimal assemble "supplier renewal" "$workspace"
```

Look for the same `optimal://` link in the search result and the answer’s `envelope.sources`.
You can pass that link in place of the signal ID to `read`.
The `--tier full` flag returns the original text, including the new date and the open contract review.
Without it, you may get a generated summary.

`assemble` shows the reviewed context available to an agent in this workspace.
Its source list can be empty until someone promotes the claims.

## 6. Check the running build

```bash
apps/cli/optimal version
apps/cli/optimal status
```

`version` shows the running Engine’s application version, release channel, git commit, build time, API version and expected migration.
Compare `engine.git_sha` and `engine.capabilities` with the checkout you intend to use.
The client version alone describes the executable on your machine.

If `status` reports `embedder_unreachable`, the Engine cannot reach its embedding service.
The lexical search and citation check above work without a model.
Check the [embedding settings](../../OPTIONS.md#text-embeddings) before testing semantic search.

## Verify a backup

A fresh Engine can pass `status` while `GET /api/stores/audit` returns HTTP 503.
Read the failing check.
If it is `verified_backup` with `no_verified_backup`, the server needs a verified database backup.

On this test store, use the operator's `admin` permission to make one.

```bash
apps/cli/optimal backup --field integrity_status
apps/cli/optimal api GET /api/stores/audit --field ok
```

Expect `verified` and then `true`.
Other failures need their own investigation.
The database backup excludes filesystem assets.
See [backup and restore](installation-and-deployment.md#backup-and-restore) for a complete recovery plan.

## Optional conformance checks

Only run these checks against a disposable store.
They create temporary workspaces and an API key.
Use the option from step 1.

```bash
# Option A, from the checkout
mix optimal.conformance --url "$OPTIMAL_ENGINE_URL"
```

```bash
# Option B, inside the running container
docker exec -e OPTIMAL_ENGINE_API_KEY -e RELEASE_DISTRIBUTION=none optimal-engine \
  /app/bin/optimal maintenance conformance --url http://127.0.0.1:4200
```

Both commands print a JSON report alongside a human-readable summary.
For a file that a script can parse, add `--json report.json` to the checkout command.
In Docker, append `--json /tmp/report.json` to the maintenance command and run `docker cp optimal-engine:/tmp/report.json ./report.json` after it finishes.
Use a fresh path, keep the report private and check the command’s exit status as well as `summary.ok`.
It checks the release contract, that authentication is enforced, that a workspace-scoped key cannot read another workspace, a decision and the evidence chain, every store family, the size gauges, a use-case preset, the pre-send draft check, analysis reports and the job queue, replication status, the viability report, and the operating routes.
It creates its own workspaces and key, archives those workspaces, revokes the key and exits non-zero on failure.
The checkout also checks the repository’s API reference and runs a separate proof against a disposable store.
The packaged command reports the reference check as skipped because it has no checkout.
See [release identity](versioning-and-releases.md) for the identity it compares against.

## Finish the session

For a source process, interrupt the foreground server in its own terminal.
For Docker, use `docker stop optimal-engine` and `docker start optimal-engine` to resume with the same volume.
Run `unset OPTIMAL_ENGINE_API_KEY` in the client shell after saving the key securely.
Clearing a local variable leaves the key valid on the server.

## Where to go next

| Goal | Read |
| --- | --- |
| Project grants, Change Agent and historical citations | [Playbook walkthrough](library-walkthrough.md) |
| Every client command | [Client CLI and MCP server](cli.md) |
| A first real workspace, end to end | [First workspace story](first-workspace-story.md) |
| Sizes, when to grow, and use-case presets | [Sizes and presets](sizing-and-presets.md) |
| One setup per use case, with the calls that use it | [Recipes](recipes.md) |
| Agent loops over the operating routes | [Operating layer](operating-layer.md) |
| The protocol an agent follows | [Agent CLI SOP](agent-cli-sop.md) |
| Native engine tasks and stores | [Mix tasks](mix-tasks.md) |
| Deployment profiles, TLS, backups | [Installation and deployment](installation-and-deployment.md) |
| What each store owns and where the data lives | [Store and layer reality](store-and-layer-reality.md) |
| Releases, channels, upgrades | [Versioning and releases](versioning-and-releases.md) |

The Engine is a data layer with several interfaces, so the same workspace can be read by the CLI, the HTTP API, the MCP server, an app, or the desktop surface.
Nothing in this guide depends on another product being installed.

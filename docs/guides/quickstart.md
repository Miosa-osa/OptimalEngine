# Quickstart: The Engine On Its Own

Save a note about a supplier renewal, ask what still needs review, then open the original note to check the answer.
The exercise runs on one machine with no hosted account.
Use a fresh checkout and local data volume for these examples.

You will end with:

```text
a running Engine on http://127.0.0.1:4200
an API key that the Engine uses to identify and scope every request
a workspace with one stored source
a search result and a cited read of that source
```

## 1. Run the Engine

### Option A: from a checkout

Requirements: Erlang/OTP 27 or newer but not 28.0 to 28.2 (their runtime can crash the whole VM; use 28.3 or later), Elixir `~> 1.17`, git, a C toolchain for the SQLite NIF, and Snappy when you want the RocksDB knowledge backend.

```bash
git clone https://github.com/Miosa-osa/OptimalEngine.git
cd OptimalEngine
mix deps.get
```

Mint the first key before the server starts, so the key is written to the store the server will open.
The token is printed once; store it in a secret manager or an environment variable.

```bash
mix optimal.auth mint --name "root" --workspace '*'
```

Start the Engine with the API enabled:

```bash
OPTIMAL_API_ENABLED=true OPTIMAL_AUTH_REQUIRED=true mix run --no-halt
```

Paths default to `.optimal/` beside the checkout: the SQLite store at `.optimal/index.db`, the cache at `.optimal/cache`, and workspace files under `.optimal/workspaces`.
Set `OPTIMAL_ENGINE_ROOT`, `OPTIMAL_ENGINE_DB`, `OPTIMAL_ENGINE_CACHE`, and `OPTIMAL_API_PORT` to move them, which is what a packaged or container deployment does.
See [installation and deployment](installation-and-deployment.md) for the four deployment modes.

Leave that process running.
In a second terminal in the checkout, enter the key you minted when prompted.

```bash
printf 'Engine API key (input hidden) '
read -rs OPTIMAL_ENGINE_API_KEY
echo
export OPTIMAL_ENGINE_API_KEY
```

### Option B: from the release image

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
Wait for `docker ps` to show `healthy` before minting the operator key.

```bash
docker run -d --name optimal-engine -p 127.0.0.1:4200:4200 \
  -v optimal-quickstart:/data \
  --env-file ~/.optimal-engine/quickstart.env \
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

## 2. Point The Client At The Engine

`optimal` is the client CLI at [apps/cli/optimal](../../apps/cli/optimal), and `oe` is the same program under another name.
It needs only `sh`, `curl`, and `awk`, so it runs anywhere the Engine does.
It never prints the key and never puts it in a process list.

```bash
export OPTIMAL_ENGINE_URL=http://127.0.0.1:4200
apps/cli/optimal --version
apps/cli/optimal doctor
```

`doctor` reports where each setting came from and whether the Engine answers.
A profile file at `~/.config/optimal/profile` holds the same three settings for later sessions; see the [client CLI and MCP guide](cli.md).

## 3. Create A Workspace

A workspace is one walled section of the Engine: its own nodes, signals, memories, loops, and rhythm.

```bash
workspace=$(apps/cli/optimal api POST /api/workspaces '{"slug":"personal","name":"Personal Brain"}' --field id)
printf 'Workspace ID: %s\n' "$workspace"
apps/cli/optimal workspaces
```

Keep this shell open for the remaining steps.
The server adds the tenant to the slug `personal`, so the workspace ID on a fresh default installation is `default:personal`.
If the workspace already exists, run `apps/cli/optimal workspaces` and set `workspace` to the full ID shown for your workspace.

## 4. Store A Source

Ingest keeps the source text and the structured signal the Engine derived from it.

```bash
signal=$(apps/cli/optimal capture "Renewal call with the supplier moved to the 14th; the contract review is still open." "${workspace:?Set the workspace ID first}" --title "Supplier renewal call" --field signal_id)
printf 'Signal ID: %s\n' "$signal"
```

The CLI saves the returned signal ID in `$signal` so you can reopen the exact note later.
You can search the note immediately.
Any proposed claim stays pending until someone with review access approves or rejects it.

## 5. Retrieve With Citations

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

## 6. Confirm What You Are Running

```bash
apps/cli/optimal version
apps/cli/optimal status
```

`version` shows the running Engine’s application version, release channel, git commit, build time, API version and expected migration.
Run the conformance checks using the same option you chose in step 1.

```bash
# Option A, from the checkout
mix optimal.conformance --url "$OPTIMAL_ENGINE_URL"
```

```bash
# Option B, inside the running container
docker exec -e OPTIMAL_ENGINE_API_KEY -e RELEASE_DISTRIBUTION=none optimal-engine \
  /app/bin/optimal maintenance conformance --url http://127.0.0.1:4200
```

The suite returns a JSON report with a verdict and evidence for each check.
It checks the release contract, that authentication is enforced, that a workspace-scoped key cannot read another workspace, a decision and the evidence chain, every store family, the size gauges, a use-case preset, the pre-send draft check, analysis reports and the job queue, replication status, the viability report, and the operating routes.
It creates its own workspaces and key, archives those workspaces, revokes the key and exits non-zero on failure.
The checkout also checks the repository’s API reference and runs a separate proof against a disposable store.
The packaged command reports the reference check as skipped because it has no checkout.
See [release identity](versioning-and-releases.md) for the identity it compares against.

## Where To Go Next

| Goal | Read |
| --- | --- |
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

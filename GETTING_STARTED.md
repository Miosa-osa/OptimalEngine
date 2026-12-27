# Run Optimal Engine locally

Choose a path by what you want to keep.

| Goal | Start here |
| --- | --- |
| Check one answer against its source and stop the server | [Run the local check](#run-the-local-check) |
| Use one record in a mobile app, dashboard and assistant | [Run the permission checks](docs/guides/multiple-organizations.md#check-the-boundary-yourself) |
| Keep a workspace and try the commands yourself | [Authenticated quickstart](docs/guides/quickstart.md) |
| Try a project, a proposed edit and a review | [Playbook walkthrough](docs/guides/library-walkthrough.md) |
| Work on the Engine or its filesystem views | [Developer setup](docs/guides/getting-started.md) |
| Connect to an Engine that already exists | [Configure the client](docs/guides/cli.md#configure) |

## Build tools

For a source checkout, use Git, Elixir `~> 1.17`, Erlang/OTP 27 or 28.3+, Mix with Hex and Rebar, and a C/C++ build toolchain.
Avoid OTP 28.0 through 28.2.
Install the Snappy development library for the native RocksDB dependency.

The local check also uses Bash, curl, awk, OpenSSL and Python 3.
It uses SQLite and lexical search.
You can run it without Docker, a hosted account, an embedding service or a paid model.

On macOS, install the Xcode command line tools and use `brew install elixir snappy`.
On Linux, include the compiler, make and development headers for Snappy, OpenSSL, zstd and LZ4.

If this is your first Mix project, install Hex and Rebar when prompted or run `mix local.hex` and `mix local.rebar`.

## Choose a checkout

```bash
git clone https://github.com/Miosa-osa/OptimalEngine.git
cd OptimalEngine
cat engine-contract.json
```

A normal clone follows `main`.
If you are reading a pull request, check out its revision in your **new clone** before running branch-specific examples.
A release tag, a review branch and an installed server can each point to different code.

The playbook walkthrough needs `governed_library_v1`.
Check [the contract](engine-contract.json) in your checkout and `apps/cli/optimal version --field engine.capabilities` on a running server.
A server restart alone cannot add a missing release capability.

## Run the local check

In a clean shell with no production credentials or provider settings, choose a free loopback port.
Keep the directory path so you can inspect and remove this run.

```bash
proof_dir=$(mktemp -d)
DATA="${proof_dir:?}" PORT=4211 \
  scripts/proof-engine-only.sh
```

The [script](scripts/proof-engine-only.sh) fetches dependencies, starts the Engine with a temporary database and stops the process on exit.
Initial compilation can take several minutes.
The check writes only sample records to that store.

| Output on this revision | What passed |
| --- | --- |
| `TOPOLOGY_MATCH=true` | An organization, its workspaces and a person survived import and export. |
| `CITATION_MATCH=true` | Search and the answer cited the same signal. Reopening it returned the exact input and assembly stayed in the intended workspace. |
| `AUTHORITY_STATUS=200` | The authenticated operator could list pending requests. |
| `PASS engine-only quickstart` | All steps completed within the script's time limit. |

## Inspect the result

```bash
python3 -m json.tool "$proof_dir/answer.json"
python3 -m json.tool "$proof_dir/search.json"
```

Compare `envelope.sources` with `results[0].uri`.
Look for the supplier note and the words “contract review is still open.”
A later decision to approve it would need its own source.

The temporary directory includes the database and server log.
If the check fails, inspect `"$proof_dir/server.log"` locally and use a **new** directory and free port for a retry.
Remove the disposable directory when you finish.
Keep real workspace data, credentials and logs out of Git.

## Common first-run questions

**Why did the server stop?**
The automated check owns its process.
Use the [persistent quickstart](docs/guides/quickstart.md) to work with a running server.

**Which command should I use?**
`apps/cli/optimal` talks to the configured HTTP service.
`bin/optimal` is the checkout wrapper.
Native Mix tasks can open a local store directly.
Use one owner per database and avoid starting another runtime against it.

**Why does status work while the storage audit fails?**
Check the failing item in the audit.
A new store can lack a verified backup.
Follow the [first backup steps](docs/guides/quickstart.md#verify-a-backup) for a server you administer.

**Why is my project empty?**
Check the server, key, full workspace ID, project slug and private or team visibility.
See [project discovery](docs/guides/governed-library.md#find-a-project) before importing anything again.

[Back to the Engine](README.md) · [All guides](docs/README.md)

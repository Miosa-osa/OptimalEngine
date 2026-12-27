# Optimal Engine for TypeScript

The TypeScript client for [Optimal Engine](https://github.com/Miosa-osa/OptimalEngine) works with application records, documents and the evidence behind decisions.
Use the same client with a MIOSA deployment or an Engine you host yourself.
The core package uses native `fetch` and ships ESM, CommonJS and TypeScript declarations.

## Install from source

Use Node.js 20 or later.
From the root of an [Optimal Engine checkout](https://github.com/Miosa-osa/OptimalEngine), build a package for your application.

```bash
cd sdks/typescript
npm ci
npm run build
npm pack
```

In your application directory, run `npm install /absolute/path/to/optimal-engine-client-0.2.0.tgz` using the archive path from the previous step.
The SDK and the Engine server have separate version numbers.

## Quickstart

Start a [local server](https://github.com/Miosa-osa/OptimalEngine/blob/main/docs/guides/versioning-and-releases.md#start-a-downloaded-server) or use an existing Engine.
Set `OPTIMAL_ENGINE_URL` to the server origin, `OPTIMAL_WORKSPACE` to the workspace ID and `OPTIMAL_ENGINE_API_KEY` to a key with read access to that workspace.
Run this example on the server so the key stays out of browser bundles.

Save the following as `collections.mjs` and run `node collections.mjs`.
An empty list is a valid result for a new workspace.

```js
import { OptimalEngine } from "@optimal-engine/client";

const { OPTIMAL_ENGINE_URL, OPTIMAL_WORKSPACE, OPTIMAL_ENGINE_API_KEY } = process.env;
if (!OPTIMAL_ENGINE_URL || !OPTIMAL_WORKSPACE || !OPTIMAL_ENGINE_API_KEY) {
  throw new Error("Supply the Engine URL, workspace ID and scoped API key.");
}
const client = new OptimalEngine({
  baseUrl: OPTIMAL_ENGINE_URL,
  workspace: OPTIMAL_WORKSPACE,
  apiKey: OPTIMAL_ENGINE_API_KEY,
});
const collections = await client.data().listCollections();
console.log(collections.map((item) => item.name));
```

In the [two-organization example](https://github.com/Miosa-osa/OptimalEngine/blob/main/docs/guides/multiple-organizations.md), Freight and Supply both have delivery `D42`.
Run `await client.data().collection("deliveries").get("D42")` to read the copy in the selected workspace.
The Freight key cannot open Supply’s copy.

## API Reference

### `new OptimalEngine(config?)`

| Option | Type | Default | Description |
|--------|------|---------|-------------|
| `baseUrl` | `string` | `http://localhost:4200` | Engine base URL |
| `apiKey` | `string` | none | Sent as `Bearer` token when provided |
| `workspace` | `string` | none | Default workspace for all calls |

### Retrieval

```typescript
await client.ask(query, { workspace?, audience?, format?, bandwidth?, asOf? })
await client.search(query, { workspace?, limit?, offset?, type?, asOf?, mode? })
await client.grep(query, { workspace?, intent?, scale?, modality?, limit?, offset?, literal?, path?, asOf? })
await client.profile({ workspace?, audience?, bandwidth?, node? })
```

Option values:

| Option | Values |
|--------|--------|
| `ask` `format` | `plain`, `markdown`, `claude`, `openai` |
| `ask` `bandwidth` | `small`, `medium`, `large` |
| `search` `type` | `memory` (durable memories only) |
| `grep` `scale` | `document`, `section`, `paragraph`, `chunk` |
| `grep` `path` | A node slug or slug prefix |
| `profile` `bandwidth` | `l0`, `l1`, `full` |

Response shapes, as the Engine serves them:

| Call | Result |
|------|--------|
| `ask` | `{ source, envelope: { body, format, sources, warnings }, trace, org_policy, context_package? }` |
| `search` | `{ query, results: SearchHit[], pagination }` |
| `grep` | `{ query, workspace_id, results: GrepHit[], pagination }` |
| `recall.*` | The `ask` result plus `recall_query`, the question the Engine asked |

A `SearchHit` has `id`, `title`, `node`, `genre`, `uri`, `content`, `l0_abstract`, `sn_ratio`, `score`, `workspace_id`, `metadata`, `inherited`, and `source_workspace_id`.
Every field except `id` and `inherited` can be `null`.
`inherited: true` marks an org policy memory inherited from the tenant's org section.
`source_workspace_id` names the workspace it came from.

A `GrepHit` is one chunk: `slug` (the node it belongs to), `scale`, `intent`, `sn_ratio`, `modality`, `snippet`, `score`, and `uri` (the `optimal://` context it belongs to, or `null`).
There is no `id` or `content` on a grep hit.

`pagination` is `{ offset, limit, total, has_more }`.
`org_policy` lists the org policy memories that apply, how many were withheld for the audience, and why.

### Memory

```typescript
await client.memory.create({ content, workspace?, isStatic?, audience?, citationUri?, metadata? })
await client.memory.get(id)
await client.memory.list({ workspace?, audience?, includeForgotten?, limit? })
await client.memory.forget(id, { reason?, forgetAfter? })
await client.memory.update(id, { content, ...rest })
await client.memory.extend(id, { content, ...rest })
await client.memory.derive(id, { content, ...rest })
await client.memory.versions(id)
await client.memory.relations(id)
await client.memory.delete(id)
```

### Recall

```typescript
await client.recall.actions({ topic, actor?, since?, workspace? })
await client.recall.who({ topic, role?, workspace? })
await client.recall.when({ event, workspace? })
await client.recall.where({ thing, workspace? })
await client.recall.owns({ actor, workspace? })
```

### Workspaces

```typescript
await client.workspaces.list({ tenant? })
await client.workspaces.create({ slug, name, description?, tenant? })
await client.workspaces.get(id)
await client.workspaces.config(id)
await client.workspaces.updateConfig(id, patch)
```

### Wiki

```typescript
await client.wiki.list({ workspace? })
await client.wiki.get(slug, { workspace?, audience?, format? })
await client.wiki.contradictions({ workspace? })
```

### Subscriptions & SSE surface

```typescript
// Create and list subscriptions
await client.subscriptions.create({ workspace, scope, scopeValue?, categories? })
await client.subscriptions.list({ workspace? })

// Open a live SSE stream
const stream = client.surface.stream(subscriptionId)
stream
  .on((event) => console.log(event.type, event.data))
  .onError((err) => console.error(err))

// Disconnect
stream.close()
```

### System

```typescript
await client.status()        // { status: "ok" | "degraded" | "down", version? }
await client.architectures() // list of registered architectures
```

## Vercel AI SDK Integration

Run `npm install ai@6 zod@4` in the application.
Use the server-side `client` from the quickstart.
Pick the tools that match the caller’s permissions.

```js
import { optimalEngineTools } from "@optimal-engine/client/adapters/ai-sdk";

const { askEngine, searchMemory } = optimalEngineTools(client);
const tools = { askEngine, searchMemory };
```

Pass `tools` to the AI SDK’s `generateText` call.
A key limited to a collection cannot read a workspace’s knowledge base.

Available tools:

| Tool | Description |
|------|-------------|
| `askEngine` | Ask the second brain. Curated wiki first, hybrid search second. |
| `searchMemory` | Hybrid semantic + keyword search across memory. |
| `grepMemory` | Structured grep with intent, scale, and modality filters. |
| `recallActions` | Recover past actions / decisions / commitments by topic. |
| `recallWho` | Find who owns / is accountable for a topic. |
| `addMemory` | Add a fact or decision to long-term memory. |
| `forgetMemory` | Soft-forget a memory (audit trail preserved). |
| `getProfile` | Get the 4-tier workspace profile. |

## OpenAI Agents SDK Integration

Run `npm install @openai/agents zod@4` in the application.
The adapter returns tool definitions.
Register just the search tool with an agent that has a workspace read key.
The search definition accepts optional filters, so this example supplies a JSON schema and validates inputs with Zod before calling the Engine.

```js
import { Agent, tool } from "@openai/agents";
import { z } from "zod";
import { optimalEngineAgentTools } from "@optimal-engine/client/adapters/openai-agents";

const search = optimalEngineAgentTools(client).find((entry) => entry.name === "search_memory");
if (!search) throw new Error("Missing search tool");
const searchTool = tool({
  name: search.name,
  description: search.description,
  parameters: { ...z.toJSONSchema(search.parameters) },
  strict: false,
  execute: (input) => search.execute(search.parameters.parse(input)),
});
const agent = new Agent({ name: "Research", tools: [searchTool] });
```

## App Data

`engine.data(workspace)` uses the Engine as an app database: collections with typed fields, versioned records, filter and search queries with cursors, transactions, files, a resumable change feed, schema migrations, and data keys for end users.
See the [app data guide](https://github.com/Miosa-osa/OptimalEngine/blob/main/docs/guides/app-data-api.md) for routes and limits.

```ts
import { DataError, OptimalEngine, defineCollection, type RecordOf } from "@optimal-engine/client";

const tasks = defineCollection({
  name: "tasks",
  fields: [
    { name: "title", type: "string", required: true },
    { name: "done", type: "boolean", default: false },
    { name: "due", type: "datetime" },
    { name: "owner", type: "string" },
  ],
  owner_field: "owner",
  indexes: [{ fields: ["owner", "done", "due"] }],
  search: { text: ["title"] },
} as const);
type Task = RecordOf<typeof tasks>; // { title: string; done: boolean | null; ... }

const data = new OptimalEngine({ baseUrl, apiKey, workspace: "default:todo" }).data();
await data.migrate("todo", [{ version: 1, operations: [{ op: "create_collection", collection: tasks }] }]);

const todo = data.collection<Task>("tasks");
const task = await todo.create({ title: "write the report", owner: "user-a" });
for await (const t of todo.iterate({ where: { owner: "user-a", done: false }, sort: ["due"] })) {
  console.log(t.data.title);
}
try {
  await todo.update(task.id, { done: true }, { version: task.version });
} catch (e) {
  if (e instanceof DataError && e.code === "version_conflict") { /* reload and retry */ }
}
```

`examples/todo-app.ts` is a complete reference app (run it after `npm run build`).

## Error Handling

Non-2xx responses throw `OptimalEngineError`:

```typescript
import { OptimalEngineError } from "@optimal-engine/client";

try {
  await client.memory.get(id);
} catch (err) {
  if (err instanceof OptimalEngineError) {
    console.error(err.status, err.code, err.message);
  }
}
```

## Bandwidth Levels

`profile` and `ask` use different bandwidth sets.

Profile bandwidth (`GET /api/profile`):

| Level | Description |
|-------|-------------|
| `l0` | Headline only, minimal tokens |
| `l1` | Summary, balanced |
| `full` | All tiers |

Ask bandwidth (`POST /api/rag`):

| Level | Description |
|-------|-------------|
| `small` | Smallest envelope |
| `medium` | Default |
| `large` | Largest envelope |

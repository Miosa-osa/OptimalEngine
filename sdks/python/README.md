# Optimal Engine for Python

The Python client for [Optimal Engine](https://github.com/Miosa-osa/OptimalEngine) works with application records, documents and the evidence behind decisions.
Use the same client with a MIOSA deployment or an Engine you host yourself.

## Install from source

Use Python 3.10 or later.
From the root of an [Optimal Engine checkout](https://github.com/Miosa-osa/OptimalEngine), run the following commands.

```bash
python3 -m venv .venv
source .venv/bin/activate
python -m pip install ./sdks/python
```

## Quick start

Start a [local server](https://github.com/Miosa-osa/OptimalEngine/blob/main/docs/guides/versioning-and-releases.md#start-a-downloaded-server) or use an existing Engine.
Set `OPTIMAL_ENGINE_URL` to the server origin, `OPTIMAL_WORKSPACE` to the workspace ID and `OPTIMAL_ENGINE_API_KEY` to a key with read access to that workspace.
Keep keys out of source files.

This first call lists the collections visible to the key.
An empty list is a valid result for a new workspace.

```python
import os
from optimal_engine import OptimalEngine

config = {
    "base_url": os.environ["OPTIMAL_ENGINE_URL"],
    "workspace": os.environ["OPTIMAL_WORKSPACE"],
    "api_key": os.environ["OPTIMAL_ENGINE_API_KEY"],
}

with OptimalEngine(**config) as client:
    print([item["name"] for item in client.data.list_collections()])
```

For an asynchronous application, reuse `config` with the async client.

```python
import asyncio
from optimal_engine import AsyncOptimalEngine

async def main():
    async with AsyncOptimalEngine(**config) as client:
        print([item["name"] for item in await client.data.list_collections()])

asyncio.run(main())
```

In the [two-organization example](https://github.com/Miosa-osa/OptimalEngine/blob/main/docs/guides/multiple-organizations.md), Freight and Supply both have delivery `D42`.
Inside the `with` block, `client.data.collection("deliveries").get("D42")` reads the copy in the selected workspace.
The Freight key cannot open Supply’s copy.

## API surface

### Retrieval

```python
result   = client.ask("pricing decisions", audience="sales")
results  = client.search("microvm", limit=10, as_of="2026-10-20T12:00:00Z")
matches  = client.grep("pricing", intent="decision", scale="paragraph")
profile  = client.profile(audience="default", bandwidth="l1")
```

### Recall (Engramme-style cued recall)

```python
client.recall.actions(topic="pricing", since="2026-01-01")
client.recall.who(topic="microvm")
client.recall.when(event="renewal pipeline")
client.recall.where(thing="security audit notes")
client.recall.owns(actor="Bob")
```

### Memory

```python
mem = client.memory.create(
    content="Bob is the platform lead",
    citation_uri="slack://team/messages/1234",
    is_static=True,
    audience="sales",
)

client.memory.get(mem.id)
client.memory.list(workspace="default", limit=20)
client.memory.update(mem.id, content="Bob is now the engineering director")
client.memory.forget(mem.id, reason="superseded by org chart change")
client.memory.versions(mem.id)
client.memory.relations(mem.id)
```

### Workspaces

```python
ws       = client.workspaces.create(slug="research", name="Research Brain")
config   = client.workspaces.config("research")
client.workspaces.update_config("research", {"contradictions": {"policy": "reject"}})
client.workspaces.archive("research")
```

### Wiki

```python
pages = client.wiki.list()
page  = client.wiki.get("customer portal-pricing-decision", audience="sales")
client.wiki.contradictions()
```

### Subscriptions and surfacing (SSE)

```python
sub = client.subscriptions.create(
    scope="topic",
    scope_value="pricing",
    categories=["recent_actions"],
)

for event in client.surface.stream(sub.id):
    print(event.event, event.data)
```

Async stream:

```python
async for event in client.surface.stream(sub.id):
    print(event.event, event.data)
```

---

## App data

`client.data` uses the Engine as an app database: collections, versioned records, queries with cursors, transactions, files, the change feed, migrations, and data keys.
See the [app data guide](https://github.com/Miosa-osa/OptimalEngine/blob/main/docs/guides/app-data-api.md).

```python
from optimal_engine import ConflictError, OptimalEngine

with OptimalEngine(base_url="http://localhost:4200", api_key="oe_...", workspace="default:todo") as client:
    tasks = client.data.collection("tasks")
    task = tasks.create({"title": "write the report", "owner": "user-a"})
    for t in tasks.iterate(where={"owner": "user-a", "done": False}, sort=["due"]):
        print(t["data"]["title"])
    try:
        tasks.update(task["id"], {"done": True}, version=task["version"])
    except ConflictError as exc:
        print(exc.body["error"], exc.body.get("current_version"))
```

## Adapters

Install each optional adapter from the repository root.
Reuse `config` from the quick start with an Engine key that has permission for the operations you enable.

### OpenAI Agents SDK

```bash
python -m pip install "./sdks/python[openai]"
```

```python
from agents import Agent
from optimal_engine import OptimalEngine
from optimal_engine.adapters.openai_agents import optimal_engine_tools

client = OptimalEngine(**config)
agent = Agent(
    name="brain",
    instructions="Use the available sources to support your answers.",
    tools=optimal_engine_tools(client),
)
```

### LangChain

```bash
python -m pip install "./sdks/python[langchain]"
```

```python
from optimal_engine import OptimalEngine, AsyncOptimalEngine
from optimal_engine.adapters.langchain import optimal_engine_tools

client = OptimalEngine(**config)
async_client = AsyncOptimalEngine(**config)
tools = optimal_engine_tools(client, async_client=async_client)
```

---

## Errors

Every error inherits from `OptimalEngineError`:

```python
from optimal_engine import (
    OptimalEngineError,
    NotFoundError,
    ValidationError,
    RateLimitError,
    APIConnectionError,
)

try:
    client.memory.get("does-not-exist")
except NotFoundError:
    ...
except OptimalEngineError as e:
    print(e.status_code, e.message, e.body)
```

---

## License

Apache 2.0.

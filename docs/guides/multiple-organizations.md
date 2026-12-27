# Two organizations in one Engine

Northline Freight and Northline Supply each have an Operations workspace.
Each company has a delivery called `D42`, but Scheduling approves it at Freight and Purchasing approves it at Supply.
A Freight application should retrieve its own version and have no access to Supply’s record.

![Northline Group has two organizations. Each has its own Operations workspace.](../assets/organization-map.png)

## Choose the boundary

- **Tenant** determines the outer access boundary of an authenticated caller.
  Choose separate tenants for unrelated customers that require tenant isolation.
- **Organization** identifies the business that owns a workspace.
  A group can add organizations to represent subsidiaries, divisions or ventures.
- **Workspace** determines where the app stores its collections and the team keeps its sources.
  Use different slugs inside the tenant even if display names match.
  Pass the returned IDs to the API.
- **Project** binds a workspace node to a library.
  [Project grants](governed-library.md#set-up-a-project) control access to library content.
  A [data key](app-data-api.md#data-keys) can restrict an app to specific operations on selected collections.

An organization label alone does not restrict a key with broad permissions.
In this example, the test operator can read both workspaces.
The application uses three keys that each expire after five minutes and only work with Freight’s `deliveries` collection.

## One delivery, three interfaces

Sam marks delivery `D42` as delivered on a phone.
Dispatch sees the change on its next read, and an assistant can now answer “Has D42 arrived?” using the same record.
Each request goes through the application server with a different [data key](app-data-api.md#data-keys).

| Interface | What the application allows | What the key allows |
| --- | --- | --- |
| Dispatch dashboard | Show deliveries for Northline Freight | Read the Freight `deliveries` collection |
| Driver’s mobile app | Mark assigned deliveries as delivered | Read and update rows owned by Sam |
| AI assistant | Answer Sam’s delivery questions | Read rows owned by Sam |

### Where the rules live

1. **Your application** signs the user in, looks up the workspace and owner from that session and selects a credential on the server.
   Keep privileged keys out of the interface and the model’s input.
2. **Optimal Engine** checks the tenant, workspace, collection and operation on each authenticated app data request.
   To filter records by driver, set `owner_field` on the collection and bind the key to that owner.
   A key without an owner can read every row its other grants permit.
3. **Your application** decides which fields and status changes to allow.
   Here the driver action accepts only a delivery ID and the version the driver saw.
   The server constructs the update because the Engine’s `update` grant applies to the whole record.
4. **Other interfaces** can read the new version after the write commits or [follow the change feed](app-data-api.md#change-feed) to refresh their views.
   A client that sends an old version gets a conflict and can reload before retrying.

## Check the boundary yourself

Use Python 3 and a **fresh, disposable** [v0.6.0 local server](versioning-and-releases.md#start-a-downloaded-server) with authentication enabled and the default `org` scope.
Run this in the same shell as the server setup.
It creates two organizations, two workspaces, sample records and three short-lived keys.
The test operator creates the fixtures and confirms that Supply has its own record.
Each interface then uses its own credential.

```bash
DEMO_PORT="${OPTIMAL_API_PORT:?}" DEMO_KEY="${OPTIMAL_BOOTSTRAP_KEY:?}" python3 - <<'PY'
import json
import os
import urllib.error
import urllib.request

base = "http://127.0.0.1:" + str(int(os.environ["DEMO_PORT"]))
admin = os.environ["DEMO_KEY"]
if not __debug__:
    raise RuntimeError("Run Python with assertions enabled.")

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None

client = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())

def call(key, path, workspace=None, method="POST", **body):
    if workspace:
        body["workspace"] = workspace
    req = urllib.request.Request(
        base + "/api/" + path, method=method, data=json.dumps(body).encode(),
        headers={"Authorization": "Bearer " + key, "Content-Type": "application/json"},
    )
    with client.open(req, timeout=10) as response:
        return json.load(response)

def setup(slug, approver):
    org = call(admin, "organizations", slug=slug, name="Northline " + slug.title())
    ws = call(admin, "workspaces", organization=org["id"], slug=slug + "-ops",
              name="Operations")
    assert ws["organization_id"] == org["id"] and ws["name"] == "Operations"
    workspace = ws["id"]
    call(admin, "data/collections", workspace, name="deliveries", owner_field="driver",
         fields=[{"name": field, "type": "string", "required": True}
                 for field in ("approver", "driver", "status")])
    for delivery, driver in [("D42", "sam"), ("D43", "lee")]:
        call(admin, records, workspace, id=delivery,
             data={"approver": approver, "driver": driver, "status": "in transit"})
    return workspace

records = "data/collections/deliveries/records"
freight = setup("freight", "Scheduling")
supply = setup("supply", "Purchasing")
assert freight != supply

def grant(name, operations, **limits):
    return call(admin, "data/keys", freight, name=name, collections=["deliveries"],
                operations=operations, expires_in=300, **limits)["key"]

dashboard = grant("Dispatch", ["read"])
phone = grant("Driver", ["read", "update"], owner="sam")
assistant = grant("Assistant", ["read"], owner="sam")

def view(key, workspace=freight):
    page = call(key, "data/collections/deliveries/query", workspace)
    return {row["id"]: row for row in page["records"]}

def deliver(key, delivery, version):
    return call(key, records + "/" + delivery, freight, method="PATCH",
                version=version, data={"status": "delivered"})

def expect(code, action, *args):
    try:
        action(*args)
    except urllib.error.HTTPError as exc:
        if exc.code == code:
            return
        raise
    raise RuntimeError(f"Expected HTTP {code}")

assert view(admin, supply)["D42"]["data"]["approver"] == "Purchasing"
team = view(dashboard)
assert set(team) == {"D42", "D43"}
assert set(view(phone)) == set(view(assistant)) == {"D42"}
before = view(phone)["D42"]
assert before["data"]["approver"] == "Scheduling"
assert before["data"]["status"] == "in transit"
updated = deliver(phone, "D42", before["version"])
assert updated["version"] == before["version"] + 1
for key in (dashboard, assistant):
    row = view(key)["D42"]
    assert row["version"] == updated["version"]
    assert row["data"]["status"] == "delivered"

expect(403, view, dashboard, supply)
expect(404, deliver, phone, "D43", team["D43"]["version"])
expect(403, deliver, assistant, "D42", updated["version"])
expect(409, deliver, phone, "D42", before["version"])
after = view(dashboard)
assert after["D42"]["version"] == updated["version"]
assert after["D43"]["data"]["status"] == "in transit"
print("Dispatch and the assistant read the driver's update. All four checks passed.")
PY
```

The four checks verify that the Freight key cannot open Supply (`403`), Sam cannot update Lee’s delivery (`404`), the assistant cannot write (`403`) and a stale edit cannot replace the new version (`409`).
A version check applies only when you send the version with the write.

Stop the [temporary server](versioning-and-releases.md#start-a-downloaded-server) and discard its sample store when finished.

## Connect the data to a decision

The delivery row tells the app which team can sign.
A playbook in the workspace can explain the rule.
Keep the record ID and the relevant playbook revision together in your application’s audit history.
Updating the playbook does not update application records automatically.

[Trace a change to the sign-off rule](library-walkthrough.md) or [follow the application change feed](app-data-api.md).
For a deployment limited to a single workspace, check [Engine scope](scope-and-portability.md#engine-scope) before provisioning.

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
The application receives a five-minute key limited to reading the Freight collection.

## Check the boundary yourself

Use Python 3 and a **fresh, disposable** [v0.6.0 local server](versioning-and-releases.md#start-a-downloaded-server) with default `org` scope.
Run the following in the same shell while that server is running.
This creates two organizations, two workspaces, collections, sample records and a temporary key.
Use only the test operator credentials from the linked setup.
Start with a new test store if you repeat the example.

```bash
DEMO_PORT="${OPTIMAL_API_PORT:?}" DEMO_KEY="${OPTIMAL_BOOTSTRAP_KEY:?}" python3 - <<'PY'
import json
import os
import urllib.error
import urllib.request

base = "http://127.0.0.1:" + str(int(os.environ["DEMO_PORT"]))
admin = os.environ["DEMO_KEY"]
class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None

client = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())

def post(path, body, token=admin):
    req = urllib.request.Request(
        base + "/api/" + path,
        data=json.dumps(body).encode(),
        headers={"Authorization": "Bearer " + token, "Content-Type": "application/json"},
    )
    with client.open(req, timeout=10) as response:
        return json.load(response)

def operations(slug, approver):
    org = post("organizations", {"slug": slug, "name": "Northline " + slug.title()})
    ws = post("workspaces", {
        "organization": org["id"], "slug": slug + "-ops", "name": "Operations"
    })
    assert ws["organization_id"] == org["id"] and ws["name"] == "Operations"
    workspace = ws["id"]
    post("data/collections", {
        "workspace": workspace, "name": "deliveries",
        "fields": [{"name": "approver", "type": "string", "required": True}]
    })
    post("data/collections/deliveries/records", {
        "workspace": workspace, "id": "D42", "data": {"approver": approver}
    })
    return workspace

freight = operations("freight", "Scheduling")
supply = operations("supply", "Purchasing")
assert freight != supply
key = post("data/keys", {
    "workspace": freight, "name": "Freight reader", "collections": ["deliveries"],
    "operations": ["read"], "expires_in": 300
})["key"]

def approver(workspace, token):
    page = post("data/collections/deliveries/query", {"workspace": workspace}, token)
    record, = page["records"]
    assert record["id"] == "D42"
    return record["data"]["approver"]

assert approver(freight, key) == "Scheduling"
assert approver(supply, admin) == "Purchasing"
try:
    approver(supply, key)
except urllib.error.HTTPError as exc:
    if exc.code != 403:
        raise
    print("Freight returned Scheduling. The Freight key cannot read Supply.")
else:
    raise RuntimeError("Unexpected access to Supply")
PY
```

On success the script prints the following message.

```text
Freight returned Scheduling. The Freight key cannot read Supply.
```

Both writes used the same collection name and record ID.
The operator confirmed the second record exists.
The final request reused the Freight key for Supply and received HTTP 403.
Stop the [temporary server](versioning-and-releases.md#start-a-downloaded-server) and discard its sample store when finished.

## Connect the data to a decision

The delivery row tells the app which team can sign.
A playbook in the workspace can explain the rule.
Keep the record ID and the relevant playbook revision together in your application’s audit history.
Updating the playbook does not update application records automatically.

[Trace a change to the sign-off rule](library-walkthrough.md) or [follow the application change feed](app-data-api.md).
For a deployment limited to a single workspace, check [Engine scope](scope-and-portability.md#engine-scope) before provisioning.

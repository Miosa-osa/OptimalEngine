#!/usr/bin/env python3
"""Exercise the local importer with synthetic folders on an isolated Engine."""

import argparse
import json
import os
import secrets
import sys
import tempfile
import time
from pathlib import Path

from library_acceptance import RIGHTS, endpoint, require

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from scripts.library_enroll import Local, ask, inventory, plan


def prepare(root, port, directory, count):
    salt = secrets.token_hex(4)
    owner = "user:inventory-" + salt
    root.call(
        "principals", {"kind": "user", "id": owner, "display_name": "Inventory owner"}
    )
    spec = {
        "version": 1,
        "tenant_id": "default",
        "organization_id": "default",
        "principal_id": owner,
        "entries": [],
    }
    for i in range(count):
        name = f"book-{salt}-{i:02d}"
        workspace = root.call(
            "workspaces",
            {"slug": name, "name": f"Synthetic folder {i}"},
            expected=(201,),
        )[0]
        wid = workspace["id"]
        clause = {"workspace": wid, "project": "operations"}
        node = root.call(
            "nodes",
            {
                "workspace": wid,
                "slug": "operations",
                "name": "Operations",
                "kind": "project",
            },
        )[0]
        root.call(
            "library/access",
            dict(
                clause,
                principal_id=owner,
                permission="write",
                expected_permission="absent",
                request_id="acl",
                reason="Synthetic intake",
            ),
        )
        folder = directory / name
        folder.mkdir()
        (folder / "log.md").write_bytes(
            f"# Log\r\nShared vocabulary.\r\n# Assignment\r\nresponsible{i:04d}\r\n".encode()
        )
        (folder / "exclude.txt").write_text("privateomission")
        spec["entries"].append(
            dict(
                clause,
                slug=name,
                node_id=node["id"],
                folder=name,
                classification="internal",
                sources=[
                    {
                        "path": "log.md",
                        "id": "shift-log",
                        "title": "Shift log",
                        "type": "note",
                    }
                ],
            )
        )
    key = root.call(
        "auth/keys",
        {
            "name": "Registry test",
            "principal_id": owner,
            "workspace_scope": [item["workspace"] for item in spec["entries"]],
            "allowed_security_labels": ["internal"],
            "scopes": RIGHTS,
        },
        expected=(201,),
    )[0]["key"]
    api = Local(port, key)
    for entry in spec["entries"]:
        api.write(
            "library/bind",
            {
                "workspace": entry["workspace"],
                "project": entry["project"],
                "node_id": entry["node_id"],
                "request_id": "bind",
            },
        )
    return api, spec


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--disposable", action="store_true", required=True)
    parser.add_argument("--size", type=int, default=39)
    args = parser.parse_args()
    require(1 <= args.size <= 100, "Use 1 to 100 synthetic folders")
    root, version = endpoint(args.port, os.environ["OPTIMAL_BENCH_KEY"])
    with tempfile.TemporaryDirectory() as path:
        directory = Path(path).resolve()
        client, spec = prepare(root, args.port, directory, args.size)
        report = inventory(client, directory, spec["organization_id"])
        require(
            len(report["workspaces"]) == args.size
            and not report["unmatched_folders"]
            and all(
                item["folder_matches_slug"]
                and any(
                    p["project"] == "operations" and p["state"] == "bound"
                    for p in item["projects"]
                )
                for item in report["workspaces"]
            ),
            "Folder or project missing from the inventory",
        )
        t = time.monotonic()
        first = plan(client, directory, spec)
        done = first.apply(first.summary["digest"])
        require(done["applied"] == args.size, "Wrong import count")
        duration = time.monotonic() - t
        second = plan(client, directory, spec)
        require(
            second.apply(second.summary["digest"])["applied"] == 0,
            "Unexpected duplicate",
        )
        testfile = directory / spec["entries"][0]["folder"] / "log.md"
        testfile.write_text("Changed after first review")
        update = plan(client, directory, spec)
        require(
            update.apply(update.summary["digest"])["applied"] == 1,
            "Updated files did not append",
        )
        history = client.read(
            "library/history/" + done["receipts"][0]["id"],
            workspace=spec["entries"][0]["workspace"],
            project="operations",
        )
        require(
            len(history["revisions"]) == 2
            and history["master_id"] == history["reference_id"],
            "Source update lost custody",
        )
        matches = ask(client, spec, "responsible0000")
        require(
            [j for j, item in enumerate(matches) if item["hits"]] == [0],
            "Wrong workspace match",
        )
        all_scopes = ask(client, spec, "vocabulary")
        require(
            all(
                len(item["hits"]) == 1 and item["verified_citations"] == 1
                for item in all_scopes
            ),
            "Workspace coverage incomplete",
        )
        require(
            not any(item["hits"] for item in ask(client, spec, "privateomission")),
            "Unselected file imported",
        )
        print(
            json.dumps(
                {
                    "commit": version["git_sha"],
                    "folders": args.size,
                    "inventory_bindings": len(report["workspaces"]),
                    "imported": done["applied"],
                    "unexpected_duplicates": 0,
                    "source_updates": 1,
                    "hidden_inputs_visible": 0,
                    "matched_scopes": len(all_scopes),
                    "verified_citations": sum(
                        item["verified_citations"] for item in all_scopes
                    ),
                    "wrong_scope_hits": 0,
                    "seconds": round(duration, 3),
                },
                indent=2,
            )
        )


if __name__ == "__main__":
    main()

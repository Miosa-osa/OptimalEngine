#!/usr/bin/env python3
"""Prove reviewed transfer and citation integrity across two disposable Engines.

Only synthetic text is written. Use fresh loopback Engines with distinct bootstrap
and authority keys. No personal folder or remote embedding provider is involved.
"""

import argparse
import base64
import json
import os
import secrets
import time

from library_benchmark import Client, corpus, digest, latencies

RIGHTS = ["read", "write", "library:review", "library:manage", "library:publish"]


def require(value, description):
    if not value:
        raise RuntimeError(description)


def endpoint(port, key):
    root = Client(port, key)
    identity, _ = root.call("version")
    require(
        identity["release_channel"] in ("dev", "beta"), "Use disposable builds only"
    )
    require(
        "governed_library_v1" in identity["capabilities"], "Library capability missing"
    )
    require(identity["git_sha"] != "unknown", "Unpinned build")
    return root, identity


def mint(root, port, actor, workspaces, scopes):
    credential, _ = root.call(
        "auth/keys",
        {
            "name": "Library synthetic check",
            "principal_id": actor,
            "workspace_scope": workspaces,
            "scopes": scopes,
            "allowed_security_labels": ["internal"],
        },
        expected=(201,),
    )
    return Client(port, credential["key"])


class Shelf:
    def __init__(self, root, port, slug, visibility):
        workspace, _ = root.call(
            "workspaces", {"name": "Synthetic " + slug, "slug": slug}, expected=(201,)
        )
        self.ws = workspace["id"]
        self.actor = "user:" + slug
        self.root = root
        self.port = port
        root.call(
            "principals",
            {"id": self.actor, "kind": "user", "display_name": "Test owner"},
        )
        self.api = mint(root, port, self.actor, [self.ws], RIGHTS)
        self.scope = {
            "workspace": self.ws,
            "project": "delivery",
            "visibility": visibility,
        }
        self.read("status", status=403)
        root.call(
            "library/access",
            {
                "workspace": self.ws,
                "project": "delivery",
                "principal_id": self.actor,
                "permission": "write",
                "expected_permission": "absent",
                "request_id": "access",
                "reason": "Disposable check",
            },
        )
        node, _ = root.call(
            "nodes",
            {
                "workspace": self.ws,
                "kind": "project",
                "slug": "delivery",
                "name": "Delivery",
            },
        )
        self.write("bind", node_id=node["id"], request_id="bind")
        require(self.read("status")["node_id"] == node["id"], "Wrong binding")

    def read(self, path, status=200, **params):
        return self.api.call(
            "library/" + path, query={**self.scope, **params}, expected=(status,)
        )[0]

    def write(self, path, status=200, **body):
        data = {**self.scope, **body}
        return self.api.call("library/" + path, data, expected=(status,))[0]

    def vary(self, document, source, body, branch, code):
        data = {
            "request_id": "propose-" + code,
            "parent_id": document["revision_id"],
            "branch": branch,
            "expected_reference": document["revision_id"],
            "reason": "New owner",
            "trigger": "note",
            "content": body,
            "evidence": [{"revision_id": source["revision_id"], "section": 1}],
        }
        proposal = self.write("proposals", **data)
        require(self.write("proposals", **data) == proposal, "Unsafe retry")
        require(
            self.read("proposals")["proposals"][0]["proposal_id"]
            == proposal["proposal_id"],
            "Proposal missing",
        )
        preview = self.read("proposals/" + proposal["proposal_id"])
        require(
            preview["diff"] and preview["run"]["agent"] == "Change Agent",
            "No review trail",
        )
        require(preview["content"] == body, "Wrong preview")
        decision = {
            "request_id": "accept-" + code,
            "proposal_id": proposal["proposal_id"],
            "digest": preview["digest"],
            "decision": "approve",
        }
        self.write("review", status=409, **{**decision, "digest": "stale"})
        rev = self.write("review", **decision)
        require(
            self.read("history/" + document["id"])["reference_id"]
            == document["revision_id"],
            "Approval advanced the reference",
        )
        self.write(
            "reference",
            revision_id=rev["revision_id"],
            expected_reference=document["revision_id"],
            reason="Adopt the revision",
            request_id="select-" + code,
        )
        return rev


def check_citation(api, hit):
    require(hit["url"].startswith("/api/library/revisions/"), "External link")
    view, _ = api.call(hit["url"][5:])
    require(
        view["section"]["digest"] == hit["section_digest"]
        and view["revision_id"] == hit["revision_id"]
        and view["digest"] == hit["digest"]
        and view["section"]["text"].startswith(hit["quote"]),
        "Citation mismatch",
    )


def workload(local, count):
    rows = corpus(count)
    writes, reads, opens = [], [], []
    docs = []
    for i, row in enumerate(rows):
        data = dict(
            local.scope,
            request_id=f"ingest-{i}",
            source=f"notes/{i}.md",
            origin="file",
            title=row["title"],
            type="source",
            content=row["text"],
        )
        receipt, elapsed = local.api.call("library/capture", data)
        writes.append(elapsed)
        docs.append(receipt["id"])
    for i, row in enumerate(rows):
        question = row["text"].split("Send ")[1].split(" ")[0]
        found, elapsed = local.api.call(
            "library/search", query=dict(local.scope, q=question)
        )
        reads.append(elapsed)
        hits = found["hits"]
        require(
            len(hits) == 1
            and hits[0]["document_id"] == docs[i]
            and hits[0]["section"] == 2,
            "Lexical retrieval failed",
        )
        start = time.perf_counter()
        check_citation(local.api, hits[0])
        opens.append((time.perf_counter() - start) * 1000)
    for i in range(8):
        require(
            not local.read("search", q="missingterm" + str(i))["hits"],
            "Expected no evidence",
        )
    return {
        "corpus_digest": digest(rows),
        "ingest": latencies(writes),
        "search": latencies(reads),
        "open": latencies(opens),
        "first_rank": count,
        "citations_verified": count,
        "empty_controls": 8,
    }


def accept(private, team):
    base = private.write(
        "capture",
        request_id="base",
        title="Routing",
        type="playbook",
        origin="file",
        source="unpublished/base.md",
        content="# Start\nDispatch.",
    )
    voice = private.write(
        "capture",
        request_id="voice",
        title="Voice note",
        type="note",
        origin="voice",
        source="local:voice",
        content="privateword operations",
    )
    appendix = private.write(
        "capture",
        request_id="checklist",
        title="Checklist",
        type="reference",
        origin="manual",
        source="local:checklist",
        content="Check priority.",
    )
    old = private.read("search", q="Dispatch")["hits"][0]
    rev = private.vary(base, voice, "# Owner\nAsk operations.", "Updated", "local")
    check_citation(private.api, old)
    require(
        private.read("history/" + base["id"], as_of_sequence=rev["sequence"])[
            "reference_id"
        ]
        == base["master_id"],
        "Wrong as-of result",
    )
    private.write(
        "terms",
        request_id="term",
        label="Operations",
        aliases=["Routing desk"],
        definition="Accepts requests",
        key="ops",
        type="team",
        expected_version=0,
    )
    alias_hits = private.read("search", q="Who is the routing desk?")["hits"]
    require(
        any(hit["revision_id"] == rev["revision_id"] for hit in alias_hits),
        "Alias lost",
    )
    readonly = mint(private.root, private.port, private.actor, [private.ws], ["read"])
    readonly.call(
        "library/proposals", dict(private.scope, request_id="blocked"), expected=(403,)
    )
    private.read("search", q="privateword", project="other", status=403)
    team.read("revisions/" + voice["revision_id"], status=404)
    destination = team.write("identity")
    origin = private.write("identity")
    require(
        destination["fingerprint"] != origin["fingerprint"],
        "Same authority on both Engines",
    )
    selected = {
        "destination": destination,
        "revision_id": rev["revision_id"],
        "attachments": [appendix["revision_id"]],
    }
    plan = private.write("release-plan", **selected)
    private.write(
        "release-plan",
        status=422,
        **{**selected, "attachments": [voice["revision_id"]]},
    )
    sent = private.write(
        "release",
        request_id="publish",
        approved_digest=plan["digest"],
        reason="Approved for team use",
        **selected,
    )
    envelope = private.read("releases/" + sent["release_id"])
    claims = base64.urlsafe_b64decode(envelope["token"].split(".")[1] + "==").decode()
    for hidden in [
        "unpublished/base.md",
        "privateword",
        base["id"],
        voice["revision_id"],
        rev["revision_id"],
        private.actor,
        "Updated",
        "Dispatch.",
    ]:
        require(hidden not in claims, "Private metadata in transfer")
    require(team.read("status")["documents"] == 0, "Unexpected automatic transfer")
    accept_data = {
        "request_id": "receive",
        "envelope": envelope,
        "approved_digest": plan["digest"],
        "trusted_issuer": origin["fingerprint"],
    }
    team.write("receive", status=403, **{**accept_data, "trusted_issuer": "wrong"})
    team.write("receive", status=409, **{**accept_data, "approved_digest": "wrong"})
    team.write("receive", status=403, **accept_data, project="other")
    copy = team.write("receive", **accept_data)
    require(
        team.write("receive", **accept_data) == copy,
        "Transfer replay changed the receipt",
    )
    require(team.read("status")["documents"] == 2, "Wrong team count")
    require(
        not team.read("search", q="privateword", history="true")["hits"],
        "Raw evidence leak",
    )
    require(
        not team.read("search", q="Dispatch", history="true")["hits"], "History leak"
    )
    hit = team.read("search", q="operations")["hits"][0]
    check_citation(team.api, hit)
    team.vary(copy, copy, "Ask intake.", "Team", "team")
    check_citation(team.api, hit)
    require(
        private.read("history/" + base["id"])["reference_id"] == rev["revision_id"],
        "Team changed private reference",
    )
    require(
        private.read("revisions/" + base["revision_id"])["content"]
        == "# Start\nDispatch.",
        "Master changed",
    )
    for library in [private, team]:
        status = library.read("status")
        require(
            status["sync"] is False
            and status["pending"] == 0
            and status["proposals"] == 0,
            "Unfinished work",
        )
    return {
        "review": "passed",
        "transfer": "passed",
        "independent_keys": True,
        "private_documents_exposed": 0,
        "attachments": 1,
        "old_citations_resolved": 2,
        "taxonomy_alias": "passed",
        "team_branch": "passed",
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--private-port", type=int, required=True)
    parser.add_argument("--team-port", type=int, required=True)
    parser.add_argument("--size", type=int, default=96)
    parser.add_argument("--disposable", action="store_true", required=True)
    args = parser.parse_args()
    require(1 <= args.size <= 2500, "Use 1 through 2500 records")
    require(args.private_port != args.team_port, "Two separate Engines required")
    local, source = endpoint(args.private_port, os.environ["OPTIMAL_BENCH_KEY"])
    remote, target = endpoint(args.team_port, os.environ["OPTIMAL_BENCH_TEAM_KEY"])
    suffix = secrets.token_hex(4)
    private = Shelf(local, args.private_port, "private-" + suffix, "private")
    team = Shelf(remote, args.team_port, "team-" + suffix, "team")
    report = {
        "source": source["git_sha"],
        "target": target["git_sha"],
        "contract": 1,
        "run": suffix,
        "checks": accept(private, team),
        "search": workload(private, args.size),
    }
    report["rate_limit_retries"] = sum(
        client.rate_retries for client in (local, remote, private.api, team.api)
    )
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()

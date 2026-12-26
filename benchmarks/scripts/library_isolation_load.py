"""Authenticated same-project read test on a disposable, empty beta Engine.

This creates a synthetic workspace with 25 separate private owners.
Supply the disposable bootstrap key via OPTIMAL_BENCH_KEY.
Delete the store after testing.
"""

import argparse
import hashlib
import json
import os
import secrets
import sys
import time
from concurrent import futures

from library_acceptance import Shelf, endpoint, mint, require
from library_benchmark import latencies

USERS = 25
INTERVAL = 0.60


def sha(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--disposable", action="store_true", required=True)
    parser.add_argument("--store", required=True, choices=("sqlite", "postgres"))
    parser.add_argument("--expect-commit", required=True)
    parser.add_argument(
        "--burst",
        action="store_true",
        help="Quick regression check with 500 documents and 250 reads",
    )
    args = parser.parse_args()
    documents, rounds = (20, 10) if args.burst else (100, 400)
    require(
        len(args.expect_commit) == 40 and args.port >= 1024 and args.port != 4200,
        "Supply the disposable test port and full commit",
    )
    root, build = endpoint(args.port, os.environ["OPTIMAL_BENCH_KEY"])
    require(build["git_sha"] == args.expect_commit, "Wrong commit")
    run_id = "shared-" + secrets.token_hex(6)
    project = Shelf(root, args.port, run_id, "private")
    scope = project.scope
    binding = project.read("status")["node_id"]
    clients = []
    # Reuse source IDs, request IDs and search terms across every private space.
    records = [[] for _ in range(USERS)]
    for i in range(USERS):
        actor = f"user:{run_id}-{i}"
        root.call(
            "principals", {"id": actor, "kind": "user", "display_name": f"Operator {i}"}
        )
        client = mint(
            root, args.port, actor, [project.ws], ["read", "write", "library:manage"]
        )
        client.call("library/status", query=scope, expected=(403,))
        root.call(
            "library/access",
            {
                "workspace": project.ws,
                "project": scope["project"],
                "principal_id": actor,
                "permission": "write",
                "expected_permission": "absent",
                "request_id": f"grant-{i}",
                "reason": "Disposable library benchmark",
            },
        )
        client.call("library/bind", {**scope, "request_id": "bind", "node_id": binding})
        clients.append(client)

    def seed(i):
        client = clients[i]
        for j in range(documents):
            section = f"# Assignment\nCase{j:04d} belongs to reader{i:03d}."
            text = "# Runbook\nReview before use.\n" + section
            receipt, elapsed = client.call(
                "library/capture",
                {
                    **scope,
                    "request_id": f"ingest-{j}",
                    "source": f"files/{j}.md",
                    "origin": ["file", "voice", "connector", "api", "manual"][j % 5],
                    "type": "source",
                    "title": f"Case {j:04d}",
                    "content": text,
                },
            )
            records[i].append(
                (receipt["revision_id"], sha(text), sha(section), elapsed)
            )
        status, _ = client.call("library/status", query=scope)
        require(
            status["documents"] == documents
            and status["pending"] == 0
            and not status["sync"],
            "Wrong scope count",
        )

    with futures.ThreadPoolExecutor(max_workers=5) as pool:
        list(pool.map(seed, range(USERS)))
    require(
        len({row[0] for block in records for row in block}) == USERS * documents,
        "Shared identifiers",
    )
    print("Seed and grant checks passed", file=sys.stderr, flush=True)
    for i, client in enumerate(clients):
        other = (i + 1) % USERS
        client.call(
            "library/revisions/" + records[other][0][0],
            query=dict(scope, section=2),
            expected=(404,),
        )
        empty, _ = client.call(
            "library/search", query=dict(scope, q=f"reader{other:03d}")
        )
        require(empty["hits"] == [], "Other reader was visible")

    retries = sum(c.rate_retries for c in clients)

    def probe(i, j):
        client = clients[i]
        index = (37 * j + 17 * i) % documents
        rev, digest, section, _ = records[i][index]
        result, query_ms = client.call(
            "library/search", query=dict(scope, q=f"Case{index:04d}", mode="lexical")
        )
        hits = result["hits"]
        require(
            len(hits) == 1
            and hits[0]["revision_id"] == rev
            and hits[0]["digest"] == digest
            and hits[0]["section"] == 2
            and hits[0]["section_digest"] == section,
            "Wrong result",
        )
        view, open_ms = client.call(
            "library/revisions/" + rev, query=dict(scope, section=2)
        )
        require(
            view["digest"] == digest
            and view["revision_id"] == rev
            and view["section"]["number"] == 2
            and sha(view["section"]["text"]) == section,
            "Wrong citation",
        )
        return query_ms, open_ms

    timings = []
    with futures.ThreadPoolExecutor(max_workers=USERS) as pool:
        start = time.monotonic()
        for j in range(rounds):
            due = start + j * INTERVAL
            time.sleep(max(0, due - time.monotonic()))
            tasks = [pool.submit(probe, i, j) for i in range(USERS)]
            timings.extend(t.result() for t in tasks)
            if (j + 1) % 50 == 0:
                print("Verified", len(timings), file=sys.stderr, flush=True)
        seconds = time.monotonic() - start
    queries = latencies([x for x, y in timings])
    opens = latencies([y for x, y in timings])
    count = len(timings)
    report = {
        "git_sha": build["git_sha"],
        "workload": "same-project-isolated-read-v1",
        "store": args.store,
        "actors": USERS,
        "documents_per_actor": documents,
        "documents": USERS * documents,
        "rounds": rounds,
        "batch_interval_s": INTERVAL,
        "denied_before_grant": USERS,
        "sibling_revision_not_found": USERS,
        "sibling_search_empty": USERS,
        "seed": latencies([row[3] for batch in records for row in batch]),
        "query": queries,
        "open": opens,
        "seconds": round(seconds, 3),
        "verified_citations": count,
        "wrong_principal_results": 0,
        "errors": 0,
        "read_rate_retries": sum(c.rate_retries for c in clients) - retries,
        "passed": count == USERS * rounds
        and queries["p95_ms"] <= 400
        and queries["p99_ms"] <= 900
        and opens["p95_ms"] <= 400
        and opens["p99_ms"] <= 900,
    }
    print(json.dumps(report, indent=2))
    if not report["passed"]:
        raise SystemExit(1)


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Measure the review path, including authorization, on a clean synthetic project."""

import argparse
import json
import os
import secrets
import time

from library_acceptance import Shelf, check_citation, endpoint, require
from library_benchmark import digest, latencies


def exercise(shelf, count):
    timings = {}

    def record(name, elapsed):
        timings.setdefault(name, []).append(elapsed)

    def measure(name, path, **data):
        result, elapsed = shelf.api.call(
            "library/" + path, {**shelf.scope, **data}, expected=(200,)
        )
        record(name, elapsed)
        return result

    def cited(term, expected):
        result = shelf.read("search", q=term, mode="lexical")
        require(len(result["hits"]) == 1, "Expected one result")
        hit = result["hits"][0]
        require(
            hit["revision_id"] == expected["revision_id"] and hit["section"] == 2,
            "The selected reference is not searchable",
        )
        check_citation(shelf.api, hit)
        return hit

    original = []
    for index in range(count):
        label = f"case{index:06d}"
        words = f"# Checklist\nConfirm the route.\n# Owner\n{label} dispatch."
        original.append(words)
        start = time.perf_counter()
        master = measure(
            "capture",
            "capture",
            request_id=f"master-{label}",
            title=f"Routing guide {index}",
            type="playbook",
            origin="file",
            source=f"handbook/{label}",
            content=words,
        )
        old = cited(label, master)
        record("capture_to_first_citation", (time.perf_counter() - start) * 1000)
        start = time.perf_counter()
        note = measure(
            "dictation",
            "capture",
            request_id=f"note-{label}",
            title="Dispatch update",
            type="note",
            origin="voice",
            source=f"voice/{label}",
            content=f"Move route {index} from dispatch to scheduling.",
        )
        proposal = measure(
            "proposal",
            "proposals",
            request_id=f"propose-{label}",
            parent_id=master["revision_id"],
            branch="New owner",
            expected_reference=master["revision_id"],
            reason="Duty reassigned",
            trigger="voice",
            content=words.replace("dispatch", "scheduling"),
            evidence=[{"revision_id": note["revision_id"], "section": 1}],
        )
        record("source_to_proposal", (time.perf_counter() - start) * 1000)
        preview = shelf.read("proposals/" + proposal["proposal_id"])
        require(
            preview["run"]["agent"] == "Change Agent"
            and preview["run"]["delegated_by"] == shelf.actor
            and preview["evidence"][0]["revision_id"] == note["revision_id"]
            and preview["diff"],
            "Untraceable proposal",
        )
        fields = {
            "proposal_id": proposal["proposal_id"],
            "digest": preview["digest"],
            "request_id": f"approve-{label}",
            "decision": "approve",
        }
        accepted = measure("approval_commit", "review", **fields)
        require(shelf.write("review", **fields) == accepted, "Review duplicated")
        require(cited(label, master) == old, "Review changed the selected reference")
        start = time.perf_counter()
        measure(
            "select",
            "reference",
            request_id=f"select-{label}",
            revision_id=accepted["revision_id"],
            expected_reference=master["revision_id"],
            reason="Scheduling owns this route",
        )
        cited(label, accepted)
        record("selection_to_citation", (time.perf_counter() - start) * 1000)
        check_citation(shelf.api, old)
        history = shelf.read(
            "history/" + master["id"], as_of_sequence=accepted["sequence"]
        )
        require(history["reference_id"] == master["revision_id"], "History moved")
        docs, elapsed = shelf.api.call("library/documents", query=shelf.scope)
        require(bool(docs["documents"]), "Browse failed")
        record("browse_first_page", elapsed)
    state = shelf.read("status")
    require(
        state["documents"] == 2 * count
        and state["revisions"] == 3 * count
        and state["pending"] == 0
        and state["proposals"] == 0
        and not state["sync"]
        and not state["workspace_sync_enabled"],
        "Unexpected durable counts, sync or backlog",
    )
    return {
        "cases": count,
        "master_corpus": digest(original),
        "timings": {k: latencies(v) for k, v in timings.items()},
        "verified": {
            k: state[k]
            for k in ("documents", "revisions", "pending", "proposals", "sync")
        },
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--disposable", action="store_true", required=True)
    parser.add_argument("--size", type=int, default=48)
    args = parser.parse_args()
    require(1 <= args.size <= 500, "Use 1 to 500 synthetic cases")
    api, identity = endpoint(args.port, os.environ["OPTIMAL_BENCH_KEY"])
    shelf = Shelf(api, args.port, "history-" + secrets.token_hex(4), "private")
    result = exercise(shelf, args.size)
    result["commit"] = identity["git_sha"]
    result["rate_limit_retries"] = api.rate_retries + shelf.api.rate_retries
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()

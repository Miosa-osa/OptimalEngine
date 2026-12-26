#!/usr/bin/env python3
"""Compare exact text, local embeddings and hybrid ranks on synthetic questions.

The fixtures deliberately use paraphrases. This checks retrieval and citation
resolution on a small set. It is not a public leaderboard or a load test.
"""

import argparse
import json
import os
import secrets

from library_acceptance import Shelf, endpoint, require
from library_benchmark import digest, latencies

CASES = [
    (
        "Employees must use a hardware token for a second authentication factor.",
        "How do staff sign in securely?",
    ),
    (
        "A customer may return an unused purchase within 30 days for a full refund.",
        "When can buyers get their money back?",
    ),
    (
        "The packing crew photographs broken merchandise before filing a freight claim.",
        "What proof do we need for damaged shipments?",
    ),
    (
        "Revoke temporary accounts after a contractor leaves the company.",
        "How should we offboard freelancers?",
    ),
    (
        "Book annual leave in the team calendar before purchasing airline tickets.",
        "Where do employees schedule vacations?",
    ),
    (
        "Recharge electric vehicles overnight at the depot.",
        "When should fleet drivers plug in their cars?",
    ),
    (
        "The finance director approves invoices above the spending threshold.",
        "Who signs off on large vendor bills?",
    ),
    (
        "Restore the most recent verified backup after disk failure.",
        "How can we recover lost files?",
    ),
    (
        "Urgent incidents page the on-call technician.",
        "Who gets alerted during an outage?",
    ),
    (
        "Water the greenhouse seedlings every morning before sunrise.",
        "When do the new plants get irrigation?",
    ),
    (
        "Two editors proofread the article before publication.",
        "How many reviewers check a blog post?",
    ),
    (
        "Reorder medical supplies when the storeroom has only ten boxes left.",
        "What is the minimum hospital inventory level?",
    ),
]


def measure(shelf, revisions, mode):
    times, reciprocal, verified = [], [], 0
    for (_, question), target in zip(CASES, revisions):
        response, ms = shelf.api.call(
            "library/search", query={**shelf.scope, "q": question, "mode": mode}
        )
        times.append(ms)
        require(response["mode"] == mode, "Unexpected fallback in " + mode)
        hits = response["hits"]
        correct = [n for n, h in enumerate(hits, 1) if h["revision_id"] == target]
        reciprocal.append(1 / correct[0] if correct else 0.0)
        for hit in hits:
            citation = shelf.read(
                "revisions/" + hit["revision_id"], section=str(hit["section"])
            )
            require(
                citation["section"]["text"] == hit["quote"]
                and hit["section_digest"] == citation["section"]["digest"]
                and hit["digest"] == citation["digest"],
                "Unresolved citation",
            )
            verified += 1
    return {
        "first_rank": reciprocal.count(1.0),
        "recall_at_5": round(sum(x >= 0.2 for x in reciprocal) / len(reciprocal), 4),
        "mrr_at_10": round(sum(reciprocal) / len(reciprocal), 4),
        "verified_results": verified,
        "latency": latencies(times),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--disposable", action="store_true", required=True)
    parser.add_argument("--port", type=int, required=True)
    args = parser.parse_args()
    root, identity = endpoint(args.port, os.environ["OPTIMAL_BENCH_KEY"])
    shelf = Shelf(root, args.port, "meaning-" + secrets.token_hex(6), "private")
    require(
        shelf.read("status")["semantic"]["enabled"],
        "Enable a local embedding service on the disposable Engine",
    )
    revisions = []
    for n, (text, _) in enumerate(CASES):
        doc = shelf.write(
            "capture",
            type="note",
            origin="manual",
            title=f"Procedure {n}",
            source=f"fixture-{n}",
            content=text,
            request_id=f"capture-{n}",
        )
        rev = doc["revision_id"]
        index = shelf.write("embed", revision_id=rev, request_id=f"embed-{n}")
        require(index["sections"] == 1 and index["next"] is None, "Incomplete index")
        revisions.append(rev)
    coverage = shelf.read("status")["semantic"]
    require(
        coverage["indexed"] == coverage["sections"] == len(CASES), "Missing sections"
    )
    print(
        json.dumps(
            {
                "commit": identity["git_sha"],
                "corpus": digest(CASES),
                "model": coverage["model"],
                "questions": len(CASES),
                "modes": {
                    m: measure(shelf, revisions, m)
                    for m in ("lexical", "semantic", "hybrid")
                },
            },
            indent=2,
        )
    )


if __name__ == "__main__":
    main()

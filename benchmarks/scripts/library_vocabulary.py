#!/usr/bin/env python3
"""Check local names, source pins and fact history on a disposable Engine.

Every workspace reuses identical aliases for different local terms.
All input and expected matches are synthetic. Delete the test store afterwards.
"""

import argparse
import json
import os
import secrets
from urllib.parse import parse_qs, urlparse

from library_acceptance import Shelf, check_citation, endpoint, require

ORIGINS = ("file", "connector", "voice", "api", "manual")
NAMES = (
    ("harbor", "Dock dispatcher"),
    ("lantern", "Mobile scheduler"),
    ("willow", "Access desk"),
    ("velvet", "Shift planner"),
    ("tulip", "Payables clerk"),
    ("crimson", "Content lead"),
    ("ocean", "Invoice approver"),
    ("copper", "Technical owner"),
    ("jasmine", "Intake manager"),
    ("lilac", "Contract reviewer"),
)


def define(shelf, key, label, prior, aliases, request, status=200):
    return shelf.write(
        "terms",
        status=status,
        key=key,
        request_id=request,
        label=label,
        type="process",
        aliases=aliases,
        expected_version=prior,
        definition="Local procedure for " + label,
    )


def check_scope(shelf, origin, counts):
    local = set()
    group = shelf.write(
        "terms",
        request_id="own",
        key="review-team",
        type="team",
        label="Review team",
        definition="Responsible for the procedure.",
        expected_version=0,
    )
    for label, alias in NAMES:
        key = label + "-" + origin
        title = label.title() + " " + origin
        first = define(shelf, key, title, 0, [alias], "first-" + label)
        doc = shelf.write(
            "capture",
            request_id="source-" + label,
            title="Procedure",
            type="source",
            origin=origin,
            source=label + ".md",
            content=f"# Intake\nAsk the operator.\n# Routing\nUse {title} for {origin}.",
        )
        local.add((doc["id"], doc["revision_id"]))
        counts["captures"] += 1
        fact = shelf.write(
            "facts",
            request_id="own-" + label,
            subject=group["id"],
            object=first["id"],
            predicate="owns",
            evidence={"revision_id": doc["revision_id"], "section": 2},
        )
        define(
            shelf,
            "repeat-" + key,
            "Duplicate " + title,
            0,
            [alias.swapcase()],
            "repeat-" + label,
            409,
        )
        counts["rejected_collisions"] += 1
        second = define(
            shelf, key, "Updated " + title, 1, [alias, title], "rename-" + label
        )
        require(
            shelf.read("terms", key=key, version=1)["id"] == first["id"],
            "Term history changed",
        )
        for variant in (
            alias,
            alias.upper(),
            " " + alias.lower().replace(" ", "   ") + " ",
            title,
        ):
            found = shelf.read("terms", label=variant)
            require(
                found["id"] == second["id"] and found["key"] == key,
                "Incorrect canonical term",
            )
            counts["canonical_lookups"] += 1
        reply = shelf.read("search", q=alias)
        require(reply["workspace_id"] == shelf.ws, "Wrong workspace")
        hits = reply["hits"]
        require(
            hits
            and hits[0]["revision_id"] == doc["revision_id"]
            and hits[0]["section"] == 2,
            "Incorrect first match",
        )
        counts["first_match"] += 1
        for hit in hits:
            query = parse_qs(urlparse(hit["url"]).query)
            require(
                (hit["document_id"], hit["revision_id"]) in local
                and query["workspace"] == [shelf.ws],
                "Foreign citation",
            )
            counts["checked_hits"] += 1
        check_citation(shelf.api, hits[0])
        counts["exact_sections"] += 1
        moment = {"id": first["id"], "as_of_sequence": fact["sequence"]}
        old = shelf.read("graph", **moment)
        edge = old["edges"][0]
        require(
            edge["object"] == first["id"]
            and edge["evidence"]["revision_id"] == doc["revision_id"],
            "Fact lost its evidence",
        )
        counts["old_version_pins"] += 1
        shelf.write(
            "retract",
            request_id="retire-" + key,
            id=fact["id"],
            reason="A revised assignment",
        )
        require(
            not shelf.read("graph", id=first["id"])["edges"], "Active retracted fact"
        )
        require(
            shelf.read("graph", **moment)["edges"] == old["edges"],
            "Retraction rewrote history",
        )
        counts["confirmed_retractions"] += 1
        shelf.read("terms", status=404, label="unregistered " + label)
        counts["unresolved"] += 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--disposable", action="store_true", required=True)
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--expect-commit", required=True)
    args = parser.parse_args()
    root, ver = endpoint(args.port, os.environ["OPTIMAL_BENCH_KEY"])
    require(
        len(args.expect_commit) == 40 and ver["git_sha"] == args.expect_commit,
        "Wrong build",
    )
    counts = dict.fromkeys(
        (
            "captures",
            "canonical_lookups",
            "first_match",
            "exact_sections",
            "checked_hits",
            "rejected_collisions",
            "unresolved",
            "old_version_pins",
            "confirmed_retractions",
        ),
        0,
    )
    run = "names-" + secrets.token_hex(6)
    for origin in ORIGINS:
        check_scope(
            Shelf(root, args.port, run + "-" + origin, "private"), origin, counts
        )
    require(counts["exact_sections"] == len(ORIGINS) * len(NAMES), "Incomplete corpus")
    print(
        json.dumps(
            {
                "git_sha": ver["git_sha"],
                "origins": ORIGINS,
                "counts": counts,
                "wrong_workspace_hits": 0,
                "passed": True,
            },
            indent=2,
        )
    )


if __name__ == "__main__":
    main()

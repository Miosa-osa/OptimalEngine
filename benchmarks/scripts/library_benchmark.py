#!/usr/bin/env python3
"""Measure the same scoped, synthetic HTTP workload on two Engine builds.

Writes only to a fresh loopback test instance created by the caller. No external
embedding service or customer material is needed. Empty result sets count as misses.
"""

import argparse
import hashlib
import json
import math
import os
import platform
import sys
import time
from pathlib import Path
from urllib import error, parse, request

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from scripts.library_enroll import retry_delay


def digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True).encode()).hexdigest()


def latencies(samples):
    ordered = sorted(samples)
    return {
        "n": len(samples),
        **{
            f"p{k}_ms": round(ordered[math.ceil(len(samples) * k / 100) - 1], 3)
            for k in (50, 95, 99)
        },
    }


def corpus(size):
    return [
        {
            "title": f"Desk {i:04d}",
            "text": f"# Intake\nCheck the request log for desk {i}.\n# Routing\n"
            f"Send route{(i * 137 + 17):06d} to the {['review', 'delivery', 'billing', 'operations'][i % 4]} queue.",
        }
        for i in range(size)
    ]


class NoRedirects(request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise RuntimeError("Refusing a redirect from the disposable Engine")


class Client:
    def __init__(self, port, key=None):
        if port < 1024 or port == 4200:
            raise ValueError("Use an isolated test port")
        self.url = f"http://127.0.0.1:{port}/api/"
        self.headers = {
            "Authorization": "Bearer " + (key or os.environ["OPTIMAL_BENCH_KEY"]),
            "Content-Type": "application/json",
        }
        self.rate_retries = 0
        self.opener = request.build_opener(request.ProxyHandler({}), NoRedirects())

    def call(self, path, data=None, query=None, expected=(200, 201)):
        url = self.url + path + ("?" + parse.urlencode(query) if query else "")
        req = request.Request(
            url,
            headers=self.headers,
            data=None if data is None else json.dumps(data).encode(),
        )
        t0 = time.perf_counter()
        for attempt in range(5):
            try:
                response = self.opener.open(req, timeout=45)
            except error.HTTPError as exc:
                response = exc
            with response:
                result = json.load(response)
                if response.status in expected:
                    return result, (time.perf_counter() - t0) * 1000
                if response.status == 429 and attempt < 4:
                    wait = retry_delay(result)
                    if wait is not None:
                        self.rate_retries += 1
                        time.sleep(wait)
                        continue
                raise RuntimeError(
                    f"{path} HTTP {response.status}: {result.get('error')}"
                )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--size", type=int, default=96)
    parser.add_argument("--disposable", action="store_true", required=True)
    args = parser.parse_args()
    if not 1 <= args.size <= 5000:
        parser.error("Use 1 to 5000 test documents")
    e = Client(args.port)
    identity, _ = e.call("version")
    if (
        identity["release_channel"] not in ("dev", "beta")
        or identity["git_sha"] == "unknown"
    ):
        sys.exit("Use a disposable, SHA-pinned test build.")
    samples = corpus(args.size)
    report = {
        "release": identity,
        "platform": platform.platform(),
        "cpu": platform.machine(),
        "seed": 17,
        "corpus_digest": digest(samples),
        "size": len(samples),
    }
    ws, _ = e.call(
        "workspaces",
        {"slug": "library-benchmark", "name": "Synthetic benchmark"},
        expected=(201,),
    )
    workspace = ws["id"]
    ids, ingest = [], []
    for row in samples:
        item, ms = e.call("ingest", dict(row, workspace=workspace, write_files=False))
        ids.append(item["signal_id"])
        ingest.append(ms)
    report["ingest"] = {
        **latencies(ingest),
        "records_per_s": round(1000 * len(ingest) / sum(ingest), 2),
    }
    failures = []
    for trial in ("first_pass", "warm"):
        timings, ranks = [], []
        for i, row in enumerate(samples):
            term = row["text"].split("Send ")[1].split(" ")[0]
            response, ms = e.call(
                "search",
                query={
                    "workspace": workspace,
                    "q": term,
                    "mode": "lexical",
                    "limit": 5,
                },
            )
            timings.append(ms)
            hits = response["results"]
            if any(
                h.get("workspace_id", h.get("workspace")) != workspace
                and not h.get("uri", "").startswith("optimal://" + workspace + "/")
                for h in hits
            ):
                failures.append("wrong workspace")
            matches = [j for j, h in enumerate(hits, 1) if h["id"] == ids[i]]
            ranks.append(matches[0] if matches else 0)
        report[trial] = {
            **latencies(timings),
            "recall_at_5": sum(bool(x) for x in ranks) / len(ranks),
            "mrr_at_5": sum(1 / x if x else 0 for x in ranks) / len(ranks),
        }
        if 0 in ranks:
            failures.append("missing target")
    report["rate_limit_retries"] = e.rate_retries
    report["failures"] = failures
    print(json.dumps(report, indent=2))
    return int(bool(failures))


if __name__ == "__main__":
    sys.exit(main())

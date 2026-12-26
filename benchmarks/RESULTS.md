# How to read the Engine benchmarks

[Engine overview](../README.md) · [Run a benchmark](README.md) · [Evaluation protocol](../docs/guides/BENCHMARKING.md)

These are recorded experiments.
For a deployment decision, run the [qualification suite](README.md#run-the-complete-release-scorecard) against the build and hardware you intend to use.

## Finding evidence

The LoCoMo dataset used here has 1,540 questions.
Four have no labeled evidence.
For the remaining 1,536 questions, the retrieval test asks whether the Engine found at least one labeled item in the first 100 results.

| Measure | [Routed retrieval](results/truememory/optimal_engine_locomo_intent_routed_retrieval_run3.json) | [Candidate Portfolio](results/truememory/optimal_engine_locomo_candidate_portfolio_retrieval_run3.json) |
| --- | ---: | ---: |
| Questions with a hit | 1,454 / 1,536 (94.661%) | 1,476 / 1,536 (96.094%) |
| Individual evidence items found | 2,030 / 2,362 (85.944%) | 2,058 / 2,362 (87.130%) |
| Median retrieval latency | 443.3 ms | 452.9 ms |
| 95th percentile | 702.9 ms | 665.5 ms |
| 99th percentile | 879.1 ms | 818.4 ms |

The portfolio found evidence for 22 more questions and returned 28 more labeled items overall.
It improved tail latency in this run while the median rose by 9.6 ms.
It remains opt-in because it missed more of the evidence for time-based questions.

### Check the counts

Run this from the repository root.
The [scorer](scripts/truememory_engine_run.py) counts a question once even if it has several relevant sources.
Evidence recall counts each source separately.

```bash
python3 - <<'PY'
import json
from pathlib import Path

for method in ("intent_routed", "candidate_portfolio"):
    file = Path("benchmarks/results/truememory") / f"optimal_engine_locomo_{method}_retrieval_run3.json"
    rows = json.loads(file.read_text())["details"]
    scored = [r for r in rows if r["evidence_total"] > 0]
    hits = sum(r["evidence_found"] > 0 for r in scored)
    found = sum(r["evidence_found"] for r in scored)
    total = sum(r["evidence_total"] for r in scored)
    print(method, f"{hits}/{len(scored)} questions", f"{found}/{total} items")
PY
```

### How the retrieval paths compare

Each link opens the underlying result, including configuration and question-level evidence counts.

| Retrieval path | Question recall | Evidence recall | Median | P95 |
| --- | ---: | ---: | ---: | ---: |
| [Lexical](results/truememory/optimal_engine_locomo_run1.json) | 83.984% | 70.703% | 473.2 ms | 572.0 ms |
| [Raw semantic](results/truememory/optimal_engine_locomo_semantic_retrieval_run1.json) | 93.750% | 84.081% | 406.5 ms | 596.8 ms |
| [Semantic only](results/truememory/optimal_engine_locomo_semantic_only_retrieval_run1.json) | 93.750% | 84.081% | 370.0 ms | 511.8 ms |
| [Task profile](results/truememory/optimal_engine_locomo_nomic_task_retrieval_run1.json) | 94.271% | 85.140% | 373.0 ms | 480.2 ms |
| [Contextual](results/truememory/optimal_engine_locomo_contextual_retrieval_run1.json) | 94.141% | 84.928% | 367.7 ms | 555.2 ms |
| [Multimodal fusion](results/truememory/optimal_engine_locomo_multimodal_fused_retrieval_run3.json) | 94.531% | 85.648% | 473.6 ms | 680.6 ms |
| [Routed](results/truememory/optimal_engine_locomo_intent_routed_retrieval_run3.json) | 94.661% | 85.944% | 443.3 ms | 702.9 ms |
| [Candidate Portfolio](results/truememory/optimal_engine_locomo_candidate_portfolio_retrieval_run3.json) | 96.094% | 87.130% | 452.9 ms | 665.5 ms |

### Where coverage regressed

Category 2 is a useful warning.
The portfolio found at least one supporting item more often, but it found a smaller fraction of all the items needed for those questions.
Check both measures when evaluating multi-source answers.

| LoCoMo category | Routed question recall | Portfolio question recall | Routed evidence recall | Portfolio evidence recall |
| --- | ---: | ---: | ---: | ---: |
| 1 | 97.518% | 97.872% | 80.543% | 81.674% |
| 2 | 94.393% | 94.704% | 92.800% | 92.000% |
| 3 | 84.783% | 85.870% | 60.577% | 62.981% |
| 4 | 94.887% | 97.146% | 94.302% | 96.089% |

## Answering questions

Only the [matched lexical run](results/truememory/optimal_engine_locomo_run1.json) in this comparison includes judged answers.
It scored **1,353 / 1,540 (87.857%)**.
The portfolio has no matched answer score here.

Use the [TrueMemory guide](truememory/README.md) for pinned inputs, model settings, retrieval and judging.
The [compatibility report](results/truememory/COMPATIBILITY-CURRENT.md) distinguishes dataset preparation from completed evaluations for LoCoMo, LongMemEval and BEAM.

## Local speed and reliability

These historical checks used different workloads.
An isolated storage lookup excludes the cost of authentication, retrieval, assembly and serving a response.

| Recorded check | Result | Limit |
| --- | --- | --- |
| [Release suite](results/RELEASE-CURRENT.md) | 12 of 12 families passed | The linked report dates from August 13, 2026. |
| [Behavioral scale](results/behavioral_governed_scale_2026-08-13.md) | 21 of 21 correct, 31 ms P95 | A small set of controlled examples. |
| [Tiered](results/behavioral_governed_tiered_2026-08-13.md) and [reconstructive](results/behavioral_governed_reconstructive_2026-08-13.md) smoke tests | 1 of 7 and 7 of 7 correct respectively | Retrieval strategy mattered on this fixture. |
| [Paced HTTP](results/system_governed_sustained_2026-08-13.json) | Tiered 12.3 ms P95, reconstructive 66.0 ms P95 | 60 requests per path at 5 requests per second, zero failures. |
| [Interactive HTTP](results/system_governed_interactive_2026-08-13.json) | Tiered 320 failures, reconstructive 492 failures | 500 attempts per path. The report records HTTP 429 responses. Successful requests alone would misrepresent this run. |
| [Storage](results/storage_capacity_100k_2026-08-13.json) | 0.061 ms lookup P95, 25,507 inserts per second | Isolated 100,000-record run. |

For a new project library, start with [the library measurements](README.md#governed-library-measurements).
Check the commit, store, caller isolation, citations, errors, retries and latency before comparing runs.
Keep customer data and private benchmarks outside this repository.

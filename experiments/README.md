# Reproduce the Jac model-routing evaluation

The live results and frozen thresholds are in `live/verified/`. The shared budget ledger is
`live/budget.sqlite`. The sandboxed pilot failure is saved separately under `live/`, including
its retained reservation. The generated report, figures, tables, and accounting totals are in
`results/`. This checkout is based on revision `7877a518e41ca03eeb71b2337560dc29aa279dc5`.

Run commands from the checkout root. Build Jac using the repository setup instructions and
put its binary on PATH. Use a writable Jac cache. The run used the embedded Python 3.14,
LiteLLM 1.102.4, and OpenAI Python SDK 2.54.0. Analysis ran with Python 3.9.6 and the
versions in `requirements.txt`.

```sh
export PATH="$PWD/jac/zig-out/bin:$PATH"
export JAC_CACHE_HOME=/tmp/cse583-jac-cache
jac install 'litellm==1.102.4' 'openai==2.54.0' 'pillow==13.0.0' 'httpx==0.29.0' 'loguru==0.7.3' --global
python3 -m pip install -r experiments/requirements.txt
python3 experiments/prepare_data.py --seed 583 --calibration-per-category 2 --heldout-per-category 12
python3 -m unittest discover -s experiments -p 'test_*.py' -v
jac check experiments/workload.jac
JAC_TEST_STRICT=1 jac test jac/jaclang/byllm/tests/test_task_router.jac -v
```

Use `OPENAI_API_KEY` from the calling environment with the direct OpenAI standard endpoint.
No API access is needed to analyze saved results. To regenerate all figures, tables, and the
report from the saved data:

```sh
python3 experiments/analyze.py
```

To run fresh, choose a fresh result directory. The budget SQLite file remains shared, so all
prior dispatches still count. The selected sample is 72 held-out inputs, 12 per category
and six per difficulty stratum. The runner establishes all IDs, arms, and execution order
before sending any held-out input. It uses a shared exclusive lock and sends requests
sequentially. Repeat the same command to resume. A completed operation is skipped.
An interrupted operation with prior dispatch evidence is recorded as interrupted with its
ledger entries rather than automatically sent again. Each completed row is committed to
SQLite and exported to JSONL. Changing the code of an incomplete phase or changing a frozen
plan requires a new directory. Completed phases can re-export their saved results after source
changes.

```sh
python3 experiments/run_evaluation.py --directory experiments/live/reproduction --per-category 12
```

To run phases individually or confirm the single row resumes without sending another request:

```sh
python3 experiments/run.py first --directory experiments/live/reproduction
python3 experiments/run.py first --directory experiments/live/reproduction
python3 experiments/run.py smoke --directory experiments/live/reproduction
python3 experiments/run.py calibration --directory experiments/live/reproduction
python3 experiments/run.py heldout --directory experiments/live/reproduction --per-category 12
python3 experiments/analyze.py --directory experiments/live/reproduction --output experiments/results-reproduction
```

The synthetic dataset is generated from project-authored templates and uses the repository
license. It has no external dataset dependency. The manifest seed is 583. Smoke uses
six separate examples. The independent single-row connectivity probe uses the smoke
classification input. Calibration uses two examples per category and two prespecified
threshold variants. Held-out data uses disjoint IDs and normalized input content. Input length
is recorded separately from difficulty. The harder examples add competing opinions,
distracting invoice values, field transforms, draft versus final summary facts,
multi-step math, or reachability over multi-edge graphs.

The primary score is normalized exact match for sentiment, math, and logic, exact semantic
agreement on all required fields for extraction and structured generation, and both lexical
fact coverage and a single sentence for summarization. The summary metric can miss
paraphrases and does not establish factual correctness beyond these explicit checks.
Typed output and scorer schema checks are recorded separately from semantic correctness.
Gold values are never sent to Jac. Fallback is evaluated with structural validation and a
maximum of two tier escalations. The workload disables transport and typed-output retries at
the Jac call site, and the guard disables LiteLLM and SDK retries. Forced-tool recovery is
still possible and each dispatch has its own reservation. The analysis reports paired
comparisons across six main arms. Input-only routing was deferred.

The ledger prices returned usage at the rates in [provider bounds](provider_bounds.md).
The hard cap is enforced on committed costs plus open reservations and a $1 prior-spend
reserve, including the earlier smoke. The report also shows exact usage pricing and separates
retained reservations from usage cost. Unknown usage contributes to the cap until reconciled.

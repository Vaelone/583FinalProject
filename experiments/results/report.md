# Task-Aware Model Selection for LLM Operations in Jac

The held-out analysis includes **72 complete paired inputs** across six categories. The runner saved 432/432 planned held-out operations. Dynamic routing cost 77.5% less than fixed large at published rates. Its observed accuracy was 95.8%, compared with 97.2% for fixed large.

## Method

Each paired input ran with the six arms in seeded, shuffled order at concurrency one. Category counts were classification 12, extraction 12, logic 12, math 12, structured 12, summarization 12. The prespecified 72-input sample is a pilot-sized evaluation. The six categories use original synthetic templates with typed Jac return values. Gold answers are used only by the offline scorer. Difficulty varies via sentiment attribution, competing fields, arithmetic transforms, distracting notes, arithmetic depth, or graph reachability. The dataset also records input length.

The resolved models were gpt-4.1-mini-2025-04-14, gpt-4o-2024-08-06, gpt-4o-mini-2024-07-18. The runner used OpenAI standard Chat Completions and the provider’s reported usage, with cached input priced separately. The guard reserved the full model context at the uncached rate plus 512 output tokens. It priced reconciled usage using standard rates and retained uncertain reservations. See [provider bounds](../provider_bounds.md) for the date, rates, and sources.

Calibration used separate inputs. The default thresholds scored 11/12 at $0.001280. The lower thresholds scored 10/12 at $0.001381. The prespecified rule selected most correct, then lowest accounted cost, then variant name. The runner froze **default** for the held-out dynamic arms. Static retained its default thresholds.

## Results

| Strategy | N | Accuracy | Mean ms | P95 ms | Tokens | Cost (USD) | Cost reduction | Accuracy Δ (pp) |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Small | 72 | 88.9% | 669.9 | 918.9 | 11,195 | 0.002021 | 94.1% | -8.3 |
| Medium | 72 | 93.1% | 809.6 | 1342.3 | 11,308 | 0.005571 | 83.7% | -4.2 |
| Large | 72 | 97.2% | 677.7 | 963.1 | 11,253 | 0.034267 | 0.0% | +0.0 |
| Static | 72 | 95.8% | 698.8 | 1028.9 | 11,205 | 0.007719 | 77.5% | -1.4 |
| Dynamic | 72 | 95.8% | 720.2 | 1025.4 | 11,201 | 0.007717 | 77.5% | -1.4 |
| Dynamic + fallback | 72 | 95.8% | 765.9 | 1077.8 | 11,183 | 0.007706 | 77.5% | -1.4 |

Dynamic minus fixed large accuracy was -1.39 (95% CI -4.17 to +0.00) percentage points. The difference in average latency was +42.60 (95% CI -6.78 to +93.63) ms, a relative change of +6.3%. The difference in priced cost per operation was -0.3688 (95% CI -0.4501 to -0.2922) mUSD.

Dynamic and static selected different initial tiers on 0/72 paired inputs. Dynamic minus static accuracy was +0.00 (95% CI +0.00 to +0.00) percentage points, with a latency difference of +21.46 (95% CI -32.77 to +76.30) ms and a priced cost difference of -0.0000 (95% CI -0.0005 to +0.0004) mUSD per operation. Observed accuracy was 95.8% versus 95.8%. The dynamic initial model distribution was large 24, small 48. The workload provides no evidence that input awareness improved on static routing under these thresholds.

Dynamic minus fixed large differences in the number correct by category were extraction -1. The other categories matched. Execution failures by strategy were Small 0, Medium 0, Large 0, Static 0, Dynamic 0, Dynamic + fallback 0. See the difficulty CSV for the easy and hard subsets.

Fallback escalated 0/72 operations and added 0 router attempts. Fallback minus dynamic accuracy was +0.00 (95% CI +0.00 to +0.00) percentage points. Latency changed by +45.67 (95% CI -29.61 to +138.81) ms and priced cost by -0.0001 (95% CI -0.0005 to +0.0000) mUSD per operation. The runtime uses structural validation for this workload. Zero escalations leave the cost and accuracy contribution of actual escalation unmeasured. First rejected candidates are unavailable for semantic scoring.

Across phases, recorded usage priced at published rates was **$0.07534555** including the earlier smoke estimate of $0.0031932. The ledger reconciled $0.072350 in new spend after rounding up per dispatch, held $0.019508 for uncertain requests, and reserved $1.00 for previous activity including the earlier smoke. The ledger recorded 494 new dispatch reservations, of which 493 reconciled. Total cap obligation was $1.091858. Provider invoices were unavailable.

## Interpretation and limitations

The complete pairs include failures in the accuracy denominator. Measured token and cost totals cover dispatches with returned usage. The CSV records any unpriced dispatches separately. Latency uses router telemetry including attempts and excludes Jac startup, and the table lists the number of usable latency records by arm in the CSV. Paired percentile bootstrap intervals resample operation input IDs 10,000 times. They describe variability within this workload. Category estimates and P95 are less stable than overall averages. The synthetic inputs and single provider limit generalization. A high accuracy ceiling or low fallback count limits any inference about harder inputs or validation efficacy. Input-only routing was deferred in favor of the full six-arm comparison.

See [reproduction instructions](../README.md), [per-category results](category.csv), [difficulty strata](difficulty.csv), [paired intervals](paired_intervals.csv), and [dispatch accounting](accounting.json).

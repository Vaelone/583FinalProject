# OpenAI budget bounds

Sources checked 2026-12-14. The OpenAI [context window guide](https://developers.openai.com/api/docs/guides/conversation-state)
defines the window as the maximum token use per request, including inputs and outputs.
The [Chat Completions reference](https://developers.openai.com/api/reference/python/resources/chat/subresources/completions/methods/create)
documents the `max_completion_tokens` cap and standard pricing with `service_tier=default`.
The benchmark explicitly requests that tier and caps output at 512 tokens.

| Requested model | Context | Uncached input / 1M | Cached input / 1M | Output / 1M | Worst per dispatch |
| --- | ---: | ---: | ---: | ---: | ---: |
| [gpt-4o-mini](https://developers.openai.com/api/docs/models/gpt-4o-mini) | 128,000 | $0.15 | $0.075 | $0.60 | $0.019508 |
| [gpt-4.1-mini](https://developers.openai.com/api/docs/models/gpt-4.1-mini) | 1,047,576 | $0.40 | $0.10 | $1.60 | $0.419850 |
| [gpt-4o](https://developers.openai.com/api/docs/models/gpt-4o) | 128,000 | $2.50 | $1.25 | $10.00 | $0.325120 |

See also [OpenAI standard API prices](https://developers.openai.com/api/docs/pricing).
The guard uses the entire model window for input at the uncached rate, even though
the output also consumes part of that window. It adds the capped output at its
full price and rounds up to a microdollar. That covers the rendered prompt, local
function schema, any structured output schema, and recovery context under the same
model limit. The allowlist confines the request to text Chat Completions with client
function tools and the direct OpenAI endpoint, without tool fees or multiple choices.
There is no serialized byte-to-token conversion in the reservation. Each dispatch makes a
new reservation, including forced-tool recovery and fallback.

Usage with reported cached tokens is priced at the exact cached and uncached rates.
If cache details are absent, the calculation conservatively uses the uncached rate.
The ledger stores the resolved model and usage, then releases unused funds on reconciliation.
Ambiguous failures and missing usage retain the full reserve. The $1 prior-spend reserve
includes the previous $0.0031932 LiteLLM smoke estimate. Spending before the available smoke
records is unknown.

# Guarded synchronous dispatch

The typed workload enters the Jac `TaskRouter` and calls `_invoke_target` for
each selected tier. `BaseLLM.dispatch_no_streaming` eventually calls
`Model.model_call_no_stream`. Its initial LiteLLM completion and forced-tool recovery
completion use `_sync_litellm_completion`. It reserves funds through the benchmark guard when
`BYLLM_BENCH_LEDGER` is set.
The benchmark mode rejects HTTP and proxy transports, image generation, and both
sync and async streaming. The runner uses only the three allowlisted text models.

The guard verifies the request shape and endpoint, disables LiteLLM retries, requests
standard pricing, and reserves funds before each completion call. The installed
LiteLLM version forwards `num_retries=0` as the SDK maximum retries. Jac's
typed-output retries, transient retries, and per-tier retries are disabled for this
workload. Router fallback and forced-tool recovery remain in scope and cannot bypass
the reservation check.

The typed-Jac tests replace LiteLLM completion, observe the reservation within the fake
provider before returning, and verify that recovery reaches the fake only when it can
reserve. Exhaustion leaves the first ambiguous request reserved with no second network
call. The ledger unit tests also verify shared cap, reconciliation, and missing usage.

# Task-Aware Model Selection for Jac byLLM Operations

This project implements task-aware, type-informed model selection, validation-driven cascade fallback, and machine-readable telemetry inside Jac's `byllm` runtime. Instead of sending every `by llm()` operation to a single fixed model or routing solely on raw prompt text, the router combines compiler-extracted Meaning-Typed IR (MTIR) and Python type metadata with runtime input profiling to choose among configurable small, medium, and large models.

## 1. Installation and Reproducibility

### Repository Revision and Toolchain

- Base repository revision: `adcf113f7c705fa883c2d0369799f1b235fd670a`
- Python runtime used for development and testing: `Python 3.12.8`
- Vendored typeshed commit (`jac/jaclang/vendor/typeshed/PIN`): `bbbf7530a987e59c8458127351cacad2e57f04bf`

### Pinned Python Dependencies

If running directly from the source tree without the prebuilt `jac` binary, create a virtual environment and install the following verified package versions:

```bash
python3.12 -m venv .venv
.venv/bin/pip install \
  "litellm==1.102.4" \
  "openai==2.54.0" \
  "pydantic==2.14.4" \
  "httpx==0.29.0" \
  "pillow==13.0.0" \
  "loguru==0.7.3" \
  "pyyaml==6.0.4" \
  "pytest==9.2.0" \
  "pytest-xdist==3.9.0"
```

If using the `jac` binary (`./scripts/fresh_env.sh`), install the `llm` capability dependencies via `jac install`.

### Credentials via Environment Variables

Never hardcode API keys in `jac.toml` or `.jac` files. Supply provider keys through standard environment variables:

```bash
export OPENAI_API_KEY="sk-..."       # or ANTHROPIC_API_KEY, GEMINI_API_KEY, etc.
```

## 2. Where the Implementation Integrates with Jac and byLLM

Every `by llm()` call compiled by `JcirGenPass` lowers to `JacRuntime.get_mtir(...)` followed by `JacRuntime.call_llm(model, mt_run)` (or `acall_llm`), which invokes `model.invoke(mt_run)` / `model.ainvoke(mt_run)`.

The integration extends existing runtime abstractions without modifying the compiler:

- **Task and Type Profiler** ([`profiler.jac`](../../profiler.jac), [`impl/profiler.impl.jac`](../../impl/profiler.impl.jac)): Extracts `TaskProfile` and `SchemaComplexity` from `MTRuntime`, `MTIR` (`FunctionInfo`, `ParamInfo`, `ClassInfo`, `EnumInfo`, `TypeForm`), Python `inspect` / `get_type_hints`, JSON output schemas (`mt_run.get_typed_output_schema()`), tools, and runtime inputs.
- **Model Router and Cascade Fallback** ([`router.jac`](../../router.jac), [`impl/router.impl.jac`](../../impl/router.impl.jac)): Implements `TaskRouter(BaseLLM)` as a drop-in `BaseLLM` subclass supporting sync (`invoke`), async (`ainvoke`), and streaming delegation, plus structural and semantic validation (`ValidationResult`, `register_task_validator`).
- **Telemetry Collector and Exporter** ([`telemetry.jac`](../../telemetry.jac), [`telemetry.impl/telemetry.impl.jac`](../../telemetry.impl/telemetry.impl.jac)): Adds `AttemptTelemetry`, `RoutingTelemetryRecord`, and `TelemetryCollector` with JSONL/JSON export and attaches `"routing"` metadata to `_emit_agent_telemetry`.
- **Configuration and Default Runtime Wiring** ([`config_loader.jac`](../../config_loader.jac), [`impl/config_loader.impl.jac`](../../impl/config_loader.impl.jac), [`runtime.impl.jac`](../../../runtime/impl/runtime.impl.jac)): `JacByllmConfig.get_routing_config()` reads `[byllm.routing]` from `jac.toml` and `BYLLM_*` environment variables. When routing is enabled, `JacLLM.default_llm()` returns `TaskRouter.from_config()`, so unmodified `by llm()` workloads run under any strategy.
- **Module Wiring and Public Exports** ([`archwire.jac`](../../../archwire.jac), [`lib.jac`](../../lib.jac), [`llm.impl/model.impl.jac`](../../llm.impl/model.impl.jac)): Wires dependencies under `archwire.jac`, exports routing APIs from `jaclang.byllm.lib`, and suppresses duplicate per-attempt agent telemetry when `Model` is invoked inside a `TaskRouter` cascade.

## 3. How the Routing Algorithm Works

No extra LLM call is made to select a model. Routing proceeds in two deterministic stages:

### Stage A: Task and Type Profiling (`profile_operation`)

1. **Function and Semantic Metadata**: Extracts function name, module name, function docstring/`sem` string (`FunctionInfo.semstr` or `_jac_semstr`), parameter types and `sem` strings, and return type `sem` strings.
2. **Output Schema Complexity (`SchemaComplexity`)**: Unwraps `mt_run.get_typed_output_schema()` (and falls back to `ClassInfo` / `EnumInfo` / `TypeForm` when needed) to measure `field_count`, `required_field_count`, `nesting_depth`, `has_nested_objects`, `has_collections`, `has_unions`, `enum_count`, and a normalized `complexity_score` in `[0.0, 1.0]`.
3. **Task Categorization (`TaskCategory`)**: Categorizes operations into `classification`, `extraction`, `structured_generation`, `summarization`, `complex_reasoning`, or `general` using return type kind (`enum`, `bool`, `object`, `collection`, `union`, `str`), tool count (excluding auto-appended `finish_tool`), and identifier/semantic cues.
4. **Static Difficulty Score (`static_difficulty_score`)**: Combines a category base prior (`classification`: `0.14`, `extraction`: `0.24`, `summarization`: `0.30`, `general`: `0.34`, `structured_generation`: `0.48`, `complex_reasoning`: `0.72`), weighted `schema_complexity.complexity_score`, `static_reasoning_score`, and tool-use bonus.
5. **Dynamic Input Profiling** (enabled for `dynamic` and `dynamic_fallback`, skipped for `static`): Measures non-system prompt and raw argument character length, `estimated_input_tokens` (`chars // 4`), `input_structure` (`short_scalar`, `long_text`, `structured_object`, `collection`, `multi_turn`, `multimodal`), `input_item_count`, `input_nesting_depth`, conversation turns, and runtime reasoning cues (multi-question inputs, comparative/analytical keywords, multi-clause structure).

### Stage B: Tier Selection (`TaskRouter.route`)

- Computes `total_score = min(1.0, static_score + dynamic_delta)`.
- Maps `total_score` against configurable thresholds:
  - `total_score < small_max_score` (default `0.40`) -> `small`
  - `total_score < medium_max_score` (default `0.70`) -> `medium`
  - `total_score >= medium_max_score` -> `large`
- Applies structural/parameter guardrails (for example, escalating to `medium` or `large` when `nesting_depth >= complex_schema_depth` or `field_count >= complex_schema_fields`, or when `thinking` / `reasoning_effort="high"` is configured).
- Produces a `RoutingDecision` with `reasons` and a human-readable `explanation`.

### Stage C: Validation and Bounded Cascade Fallback

In `dynamic_fallback` mode, `TaskRouter` builds an escalation ladder from the selected tier upward (`small -> medium -> large`), bounded by `max_fallback_attempts` (default `2`).

1. **Structural Validation**: Reuses byLLM's `MTRuntime.parse_response`, `json_to_instance`, and `pydantic.TypeAdapter` to detect malformed JSON, type mismatches, missing required fields, invalid enum members, and empty replies for non-`str` types.
2. **Semantic Validation**: Structural validity is never treated as semantic correctness. If a task-specific validator is attached via `by router(validator=fn)` or `register_task_validator(func, fn)`, it runs after structural validation passes. A structurally valid response rejected by the validator is classified as `semantic_failure` (`structural_valid=True`, `semantic_valid=False`).
3. **Escalation and Bounds**: On structural failure, semantic failure, or provider error (when `fallback_on_provider_error=True`), `mt_run` messages and scaffolding are reset cleanly while preserving `mt_run._usage_history` so all attempts' tokens, latency, and cost are aggregated. Non-final tiers use `per_tier_retries` (default `0`) before escalating.

## 4. Configuring Models, Thresholds, and Strategies

### Via `jac.toml`

```toml
[byllm.routing]
enabled = true
strategy = "dynamic_fallback"
small_model = "gpt-4o-mini"
medium_model = "gpt-4.1-mini"
large_model = "gpt-4o"
small_max_score = 0.40
medium_max_score = 0.70
medium_token_threshold = 500
large_token_threshold = 2000
complex_schema_depth = 3
complex_schema_fields = 8
max_fallback_attempts = 2
per_tier_retries = 0
fallback_on_provider_error = true
raise_on_semantic_failure = true
telemetry_path = "/tmp/byllm_routing_telemetry.jsonl"
```

### Via Environment Variables

Environment variables override `jac.toml` so the same Jac workload can switch strategies without code edits:

- `BYLLM_ROUTING_ENABLED=1`
- `BYLLM_ROUTING_STRATEGY` (`fixed_small` | `fixed_medium` | `fixed_large` | `static` | `dynamic` | `dynamic_fallback`)
- `BYLLM_SMALL_MODEL`, `BYLLM_MEDIUM_MODEL`, `BYLLM_LARGE_MODEL`
- `BYLLM_TELEMETRY_PATH`

### Programmatically in Jac

```jac
import from jaclang.byllm.lib { RoutingStrategy, RoutingThresholds, TaskRouter }

glob llm = TaskRouter(
    small="gpt-4o-mini",
    medium="gpt-4.1-mini",
    large="gpt-4o",
    strategy=RoutingStrategy.DYNAMIC_FALLBACK,
    thresholds=RoutingThresholds(medium_token_threshold=400, large_token_threshold=1500)
);
```

Switch strategies dynamically without rewriting operations:

```jac
llm.set_strategy(RoutingStrategy.STATIC);
# or per call site:
def classify(text: str) -> Priority by llm(routing_strategy="fixed_small");
```

## 5. Supported Routing Strategies

| Strategy | Function Metadata | Runtime Input Features | Validation Cascade |
|---|---|---|---|
| `fixed_small` | Ignored | Ignored | No |
| `fixed_medium` | Ignored | Ignored | No |
| `fixed_large` | Ignored | Ignored | No |
| `static` | Used | Ignored | No |
| `dynamic` | Used | Used | No |
| `dynamic_fallback` | Used | Used | Yes (`small -> medium -> large`) |

## 6. Running Examples and Tests

Run commands from the repository root with `PYTHONPATH=jac` using the `.venv` Python interpreter (or use `jac` directly if built with `./scripts/fresh_env.sh`):

```bash
# 1. Run the task-router unit and integration test suite
PYTHONPATH=jac .venv/bin/python -m jaclang test jac/jaclang/byllm/tests/test_task_router.jac -v

# 2. Run the full byLLM test suite
PYTHONPATH=jac JAC_TEST_STRICT=1 .venv/bin/python -m jaclang test \
  jac/jaclang/byllm/tests --ignore jac/jaclang/byllm/tests/test_mtir_integration.jac

# 3. Run the deterministic 6-strategy demo workload (exports JSONL telemetry)
PYTHONPATH=jac .venv/bin/python -m jaclang run \
  jac/jaclang/byllm/examples/task_routing/run_strategies_demo.jac

# 4. Run the real-API smoke test (requires provider API key in environment)
OPENAI_API_KEY="sk-..." BYLLM_ROUTING_ENABLED=1 BYLLM_ROUTING_STRATEGY=dynamic_fallback \
  PYTHONPATH=jac .venv/bin/python -m jaclang run \
  jac/jaclang/byllm/examples/task_routing/real_api_example.jac
```

Example files in this directory:

- [`tasks_workload.jac`](tasks_workload.jac): Workload covering classification, extraction, structured generation, summarization, and complex reasoning via `by llm()`.
- [`run_strategies_demo.jac`](run_strategies_demo.jac): Executes `tasks_workload.jac` across all 6 strategies using deterministic mocked tier models and exports JSONL telemetry.
- [`real_api_example.jac`](real_api_example.jac): Executes `tasks_workload.jac` against live provider APIs configured via environment variables.
- [`jac.toml`](jac.toml): Sample routing configuration.

## 7. Telemetry Collection and Format

Each routed operation records a `RoutingTelemetryRecord` containing:

- `operation_id`, `timestamp`, `caller_name`, `task_category`, `task_features`
- `strategy`, `selected_tier`, `selected_model`, `routing_explanation`, `routing_reasons`
- `input_tokens`, `output_tokens`, `total_tokens`, `measured_input_tokens`, `measured_output_tokens`, `estimated_input_tokens`, `estimated_output_tokens`, `token_source` (`provider_measured`, `estimated`, or `mixed`)
- `latency_ms` (end-to-end wall time including all fallback attempts)
- `estimated_cost_usd`, `measured_cost_usd`, `cost_source` (`provider_measured`, `litellm_computed`, `config_estimated`, `mixed`, or `unavailable`)
- `validation_outcome`, `structural_valid`, `semantic_valid`, `validation_details`
- `fallback_attempts`, `models_attempted`, `fallback_models`, `attempts` (per-attempt breakdown)
- `final_tier`, `final_model`, `outcome`, `error`

Export or inspect telemetry programmatically:

```jac
import from jaclang.byllm.lib {
    clear_routing_telemetry,
    export_routing_telemetry,
    get_routing_telemetry,
    routing_telemetry_summary
}

records = get_routing_telemetry();
summary = routing_telemetry_summary();
export_routing_telemetry("runs/telemetry.jsonl", fmt="jsonl");
export_routing_telemetry("runs/telemetry.json", fmt="json");
```

## 8. Known Limitations

1. **Streaming Cascade**: For `stream=True` calls, `TaskRouter` profiles and routes to the selected tier and records telemetry, but does not perform mid-stream cascade fallback once tokens have been yielded to the caller.
2. **Heuristic Scoring Calibration**: Task categorization and difficulty weights are rule-based heuristics designed to be explainable and zero-overhead. Domain-specific workloads may need tuning of `RoutingThresholds` (`small_max_score`, `medium_max_score`, token thresholds).
3. **Token and Cost Estimation Fallback**: When a provider or mock does not return usage counts, input/output tokens are estimated via `chars // 4` and cost via `model_costs` (or left `None` with `cost_source="unavailable"` if unpriceable). Measured vs. estimated fields are explicitly separated in telemetry.
4. **Module-Scoped `llm` Binding**: In Jac, `from jaclang.runtime.builtin import llm` binds `llm` when a module is imported. Environment overrides (`BYLLM_ROUTING_ENABLED`, `BYLLM_ROUTING_STRATEGY`) must be set before importing the target Jac module (or override `module.llm` directly).
5. **Real-API Verification**: Live API smoke tests require valid provider credentials and network access; offline CI/sandbox runs validate routing, fallback, and telemetry using deterministic `MockLLM` responses.

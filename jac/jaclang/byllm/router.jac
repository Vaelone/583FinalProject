import inspect;
import time;
import uuid;

import from enum { StrEnum }
import from pathlib { Path }
import from typing { AsyncGenerator, Generator }

enum ModelTier(StrEnum) { SMALL = "small", MEDIUM = "medium", LARGE = "large" }

enum RoutingStrategy(StrEnum) {
    FIXED_SMALL = "fixed_small",
    FIXED_MEDIUM = "fixed_medium",
    FIXED_LARGE = "fixed_large",
    STATIC = "static",
    DYNAMIC = "dynamic",
    DYNAMIC_FALLBACK = "dynamic_fallback"
}

enum ValidationStatus(StrEnum) {
    PASSED = "passed",
    STRUCTURAL_FAILURE = "structural_failure",
    SEMANTIC_FAILURE = "semantic_failure",
    PROVIDER_ERROR = "provider_error"
}

obj SemanticValidationError(ByLLMError) {
    has raw_output: object = None;
}

obj RoutingThresholds {
    has small_max_score: float = 0.40,
        medium_max_score: float = 0.70,
        medium_token_threshold: int = 500,
        large_token_threshold: int = 2000,
        complex_schema_depth: int = 3,
        complex_schema_fields: int = 8,
        medium_token_boost: float = 0.22,
        large_token_boost: float = 0.40;

    def to_dict -> dict[str, any];
}

obj RoutingConfig {
    has strategy: RoutingStrategy = RoutingStrategy.DYNAMIC_FALLBACK,
        small_model: str = "gpt-4o-mini",
        medium_model: str = "gpt-4o-mini",
        large_model: str = "gpt-4o",
        thresholds: RoutingThresholds = RoutingThresholds(),
        max_fallback_attempts: int = 2,
        per_tier_retries: int = 0,
        fallback_on_provider_error: bool = True,
        raise_on_semantic_failure: bool = True,
        telemetry_path: str = "",
        model_costs: dict[str, dict[str, float]] = {};

    static def from_dict(data: dict[str, any]) -> RoutingConfig;
    static def from_byllm_config(project_dir: Path | None = None) -> RoutingConfig;
}

obj RoutingDecision {
    has selected_tier: ModelTier = ModelTier.SMALL,
        selected_model: str = "",
        strategy: RoutingStrategy = RoutingStrategy.DYNAMIC_FALLBACK,
        task_category: TaskCategory = TaskCategory.GENERAL,
        static_score: float = 0.0,
        dynamic_delta: float = 0.0,
        total_score: float = 0.0,
        reasons: list[str] = [],
        explanation: str = "";

    def to_dict -> dict[str, any];
}

obj ValidationResult {
    has structural_valid: bool = True,
        semantic_valid: bool | None = None,
        status: ValidationStatus = ValidationStatus.PASSED,
        reason: str = "",
        error_type: str = "";

    def outcome_label -> str;
}

glob _task_validators: dict[str, Callable] = {},
     _ROUTER_ONLY_CALL_PARAMS: tuple[str, ...] = (
         "validator",
         "routing_strategy",
         "routing_tier",
         "max_fallback_attempts",
         "per_tier_retries",
         "fallback_on_provider_error",
         "raise_on_semantic_failure",
         "operation_id"
     );

def:pub register_task_validator(target: object, validator: Callable) -> None;

def:pub unregister_task_validator(target: object) -> None;

def _validator_key(target: object) -> str;

def _resolve_validator(
    mt_run: MTRuntime, call_params: dict[str, any], router_validator: Callable | None
) -> Callable | None;

def _coerce_strategy(value: object) -> RoutingStrategy;

def _coerce_tier(value: object) -> ModelTier | None;

def _validate_structural(mt_run: MTRuntime, value: object) -> ValidationResult;

def _invoke_validator(
    validator: Callable, value: object, mt_run: MTRuntime
) -> tuple[bool, str];

def _validate_output(
    mt_run: MTRuntime, value: object, validator: Callable | None
) -> ValidationResult;

def _reset_mt_run_for_retry(
    mt_run: MTRuntime, base_msgs: list[any], base_scaffolding: list[int]
) -> None;

def _estimate_attempt_cost(
    model_name: str,
    input_tokens: int,
    output_tokens: int,
    model_costs: dict[str, dict[str, float]]
) -> tuple[float | None, str];

def _summarize_attempt_usage(
    usage_slice: list[dict[str, any]],
    model_name: str,
    est_in_tokens: int,
    est_out_tokens: int,
    model_costs: dict[str, dict[str, float]]
) -> tuple[int, int, int, bool, float | None, str];

obj TaskRouter(BaseLLM) {
    has model_name: str = "task-router",
        small: BaseLLM | str | None = None,
        medium: BaseLLM | str | None = None,
        large: BaseLLM | str | None = None,
        strategy: RoutingStrategy | str = RoutingStrategy.DYNAMIC_FALLBACK,
        routing_config: RoutingConfig | None = None,
        thresholds: RoutingThresholds | None = None,
        max_fallback_attempts: int | None = None,
        per_tier_retries: int | None = None,
        fallback_on_provider_error: bool | None = None,
        raise_on_semantic_failure: bool | None = None,
        validator: Callable | None = None,
        model_costs: dict[str, dict[str, float]] = {},
        _tier_models: dict[str, BaseLLM] = {},
        _last_decision: RoutingDecision | None = None,
        _last_profile: TaskProfile | None = None,
        _last_telemetry: RoutingTelemetryRecord | None = None;

    def postinit -> None;
    static def from_config(project_dir: Path | None = None) -> TaskRouter;
    def _build_tier_model(spec: BaseLLM | str | None, fallback_name: str) -> BaseLLM;
    def set_strategy(strategy: RoutingStrategy | str) -> None;
    def get_model_for_tier(tier: ModelTier) -> BaseLLM;
    def route(mt_run: MTRuntime) -> tuple[TaskProfile, RoutingDecision];
    def _select_decision(
        profile: TaskProfile, eff_strategy: RoutingStrategy, call_params: dict[str, any]
    ) -> RoutingDecision;

    def _escalation_ladder(
        start_tier: ModelTier, eff_strategy: RoutingStrategy, max_fb: int
    ) -> list[ModelTier];

    def _invoke_target(target: BaseLLM, mt_run: MTRuntime) -> object;
    async def _ainvoke_target(target: BaseLLM, mt_run: MTRuntime) -> object;
    def _prepare_dispatch(mt_run: MTRuntime) -> dict[str, any];
    def _classify_exec_error(e: Exception, is_conversion: bool) -> ValidationResult;
    def _append_attempt(
        attempts: list[AttemptTelemetry],
        idx: int,
        tier: ModelTier,
        model_name: str,
        attempt_ms: float,
        usage_slice: list[dict[str, any]],
        est_in: int,
        est_out: int,
        model_costs: dict[str, dict[str, float]],
        val_res: ValidationResult,
        err_str: str | None
    ) -> None;

    def _emit_routed_result(
        mt_run: MTRuntime,
        ctx: dict[str, any],
        attempts: list[AttemptTelemetry],
        total_ms: float,
        val_res: ValidationResult,
        final_tier: ModelTier,
        final_model: str,
        outcome: str,
        result_val: object,
        err_obj: Exception | None,
        err_msg: str | None
    ) -> RoutingTelemetryRecord;

    def _build_telemetry_record(
        operation_id: str,
        profile: TaskProfile,
        decision: RoutingDecision,
        attempts: list[AttemptTelemetry],
        total_latency_ms: float,
        val_result: ValidationResult,
        final_tier: ModelTier,
        final_model: str,
        outcome: str,
        error_msg: str | None
    ) -> RoutingTelemetryRecord;

    override def invoke(mt_run: MTRuntime) -> any;
    override async def ainvoke(mt_run: MTRuntime) -> any;
}

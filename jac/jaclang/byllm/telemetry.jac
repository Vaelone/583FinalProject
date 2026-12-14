import from contextvars { ContextVar }
import json;
import logging;
import os;
import from pathlib { Path }
import threading;

glob _agent_callbacks: list[Callable[[dict[str, any]], None]] = [],
     _llm_call_hooks: list[Callable[[dict[str, any]], None]] = [],
     logger = logging.getLogger(__name__),
     _current_invocation_id: ContextVar[str | None] = ContextVar(
         'byllm_invocation_id', `default=None
     ),
     _current_tool_call_id: ContextVar[str] = ContextVar(
         'byllm_tool_call_id', `default=""
     ),
     _telemetry_lock: threading.Lock = threading.Lock();

obj AttemptTelemetry {
    has attempt_index: int = 0,
        tier: str = "",
        model_name: str = "",
        latency_ms: float = 0.0,
        input_tokens: int = 0,
        output_tokens: int = 0,
        total_tokens: int = 0,
        tokens_measured: bool = False,
        cost_usd: float | None = None,
        cost_source: str = "unavailable",
        validation_status: str = "passed",
        structural_valid: bool = True,
        semantic_valid: bool | None = None,
        error: str | None = None;

    def to_dict -> dict[str, any];
}

obj RoutingTelemetryRecord {
    has operation_id: str = "",
        timestamp: float = 0.0,
        caller_name: str = "unknown",
        task_category: str = "general",
        task_features: dict[str, any] = {},
        strategy: str = "dynamic_fallback",
        selected_tier: str = "small",
        selected_model: str = "",
        routing_explanation: str = "",
        routing_reasons: list[str] = [],
        input_tokens: int = 0,
        output_tokens: int = 0,
        total_tokens: int = 0,
        measured_input_tokens: int = 0,
        measured_output_tokens: int = 0,
        estimated_input_tokens: int = 0,
        estimated_output_tokens: int = 0,
        token_source: str = "estimated",
        latency_ms: float = 0.0,
        estimated_cost_usd: float | None = None,
        measured_cost_usd: float | None = None,
        cost_source: str = "unavailable",
        validation_outcome: str = "passed_structural_only",
        structural_valid: bool = True,
        semantic_valid: bool | None = None,
        validation_details: str = "",
        fallback_attempts: int = 0,
        models_attempted: list[str] = [],
        fallback_models: list[str] = [],
        attempts: list[AttemptTelemetry] = [],
        final_tier: str = "small",
        final_model: str = "",
        outcome: str = "success",
        error: str | None = None;

    def to_dict -> dict[str, any];
}

obj TelemetryCollector {
    has records: list[RoutingTelemetryRecord] = [],
        auto_export_path: str = "";

    def record(entry_item: RoutingTelemetryRecord) -> None;
    def list_records -> list[RoutingTelemetryRecord];
    def clear -> None;
    def summary -> dict[str, any];
    def export(path: str, fmt: str = "jsonl") -> str;
}

glob _routing_collector: TelemetryCollector = TelemetryCollector();

def:pub register_agent_callback(callback: Callable[[dict[str, any]], None]) -> None;

def:pub register_llm_call_hook(hook: Callable[[dict[str, any]], None]) -> None;

def:pub unregister_llm_call_hook(hook: Callable[[dict[str, any]], None]) -> None;

def:pub current_tool_call_id -> str;

def:pub get_routing_telemetry -> list[RoutingTelemetryRecord];

def:pub clear_routing_telemetry -> None;

def:pub export_routing_telemetry(path: str, fmt: str = "jsonl") -> str;

def:pub set_routing_telemetry_export_path(path: str) -> None;

def:pub routing_telemetry_summary -> dict[str, any];

def _record_routing_telemetry(entry_item: RoutingTelemetryRecord) -> None;

def _notify_llm_call(mt_run: MTRuntime) -> None;

def _aggregate_usage(usage_history: list[dict[str, any]]) -> dict[str, object];

def _emit_agent_telemetry(
    mt_run: MTRuntime,
    result: object,
    model_name: str,
    latency_ms: float,
    status: str,
    error: Exception | None
) -> None;

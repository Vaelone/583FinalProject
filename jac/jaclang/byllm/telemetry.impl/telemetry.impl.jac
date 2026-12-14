impl register_agent_callback(callback: Callable[[dict[str, any]], None]) -> None {
    if callback not in _agent_callbacks {
        _agent_callbacks.append(callback);
    }
}

impl register_llm_call_hook(hook: Callable[[dict[str, any]], None]) -> None {
    if hook not in _llm_call_hooks {
        _llm_call_hooks.append(hook);
    }
}

impl unregister_llm_call_hook(hook: Callable[[dict[str, any]], None]) -> None {
    if hook in _llm_call_hooks {
        _llm_call_hooks.remove(hook);
    }
}

impl current_tool_call_id -> str {
    return _current_tool_call_id.get();
}

def _plain_message(msg: any) -> dict[str, any];

impl _notify_llm_call(mt_run: MTRuntime) -> None {
    if not _llm_call_hooks or not mt_run.messages {
        return;
    }
    sent = list(mt_run.messages[mt_run._llm_hook_cursor:-1]);

    if mt_run._llm_hook_cursor == 0 and sent and mt_run._sent_system is not None {
        sent[0] = mt_run._sent_system;
    }
    mt_run._llm_hook_cursor = len(mt_run.messages);
    caller = mt_run.mtir.caller if mt_run.mtir else None;
    usage = dict(mt_run._usage_history[-1]) if mt_run._usage_history else {};
    record: dict[str, any] = {
        "invocation_id": mt_run._invocation_id,
        "parent_invocation_id": mt_run._parent_invocation_id,
        "caller": caller?.__name__,
        "call_kind": usage.get("call_kind") or mt_run._call_kind,
        "new_messages": [_plain_message(m) for m in sent],
        "reply": _plain_message(mt_run.messages[-1]),
        "usage": usage,
        "after_compaction": mt_run._llm_hook_compacted
    };
    mt_run._llm_hook_compacted = False;
    for hook in list(_llm_call_hooks) {
        try {
            hook(record);
        } except Exception as e {
            logger.warning(f"byLLM llm call hook {hook!r} raised: {e}");
        }
    }
}

impl _aggregate_usage(usage_history: list[dict[str, any]]) -> dict[str, object] {
    totals: dict[str, any] = {};
    by_kind: dict[str, any] = {};
    for u in usage_history {
        kind = u.get("call_kind", "react_iteration");
        if kind not in by_kind {
            by_kind[kind] = {};
        }
        for (k, v) in u.items() {
            if isinstance(v, (int, float)) {
                totals[k] = totals.get(k, 0) + v;
                by_kind[kind][k] = by_kind[kind].get(k, 0) + v;
            }
        }
    }
    return {
        "total": totals,
        "by_kind": by_kind,
        "per_call": list(usage_history),
        "requests": len(usage_history)
    };
}

impl _emit_agent_telemetry(
    mt_run: MTRuntime,
    result: object,
    model_name: str,
    latency_ms: float,
    status: str,
    error: Exception | None
) -> None {
    import types as _types_mod;

    user_prompt = "";
    try {
        messages = getattr(mt_run, "messages");
        user_prompt = str(messages[1].content[0].text)[:2000];
    } except Exception as e {
        logger.debug(f"user_prompt extraction failed: {e}");
    }

    caller_args: dict[str, any] = {};
    try {
        mtir = getattr(mt_run, "mtir");
        if mtir and mtir.args {
            for k in mtir.args {
                caller_args[str(k)] = str(mtir.args[k])[:500];
            }
        }
    } except Exception as e {
        logger.debug(f"caller_args extraction failed: {e}");
    }

    conv_history: list[any] = [];
    try {
        conv_history = getattr(mt_run, "get_msg_list")();
    } except Exception as e {
        logger.debug(f"conv_history extraction failed: {e}");
    }

    agent_response = "";
    if result is not None {
        if isinstance(result, _types_mod.GeneratorType) {
            agent_response = "[streaming]";
        } else {
            agent_response = str(result)[:2000];
        }
    }

    tokens: dict[str, any] = {
        "total": {},
        "by_kind": {},
        "per_call": [],
        "requests": 0
    };
    try {
        history = mt_run._usage_history;
        tokens = _aggregate_usage(history);
    } except Exception as e {
        logger.debug(f"tokens aggregation failed: {e}");
    }

    record_mtir = mt_run.mtir;
    record = {
        "invocation_id": mt_run._invocation_id,
        "parent_invocation_id": mt_run._parent_invocation_id,
        "caller_name": record_mtir.caller.__name__ if record_mtir else "unknown",
        "caller_args": caller_args,
        "user_prompt": user_prompt,
        "agent_response": agent_response,
        "conversation_history": conv_history,
        "model": model_name,
        "latency_ms": latency_ms,
        "status": status,
        "error": str(error)[:1000] if error else None,
        "tokens": tokens,
        "compactions": list(mt_run._compactions)
    };
    routing_meta = mt_run?._routing_telemetry;
    if routing_meta is not None {
        record["routing"] = routing_meta;
    }

    for callback in _agent_callbacks {
        try {
            callback(record);
        } except Exception as e {
            logger.debug(f"Agent telemetry callback error: {e}");
        }
    }
}

impl _plain_message(msg: any) -> dict[str, any] {
    if isinstance(msg, dict) {
        return dict(msg);
    }
    to_dict = msg?.to_dict;
    if callable(to_dict) {
        return to_dict();
    }
    dump = msg?.model_dump;
    return dump(exclude_none=True) if callable(dump) else {"raw": str(msg)};
}

impl AttemptTelemetry.to_dict -> dict[str, any] {
    return {
        "attempt_index": self.attempt_index,
        "tier": self.tier,
        "model_name": self.model_name,
        "latency_ms": round(self.latency_ms, 3),
        "input_tokens": self.input_tokens,
        "output_tokens": self.output_tokens,
        "total_tokens": self.total_tokens,
        "tokens_measured": self.tokens_measured,
        "cost_usd": self.cost_usd,
        "cost_source": self.cost_source,
        "validation_status": self.validation_status,
        "structural_valid": self.structural_valid,
        "semantic_valid": self.semantic_valid,
        "error": self.error
    };
}

impl RoutingTelemetryRecord.to_dict -> dict[str, any] {
    return {
        "operation_id": self.operation_id,
        "timestamp": self.timestamp,
        "caller_name": self.caller_name,
        "task_category": self.task_category,
        "task_features": dict(self.task_features),
        "strategy": self.strategy,
        "selected_tier": self.selected_tier,
        "selected_model": self.selected_model,
        "routing_explanation": self.routing_explanation,
        "routing_reasons": list(self.routing_reasons),
        "input_tokens": self.input_tokens,
        "output_tokens": self.output_tokens,
        "total_tokens": self.total_tokens,
        "measured_input_tokens": self.measured_input_tokens,
        "measured_output_tokens": self.measured_output_tokens,
        "estimated_input_tokens": self.estimated_input_tokens,
        "estimated_output_tokens": self.estimated_output_tokens,
        "token_source": self.token_source,
        "latency_ms": round(self.latency_ms, 3),
        "estimated_cost_usd": self.estimated_cost_usd,
        "measured_cost_usd": self.measured_cost_usd,
        "cost_source": self.cost_source,
        "validation_outcome": self.validation_outcome,
        "structural_valid": self.structural_valid,
        "semantic_valid": self.semantic_valid,
        "validation_details": self.validation_details,
        "fallback_attempts": self.fallback_attempts,
        "models_attempted": list(self.models_attempted),
        "fallback_models": list(self.fallback_models),
        "attempts": [a.to_dict() for a in self.attempts],
        "final_tier": self.final_tier,
        "final_model": self.final_model,
        "outcome": self.outcome,
        "error": self.error
    };
}

impl TelemetryCollector.record(entry_item: RoutingTelemetryRecord) -> None {
    with _telemetry_lock {
        self.records.append(entry_item);
        target_path = self.auto_export_path
            or os.environ.get("BYLLM_TELEMETRY_PATH", "");
        if target_path {
            try {
                dest = Path(target_path);
                dest.parent.mkdir(parents=True, exist_ok=True);
                with open(dest, "a", encoding="utf-8") as fh {
                    fh.write(
                        json.dumps(entry_item.to_dict(), ensure_ascii=False) + "\n"
                    );
                }
            } except Exception as e {
                logger.warning(
                    f"Failed to append routing telemetry to {target_path}: {e}"
                );
            }
        }
    }
}

impl TelemetryCollector.list_records -> list[RoutingTelemetryRecord] {
    with _telemetry_lock {
        return list(self.records);
    }
}

impl TelemetryCollector.clear -> None {
    with _telemetry_lock {
        self.records.clear();
    }
}

impl TelemetryCollector.summary -> dict[str, any] {
    with _telemetry_lock {
        total = len(self.records);
        successes = sum(
            1
            for r in self.records
            if r.outcome == "success"
        );
        fallbacks = sum(
            1
            for r in self.records
            if r.fallback_attempts > 0
        );
        total_tokens = sum(r.total_tokens for r in self.records);
        total_latency = sum(r.latency_ms for r in self.records);
        total_cost = sum(
            float(r.estimated_cost_usd)
            for r in self.records
            if r.estimated_cost_usd is not None
        );
        by_tier: dict[str, int] = {};
        by_category: dict[str, int] = {};
        for r in self.records {
            by_tier[r.final_tier] = by_tier.get(r.final_tier, 0) + 1;
            by_category[r.task_category] = by_category.get(r.task_category, 0) + 1;
        }
        return {
            "total_operations": total,
            "successful_operations": successes,
            "failed_operations": total - successes,
            "operations_with_fallback": fallbacks,
            "total_tokens": total_tokens,
            "total_latency_ms": round(total_latency, 3),
            "avg_latency_ms": round(total_latency / total, 3) if total else 0.0,
            "total_cost_usd": round(total_cost, 8),
            "by_final_tier": by_tier,
            "by_task_category": by_category
        };
    }
}

impl TelemetryCollector.export(path: str, fmt: str = "jsonl") -> str {
    with _telemetry_lock {
        dest = Path(path);
        dest.parent.mkdir(parents=True, exist_ok=True);
        payload = [r.to_dict() for r in self.records];
        norm_fmt = (fmt or "jsonl").strip().lower();
        if norm_fmt == "json" {
            with open(dest, "w", encoding="utf-8") as fh {
                json.dump(payload, fh, indent=2, ensure_ascii=False);
            }
        } else {
            with open(dest, "w", encoding="utf-8") as fh {
                for item in payload {
                    fh.write(json.dumps(item, ensure_ascii=False) + "\n");
                }
            }
        }
        return str(dest);
    }
}

impl get_routing_telemetry -> list[RoutingTelemetryRecord] {
    return _routing_collector.list_records();
}

impl clear_routing_telemetry -> None {
    _routing_collector.clear();
}

impl export_routing_telemetry(path: str, fmt: str = "jsonl") -> str {
    return _routing_collector.export(path, fmt);
}

impl set_routing_telemetry_export_path(path: str) -> None {
    with _telemetry_lock {
        _routing_collector.auto_export_path = path;
    }
}

impl routing_telemetry_summary -> dict[str, any] {
    return _routing_collector.summary();
}

impl _record_routing_telemetry(entry_item: RoutingTelemetryRecord) -> None {
    _routing_collector.record(entry_item);
}

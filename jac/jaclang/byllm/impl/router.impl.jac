impl RoutingThresholds.to_dict -> dict[str, any] {
    return {
        "small_max_score": self.small_max_score,
        "medium_max_score": self.medium_max_score,
        "medium_token_threshold": self.medium_token_threshold,
        "large_token_threshold": self.large_token_threshold,
        "complex_schema_depth": self.complex_schema_depth,
        "complex_schema_fields": self.complex_schema_fields,
        "medium_token_boost": self.medium_token_boost,
        "large_token_boost": self.large_token_boost
    };
}

impl RoutingConfig.from_dict(data: dict[str, any]) -> RoutingConfig {
    th = RoutingThresholds(
        small_max_score=float(data.get("small_max_score", 0.40)),
        medium_max_score=float(data.get("medium_max_score", 0.70)),
        medium_token_threshold=int(data.get("medium_token_threshold", 500)),
        large_token_threshold=int(data.get("large_token_threshold", 2000)),
        complex_schema_depth=int(data.get("complex_schema_depth", 3)),
        complex_schema_fields=int(data.get("complex_schema_fields", 8))
    );
    raw_costs = data.get("model_costs");
    costs: dict[str, dict[str, float]] = {};
    if isinstance(raw_costs, dict) {
        for (mname, entry_val) in raw_costs.items() {
            if isinstance(entry_val, dict) {
                costs[str(mname)] = {
                    "input": float(entry_val.get("input", 0.0)),
                    "output": float(entry_val.get("output", 0.0))
                };
            }
        }
    }
    return RoutingConfig(
        strategy=_coerce_strategy(data.get("strategy", "dynamic_fallback")),
        small_model=str(data.get("small_model", "gpt-4o-mini")),
        medium_model=str(data.get("medium_model", "gpt-4o-mini")),
        large_model=str(data.get("large_model", "gpt-4o")),
        thresholds=th,
        max_fallback_attempts=max(0, int(data.get("max_fallback_attempts", 2))),
        per_tier_retries=max(0, int(data.get("per_tier_retries", 0))),
        fallback_on_provider_error=bool(data.get("fallback_on_provider_error", True)),
        raise_on_semantic_failure=bool(data.get("raise_on_semantic_failure", True)),
        telemetry_path=str(data.get("telemetry_path", "")),
        model_costs=costs
    );
}

impl RoutingConfig.from_byllm_config(project_dir: Path | None = None) -> RoutingConfig {
    cfg = get_byllm_config(project_dir).get_routing_config();
    return RoutingConfig.from_dict(cfg);
}

impl RoutingDecision.to_dict -> dict[str, any] {
    return {
        "selected_tier": str(self.selected_tier),
        "selected_model": self.selected_model,
        "strategy": str(self.strategy),
        "task_category": str(self.task_category),
        "static_score": round(self.static_score, 4),
        "dynamic_delta": round(self.dynamic_delta, 4),
        "total_score": round(self.total_score, 4),
        "reasons": list(self.reasons),
        "explanation": self.explanation
    };
}

impl ValidationResult.outcome_label -> str {
    if self.status == ValidationStatus.PASSED {
        if self.semantic_valid is True {
            return "passed_structural_and_semantic";
        }
        return "passed_structural_only";
    }
    if self.status == ValidationStatus.STRUCTURAL_FAILURE {
        return "failed_structural";
    }
    if self.status == ValidationStatus.SEMANTIC_FAILURE {
        return "failed_semantic";
    }
    return "provider_error";
}

impl _validator_key(target: object) -> str {
    if isinstance(target, str) {
        return target;
    }
    mod = getattr(target, "__module__", "") or "";
    name = target?.__qualname__ or target?.__name__;
    if name {
        return f"{mod}.{name}" if mod else str(name);
    }
    return str(target);
}

impl register_task_validator(target: object, validator: Callable) -> None {
    key = _validator_key(target);
    _task_validators[key] = validator;
    short = target?.__name__;
    if short and short != key {
        _task_validators[str(short)] = validator;
    }
}

impl unregister_task_validator(target: object) -> None {
    key = _validator_key(target);
    _task_validators.pop(key, None);
    short = target?.__name__;
    if short {
        _task_validators.pop(str(short), None);
    }
}

impl _resolve_validator(
    mt_run: MTRuntime, call_params: dict[str, any], router_validator: Callable | None
) -> Callable | None {
    v = call_params.get("validator");
    if callable(v) {
        return v;
    }
    if mt_run.mtir is not None and mt_run.mtir.caller is not None {
        caller = mt_run.mtir.caller;
        full_key = _validator_key(caller);
        if full_key in _task_validators {
            return _task_validators[full_key];
        }
        short_key = getattr(caller, "__name__", "");
        if short_key and short_key in _task_validators {
            return _task_validators[short_key];
        }
    }
    return router_validator;
}

impl _coerce_strategy(value: object) -> RoutingStrategy {
    if isinstance(value, RoutingStrategy) {
        return value;
    }
    norm = str(value or "dynamic_fallback").strip().lower();
    for s in RoutingStrategy {
        if s.value == norm {
            return s;
        }
    }
    raise ConfigurationError(
        f"Unknown routing strategy '{value}'. Expected one of: "
            + ", ".join(s.value for s in RoutingStrategy)
    );
}

impl _coerce_tier(value: object) -> ModelTier | None {
    if value is None {
        return None;
    }
    if isinstance(value, ModelTier) {
        return value;
    }
    norm = str(value).strip().lower();
    for t in ModelTier {
        if t.value == norm {
            return t;
        }
    }
    raise ConfigurationError(f"Unknown model tier '{value}'.");
}

impl _validate_structural(mt_run: MTRuntime, value: object) -> ValidationResult {
    rt = mt_run.resp_type;
    if rt is None {
        return ValidationResult(
            structural_valid=True,
            semantic_valid=None,
            status=ValidationStatus.PASSED,
            reason="untyped return"
        );
    }
    if rt is str {
        if isinstance(value, str) {
            return ValidationResult(
                structural_valid=True,
                semantic_valid=None,
                status=ValidationStatus.PASSED,
                reason="valid str"
            );
        }
        return ValidationResult(
            structural_valid=False,
            semantic_valid=None,
            status=ValidationStatus.STRUCTURAL_FAILURE,
            reason=f"Expected str, got {type(value).__name__}",
            error_type="TypeMismatch"
        );
    }
    if value is None and rt is not type(None) {
        try {
            TypeAdapter(rt).validate_python(None);
        } except Exception as e {
            return ValidationResult(
                structural_valid=False,
                semantic_valid=None,
                status=ValidationStatus.STRUCTURAL_FAILURE,
                reason=f"Missing/null output for {type_display_name(rt)}: {e}",
                error_type=type(e).__name__
            );
        }
    }
    if isinstance(value, str) and value.strip() == "" {
        return ValidationResult(
            structural_valid=False,
            semantic_valid=None,
            status=ValidationStatus.STRUCTURAL_FAILURE,
            reason=f"Empty output for non-str return type {type_display_name(rt)}",
            error_type="EmptyReplyError"
        );
    }
    try {
        TypeAdapter(rt).validate_python(value);
        return ValidationResult(
            structural_valid=True,
            semantic_valid=None,
            status=ValidationStatus.PASSED,
            reason=f"validated against {type_display_name(rt)}"
        );
    } except Exception as e {
        return ValidationResult(
            structural_valid=False,
            semantic_valid=None,
            status=ValidationStatus.STRUCTURAL_FAILURE,
            reason=f"Schema/type validation failed for {type_display_name(rt)}: {e}",
            error_type=type(e).__name__
        );
    }
}

impl _invoke_validator(
    validator: Callable, value: object, mt_run: MTRuntime
) -> tuple[bool, str] {
    try {
        sig = inspect.signature(validator);
        params = list(sig.parameters.values());
        positional = [
            p
            for p in params
            if p.kind
                in (
                    inspect.Parameter.POSITIONAL_ONLY,
                    inspect.Parameter.POSITIONAL_OR_KEYWORD
                )
        ];
        has_varargs = any(p.kind == inspect.Parameter.VAR_POSITIONAL for p in params);
        if len(positional) >= 2
            and positional[1].name in ("mt_run", "runtime", "context") {
            res = validator(value, mt_run);
        } elif (len(positional) >= 2 or has_varargs)
            and mt_run.mtir is not None
            and mt_run.mtir.args {
            pos_args = [
                mt_run.mtir.args[i]
                for i in sorted(
                    k
                    for k in mt_run.mtir.args
                    if isinstance(k, int)
                )
            ];
            kw_args = {
                k: v
                for (k, v) in mt_run.mtir.args.items()
                if isinstance(k, str)
            };
            if len(positional) == 2
                and not has_varargs
                and len(pos_args) == 0
                and len(kw_args) == 1 {
                res = validator(value, next(iter(kw_args.values())));
            } elif len(positional) <= 1 + len(pos_args) and not kw_args {
                res = validator(value, *pos_args[:max(0, len(positional) - 1)]);
            } else {
                try {
                    res = validator(value, **kw_args);
                } except TypeError {
                    res = validator(value);
                }
            }
        } else {
            res = validator(value);
        }
    } except Exception as e {
        return (False, f"Semantic validator raised {type(e).__name__}: {e}");
    }

    if isinstance(res, ValidationResult) {
        ok = res.semantic_valid
            if res.semantic_valid is not None
            else (res.status == ValidationStatus.PASSED);
        return (ok, res.reason or ("passed" if ok else "semantic validation failed"));
    }
    if isinstance(res, tuple) and len(res) >= 2 {
        return (bool(res[0]), str(res[1]));
    }
    if isinstance(res, bool) {
        return (res, "passed" if res else "task-specific validator returned False");
    }
    ok = bool(res);
    return (ok, "passed" if ok else "task-specific validator rejected output");
}

impl _validate_output(
    mt_run: MTRuntime, value: object, validator: Callable | None
) -> ValidationResult {
    structural = _validate_structural(mt_run, value);
    if not structural.structural_valid {
        return structural;
    }
    if validator is None {
        return structural;
    }
    (sem_ok, sem_reason) = _invoke_validator(validator, value, mt_run);
    if sem_ok {
        return ValidationResult(
            structural_valid=True,
            semantic_valid=True,
            status=ValidationStatus.PASSED,
            reason=sem_reason
        );
    }
    return ValidationResult(
        structural_valid=True,
        semantic_valid=False,
        status=ValidationStatus.SEMANTIC_FAILURE,
        reason=sem_reason,
        error_type="SemanticValidationError"
    );
}

impl _reset_mt_run_for_retry(
    mt_run: MTRuntime, base_msgs: list[any], base_scaffolding: list[int]
) -> None {
    mt_run.messages = list(base_msgs);
    mt_run._scaffolding_ids = list(base_scaffolding);
    mt_run._has_final_output = False;
    mt_run._final_output = None;
    mt_run._llm_hook_cursor = 0;
    mt_run._llm_hook_compacted = False;
    mt_run._reasoning_deltas = [];
    mt_run._tool_arg_deltas = [];
}

impl _estimate_attempt_cost(
    model_name: str,
    input_tokens: int,
    output_tokens: int,
    model_costs: dict[str, dict[str, float]]
) -> tuple[float | None, str] {
    if input_tokens == 0 and output_tokens == 0 {
        return (None, "unavailable");
    }
    if model_name in model_costs {
        rates = model_costs[model_name];
        in_rate = float(rates.get("input", 0.0));
        out_rate = float(rates.get("output", 0.0));
        est = (input_tokens / 1000.0) * in_rate + (output_tokens / 1000.0) * out_rate;
        return (round(est, 8), "config_estimated");
    }
    try {
        cost = litellm.completion_cost(
            completion_response={
                "model": model_name,
                "usage": {
                    "prompt_tokens": input_tokens,
                    "completion_tokens": output_tokens,
                    "total_tokens": input_tokens + output_tokens
                }
            },
            model=model_name
        );
        if cost is not None {
            return (float(cost), "litellm_computed");
        }
    } except Exception {}
    return (None, "unavailable");
}

impl _summarize_attempt_usage(
    usage_slice: list[dict[str, any]],
    model_name: str,
    est_in_tokens: int,
    est_out_tokens: int,
    model_costs: dict[str, dict[str, float]]
) -> tuple[int, int, int, bool, float | None, str] {
    in_sum = 0;
    out_sum = 0;
    tot_sum = 0;
    cost_sum = 0.0;
    has_cost = False;
    served_model = model_name;

    for u in usage_slice {
        in_sum += int(u.get("prompt_tokens", 0) or 0);
        out_sum += int(u.get("completion_tokens", 0) or 0);
        tot_sum += int(u.get("total_tokens", 0) or 0);
        if u.get("model") {
            served_model = str(u["model"]);
        }
        c = u.get("cost");
        if c is not None {
            cost_sum += float(c);
            has_cost = True;
        }
    }

    if tot_sum > 0 or in_sum > 0 or out_sum > 0 {
        final_tot = tot_sum if tot_sum > 0 else (in_sum + out_sum);
        if has_cost {
            return (in_sum, out_sum, final_tot, True, cost_sum, "litellm_computed");
        }
        (est_cost, c_src) = _estimate_attempt_cost(
            served_model, in_sum, out_sum, model_costs
        );
        return (in_sum, out_sum, final_tot, True, est_cost, c_src);
    }

    est_tot = est_in_tokens + est_out_tokens;
    (est_cost, c_src) = _estimate_attempt_cost(
        model_name, est_in_tokens, est_out_tokens, model_costs
    );
    return (est_in_tokens, est_out_tokens, est_tot, False, est_cost, c_src);
}

impl TaskRouter.postinit -> None {
    base_cfg = self.routing_config or RoutingConfig();
    resolved_strategy = _coerce_strategy(self.strategy)
        if self.routing_config is None
            or self.strategy != RoutingStrategy.DYNAMIC_FALLBACK
        else base_cfg.strategy;
    resolved_thresholds = self.thresholds or base_cfg.thresholds;
    resolved_max_fb = self.max_fallback_attempts
        if self.max_fallback_attempts is not None
        else base_cfg.max_fallback_attempts;
    resolved_tier_retries = self.per_tier_retries
        if self.per_tier_retries is not None
        else base_cfg.per_tier_retries;
    resolved_fb_err = self.fallback_on_provider_error
        if self.fallback_on_provider_error is not None
        else base_cfg.fallback_on_provider_error;
    resolved_raise_sem = self.raise_on_semantic_failure
        if self.raise_on_semantic_failure is not None
        else base_cfg.raise_on_semantic_failure;
    merged_costs = dict(base_cfg.model_costs);
    merged_costs.update(self.model_costs or {});

    small_m = self._build_tier_model(self.small, base_cfg.small_model);
    medium_m = self._build_tier_model(self.medium, base_cfg.medium_model);
    large_m = self._build_tier_model(self.large, base_cfg.large_model);

    self._tier_models = {
        ModelTier.SMALL.value: small_m,
        ModelTier.MEDIUM.value: medium_m,
        ModelTier.LARGE.value: large_m
    };
    self.routing_config = RoutingConfig(
        strategy=resolved_strategy,
        small_model=small_m.model_name,
        medium_model=medium_m.model_name,
        large_model=large_m.model_name,
        thresholds=resolved_thresholds,
        max_fallback_attempts=max(0, resolved_max_fb),
        per_tier_retries=max(0, resolved_tier_retries),
        fallback_on_provider_error=resolved_fb_err,
        raise_on_semantic_failure=resolved_raise_sem,
        telemetry_path=base_cfg.telemetry_path,
        model_costs=merged_costs
    );
    self.strategy = resolved_strategy;
    if base_cfg.telemetry_path {
        set_routing_telemetry_export_path(base_cfg.telemetry_path);
    }
}

impl TaskRouter.from_config(project_dir: Path | None = None) -> TaskRouter {
    cfg = RoutingConfig.from_byllm_config(project_dir);
    return TaskRouter(
        small=cfg.small_model,
        medium=cfg.medium_model,
        large=cfg.large_model,
        strategy=cfg.strategy,
        routing_config=cfg
    );
}

impl TaskRouter._build_tier_model(
    spec: BaseLLM | str | None, fallback_name: str
) -> BaseLLM {
    if isinstance(spec, BaseLLM) {
        return spec;
    }
    chosen_name = str(spec) if spec else fallback_name;
    return Model(
        model_name=chosen_name,
        config=dict(self.config),
        api_key=self.api_key,
        api_base=self.api_base,
        call_params=dict(self.call_params),
        ctx_window=self.ctx_window,
        timeout=self.timeout
    );
}

impl TaskRouter.set_strategy(strategy: RoutingStrategy | str) -> None {
    coerced = _coerce_strategy(strategy);
    self.strategy = coerced;
    if self.routing_config is not None {
        self.routing_config.strategy = coerced;
    }
}

impl TaskRouter.get_model_for_tier(tier: ModelTier) -> BaseLLM {
    return self._tier_models[tier.value];
}

impl TaskRouter._select_decision(
    profile: TaskProfile, eff_strategy: RoutingStrategy, call_params: dict[str, any]
) -> RoutingDecision {
    cfg = self.routing_config or RoutingConfig();
    th = cfg.thresholds;
    reasons: list[str] = [];

    override_tier = _coerce_tier(call_params.get("routing_tier"));
    if override_tier is not None {
        chosen = self.get_model_for_tier(override_tier);
        reasons.append(f"explicit routing_tier override={override_tier.value}");
        return RoutingDecision(
            selected_tier=override_tier,
            selected_model=chosen.model_name,
            strategy=eff_strategy,
            task_category=profile.task_category,
            static_score=profile.static_difficulty_score,
            dynamic_delta=profile.dynamic_complexity_delta,
            total_score=profile.static_difficulty_score,
            reasons=reasons,
            explanation=f"{eff_strategy.value}: {'; '.join(reasons)}"
        );
    }

    if eff_strategy == RoutingStrategy.FIXED_SMALL {
        chosen = self.get_model_for_tier(ModelTier.SMALL);
        reasons.append("fixed_small strategy always selects small tier");
        return RoutingDecision(
            selected_tier=ModelTier.SMALL,
            selected_model=chosen.model_name,
            strategy=eff_strategy,
            task_category=profile.task_category,
            static_score=0.0,
            dynamic_delta=0.0,
            total_score=0.0,
            reasons=reasons,
            explanation=reasons[0]
        );
    }
    if eff_strategy == RoutingStrategy.FIXED_MEDIUM {
        chosen = self.get_model_for_tier(ModelTier.MEDIUM);
        reasons.append("fixed_medium strategy always selects medium tier");
        return RoutingDecision(
            selected_tier=ModelTier.MEDIUM,
            selected_model=chosen.model_name,
            strategy=eff_strategy,
            task_category=profile.task_category,
            static_score=0.5,
            dynamic_delta=0.0,
            total_score=0.5,
            reasons=reasons,
            explanation=reasons[0]
        );
    }
    if eff_strategy == RoutingStrategy.FIXED_LARGE {
        chosen = self.get_model_for_tier(ModelTier.LARGE);
        reasons.append("fixed_large strategy always selects large tier");
        return RoutingDecision(
            selected_tier=ModelTier.LARGE,
            selected_model=chosen.model_name,
            strategy=eff_strategy,
            task_category=profile.task_category,
            static_score=1.0,
            dynamic_delta=0.0,
            total_score=1.0,
            reasons=reasons,
            explanation=reasons[0]
        );
    }

    static_score = profile.static_difficulty_score;
    reasons.append(
        f"category={profile.task_category.value} (static_score={static_score:.2f})"
    );
    if profile.schema_complexity.field_count > 0
        or profile.schema_complexity.nesting_depth > 0 {
        reasons.append(
            f"schema(fields={profile.schema_complexity.field_count}, "
            f"depth={profile.schema_complexity.nesting_depth})"
        );
    }
    if profile.tool_count > 0 {
        reasons.append(f"tools={profile.tool_count}");
    }

    dyn_delta = 0.0;
    is_dynamic = eff_strategy
        in (RoutingStrategy.DYNAMIC, RoutingStrategy.DYNAMIC_FALLBACK);
    if is_dynamic {
        dyn_delta = profile.dynamic_complexity_delta;
        if profile.estimated_input_tokens >= th.large_token_threshold {
            dyn_delta += th.large_token_boost;
            reasons.append(
                f"long_input_tokens={profile.estimated_input_tokens}>={th.large_token_threshold}"
            );
        } elif profile.estimated_input_tokens >= th.medium_token_threshold {
            dyn_delta += th.medium_token_boost;
            reasons.append(
                f"medium_input_tokens={profile.estimated_input_tokens}>={th.medium_token_threshold}"
            );
        }
        if profile.dynamic_reasoning_indicators {
            reasons.append(
                f"runtime_cues({','.join(profile.dynamic_reasoning_indicators)})"
            );
        }
    }

    total_score = min(1.0, static_score + dyn_delta);

    if total_score < th.small_max_score {
        tier = ModelTier.SMALL;
    } elif total_score < th.medium_max_score {
        tier = ModelTier.MEDIUM;
    } else {
        tier = ModelTier.LARGE;
    }

    sc = profile.schema_complexity;
    if sc.nesting_depth >= th.complex_schema_depth
        and sc.field_count >= th.complex_schema_fields {
        if tier != ModelTier.LARGE {
            tier = ModelTier.LARGE;
            reasons.append("escalated to large for deep+wide output schema");
        }
    } elif (
        sc.nesting_depth >= th.complex_schema_depth
        or sc.field_count >= th.complex_schema_fields
    )
        and tier == ModelTier.SMALL {
        tier = ModelTier.MEDIUM;
        reasons.append("escalated to medium for complex output schema");
    }

    if call_params.get("thinking")
        or str(call_params.get("reasoning_effort", "")).lower() == "high" {
        if tier != ModelTier.LARGE {
            tier = ModelTier.LARGE;
            reasons.append(
                "escalated to large for explicit thinking/reasoning_effort=high"
            );
        }
    }

    if is_dynamic
        and profile.estimated_input_tokens >= th.large_token_threshold
        and tier == ModelTier.SMALL {
        tier = ModelTier.MEDIUM;
        reasons.append("escalated out of small for large token threshold");
    }

    chosen_model = self.get_model_for_tier(tier);
    explanation = (
        f"strategy={eff_strategy.value} -> tier={tier.value} ({chosen_model.model_name}) "
        f"[score={total_score:.2f}]: "
        + "; ".join(reasons)
    );
    return RoutingDecision(
        selected_tier=tier,
        selected_model=chosen_model.model_name,
        strategy=eff_strategy,
        task_category=profile.task_category,
        static_score=static_score,
        dynamic_delta=dyn_delta,
        total_score=total_score,
        reasons=reasons,
        explanation=explanation
    );
}

impl TaskRouter.route(mt_run: MTRuntime) -> tuple[TaskProfile, RoutingDecision] {
    eff_strategy = _coerce_strategy(
        mt_run.call_params.get("routing_strategy", self.strategy)
    );
    include_dynamic = eff_strategy
        in (RoutingStrategy.DYNAMIC, RoutingStrategy.DYNAMIC_FALLBACK);
    profile = profile_operation(mt_run, include_dynamic=include_dynamic);
    decision = self._select_decision(profile, eff_strategy, mt_run.call_params);
    self._last_profile = profile;
    self._last_decision = decision;
    return (profile, decision);
}

impl TaskRouter._escalation_ladder(
    start_tier: ModelTier, eff_strategy: RoutingStrategy, max_fb: int
) -> list[ModelTier] {
    if eff_strategy != RoutingStrategy.DYNAMIC_FALLBACK or max_fb <= 0 {
        return [start_tier];
    }
    ordered = [ModelTier.SMALL, ModelTier.MEDIUM, ModelTier.LARGE];
    start_idx = ordered.index(start_tier);
    candidates = ordered[start_idx:start_idx + 1 + max_fb];
    ladder: list[ModelTier] = [];
    for t in candidates {
        if not ladder {
            ladder.append(t);
            continue;
        }
        prev_model = self.get_model_for_tier(ladder[-1]);
        cur_model = self.get_model_for_tier(t);
        if cur_model is prev_model and cur_model.model_name == prev_model.model_name {
            continue;
        }
        ladder.append(t);
    }
    return ladder;
}

impl TaskRouter._invoke_target(target: BaseLLM, mt_run: MTRuntime) -> object {
    prev_suppress = getattr(mt_run, "_suppress_agent_telemetry", False);
    setattr(mt_run, "_suppress_agent_telemetry", True);
    try {
        return target.invoke(mt_run);
    } finally {
        setattr(mt_run, "_suppress_agent_telemetry", prev_suppress);
    }
}

impl TaskRouter._ainvoke_target(target: BaseLLM, mt_run: MTRuntime) -> object {
    prev_suppress = getattr(mt_run, "_suppress_agent_telemetry", False);
    setattr(mt_run, "_suppress_agent_telemetry", True);
    try {
        return await target.ainvoke(mt_run);
    } finally {
        setattr(mt_run, "_suppress_agent_telemetry", prev_suppress);
    }
}

impl TaskRouter._build_telemetry_record(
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
) -> RoutingTelemetryRecord {
    in_total = sum(a.input_tokens for a in attempts);
    out_total = sum(a.output_tokens for a in attempts);
    tok_total = sum(a.total_tokens for a in attempts);
    meas_in = sum(
        a.input_tokens
        for a in attempts
        if a.tokens_measured
    );
    meas_out = sum(
        a.output_tokens
        for a in attempts
        if a.tokens_measured
    );
    est_in = sum(
        a.input_tokens
        for a in attempts
        if not a.tokens_measured
    );
    est_out = sum(
        a.output_tokens
        for a in attempts
        if not a.tokens_measured
    );

    all_measured = bool(attempts) and all(a.tokens_measured for a in attempts);
    any_measured = any(a.tokens_measured for a in attempts);
    tok_src = (
        "provider_measured"
            if all_measured
            else ("mixed" if any_measured else "estimated")
    );

    known_costs = [
        a.cost_usd
        for a in attempts
        if a.cost_usd is not None
    ];
    est_cost = round(sum(float(c) for c in known_costs), 8) if known_costs else None;
    meas_costs = [
        a.cost_usd
        for a in attempts
        if a.cost_usd is not None
            and a.cost_source in ("provider_measured", "litellm_computed")
    ];
    meas_cost = round(sum(float(c) for c in meas_costs), 8) if meas_costs else None;

    cost_sources = {
        a.cost_source
        for a in attempts
        if a.cost_usd is not None
    };
    if not cost_sources {
        agg_cost_src = "unavailable";
    } elif cost_sources == {"provider_measured"} {
        agg_cost_src = "provider_measured";
    } elif cost_sources <= {"provider_measured", "litellm_computed"} {
        agg_cost_src = "litellm_computed";
    } elif cost_sources == {"config_estimated"} {
        agg_cost_src = "config_estimated";
    } else {
        agg_cost_src = "mixed";
    }

    models_attempted = [a.model_name for a in attempts];
    fallback_models = models_attempted[1:] if len(models_attempted) > 1 else [];

    return RoutingTelemetryRecord(
        operation_id=operation_id,
        timestamp=time.time(),
        caller_name=profile.function_name,
        task_category=profile.task_category.value,
        task_features=profile.to_dict(),
        strategy=decision.strategy.value,
        selected_tier=decision.selected_tier.value,
        selected_model=decision.selected_model,
        routing_explanation=decision.explanation,
        routing_reasons=list(decision.reasons),
        input_tokens=in_total,
        output_tokens=out_total,
        total_tokens=tok_total,
        measured_input_tokens=meas_in,
        measured_output_tokens=meas_out,
        estimated_input_tokens=est_in,
        estimated_output_tokens=est_out,
        token_source=tok_src,
        latency_ms=total_latency_ms,
        estimated_cost_usd=est_cost,
        measured_cost_usd=meas_cost,
        cost_source=agg_cost_src,
        validation_outcome=val_result.outcome_label(),
        structural_valid=val_result.structural_valid,
        semantic_valid=val_result.semantic_valid,
        validation_details=val_result.reason,
        fallback_attempts=max(0, len(attempts) - 1),
        models_attempted=models_attempted,
        fallback_models=fallback_models,
        attempts=attempts,
        final_tier=final_tier.value,
        final_model=final_model,
        outcome=outcome,
        error=error_msg
    );
}

impl TaskRouter._prepare_dispatch(mt_run: MTRuntime) -> dict[str, any] {
    cfg = self.routing_config or RoutingConfig();
    raw_call_params = dict(mt_run.call_params);
    eff_strategy = _coerce_strategy(
        raw_call_params.get("routing_strategy", self.strategy)
    );
    max_fb = int(
        raw_call_params.get("max_fallback_attempts", cfg.max_fallback_attempts)
    );
    tier_retries = int(raw_call_params.get("per_tier_retries", cfg.per_tier_retries));
    fb_on_err = bool(
        raw_call_params.get(
            "fallback_on_provider_error", cfg.fallback_on_provider_error
        )
    );
    raise_sem = bool(
        raw_call_params.get("raise_on_semantic_failure", cfg.raise_on_semantic_failure)
    );
    task_validator = _resolve_validator(mt_run, raw_call_params, self.validator);

    (profile, decision) = self.route(mt_run);
    ladder = self._escalation_ladder(decision.selected_tier, eff_strategy, max_fb);

    op_id = str(raw_call_params.get("operation_id") or "") or str(uuid.uuid4());
    _parent = _current_invocation_id.get(None);
    setattr(mt_run, "_parent_invocation_id", _parent);
    setattr(mt_run, "_invocation_id", op_id);
    ctx_token = _current_invocation_id.set(op_id);

    sanitized_params = {
        k: v
        for (k, v) in raw_call_params.items()
        if k not in _ROUTER_ONLY_CALL_PARAMS
    };
    mt_run.call_params = sanitized_params;
    return {
        "cfg": cfg,
        "raw_call_params": raw_call_params,
        "orig_max_retries": sanitized_params.get("max_output_retries"),
        "tier_retries": tier_retries,
        "fb_on_err": fb_on_err,
        "raise_sem": raise_sem,
        "task_validator": task_validator,
        "profile": profile,
        "decision": decision,
        "ladder": ladder,
        "op_id": op_id,
        "ctx_token": ctx_token
    };
}

impl TaskRouter._classify_exec_error(
    e: Exception, is_conversion: bool
) -> ValidationResult {
    return ValidationResult(
        structural_valid=False,
        semantic_valid=None,
        status=(
            ValidationStatus.STRUCTURAL_FAILURE
                if is_conversion
                else ValidationStatus.PROVIDER_ERROR
        ),
        reason=str(e),
        error_type=type(e).__name__
    );
}

impl TaskRouter._append_attempt(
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
) -> None {
    (ain, aout, atot, ameas, acost, acsrc) = _summarize_attempt_usage(
        usage_slice, model_name, est_in, est_out, model_costs
    );
    attempts.append(
        AttemptTelemetry(
            attempt_index=idx,
            tier=tier.value,
            model_name=model_name,
            latency_ms=attempt_ms,
            input_tokens=ain,
            output_tokens=aout,
            total_tokens=atot,
            tokens_measured=ameas,
            cost_usd=acost,
            cost_source=acsrc,
            validation_status=val_res.status.value,
            structural_valid=val_res.structural_valid,
            semantic_valid=val_res.semantic_valid,
            error=err_str
        )
    );
}

impl TaskRouter._emit_routed_result(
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
) -> RoutingTelemetryRecord {
    rec = self._build_telemetry_record(
        ctx["op_id"],
        ctx["profile"],
        ctx["decision"],
        attempts,
        total_ms,
        val_res,
        final_tier,
        final_model,
        outcome,
        err_msg
    );
    self._last_telemetry = rec;
    setattr(mt_run, "_routing_telemetry", rec.to_dict());
    _record_routing_telemetry(rec);
    _emit_agent_telemetry(mt_run, result_val, final_model, total_ms, outcome, err_obj);
    return rec;
}

impl TaskRouter.invoke(mt_run: MTRuntime) -> any {
    import types as _types_mod;

    ctx = self._prepare_dispatch(mt_run);
    cfg: RoutingConfig = ctx["cfg"];
    profile: TaskProfile = ctx["profile"];
    decision: RoutingDecision = ctx["decision"];
    ladder: list[ModelTier] = ctx["ladder"];
    orig_max_retries = ctx["orig_max_retries"];
    tier_retries = int(ctx["tier_retries"]);
    fb_on_err = bool(ctx["fb_on_err"]);
    raise_sem = bool(ctx["raise_sem"]);
    task_validator = ctx["task_validator"];
    raw_call_params = ctx["raw_call_params"];
    ctx_token = ctx["ctx_token"];

    if mt_run.stream {
        target = self.get_model_for_tier(decision.selected_tier);
        t0 = time.perf_counter();
        try {
            result = self._invoke_target(target, mt_run);
            elapsed_ms = (time.perf_counter() - t0) * 1000.0;
            if isinstance(result, _types_mod.GeneratorType) {
                stream_atts: list[AttemptTelemetry] = [];
                val_res = ValidationResult(
                    structural_valid=True,
                    semantic_valid=None,
                    status=ValidationStatus.PASSED,
                    reason="streaming delegated"
                );
                self._append_attempt(
                    stream_atts,
                    0,
                    decision.selected_tier,
                    target.model_name,
                    elapsed_ms,
                    [],
                    profile.estimated_input_tokens,
                    0,
                    cfg.model_costs,
                    val_res,
                    None
                );
                rec = self._build_telemetry_record(
                    ctx["op_id"],
                    profile,
                    decision,
                    stream_atts,
                    elapsed_ms,
                    val_res,
                    decision.selected_tier,
                    target.model_name,
                    "success",
                    None
                );
                self._last_telemetry = rec;
                setattr(mt_run, "_routing_telemetry", rec.to_dict());
                _record_routing_telemetry(rec);
                _current_invocation_id.reset(ctx_token);
                return result;
            }
        } except Exception as e {
            elapsed_ms = (time.perf_counter() - t0) * 1000.0;
            val_res = self._classify_exec_error(e, False);
            self._emit_routed_result(
                mt_run,
                ctx,
                [],
                elapsed_ms,
                val_res,
                decision.selected_tier,
                target.model_name,
                "error",
                None,
                e,
                str(e)
            );
            _current_invocation_id.reset(ctx_token);
            raise;
        }
    }

    op_start = time.perf_counter();
    base_msgs = list(mt_run.messages);
    base_scaffolding = list(mt_run._scaffolding_ids);
    base_conv = mt_run._conversation_list;
    mt_run._conversation_list = None;

    attempts: list[AttemptTelemetry] = [];
    last_val = ValidationResult();
    last_exc: Exception | None = None;
    last_value: object = None;
    has_last_value = False;
    final_tier = decision.selected_tier;
    final_model = decision.selected_model;

    try {
        for (idx, tier) in enumerate(ladder) {
            target = self.get_model_for_tier(tier);
            final_tier = tier;
            final_model = target.model_name;
            is_last_tier = idx >= len(ladder) - 1;

            if idx > 0 {
                _reset_mt_run_for_retry(mt_run, base_msgs, base_scaffolding);
            }
            if is_last_tier {
                if orig_max_retries is not None {
                    mt_run.call_params["max_output_retries"] = orig_max_retries;
                } else {
                    mt_run.call_params.pop("max_output_retries", None);
                }
            } else {
                mt_run.call_params["max_output_retries"] = tier_retries;
            }

            usage_start = len(mt_run._usage_history);
            t0 = time.perf_counter();
            attempt_val = ValidationResult();
            attempt_err: str | None = None;
            attempt_val_out: object = None;
            succeeded_exec = False;

            try {
                attempt_val_out = self._invoke_target(target, mt_run);
                succeeded_exec = True;
            } except (
                OutputConversionError,
                FinishToolError,
                EmptyReplyError,
                OutputTruncatedError
            ) as e {
                last_exc = e;
                attempt_err = str(e);
                attempt_val = self._classify_exec_error(e, True);
            } except Exception as e {
                last_exc = e;
                attempt_err = str(e);
                attempt_val = self._classify_exec_error(e, False);
                if not fb_on_err and not is_last_tier {
                    attempt_ms = (time.perf_counter() - t0) * 1000.0;
                    self._append_attempt(
                        attempts,
                        idx,
                        tier,
                        target.model_name,
                        attempt_ms,
                        mt_run._usage_history[usage_start:],
                        profile.estimated_input_tokens,
                        0,
                        cfg.model_costs,
                        attempt_val,
                        attempt_err
                    );
                    total_ms = (time.perf_counter() - op_start) * 1000.0;
                    self._emit_routed_result(
                        mt_run,
                        ctx,
                        attempts,
                        total_ms,
                        attempt_val,
                        final_tier,
                        final_model,
                        "error",
                        None,
                        e,
                        attempt_err
                    );
                    raise;
                }
            }

            if succeeded_exec {
                last_value = attempt_val_out;
                has_last_value = True;
                attempt_val = _validate_output(mt_run, attempt_val_out, task_validator);
                if attempt_val.status != ValidationStatus.PASSED {
                    attempt_err = attempt_val.reason;
                    if attempt_val.status == ValidationStatus.STRUCTURAL_FAILURE {
                        last_exc = OutputConversionError(attempt_val.reason);
                    } else {
                        last_exc = SemanticValidationError(
                            message=attempt_val.reason, raw_output=attempt_val_out
                        );
                    }
                }
            }

            attempt_ms = (time.perf_counter() - t0) * 1000.0;
            est_out = max(1, len(str(attempt_val_out)) // 4)
                if succeeded_exec and attempt_val_out is not None
                else 0;
            self._append_attempt(
                attempts,
                idx,
                tier,
                target.model_name,
                attempt_ms,
                mt_run._usage_history[usage_start:],
                profile.estimated_input_tokens,
                est_out,
                cfg.model_costs,
                attempt_val,
                attempt_err
            );
            last_val = attempt_val;

            if attempt_val.status == ValidationStatus.PASSED {
                total_ms = (time.perf_counter() - op_start) * 1000.0;
                self._emit_routed_result(
                    mt_run,
                    ctx,
                    attempts,
                    total_ms,
                    attempt_val,
                    final_tier,
                    final_model,
                    "success",
                    attempt_val_out,
                    None,
                    None
                );
                return attempt_val_out;
            }
        }

        total_ms = (time.perf_counter() - op_start) * 1000.0;
        if last_val.status == ValidationStatus.SEMANTIC_FAILURE
            and has_last_value
            and not raise_sem {
            self._emit_routed_result(
                mt_run,
                ctx,
                attempts,
                total_ms,
                last_val,
                final_tier,
                final_model,
                "success",
                last_value,
                None,
                last_val.reason
            );
            return last_value;
        }

        err_to_raise = last_exc
            if last_exc is not None
            else OutputConversionError(last_val.reason or "Routed LLM call failed");
        self._emit_routed_result(
            mt_run,
            ctx,
            attempts,
            total_ms,
            last_val,
            final_tier,
            final_model,
            "error",
            None,
            err_to_raise,
            str(err_to_raise)
        );
        raise err_to_raise;
    } finally {
        mt_run._conversation_list = base_conv;
        mt_run.write_back_conversation();
        mt_run.call_params = raw_call_params;
        _current_invocation_id.reset(ctx_token);
    }
}

impl TaskRouter.ainvoke(mt_run: MTRuntime) -> any {
    ctx = self._prepare_dispatch(mt_run);
    cfg: RoutingConfig = ctx["cfg"];
    profile: TaskProfile = ctx["profile"];
    decision: RoutingDecision = ctx["decision"];
    ladder: list[ModelTier] = ctx["ladder"];
    orig_max_retries = ctx["orig_max_retries"];
    tier_retries = int(ctx["tier_retries"]);
    fb_on_err = bool(ctx["fb_on_err"]);
    raise_sem = bool(ctx["raise_sem"]);
    task_validator = ctx["task_validator"];
    raw_call_params = ctx["raw_call_params"];
    ctx_token = ctx["ctx_token"];

    if mt_run.stream {
        target = self.get_model_for_tier(decision.selected_tier);
        t0 = time.perf_counter();
        try {
            result = await self._ainvoke_target(target, mt_run);
            elapsed_ms = (time.perf_counter() - t0) * 1000.0;
            stream_atts: list[AttemptTelemetry] = [];
            val_res = ValidationResult(
                structural_valid=True,
                semantic_valid=None,
                status=ValidationStatus.PASSED,
                reason="async streaming delegated"
            );
            self._append_attempt(
                stream_atts,
                0,
                decision.selected_tier,
                target.model_name,
                elapsed_ms,
                [],
                profile.estimated_input_tokens,
                0,
                cfg.model_costs,
                val_res,
                None
            );
            rec = self._build_telemetry_record(
                ctx["op_id"],
                profile,
                decision,
                stream_atts,
                elapsed_ms,
                val_res,
                decision.selected_tier,
                target.model_name,
                "success",
                None
            );
            self._last_telemetry = rec;
            setattr(mt_run, "_routing_telemetry", rec.to_dict());
            _record_routing_telemetry(rec);
            _current_invocation_id.reset(ctx_token);
            return result;
        } except Exception as e {
            elapsed_ms = (time.perf_counter() - t0) * 1000.0;
            val_res = self._classify_exec_error(e, False);
            self._emit_routed_result(
                mt_run,
                ctx,
                [],
                elapsed_ms,
                val_res,
                decision.selected_tier,
                target.model_name,
                "error",
                None,
                e,
                str(e)
            );
            _current_invocation_id.reset(ctx_token);
            raise;
        }
    }

    op_start = time.perf_counter();
    base_msgs = list(mt_run.messages);
    base_scaffolding = list(mt_run._scaffolding_ids);
    base_conv = mt_run._conversation_list;
    mt_run._conversation_list = None;

    attempts: list[AttemptTelemetry] = [];
    last_val = ValidationResult();
    last_exc: Exception | None = None;
    last_value: object = None;
    has_last_value = False;
    final_tier = decision.selected_tier;
    final_model = decision.selected_model;

    try {
        for (idx, tier) in enumerate(ladder) {
            target = self.get_model_for_tier(tier);
            final_tier = tier;
            final_model = target.model_name;
            is_last_tier = idx >= len(ladder) - 1;

            if idx > 0 {
                _reset_mt_run_for_retry(mt_run, base_msgs, base_scaffolding);
            }
            if is_last_tier {
                if orig_max_retries is not None {
                    mt_run.call_params["max_output_retries"] = orig_max_retries;
                } else {
                    mt_run.call_params.pop("max_output_retries", None);
                }
            } else {
                mt_run.call_params["max_output_retries"] = tier_retries;
            }

            usage_start = len(mt_run._usage_history);
            t0 = time.perf_counter();
            attempt_val = ValidationResult();
            attempt_err: str | None = None;
            attempt_val_out: object = None;
            succeeded_exec = False;

            try {
                attempt_val_out = await self._ainvoke_target(target, mt_run);
                succeeded_exec = True;
            } except (
                OutputConversionError,
                FinishToolError,
                EmptyReplyError,
                OutputTruncatedError
            ) as e {
                last_exc = e;
                attempt_err = str(e);
                attempt_val = self._classify_exec_error(e, True);
            } except Exception as e {
                last_exc = e;
                attempt_err = str(e);
                attempt_val = self._classify_exec_error(e, False);
                if not fb_on_err and not is_last_tier {
                    attempt_ms = (time.perf_counter() - t0) * 1000.0;
                    self._append_attempt(
                        attempts,
                        idx,
                        tier,
                        target.model_name,
                        attempt_ms,
                        mt_run._usage_history[usage_start:],
                        profile.estimated_input_tokens,
                        0,
                        cfg.model_costs,
                        attempt_val,
                        attempt_err
                    );
                    total_ms = (time.perf_counter() - op_start) * 1000.0;
                    self._emit_routed_result(
                        mt_run,
                        ctx,
                        attempts,
                        total_ms,
                        attempt_val,
                        final_tier,
                        final_model,
                        "error",
                        None,
                        e,
                        attempt_err
                    );
                    raise;
                }
            }

            if succeeded_exec {
                last_value = attempt_val_out;
                has_last_value = True;
                attempt_val = _validate_output(mt_run, attempt_val_out, task_validator);
                if attempt_val.status != ValidationStatus.PASSED {
                    attempt_err = attempt_val.reason;
                    if attempt_val.status == ValidationStatus.STRUCTURAL_FAILURE {
                        last_exc = OutputConversionError(attempt_val.reason);
                    } else {
                        last_exc = SemanticValidationError(
                            message=attempt_val.reason, raw_output=attempt_val_out
                        );
                    }
                }
            }

            attempt_ms = (time.perf_counter() - t0) * 1000.0;
            est_out = max(1, len(str(attempt_val_out)) // 4)
                if succeeded_exec and attempt_val_out is not None
                else 0;
            self._append_attempt(
                attempts,
                idx,
                tier,
                target.model_name,
                attempt_ms,
                mt_run._usage_history[usage_start:],
                profile.estimated_input_tokens,
                est_out,
                cfg.model_costs,
                attempt_val,
                attempt_err
            );
            last_val = attempt_val;

            if attempt_val.status == ValidationStatus.PASSED {
                total_ms = (time.perf_counter() - op_start) * 1000.0;
                self._emit_routed_result(
                    mt_run,
                    ctx,
                    attempts,
                    total_ms,
                    attempt_val,
                    final_tier,
                    final_model,
                    "success",
                    attempt_val_out,
                    None,
                    None
                );
                return attempt_val_out;
            }
        }

        total_ms = (time.perf_counter() - op_start) * 1000.0;
        if last_val.status == ValidationStatus.SEMANTIC_FAILURE
            and has_last_value
            and not raise_sem {
            self._emit_routed_result(
                mt_run,
                ctx,
                attempts,
                total_ms,
                last_val,
                final_tier,
                final_model,
                "success",
                last_value,
                None,
                last_val.reason
            );
            return last_value;
        }

        err_to_raise = last_exc
            if last_exc is not None
            else OutputConversionError(last_val.reason or "Routed LLM call failed");
        self._emit_routed_result(
            mt_run,
            ctx,
            attempts,
            total_ms,
            last_val,
            final_tier,
            final_model,
            "error",
            None,
            err_to_raise,
            str(err_to_raise)
        );
        raise err_to_raise;
    } finally {
        mt_run._conversation_list = base_conv;
        mt_run.write_back_conversation();
        mt_run.call_params = raw_call_params;
        _current_invocation_id.reset(ctx_token);
    }
}

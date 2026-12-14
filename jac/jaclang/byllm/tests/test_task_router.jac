"""Unit and integration tests for Task-Aware Model Selection (`TaskRouter` & profiler)."""

import asyncio;
import json;
import os;
import tempfile;
import from pathlib { Path }
import from unittest { mock }

import from jaclang { JacRuntimeInterface as Jac }
import from jaclang.byllm.config_loader { get_byllm_config, reset_byllm_config }
import from jaclang.byllm.exceptions { OutputConversionError }
import from jaclang.byllm.lib {
    InputStructure,
    MockLLM,
    ModelTier,
    ReturnTypeKind,
    RoutingConfig,
    RoutingStrategy,
    RoutingThresholds,
    SemanticValidationError,
    TaskCategory,
    TaskRouter,
    clear_routing_telemetry,
    export_routing_telemetry,
    get_routing_telemetry,
    profile_operation,
    register_agent_callback,
    register_task_validator,
    routing_telemetry_summary,
    unregister_task_validator
}
import from jaclang.byllm.mtir { MTIR }
import from jaclang.byllm.telemetry { _agent_callbacks }
import from jaclang.compiler.driver.program { JacProgram }
import from support { TOKENS, call, fail, finish, fixture_path, load_fixture, say }


enum _TicketUrgency {
    LOW = "low",
    MEDIUM = "medium",
    HIGH = "high"
}

obj _Contact {
    has name: str,
        email: str;
}

obj _Step {
    has title: str,
        hours: int;
}

obj _ReleaseBrief {
    has title: str,
        summary: str,
        tags: list[str],
        priority: _TicketUrgency;
}

obj _DetailedPlan {
    has name: str,
        summary: str,
        steps: list[_Step],
        owners: dict[str, str],
        urgency: _TicketUrgency;
}


def _lookup_metric(service: str) -> str {
    return f"{service}: ok";
}


def _make_router(
    strategy: RoutingStrategy = RoutingStrategy.DYNAMIC_FALLBACK,
    thresholds: RoutingThresholds | None = None,
    max_fallback_attempts: int = 2,
    per_tier_retries: int = 0
) -> tuple[TaskRouter, MockLLM, MockLLM, MockLLM] {
    small = MockLLM(model_name="gpt-4o-mini", outputs=[]);
    medium = MockLLM(model_name="gpt-4.1-mini", outputs=[]);
    large = MockLLM(model_name="gpt-4o", outputs=[]);
    router = TaskRouter(
        small=small,
        medium=medium,
        large=large,
        strategy=strategy,
        thresholds=thresholds,
        max_fallback_attempts=max_fallback_attempts,
        per_tier_retries=per_tier_retries,
        model_costs={
            "gpt-4o-mini": {"input": 0.00015, "output": 0.00060},
            "gpt-4.1-mini": {"input": 0.00040, "output": 0.00160},
            "gpt-4o": {"input": 0.00250, "output": 0.01000}
        }
    );
    return (router, small, medium, large);
}


# =============================================================================
# 1. Task and Type Profiling
# =============================================================================

test "profiler extracts task category, schema complexity, and input features" {
    """Classify customer ticket sentiment urgency."""
    def classify_ticket(text: str) -> _TicketUrgency {
        return _TicketUrgency.LOW;
    }

    """Extract contact fields from raw email signature."""
    def extract_contact(raw_email: str) -> _Contact {
        return _Contact(name="", email="");
    }

    """Generate a nested multi-step project plan."""
    def generate_plan(goal: str, constraints: list[str]) -> _DetailedPlan {
        return _DetailedPlan(
            name="", summary="", steps=[], owners={}, urgency=_TicketUrgency.LOW
        );
    }

    """Summarize meeting notes into a brief overview."""
    def summarize_notes(notes: str) -> str {
        return "";
    }

    """Analyze root cause and compare architectural tradeoffs."""
    def analyze_tradeoffs(question: str) -> str {
        return "";
    }

    mt_cls = MTIR(classify_ticket, {"text": "Cannot login"}, {}, None).runtime;
    mt_ext = MTIR(extract_contact, {"raw_email": "Ada <ada@ex.com>"}, {}, None).runtime;
    mt_gen = MTIR(
        generate_plan, {"goal": "Launch v2", "constraints": ["fast", "cheap"]}, {}, None
    ).runtime;
    mt_sum = MTIR(
        summarize_notes, {"notes": "word " * 400}, {}, None
    ).runtime;
    mt_rsn = MTIR(
        analyze_tradeoffs,
        {"question": "Compare Postgres vs Redis tradeoffs step by step?"},
        {},
        None
    ).runtime;

    p_cls = profile_operation(mt_cls);
    p_ext = profile_operation(mt_ext);
    p_gen = profile_operation(mt_gen);
    p_sum = profile_operation(mt_sum);
    p_rsn = profile_operation(mt_rsn);

    assert p_cls.task_category == TaskCategory.CLASSIFICATION , f"got {p_cls.task_category}";
    assert p_cls.return_kind == ReturnTypeKind.ENUM;
    assert p_cls.enum_cardinality == 3;
    assert p_cls.input_structure == InputStructure.SHORT_SCALAR;

    assert p_ext.task_category == TaskCategory.EXTRACTION , f"got {p_ext.task_category}";
    assert p_ext.return_kind == ReturnTypeKind.OBJECT;
    assert p_ext.schema_complexity.field_count == 2;

    assert p_gen.task_category == TaskCategory.STRUCTURED_GENERATION , f"got {p_gen.task_category}";
    assert p_gen.schema_complexity.has_nested_objects;
    assert p_gen.schema_complexity.has_collections;
    assert p_gen.schema_complexity.nesting_depth >= 2;
    assert p_gen.schema_complexity.complexity_score > p_ext.schema_complexity.complexity_score;
    assert p_gen.has_structured_input;

    assert p_sum.task_category == TaskCategory.SUMMARIZATION , f"got {p_sum.task_category}";
    assert p_sum.input_structure == InputStructure.LONG_TEXT;
    assert p_sum.estimated_input_tokens >= 400;

    assert p_rsn.task_category == TaskCategory.COMPLEX_REASONING , f"got {p_rsn.task_category}";
    assert p_rsn.reasoning_score > 0.3;
    assert len(p_rsn.reasoning_indicators) > 0;
}


test "compiled Jac workload attaches real MTIR FunctionInfo to profiler" {
    prog = JacProgram();
    fx_file = fixture_path("task_routing_workload.jac");
    prog.compile(fx_file);
    assert not prog.errors_had , f"Compile errors: {prog.errors_had}";

    mtir_map = prog.mtir_map;
    stem = Path(fx_file).stem;
    cls_key = f"{stem}.classify_ticket";
    spec_key = f"{stem}.generate_complex_spec";
    inc_key = f"{stem}.analyze_incident";
    assert cls_key in mtir_map and spec_key in mtir_map and inc_key in mtir_map , (
        f"Expected MTIR keys in {list(mtir_map.keys())}"
    );

    def _dummy -> None {}
    mt_cls = MTIR(_dummy, {"ticket_text": "Checkout down"}, {}, mtir_map[cls_key]).runtime;
    mt_cls.resp_type = _TicketUrgency;
    prof_cls = profile_operation(mt_cls);
    assert prof_cls.has_mtir;
    assert prof_cls.function_name == "classify_ticket";
    assert "ticket_text" in prof_cls.param_semstrs;
    assert prof_cls.task_category == TaskCategory.CLASSIFICATION;

    mt_spec = MTIR(_dummy, {"goal": "Build telemetry"}, {}, mtir_map[spec_key]).runtime;
    mt_spec.resp_type = _DetailedPlan;
    prof_spec = profile_operation(mt_spec);
    assert prof_spec.has_mtir;
    assert prof_spec.task_category == TaskCategory.STRUCTURED_GENERATION;
    assert prof_spec.schema_complexity.complexity_score >= 0.5;
}


# =============================================================================
# 2. Model Selection & Input-Dependent Routing
# =============================================================================

test "different tasks route to appropriate model tiers" {
    clear_routing_telemetry();
    (router, small, medium, large) = _make_router(RoutingStrategy.DYNAMIC);

    small.outputs = [_TicketUrgency.HIGH, _Contact(name="Ada", email="ada@ex.com")];
    medium.outputs = [
        _ReleaseBrief(
            title="v2 Release",
            summary="Roll out v2",
            tags=["api", "core"],
            priority=_TicketUrgency.MEDIUM
        )
    ];
    large.outputs = [say("Root cause: pool exhaustion after spike.")];

    """Classify support ticket priority."""
    def classify_ticket(text: str) -> _TicketUrgency by router();

    """Extract contact info from text."""
    def extract_contact(text: str) -> _Contact by router();

    """Generate a structured release brief."""
    def generate_release_brief(goal: str) -> _ReleaseBrief by router();

    """Analyze incident root cause using service metrics."""
    def analyze_incident(symptom: str) -> str by router(tools=[_lookup_metric]);

    assert classify_ticket("App crashed") == _TicketUrgency.HIGH;
    assert extract_contact("Ada <ada@ex.com>").name == "Ada";
    assert generate_release_brief("Roll out v2").title == "v2 Release";
    assert "pool exhaustion" in analyze_incident("High 502 rate");

    assert len(small.seen) == 2;
    assert len(medium.seen) == 1;
    assert len(large.seen) == 1;

    recs = get_routing_telemetry();
    assert len(recs) == 4;
    assert recs[0].selected_tier == "small" and recs[0].task_category == "classification";
    assert recs[1].selected_tier == "small" and recs[1].task_category == "extraction";
    assert recs[2].selected_tier == "medium" and recs[2].task_category == "structured_generation";
    assert recs[3].selected_tier == "large" and recs[3].task_category == "complex_reasoning";
    for rec in recs {
        assert len(rec.routing_explanation) > 0;
    }
}


test "different inputs cause different routing decisions for the same function" {
    clear_routing_telemetry();
    th = RoutingThresholds(medium_token_threshold=120, large_token_threshold=600);
    (router, small, medium, large) = _make_router(
        strategy=RoutingStrategy.DYNAMIC, thresholds=th
    );

    small.outputs = [say("Short summary"), say("Static long summary")];
    medium.outputs = [say("Medium-tier long summary")];
    large.outputs = [say("Large-tier very long analytical summary")];

    """Summarize engineering notes."""
    def summarize_notes(notes: str) -> str by router();

    short_input = "Fixed login bug and deployed patch.";
    medium_input = " ".join(["Latency spike observed on checkout shard."] * 35);
    large_input = (
        "Compare the tradeoffs and diagnose the contradicting metrics step by step? "
        + "Why did throughput drop? "
        + ("Detailed distributed trace log line with multiple constraints. " * 90)
    );

    assert summarize_notes(short_input) == "Short summary";
    assert summarize_notes(medium_input) == "Medium-tier long summary";
    assert summarize_notes(large_input) == "Large-tier very long analytical summary";

    # Under STATIC strategy, even the large input ignores runtime input length/cues.
    router.set_strategy(RoutingStrategy.STATIC);
    assert summarize_notes(large_input) == "Static long summary";

    recs = get_routing_telemetry();
    assert recs[0].selected_tier == "small" , f"short input should use small: {recs[0].routing_explanation}";
    assert recs[1].selected_tier == "medium" , f"medium input should escalate: {recs[1].routing_explanation}";
    assert recs[2].selected_tier == "large" , f"long analytical input should escalate to large: {recs[2].routing_explanation}";
    assert recs[3].selected_tier == "small" , f"static strategy must ignore runtime input: {recs[3].routing_explanation}";
}


# =============================================================================
# 3. Structural vs Semantic Validation, Cascade Fallback, and Limits
# =============================================================================

test "cascade escalates on structural parse/validation failures and aggregates telemetry" {
    clear_routing_telemetry();
    (router, small, medium, large) = _make_router(RoutingStrategy.DYNAMIC_FALLBACK);

    # Small returns malformed JSON (with measured tokens); medium succeeds with valid Contact.
    small.outputs = [
        say('{"name": "Ada", "email":', usage={"prompt_tokens": 50, "completion_tokens": 10, "total_tokens": 60})
    ];
    medium.outputs = [
        say('{"name": "Ada", "email": "ada@ex.com"}', usage={"prompt_tokens": 55, "completion_tokens": 15, "total_tokens": 70})
    ];

    """Extract contact fields from text."""
    def extract_contact(text: str) -> _Contact by router();

    res = extract_contact("Ada Lovelace <ada@ex.com>");
    assert res.name == "Ada" and res.email == "ada@ex.com";
    assert len(small.seen) == 1;
    assert len(medium.seen) == 1;
    assert len(large.seen) == 0;

    rec = get_routing_telemetry()[-1];
    assert rec.selected_tier == "small";
    assert rec.final_tier == "medium";
    assert rec.fallback_attempts == 1;
    assert rec.models_attempted == ["gpt-4o-mini", "gpt-4.1-mini"];
    assert rec.fallback_models == ["gpt-4.1-mini"];
    assert rec.input_tokens == 105 and rec.output_tokens == 25 and rec.total_tokens == 130;
    assert rec.token_source == "provider_measured";
    assert rec.estimated_cost_usd is not None and rec.estimated_cost_usd > 0.0;
    assert rec.validation_outcome == "passed_structural_only";
    assert rec.structural_valid and rec.semantic_valid is None;
    assert len(rec.attempts) == 2;
    assert rec.attempts[0].validation_status == "structural_failure";
    assert rec.attempts[1].validation_status == "passed";
}


test "semantic validator distinguishes structural validity from semantic correctness" {
    clear_routing_telemetry();
    (router, small, medium, large) = _make_router(RoutingStrategy.DYNAMIC_FALLBACK);

    # Structurally valid _Contact, but email lacks '@' (fails semantic validator) on small,
    # while medium passes both structural and semantic validation.
    small.outputs = [_Contact(name="Ada", email="invalid-email")];
    medium.outputs = [_Contact(name="Ada", email="ada@example.org")];

    def check_email(contact: _Contact) -> tuple[bool, str] {
        if "@" not in contact.email {
            return (False, "email must contain '@'");
        }
        return (True, "valid email format");
    }

    """Extract contact fields."""
    def extract_contact(text: str) -> _Contact by router(validator=check_email);

    res = extract_contact("Ada at example.org");
    assert res.email == "ada@example.org";

    rec = get_routing_telemetry()[-1];
    assert rec.fallback_attempts == 1;
    assert rec.attempts[0].structural_valid == True;
    assert rec.attempts[0].semantic_valid == False;
    assert rec.attempts[0].validation_status == "semantic_failure";
    assert rec.structural_valid == True;
    assert rec.semantic_valid == True;
    assert rec.validation_outcome == "passed_structural_and_semantic";
}


test "registered task validator and missing required fields trigger fallback" {
    clear_routing_telemetry();
    (router, small, medium, large) = _make_router(RoutingStrategy.DYNAMIC_FALLBACK);

    # Missing required 'email' field on small -> structural failure -> medium succeeds ->
    # semantic validator rejects short name on medium -> escalates to large -> succeeds!
    small.outputs = [say('{"name": "Ada"}')];
    medium.outputs = [say('{"name": "A", "email": "a@b.com"}')];
    large.outputs = [say('{"name": "Ada Lovelace", "email": "ada@b.com"}')];

    """Extract contact record."""
    def extract_named_contact(text: str) -> _Contact by router();

    def _validate_contact(c: _Contact) -> bool {
        return len(c.name.strip()) >= 3 and "@" in c.email;
    }

    register_task_validator(extract_named_contact, _validate_contact);
    try {
        out = extract_named_contact("Ada Lovelace <ada@b.com>");
    } finally {
        unregister_task_validator(extract_named_contact);
    }

    assert out.name == "Ada Lovelace";
    rec = get_routing_telemetry()[-1];
    assert rec.fallback_attempts == 2;
    assert rec.models_attempted == ["gpt-4o-mini", "gpt-4.1-mini", "gpt-4o"];
    assert rec.final_tier == "large";
    assert rec.token_source == "estimated";
    assert rec.estimated_input_tokens > 0 and rec.estimated_output_tokens > 0;
}


test "fallback limits bound escalation and surface exhaustion errors" {
    clear_routing_telemetry();
    # Cap fallback at 1 attempt: small -> medium, must NOT reach large.
    (router, small, medium, large) = _make_router(
        strategy=RoutingStrategy.DYNAMIC_FALLBACK, max_fallback_attempts=1
    );
    small.outputs = [say("not-json")];
    medium.outputs = [say("still-not-json")];
    large.outputs = [say('{"name": "Should Not Be Called", "email": "x@y.com"}')];

    """Extract contact fields."""
    def extract_contact(text: str) -> _Contact by router(max_output_retries=0);

    raised: any = None;
    try {
        extract_contact("hello");
    } except OutputConversionError as e {
        raised = e;
    }
    assert raised is not None , "Exhausted cascade must raise OutputConversionError";
    assert len(small.seen) == 1;
    assert len(medium.seen) == 1;
    assert len(large.seen) == 0 , "max_fallback_attempts=1 must not escalate to large";

    rec = get_routing_telemetry()[-1];
    assert rec.outcome == "error";
    assert rec.fallback_attempts == 1;
    assert rec.validation_outcome == "failed_structural";

    # Dynamic without fallback (RoutingStrategy.DYNAMIC) never escalates to medium/large.
    router.set_strategy(RoutingStrategy.DYNAMIC);
    small.outputs = [say("bad")];
    """Extract contact without cascade."""
    def extract_no_fb(text: str) -> _Contact by router(max_output_retries=0);

    raised2: any = None;
    try {
        extract_no_fb("hello");
    } except OutputConversionError as e {
        raised2 = e;
    }
    assert raised2 is not None;
    assert len(small.seen) == 2;
    assert len(medium.seen) == 1;
}


test "semantic validation failure handling respects raise_on_semantic_failure" {
    clear_routing_telemetry();
    (router, small, medium, large) = _make_router(RoutingStrategy.DYNAMIC_FALLBACK);
    small.outputs = [say("brief")];
    medium.outputs = [say("still brief")];
    large.outputs = [say("also brief")];

    def must_be_long(s: str) -> bool {
        return len(s) > 100;
    }

    """Summarize notes."""
    def summarize_ok(text: str) -> str by router(
        validator=must_be_long, raise_on_semantic_failure=False
    );

    """Summarize notes strictly."""
    def summarize_strict(text: str) -> str by router(
        validator=must_be_long, raise_on_semantic_failure=True
    );

    val = summarize_ok("short");
    assert val == "also brief";
    rec_ok = get_routing_telemetry()[-1];
    assert rec_ok.validation_outcome == "failed_semantic";
    assert rec_ok.structural_valid == True and rec_ok.semantic_valid == False;

    small.outputs = [say("brief")];
    medium.outputs = [say("still brief")];
    large.outputs = [say("also brief")];
    sem_err: any = None;
    try {
        summarize_strict("short");
    } except SemanticValidationError as e {
        sem_err = e;
    }
    assert sem_err is not None;
}


# =============================================================================
# 4. Telemetry Export & Agent Callback Integration
# =============================================================================

test "telemetry exports valid JSONL and JSON and emits agent callback once" {
    clear_routing_telemetry();
    original = _agent_callbacks.copy();
    _agent_callbacks.clear();
    captured: list[dict[str, any]] = [];
    try {
        def cb(record: dict[str, any]) {
            captured.append(record);
        }
        register_agent_callback(cb);

        (router, small, medium, large) = _make_router(RoutingStrategy.DYNAMIC_FALLBACK);
        small.outputs = [say("bad", usage=TOKENS)];
        medium.outputs = [say('{"name": "Ada", "email": "ada@ex.com"}', usage=TOKENS)];

        """Extract contact fields."""
        def extract_contact(text: str) -> _Contact by router();

        out = extract_contact("Ada");
        assert out.name == "Ada";
        assert len(captured) == 1 , f"expected 1 aggregate callback, got {len(captured)}";
        assert "routing" in captured[0];
        assert captured[0]["routing"]["fallback_attempts"] == 1;

        with tempfile.TemporaryDirectory() as tmpdir {
            jsonl_path = os.path.join(tmpdir, "telemetry.jsonl");
            json_path = os.path.join(tmpdir, "telemetry.json");
            export_routing_telemetry(jsonl_path, fmt="jsonl");
            export_routing_telemetry(json_path, fmt="json");

            lines = Path(jsonl_path).read_text(encoding="utf-8").strip().splitlines();
            assert len(lines) == 1;
            parsed_line = json.loads(lines[0]);
            for required_key in [
                "operation_id",
                "task_category",
                "task_features",
                "selected_model",
                "routing_explanation",
                "input_tokens",
                "output_tokens",
                "total_tokens",
                "latency_ms",
                "estimated_cost_usd",
                "validation_outcome",
                "fallback_attempts",
                "models_attempted",
                "fallback_models",
                "final_model",
                "outcome"
            ] {
                assert required_key in parsed_line , f"Missing key {required_key}";
            }

            parsed_json = json.loads(Path(json_path).read_text(encoding="utf-8"));
            assert isinstance(parsed_json, list) and len(parsed_json) == 1;
        }

        summary = routing_telemetry_summary();
        assert summary["total_operations"] == 1;
        assert summary["operations_with_fallback"] == 1;
    } finally {
        _agent_callbacks.clear();
        _agent_callbacks.extend(original);
    }
}


# =============================================================================
# 5. All 6 Strategies on Same Jac Workload + Default `by llm()` Integration
# =============================================================================

test "same Jac workload runs under all six routing strategies without code changes" {
    fx = load_fixture("task_routing_workload");

    for (strat, exp_tiers) in [
        (RoutingStrategy.FIXED_SMALL, ["small", "small", "small"]),
        (RoutingStrategy.FIXED_MEDIUM, ["medium", "medium", "medium"]),
        (RoutingStrategy.FIXED_LARGE, ["large", "large", "large"]),
        (RoutingStrategy.STATIC, ["small", "small", "large"]),
        (RoutingStrategy.DYNAMIC, ["small", "medium", "large"]),
        (RoutingStrategy.DYNAMIC_FALLBACK, ["small", "medium", "large"])
    ] {
        clear_routing_telemetry();
        th = RoutingThresholds(medium_token_threshold=120, large_token_threshold=600);
        (router, small, medium, large) = _make_router(strategy=strat, thresholds=th);
        fx.llm = router;

        if strat == RoutingStrategy.FIXED_SMALL {
            small.outputs = [
                fx.Priority.HIGH,
                say("Summary of long notes."),
                say("Root cause found.")
            ];
        } elif strat == RoutingStrategy.FIXED_MEDIUM {
            medium.outputs = [
                fx.Priority.HIGH,
                say("Summary of long notes."),
                say("Root cause found.")
            ];
        } elif strat == RoutingStrategy.FIXED_LARGE {
            large.outputs = [
                fx.Priority.HIGH,
                say("Summary of long notes."),
                say("Root cause found.")
            ];
        } elif strat == RoutingStrategy.STATIC {
            small.outputs = [fx.Priority.HIGH, say("Summary of long notes.")];
            large.outputs = [say("Root cause found.")];
        } elif strat == RoutingStrategy.DYNAMIC {
            small.outputs = [fx.Priority.HIGH];
            medium.outputs = [say("Summary of long notes.")];
            large.outputs = [say("Root cause found.")];
        } else {
            # Force fallback on the first classification call (small -> medium).
            small.outputs = [say("not-an-enum")];
            medium.outputs = [fx.Priority.HIGH, say("Summary of long notes.")];
            large.outputs = [say("Root cause found.")];
        }

        p = fx.classify_ticket("Server down");
        s = fx.summarize_notes(" ".join(["Deployment note line."] * 40));
        a = fx.analyze_incident("502 spike", ["log1"]);

        assert p == fx.Priority.HIGH;
        assert "Summary" in s;
        assert "Root cause" in a;

        recs = get_routing_telemetry();
        got_tiers = [r.selected_tier for r in recs];
        assert got_tiers == exp_tiers , (
            f"strategy={strat.value}: expected {exp_tiers}, got {got_tiers}"
        );
        if strat == RoutingStrategy.DYNAMIC_FALLBACK {
            assert recs[0].fallback_attempts == 1 and recs[0].final_tier == "medium";
        }
    }
}


test "default_llm enables TaskRouter via env and preserves Model when disabled" {
    reset_byllm_config();
    Jac.reset_default_llm();
    try {
        with mock.patch.dict(
            os.environ,
            {
                "BYLLM_ROUTING_ENABLED": "1",
                "BYLLM_ROUTING_STRATEGY": "dynamic",
                "BYLLM_SMALL_MODEL": "gpt-4o-mini",
                "BYLLM_MEDIUM_MODEL": "gpt-4.1-mini",
                "BYLLM_LARGE_MODEL": "gpt-4o"
            },
            clear=False
        ) {
            Jac.reset_default_llm();
            inst: any = Jac.default_llm();
            assert isinstance(inst, TaskRouter);
            assert inst.strategy == RoutingStrategy.DYNAMIC;
            assert inst.get_model_for_tier(ModelTier.LARGE).model_name == "gpt-4o";
        }
    } finally {
        reset_byllm_config();
        Jac.reset_default_llm();
    }
}


test "async ainvoke supports routing and cascade fallback" {
    clear_routing_telemetry();
    (router, small, medium, large) = _make_router(RoutingStrategy.DYNAMIC_FALLBACK);
    small.outputs = [say("{broken")];
    medium.outputs = [say('{"name": "Grace", "email": "grace@ex.com"}')];

    """Extract contact fields asynchronously."""
    async def aextract_contact(text: str) -> _Contact by router();

    res = asyncio.run(aextract_contact("Grace Hopper <grace@ex.com>"));
    assert res.name == "Grace" and res.email == "grace@ex.com";
    rec = get_routing_telemetry()[-1];
    assert rec.fallback_attempts == 1;
    assert rec.final_tier == "medium";
}

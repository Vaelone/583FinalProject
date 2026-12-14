"""Deterministic demo running `tasks_workload.jac` under all 6 routing strategies.

Run:
    PYTHONPATH=jac .venv/bin/python -m jaclang run jac/jaclang/byllm/examples/task_routing/run_strategies_demo.jac
"""

import json;
import os;
import from jaclang.byllm.lib {
    MockLLM,
    MockRawResponse,
    ModelTier,
    RoutingStrategy,
    TaskRouter,
    clear_routing_telemetry,
    export_routing_telemetry,
    get_routing_telemetry,
    routing_telemetry_summary
}
import tasks_workload as wk;


glob TOKENS_SMALL = {"prompt_tokens": 60, "completion_tokens": 12, "total_tokens": 72},
     TOKENS_MED = {"prompt_tokens": 140, "completion_tokens": 35, "total_tokens": 175},
     TOKENS_LARGE = {"prompt_tokens": 220, "completion_tokens": 65, "total_tokens": 285};


def _say(content: str, usage: dict[str, any], model: str = "") -> MockRawResponse {
    return MockRawResponse(content=content, usage=usage, model=model);
}


def _make_demo_router(strategy: RoutingStrategy) -> TaskRouter {
    small = MockLLM(model_name="gpt-4o-mini", outputs=[]);
    medium = MockLLM(model_name="gpt-4.1-mini", outputs=[]);
    large = MockLLM(model_name="gpt-4o", outputs=[]);
    return TaskRouter(
        small=small,
        medium=medium,
        large=large,
        strategy=strategy,
        model_costs={
            "gpt-4o-mini": {"input": 0.00015, "output": 0.00060},
            "gpt-4.1-mini": {"input": 0.00040, "output": 0.00160},
            "gpt-4o": {"input": 0.00250, "output": 0.01000}
        }
    );
}


def _prime_mocks_for_workload(router: TaskRouter, strategy: RoutingStrategy) -> None {
    inv_json = json.dumps({
        "vendor": "Acme Corp",
        "invoice_number": "INV-1042",
        "total_amount": 499.50,
        "currency": "USD"
    });
    plan_json = json.dumps({
        "project_name": "Edge Cache",
        "summary": "Roll out distributed caching.",
        "milestones": [{"title": "MVP", "deliverables": ["PoC"], "owner_role": "Backend"}],
        "risks": [{"description": "Cold starts", "severity": "medium", "mitigation": "Warm pool"}],
        "estimated_weeks": 4
    });
    tradeoff_json = json.dumps({
        "recommended_option": "PostgreSQL + Redis",
        "pros": ["Strong consistency", "Fast reads"],
        "cons": ["Two systems to operate"],
        "justification": "Separates durable state from ephemeral cache."
    });

    small: any = router.get_model_for_tier(ModelTier.SMALL);
    medium: any = router.get_model_for_tier(ModelTier.MEDIUM);
    large: any = router.get_model_for_tier(ModelTier.LARGE);

    all_replies = [
        _say('{"schema_object_wrapper": "high"}', TOKENS_SMALL, "mock"),
        _say(inv_json, TOKENS_SMALL, "mock"),
        _say(plan_json, TOKENS_MED, "mock"),
        _say("Short summary of notes.", TOKENS_SMALL, "mock"),
        _say("Detailed summary of long notes.", TOKENS_MED, "mock"),
        _say(tradeoff_json, TOKENS_LARGE, "mock")
    ];

    if strategy == RoutingStrategy.FIXED_SMALL {
        small.outputs = all_replies;
    } elif strategy == RoutingStrategy.FIXED_MEDIUM {
        medium.outputs = all_replies;
    } elif strategy == RoutingStrategy.FIXED_LARGE {
        large.outputs = all_replies;
    } elif strategy == RoutingStrategy.STATIC {
        small.outputs = [all_replies[0], all_replies[1], all_replies[3], all_replies[4]];
        large.outputs = [all_replies[2], all_replies[5]];
    } elif strategy == RoutingStrategy.DYNAMIC {
        small.outputs = [all_replies[0], all_replies[1], all_replies[3]];
        medium.outputs = [all_replies[4]];
        large.outputs = [all_replies[2], all_replies[5]];
    } else {
        # Cause the initial small classification call to fail structural JSON parsing so
        # dynamic_fallback escalates from small -> medium.
        small.outputs = [
            _say("{malformed-json", TOKENS_SMALL, small.model_name),
            all_replies[1],
            all_replies[3]
        ];
        medium.outputs = [all_replies[0], all_replies[4]];
        large.outputs = [all_replies[2], all_replies[5]];
    }
}


with entry {
    clear_routing_telemetry();
    long_notes = " ".join(["Engineering update on database sharding and latency targets."] * 75);

    strategies = [
        RoutingStrategy.FIXED_SMALL,
        RoutingStrategy.FIXED_MEDIUM,
        RoutingStrategy.FIXED_LARGE,
        RoutingStrategy.STATIC,
        RoutingStrategy.DYNAMIC,
        RoutingStrategy.DYNAMIC_FALLBACK
    ];

    for strat in strategies {
        router = _make_demo_router(strat);
        _prime_mocks_for_workload(router, strat);
        wk.llm = router;

        p = wk.classify_support_ticket("Checkout returns 502 error for all users");
        inv = wk.extract_invoice_fields("Acme Corp Invoice INV-1042 Total: $499.50 USD");
        plan = wk.generate_project_plan("Edge Cache", ["Low latency", "Zero downtime"]);
        s_short = wk.summarize_notes("Standup: API latency improved 20%.");
        s_long = wk.summarize_notes(long_notes);
        analysis = wk.analyze_architecture_tradeoff(
            "Compare Postgres+Redis vs DynamoDB for multi-region consistency tradeoffs",
            ["Postgres+Redis", "DynamoDB"]
        );

        assert p == wk.TicketPriority.HIGH;
        assert inv.vendor == "Acme Corp";
        assert plan.project_name == "Edge Cache";
        assert len(s_short) > 0 and len(s_long) > 0;
        assert analysis.recommended_option == "PostgreSQL + Redis";

        print(f"\n=== Strategy: {strat.value} ===");
        recent = get_routing_telemetry()[-6:];
        for rec in recent {
            print(
                f"  {rec.caller_name:<30} cat={rec.task_category:<21} "
                f"sel={rec.selected_tier:<6} final={rec.final_tier:<6} "
                f"fb={rec.fallback_attempts} tok={rec.total_tokens} "
                f"cost=${rec.estimated_cost_usd or 0.0:.6f}"
            );
        }
    }

    out_path = os.environ.get(
        "BYLLM_DEMO_TELEMETRY_OUT", "/tmp/byllm_routing_demo_telemetry.jsonl"
    );
    export_routing_telemetry(out_path, fmt="jsonl");
    print("\nSummary:", json.dumps(routing_telemetry_summary(), indent=2));
    print(f"Exported JSONL telemetry to: {out_path}");
}

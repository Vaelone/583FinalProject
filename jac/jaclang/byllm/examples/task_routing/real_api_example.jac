"""Real-API example executing `tasks_workload.jac` via environment-configured models.

Required environment variables (example for OpenAI):
    export OPENAI_API_KEY="sk-..."
    export BYLLM_ROUTING_ENABLED="1"
    export BYLLM_ROUTING_STRATEGY="dynamic_fallback"
    export BYLLM_SMALL_MODEL="gpt-4o-mini"
    export BYLLM_MEDIUM_MODEL="gpt-4o-mini"
    export BYLLM_LARGE_MODEL="gpt-4o"

Run:
    PYTHONPATH=jac .venv/bin/python -m jaclang run jac/jaclang/byllm/examples/task_routing/real_api_example.jac
"""

import json;
import os;
import from jaclang.byllm.lib {
    clear_routing_telemetry,
    export_routing_telemetry,
    get_routing_telemetry,
    routing_telemetry_summary
}
import tasks_workload as wk;


with entry {
    has_key = any(
        bool(os.environ.get(k))
        for k in ("OPENAI_API_KEY", "ANTHROPIC_API_KEY", "GEMINI_API_KEY", "GOOGLE_API_KEY")
    );
    if not has_key {
        print(
            "No provider API key found in environment "
            "(OPENAI_API_KEY / ANTHROPIC_API_KEY / GEMINI_API_KEY). "
            "Set credentials and re-run."
        );
    } else {
        clear_routing_telemetry();
        priority = wk.classify_support_ticket(
            "Production database primary is down and all checkout requests return 500."
        );
        invoice = wk.extract_invoice_fields(
            "Invoice #INV-9021 from Northwind Traders. Total due: 1250.00 USD."
        );
        summary = wk.summarize_notes(
            "Q4 engineering sync: migrated auth service to edge workers, "
            "cut p95 latency from 240ms to 95ms, remaining item is Redis failover test."
        );

        print("Classification:", priority);
        print("Extraction:", invoice);
        print("Summarization:", summary);

        for rec in get_routing_telemetry() {
            print(
                f"[telemetry] op={rec.caller_name} cat={rec.task_category} "
                f"model={rec.final_model} tokens={rec.total_tokens} ({rec.token_source}) "
                f"cost={rec.estimated_cost_usd} ({rec.cost_source})"
            );
        }

        out_path = os.environ.get("BYLLM_TELEMETRY_PATH", "/tmp/byllm_real_api_telemetry.jsonl");
        export_routing_telemetry(out_path, fmt="jsonl");
        print("Summary:", json.dumps(routing_telemetry_summary(), indent=2));
    }
}

"""Typed byLLM benchmark operations. This process receives inputs, never gold."""
import json;
import sys;
import os;
import from jaclang.byllm.lib {
    MockLLM,
    RoutingThresholds,
    TaskRouter,
    clear_routing_telemetry,
    get_routing_telemetry
}

glob llm: any = TaskRouter.from_config();

obj Invoice {
    has vendor: str,
        invoice_number: str,
        total_amount: float,
        currency: str;
}

obj Record {
    has name: str,
        quantity: int,
        unit_price: int;
}

"""Classify the sentiment in the input as positive or negative; return only the label."""
def classify(text: str) -> str by llm(
    max_output_retries=0, stream_num_retries=0, timeout=25.0
);

"""Extract the invoice fields from the input."""
def extract(text: str) -> Invoice by llm(
    max_output_retries=0, stream_num_retries=0, timeout=25.0
);

"""Create the requested record."""
def structured(text: str) -> Record by llm(
    max_output_retries=0, stream_num_retries=0, timeout=25.0
);

"""Summarize the notes, obeying the requested constraints."""
def summarize(text: str) -> str by llm(
    max_output_retries=0, stream_num_retries=0, timeout=25.0
);

"""Solve the math problem and return only the numerical answer."""
def math_reason(text: str) -> str by llm(
    max_output_retries=0, stream_num_retries=0, timeout=25.0
);

"""Solve the logical problem and return only yes or no."""
def logic_reason(text: str) -> str by llm(
    max_output_retries=0, stream_num_retries=0, timeout=25.0
);

def run_input(request: dict[str, any]) -> any {
    category = request["category"];
    input_text = request["input"];
    result: any = None;
    if category == "classification" {
        result = classify(input_text);
    } elif category == "extraction" {
        invoice = extract(input_text);
        result = {
            "vendor": invoice.vendor,
            "invoice_number": invoice.invoice_number,
            "total_amount": invoice.total_amount,
            "currency": invoice.currency
        };
    } elif category == "structured" {
        record = structured(input_text);
        result = {
            "name": record.name,
            "quantity": record.quantity,
            "unit_price": record.unit_price
        };
    } elif category == "summarization" {
        result = summarize(input_text);
    } elif category == "math" {
        result = math_reason(input_text);
    } elif category == "logic" {
        result = logic_reason(input_text);
    } else {
        raise ValueError("Unsupported category");
    }
    return result;
}

with entry {
    if os.environ.get("BENCH_FAKE_PROVIDER") == "1" {
        fake: any = __import__("experiments.fake_provider", fromlist=["install"]);
        fake.install();
    }
    if os.environ.get("BENCH_MOCK") == "1" {
        llm = MockLLM(outputs=["positive"]);
    }
    if os.environ.get("BENCH_WORKER") == "1" {
        # One process keeps compiler startup out of operation latency.
        for line in sys.stdin {
            request = json.loads(line);
            os.environ["BYLLM_BENCH_OPERATION"] = request["operation"];
            clear_routing_telemetry();
            llm = TaskRouter(
                small=os.environ["BYLLM_SMALL_MODEL"],
                medium=os.environ["BYLLM_MEDIUM_MODEL"],
                large=os.environ["BYLLM_LARGE_MODEL"],
                strategy=request["strategy"],
                thresholds=RoutingThresholds(
                    small_max_score=request["small_max_score"],
                    medium_max_score=request["medium_max_score"]
                ),
                per_tier_retries=0,
                max_fallback_attempts=2,
                fallback_on_provider_error=False
            );
            output: any = None;
            error: str | None = None;
            try {
                output = run_input(request);
            } except Exception as err {
                error = type(err).__name__;
            }
            records = [record.to_dict() for record in get_routing_telemetry()];
            sys.stdout.write(
                "@@BENCH@@"
                    + json.dumps(
                        {"output": output, "error_class": error, "telemetry": records}
                    )
                    + "\n"
            );
            sys.stdout.flush();
        }
    } else {
        request = json.loads(sys.stdin.read());
        sys.stdout.write(json.dumps({"output": run_input(request)}) + "\n");
    }
}

"""Workload demonstrating all five task categories using standard `by llm()`.

This same Jac workload runs unmodified under any routing strategy
(fixed_small, fixed_medium, fixed_large, static, dynamic, dynamic_fallback)
via `jac.toml` `[byllm.routing]` or `BYLLM_ROUTING_STRATEGY`.
"""


enum TicketPriority {
    LOW = "low",
    MEDIUM = "medium",
    HIGH = "high",
    CRITICAL = "critical"
}

sem TicketPriority = "Urgency level of a customer support ticket.";
sem TicketPriority.LOW = "Minor question or cosmetic issue.";
sem TicketPriority.MEDIUM = "Non-blocking issue with workaround.";
sem TicketPriority.HIGH = "Major workflow degraded for users.";
sem TicketPriority.CRITICAL = "Production outage or security incident.";

obj InvoiceFields {
    has vendor: str,
        invoice_number: str,
        total_amount: float,
        currency: str;
}

sem InvoiceFields = "Key billing fields extracted from an invoice.";
sem InvoiceFields.vendor = "Legal or display name of the billing vendor.";
sem InvoiceFields.invoice_number = "Unique invoice identifier.";
sem InvoiceFields.total_amount = "Total amount due on the invoice.";
sem InvoiceFields.currency = "Three-letter ISO currency code (e.g., USD).";

obj Milestone {
    has title: str,
        deliverables: list[str],
        owner_role: str;
}

obj RiskItem {
    has description: str,
        severity: TicketPriority,
        mitigation: str;
}

obj ProjectPlan {
    has project_name: str,
        summary: str,
        milestones: list[Milestone],
        risks: list[RiskItem],
        estimated_weeks: int;
}

sem ProjectPlan = "Structured multi-milestone implementation and risk plan.";

obj TradeoffAnalysis {
    has recommended_option: str,
        pros: list[str],
        cons: list[str],
        justification: str;
}

sem TradeoffAnalysis = "Structured comparison and justification for a technical decision.";

"""Classify the urgency of a support ticket."""
def classify_support_ticket(ticket_text: str) -> TicketPriority by llm();

sem classify_support_ticket.ticket_text = "Raw customer ticket subject and body.";

"""Extract structured billing fields from raw invoice text."""
def extract_invoice_fields(document_text: str) -> InvoiceFields by llm();

sem extract_invoice_fields.document_text = "Plain text contents of an invoice.";

"""Generate a structured multi-milestone project plan from a goal and constraints."""
def generate_project_plan(goal: str, constraints: list[str]) -> ProjectPlan by llm();

"""Summarize meeting or engineering notes into a concise overview."""
def summarize_notes(notes: str) -> str by llm();

"""Analyze architectural tradeoffs, compare candidate options, and justify the choice."""
def analyze_architecture_tradeoff(
    question: str, options: list[str]
) -> TradeoffAnalysis by llm();

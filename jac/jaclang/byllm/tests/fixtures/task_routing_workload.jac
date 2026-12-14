"""Compiled MTIR workload fixture for task-aware model routing integration tests."""


enum Priority {
    LOW = "low",
    MEDIUM = "medium",
    HIGH = "high"
}

sem Priority = "Ticket urgency classification.";

obj ExtractedContact {
    has full_name: str,
        email: str,
        company: str;
}

sem ExtractedContact = "Contact details extracted from unstructured text.";
sem ExtractedContact.full_name = "Person's full name.";
sem ExtractedContact.email = "Email address.";
sem ExtractedContact.company = "Employer or organization name.";

obj SubTask {
    has title: str,
        estimate_hours: int;
}

obj ComplexSpec {
    has title: str,
        overview: str,
        tasks: list[SubTask],
        dependencies: dict[str, str],
        priority: Priority;
}

sem ComplexSpec = "Detailed multi-part technical specification.";

glob llm: any = None;

def lookup_service_status(service: str) -> str {
    return f"{service}: degraded";
}

sem lookup_service_status = "Query live health status of a microservice.";

"""Classify the priority level of an incoming support ticket."""
def classify_ticket(ticket_text: str) -> Priority by llm();

sem classify_ticket.ticket_text = "Support ticket body text.";

"""Extract structured contact fields from a message."""
def extract_contact(message: str) -> ExtractedContact by llm();

"""Generate a complex structured specification with nested subtasks."""
def generate_complex_spec(goal: str) -> ComplexSpec by llm();

"""Summarize long engineering notes into a concise paragraph."""
def summarize_notes(notes: str) -> str by llm();

"""Analyze root cause and compare tradeoffs across system telemetry."""
def analyze_incident(
    symptom: str, logs: list[str]
) -> str by llm(tools=[lookup_service_status]);

"""Offline scoring for synthetic inputs; do not import into Jac workloads."""
import re
from decimal import Decimal, InvalidOperation


def normalize(value):
    return re.sub(r'\s+', ' ', str(value).strip().casefold()).strip(' .')


def field_matches(key, actual, expected):
    if key in ('total_amount', 'unit_price', 'quantity'):
        try:
            return Decimal(str(actual)) == Decimal(str(expected))
        except (InvalidOperation, ValueError):
            return False
    return normalize(actual) == normalize(expected)


def score(row, output):
    """Return schema validity and exact semantic success; failures count as incorrect."""
    if output is None:
        return {'schema_valid': False, 'correct': False}
    cat, gold = row['category'], row['gold']
    if cat in ('classification', 'math', 'logic'):
        return {'schema_valid': isinstance(output, str), 'correct': isinstance(output, str) and normalize(output) == normalize(gold)}
    if cat in ('extraction', 'structured'):
        valid = isinstance(output, dict) and all(k in output for k in gold)
        fields = {k: valid and field_matches(k, output[k], v) for k, v in gold.items()}
        return {'schema_valid': valid, 'correct': all(fields.values()), 'fields': fields}
    if cat == 'summarization':
        valid = isinstance(output, str)
        facts = [valid and normalize(f) in normalize(output) for f in gold['facts']]
        sentences = len([s for s in re.split(r'[.!?]+', output) if s.strip()]) if valid else 0
        return {'schema_valid': valid, 'correct': all(facts) and 0 < sentences <= gold['max_sentences'], 'fact_coverage': sum(facts) / len(facts), 'constraint_satisfied': 0 < sentences <= gold['max_sentences']}
    raise ValueError(f'unknown category: {cat}')

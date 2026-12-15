"""Test-only fake LiteLLM boundary; never sends a network request."""
import os
import sqlite3
import litellm

calls = 0

def install():
    litellm.completion = completion

def completion(**kwargs):
    global calls
    calls += 1
    if os.environ.get('BENCH_FAKE_LOG'):
        with open(os.environ['BENCH_FAKE_LOG'], 'a', encoding='utf-8') as f:
            f.write('call\n')
    with sqlite3.connect(os.environ['BYLLM_BENCH_LEDGER']) as db:
        count = db.execute("SELECT count(*) FROM reservations WHERE state='reserved'").fetchone()[0]
    if count < calls:
        raise AssertionError('provider called without a fresh reservation')
    if kwargs.get('num_retries') != 0 or kwargs.get('max_completion_tokens') != 512:
        raise AssertionError('provider request was missing the retry or output cap')
    if os.environ.get('BENCH_FAKE_FALLBACK') == '1' and calls == 1:
        raise RuntimeError('fake provider failure')
    if os.environ.get('BENCH_FAKE_RECOVERY') == '1' and calls == 1:
        raise RuntimeError('tool_choice not supported')
    return litellm.ModelResponse(model=kwargs['model'], choices=[{'index': 0, 'message': {'role': 'assistant', 'content': 'positive'}, 'finish_reason': 'stop'}], usage={'prompt_tokens': 10, 'completion_tokens': 1, 'total_tokens': 11})

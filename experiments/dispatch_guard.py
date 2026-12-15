"""Reserve the OpenAI Chat Completions context bound before each dispatch."""
import json
from decimal import Decimal, ROUND_CEILING
import os
try:
    from .ledger import Ledger
except ImportError:
    from ledger import Ledger


class GuardError(Exception):
    pass


OPENAI_ENDPOINT = 'https://api.openai.com/v1'
OUTPUT_CAP = 512
# Standard USD per million tokens: uncached input, cached input, output.
MODEL_LIMITS = {
    'gpt-4o-mini': (128_000, Decimal('0.15'), Decimal('0.075'), Decimal('0.60')),
    'gpt-4.1-mini': (1_047_576, Decimal('0.40'), Decimal('0.10'), Decimal('1.60')),
    'gpt-4o': (128_000, Decimal('2.50'), Decimal('1.25'), Decimal('10.00')),
}


def amount_microdollars(amount):
    return int(amount.to_integral_value(rounding=ROUND_CEILING))


def reservation_for(model):
    context, uncached, _, output = MODEL_LIMITS[model]
    return amount_microdollars(context * uncached + OUTPUT_CAP * output)


def field(obj, name, default=None):
    return obj.get(name, default) if isinstance(obj, dict) else getattr(obj, name, default)


def guarded_call(provider, ledger, operation, params):
    """Reserve uncached worst-case cost. Uncertain dispatches keep the reservation."""
    if params.get('stream') or params.get('num_retries', 0) != 0:
        raise GuardError('streaming or hidden retries are not supported')
    if any(key in params for key in ('audio', 'images', 'image', 'modalities')):
        raise GuardError('multimodal requests are not supported')
    allowed = {'model', 'messages', 'tools', 'tool_choice', 'parallel_tool_calls',
               'response_format', 'temperature', 'top_p', 'timeout', 'seed',
               'stop', 'api_key', 'api_base', 'num_retries', 'max_tokens', 'metadata'}
    if set(params) - allowed:
        raise GuardError('unsupported request parameters: ' + ', '.join(sorted(set(params) - allowed)))
    for message in params.get('messages', []):
        if not isinstance(message, dict):
            raise GuardError('unsupported message')
        content = message.get('content')
        if isinstance(content, list) and all(isinstance(block, dict) and block.get('type') == 'text' and set(block) <= {'type', 'text'} and isinstance(block.get('text'), str) for block in content):
            continue
        if content is not None and not isinstance(content, str):
            raise GuardError('non-text message content is not supported')
    if params.get('model') not in MODEL_LIMITS:
        raise GuardError('unrecognized model')
    if params.get('api_base') not in (None, '', 'https://api.openai.com/v1'):
        raise GuardError('unrecognized provider endpoint')
    for name in ('OPENAI_BASE_URL', 'OPENAI_API_BASE'):
        if os.environ.get(name) not in (None, '', 'https://api.openai.com/v1'):
            raise GuardError('unrecognized provider endpoint')
    if params.get('n', 1) != 1 or params.get('max_completion_tokens') is not None:
        raise GuardError('unsupported completion configuration')
    tools = params.get('tools') or []
    if any(not isinstance(t, dict) or t.get('type') != 'function' for t in tools):
        raise GuardError('unsupported tool')
    sent = dict(params)
    sent.pop('metadata', None)
    if sent.pop('max_tokens', None) not in (None, 0, OUTPUT_CAP):
        raise GuardError('conflicting output limit')
    sent.update(max_completion_tokens=OUTPUT_CAP, num_retries=0,
                api_base=OPENAI_ENDPOINT, service_tier='default')
    try:
        json.dumps({k: v for k, v in sent.items() if k != 'api_key'}, allow_nan=False)
    except (TypeError, ValueError):
        raise GuardError('unsupported request values') from None

    model = sent['model']
    context, uncached, cached, output = MODEL_LIMITS[model]
    bound = reservation_for(model)
    reservation = ledger.reserve(operation, bound, model=model)
    try:
        result = provider(**sent)
    except Exception as error:
        # Keep byLLM's forced-tool recovery recognizable without logging provider text.
        description = str(error)
        if 'tool_choice' in description and 'not supported' in description:
            ledger.note_error(reservation, 'forced tool choice rejected')
            raise GuardError('tool_choice not supported') from None
        status = getattr(error, 'status_code', None)
        suffix = f' (HTTP {status})' if type(status) is int else ''
        message = f'provider dispatch failed: {type(error).__name__}{suffix}'
        ledger.note_error(reservation, message)
        raise GuardError(message) from None
    usage = field(result, 'usage')
    in_tokens = field(usage, 'prompt_tokens')
    out_tokens = field(usage, 'completion_tokens')
    details = field(usage, 'prompt_tokens_details')
    cache_count = field(details, 'cached_tokens', 0)
    if cache_count is None:
        cache_count = 0
    if (type(in_tokens) is int and type(out_tokens) is int and type(cache_count) is int
            and 0 <= cache_count <= in_tokens <= context and 0 <= out_tokens <= OUTPUT_CAP):
        cost = (in_tokens - cache_count) * uncached + cache_count * cached + out_tokens * output
        ledger.reconcile(reservation, amount_microdollars(cost), usage={
            'input_tokens': in_tokens, 'output_tokens': out_tokens,
            'cached_tokens': cache_count, 'resolved_model': field(result, 'model'),
            'priced_usd': str(cost / 1_000_000),
        })
    return result

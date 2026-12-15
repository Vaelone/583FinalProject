#!/usr/bin/env python3
"""Run seeded, sequential Jac operations with a shared ledger and durable results."""
import argparse
from collections import defaultdict
from contextlib import closing
from datetime import datetime, timezone
import fcntl
import hashlib
import json
import os
from pathlib import Path
import random
import sqlite3
import subprocess

from dispatch_guard import MODEL_LIMITS, OUTPUT_CAP
from ledger import Ledger
from prepare_data import CATEGORIES
from score import score

ROOT = Path(__file__).resolve().parent.parent
HERE = ROOT / 'experiments'
MODELS = tuple(MODEL_LIMITS)
STRATEGIES = ('fixed_small', 'fixed_medium', 'fixed_large', 'static', 'dynamic', 'dynamic_fallback')
THRESHOLDS = {'default': (0.40, 0.70), 'lower': (0.34, 0.60)}
PHASES = ('first', 'smoke', 'calibration', 'heldout')
SEED = 583


def read_manifest(split):
    path = HERE / 'data' / f'{split}.jsonl'
    return [json.loads(line) for line in path.read_text().splitlines()]


def schedule(phase, size, frozen):
    r = random.Random(SEED + PHASES.index(phase))
    if phase == 'first':
        row = next(x for x in read_manifest('smoke') if x['category'] == 'classification')
        return [(row, 'fixed_small', 'default')]
    if phase == 'calibration':
        pairs = [('dynamic', variant) for variant in THRESHOLDS]
    else:
        pairs = [(strategy, frozen if strategy.startswith('dynamic') else 'default')
                 for strategy in STRATEGIES]
    rows = read_manifest(phase)
    if phase == 'heldout':
        groups = defaultdict(list)
        for row in rows:
            groups[row['category']].append(row)
        if set(groups) != set(CATEGORIES) or any(len(group) < size for group in groups.values()):
            raise ValueError('requested balanced sample unavailable')
        # Establish each prefix before execution, alternating difficulty within category.
        ordered = []
        for category in CATEGORIES:
            group = groups[category]
            strata = [[x for x in group if x['difficulty'] == level] for level in ('easy', 'hard')]
            for stratum in strata:
                r.shuffle(stratum)
            ordered.extend([row for pair in zip(*strata) for row in pair][:size])
        if len(ordered) != len(CATEGORIES) * size:
            raise ValueError('requested difficulty strata unavailable')
        rows = ordered
    r.shuffle(rows)
    operations = []
    for row in rows:
        shuffled = pairs.copy()
        r.shuffle(shuffled)
        operations.extend((row, strategy, variant) for strategy, variant in shuffled)
    return operations


def freeze(db):
    prior = [json.loads(row[0]) for row in db.execute(
        "SELECT result FROM operations WHERE phase='calibration' AND result IS NOT NULL")]
    if len(prior) != len(schedule('calibration', 0, 'default')):
        raise SystemExit('Complete both calibration variants before starting held-out.')
    result = {}
    for variant in THRESHOLDS:
        rows = [row for row in prior if row['variant'] == variant]
        result[variant] = {
            'n': len(rows), 'correct': sum(row['score']['correct'] for row in rows),
            'accounted_usd': sum(row['accounted_microdollars'] for row in rows) / 1e6,
        }
    return min(result, key=lambda v: (-result[v]['correct'], result[v]['accounted_usd'], v)), result


def dispatches(path, operation):
    with closing(sqlite3.connect(path)) as db:
        db.row_factory = sqlite3.Row
        rows = db.execute('''
            SELECT r.id, r.amount AS accounted_microdollars, r.state,
                   d.model, d.bound AS reserved_microdollars, d.usage, d.error
            FROM reservations r JOIN dispatches d USING (id)
            WHERE r.operation=? ORDER BY r.id
        ''', (operation,)).fetchall()
        return [dict(row) | {'usage': json.loads(row['usage']) if row['usage'] else None}
                for row in rows]


def clean(value, keys):
    if isinstance(value, dict):
        return {k: clean(v, keys) for k, v in value.items() if k not in ('error', 'validation_details')}
    if isinstance(value, list):
        return [clean(item, keys) for item in value]
    if isinstance(value, str):
        for key in keys:
            value = value.replace(key, '[redacted]')
    return value


def call_worker(proc, request):
    proc.stdin.write(json.dumps(request) + '\n')
    proc.stdin.flush()
    for line in proc.stdout:
        if line.startswith('@@BENCH@@'):
            return json.loads(line.removeprefix('@@BENCH@@'))
    raise SystemExit('Jac worker exited before returning a result (compiler and provider output suppressed).')


def export(db, directory):
    for phase in PHASES:
        rows = list(db.execute('SELECT result FROM operations WHERE phase=? AND result IS NOT NULL ORDER BY rowid', (phase,)))
        if rows:
            target = directory / f'{phase}.jsonl'
            temp = target.with_suffix('.tmp')
            temp.write_text(''.join(row[0] + '\n' for row in rows))
            temp.replace(target)


def run(args):
    directory = args.directory.resolve()
    directory.mkdir(parents=True, exist_ok=True)
    ledger_path = (HERE / 'live' / 'budget.sqlite').resolve()
    ledger_path.parent.mkdir(exist_ok=True)
    Ledger(ledger_path)
    with ledger_path.with_suffix('.lock').open('a') as lock, closing(sqlite3.connect(directory / 'results.sqlite')) as db:
        fcntl.flock(lock, fcntl.LOCK_EX)
        db.execute('CREATE TABLE IF NOT EXISTS plans (phase TEXT PRIMARY KEY, plan TEXT NOT NULL)')
        db.execute('CREATE TABLE IF NOT EXISTS operations (id TEXT PRIMARY KEY, phase TEXT NOT NULL, result TEXT)')
        frozen, calibration = freeze(db) if args.phase == 'heldout' else ('default', {})
        plan = schedule(args.phase, args.per_category, frozen)
        fingerprint = hashlib.sha256()
        for file in ('run.py', 'workload.jac', 'score.py', 'dispatch_guard.py'):
            fingerprint.update((HERE / file).read_bytes())
        fingerprint.update((ROOT / 'jac/jaclang/byllm/llm.impl/model.impl.jac').read_bytes())
        fingerprint.update(json.dumps(plan, sort_keys=True).encode())
        plan_record = json.dumps({'hash': fingerprint.hexdigest(), 'models': MODELS, 'seed': SEED,
                                  'thresholds': THRESHOLDS, 'frozen': frozen, 'calibration': calibration,
                                  'output_cap': OUTPUT_CAP, 'operations': [(r['id'], s, v) for r, s, v in plan]},
                                 sort_keys=True, indent=2)
        completed = {row[0]: row[1] for row in db.execute(
            'SELECT id, result FROM operations WHERE phase=?', (args.phase,))}
        stored = db.execute('SELECT plan FROM plans WHERE phase=?', (args.phase,)).fetchone()
        if stored and len(completed) == len(plan) and all(completed.values()):
            saved_config, requested_config = json.loads(stored[0]), json.loads(plan_record)
            for config in (saved_config, requested_config):
                config.pop('hash')
            if saved_config != requested_config:
                raise SystemExit('Phase configuration changed. Use a new results directory.')
            # A completed phase can re-export its original records after source changes.
            export(db, directory)
            print(f'{args.phase}: all {len(plan)} operations already saved; no provider requests')
            return
        with db:
            db.execute('INSERT OR IGNORE INTO plans VALUES (?, ?)', (args.phase, plan_record))
            if db.execute('SELECT plan FROM plans WHERE phase=?', (args.phase,)).fetchone()[0] != plan_record:
                raise SystemExit('Incomplete phase source or configuration changed. Use a new results directory.')
        (directory / f'{args.phase}-plan.json').write_text(plan_record + '\n')
        export(db, directory)
        key = os.environ.get('OPENAI_API_KEY')
        if not key:
            raise SystemExit('OPENAI_API_KEY is absent.')
        if any(os.environ.get(name) not in (None, '', 'https://api.openai.com/v1')
               for name in ('OPENAI_API_BASE', 'OPENAI_BASE_URL')):
            raise SystemExit('Configured endpoint differs from documented OpenAI pricing.')
        env = {k: v for k, v in os.environ.items() if not k.startswith(('BENCH_', 'BYLLM_', 'LITELLM_'))}
        env.update(BENCH_WORKER='1', BYLLM_BENCH_LEDGER=str(ledger_path),
                   JAC_CACHE_HOME=os.environ.get('JAC_CACHE_HOME', '/tmp/cse583-jac-cache'),
                   BYLLM_ROUTING_ENABLED='1', BYLLM_SMALL_MODEL=MODELS[0],
                   BYLLM_MEDIUM_MODEL=MODELS[1], BYLLM_LARGE_MODEL=MODELS[2])
        group = hashlib.sha256(str(directory).encode()).hexdigest()[:12]
        with subprocess.Popen(['jac', 'run', 'experiments/workload.jac'], cwd=ROOT, env=env,
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, text=True) as proc:
            try:
                for index, (row, strategy, variant) in enumerate(plan, 1):
                    operation = f'{group}/{args.phase}/{row["id"]}/{strategy}/{variant}'
                    if completed.get(operation):
                        continue
                    if operation in completed and dispatches(ledger_path, operation):
                        # An interrupted operation may have reached the provider. Keep its ledger entries.
                        result = {'output': None, 'error_class': 'Interrupted', 'telemetry': []}
                    else:
                        with db:
                            db.execute('INSERT OR IGNORE INTO operations VALUES (?, ?, NULL)', (operation, args.phase))
                        small, medium = THRESHOLDS[variant]
                        result = call_worker(proc, {
                            'operation': operation, 'category': row['category'], 'input': row['input'],
                            'strategy': strategy, 'small_max_score': small, 'medium_max_score': medium})
                    attempts = dispatches(ledger_path, operation)
                    result = clean(result, [key])
                    output = result['output']
                    saved = result | {
                        'operation': operation, 'phase': args.phase, 'id': row['id'], 'strategy': strategy,
                        'variant': variant, 'category': row['category'], 'difficulty': row['difficulty'],
                        'score': score(row, output), 'dispatches': attempts,
                        'accounted_microdollars': sum(r['accounted_microdollars'] for r in attempts),
                        'recorded_utc': datetime.now(timezone.utc).isoformat(),
                    }
                    with db:
                        db.execute('UPDATE operations SET result=? WHERE id=?', (json.dumps(saved), operation))
                    export(db, directory)
                    if index == 1 or index % 6 == 0 or index == len(plan):
                        print(f'{args.phase}: {index}/{len(plan)} processed', flush=True)
                    if not attempts:
                        raise SystemExit('No provider dispatch was reserved. Check workload configuration and budget.')
                    if output is None and all(a['usage'] is None for a in attempts):
                        reasons = ', '.join(a['error'] or 'missing usage' for a in attempts)
                        raise SystemExit(f'Provider returned no usable response. Reservation retained. {reasons}')
            finally:
                proc.stdin.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('phase', choices=PHASES)
    parser.add_argument('--directory', type=Path, default=HERE / 'live')
    parser.add_argument('--per-category', type=int, default=12)
    args = parser.parse_args()
    if args.per_category < 1:
        parser.error('--per-category must be positive')
    run(args)


if __name__ == '__main__':
    main()

#!/usr/bin/env python3
"""Run or resume the six-strategy evaluation in phase order."""
import argparse
import json
import subprocess
import sys
from pathlib import Path

from run import HERE, ROOT, MODELS, STRATEGIES


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--directory', type=Path, default=HERE / 'live' / 'verified')
    parser.add_argument('--per-category', type=int, default=12)
    args = parser.parse_args()

    def phase(name):
        subprocess.run(
            [sys.executable, 'experiments/run.py', name, '--directory', str(args.directory),
             '--per-category', str(args.per_category)], cwd=ROOT, check=True,
        )

    phase('first')
    phase('smoke')
    smoke = [json.loads(line) for line in (args.directory / 'smoke.jsonl').read_text().splitlines()]
    assert len(smoke) == 36
    assert {r['strategy'] for r in smoke} == set(STRATEGIES)
    for arm, model in zip(STRATEGIES[:3], MODELS):
        assert all(r['dispatches'][0]['model'] == model for r in smoke if r['strategy'] == arm)
    for row in smoke:
        assert row['dispatches'] and any(a['usage'] for a in row['dispatches'])
    assert next(r for r in smoke if r['id'].startswith('classification') and
                r['strategy'] == 'fixed_small')['score']['schema_valid']
    print('Smoke verified: 36 rows, six strategies, three distinct fixed models, provider usage present.', flush=True)
    phase('calibration')
    phase('heldout')


if __name__ == '__main__':
    main()

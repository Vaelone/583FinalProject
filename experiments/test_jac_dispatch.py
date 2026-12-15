"""Typed Jac integration against a fake LiteLLM completion boundary."""
import json
import os
import sqlite3
import subprocess
import tempfile
import unittest
from pathlib import Path
from ledger import Ledger

ROOT = Path(__file__).resolve().parent.parent

class JacDispatchTests(unittest.TestCase):
    def run_case(self, recovery=False, exhaust=False, fallback=False):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / 'ledger.db'
            log = Path(d) / 'fake.log'
            ledger = Ledger(path)
            if exhaust:
                ledger.reserve('prior_spend', 8_975_000)
            env = os.environ.copy()
            for key in ('OPENAI_API_KEY', 'OPENAI_API_BASE', 'OPENAI_BASE_URL'):
                env.pop(key, None)
            env.update(JAC_CACHE_HOME='/tmp/cse583-jac-cache', BYLLM_BENCH_LEDGER=str(path),
                       BENCH_FAKE_PROVIDER='1', BENCH_FAKE_RECOVERY='1' if recovery else '0',
                       BENCH_FAKE_LOG=str(log), BENCH_FAKE_FALLBACK='1' if fallback else '0',
                       BYLLM_ROUTING_ENABLED='1', BYLLM_ROUTING_STRATEGY='dynamic_fallback' if exhaust or fallback else 'fixed_small',
                       BYLLM_SMALL_MODEL='gpt-4o-mini', BYLLM_MEDIUM_MODEL='gpt-4.1-mini', BYLLM_LARGE_MODEL='gpt-4o')
            result = subprocess.run(['jac', 'run', 'experiments/workload.jac'], cwd=ROOT, env=env,
                                    input=json.dumps({'category':'classification','input':'Excellent service'}),
                                    text=True, capture_output=True, timeout=120)
            with sqlite3.connect(path) as db:
                states = db.execute("SELECT state FROM reservations WHERE operation != 'prior_spend' ORDER BY id").fetchall()
            calls = len(log.read_text().splitlines()) if log.exists() else 0
            return result, states, calls

    def test_initial(self):
        result, states, calls = self.run_case()
        self.assertEqual(result.returncode, 0, result.stderr[-1000:])
        self.assertIn('"output": "positive"', result.stdout)
        self.assertEqual(states, [('reconciled',)])
        self.assertEqual(calls, 1)

    def test_forced_tool_recovery(self):
        result, states, calls = self.run_case(recovery=True)
        self.assertEqual(result.returncode, 0, result.stderr[-1000:])
        self.assertEqual(states, [('reserved',), ('reconciled',)])
        self.assertEqual(calls, 2)

    def test_router_fallback_dispatch_has_separate_reservation(self):
        result, states, calls = self.run_case(fallback=True)
        self.assertEqual(result.returncode, 0, result.stderr[-1000:])
        self.assertEqual(states, [('reserved',), ('reconciled',)])
        self.assertEqual(calls, 2)

    def test_budget_blocks_recovery_and_fallback(self):
        result, states, calls = self.run_case(recovery=True, exhaust=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(states, [('reserved',)])
        self.assertEqual(calls, 1)
        self.assertIn('insufficient remaining budget', result.stderr + result.stdout)

if __name__ == '__main__': unittest.main()

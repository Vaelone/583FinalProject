import sqlite3
import tempfile
import unittest
from pathlib import Path
from ledger import BudgetExceeded, Ledger
from dispatch_guard import GuardError, guarded_call, reservation_for

class GuardTests(unittest.TestCase):
    def test_reservation_exists_before_provider(self):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / 'budget.db'
            ledger = Ledger(path, cap_usd=1, prior_usd=0)
            def provider(**kwargs):
                self.assertEqual(kwargs['max_completion_tokens'], 512)
                self.assertEqual(kwargs['num_retries'], 0)
                with sqlite3.connect(path) as db:
                    self.assertEqual(db.execute('SELECT state, amount FROM reservations').fetchone(), ('reserved', 19508))
                return {'usage': {'prompt_tokens': 20, 'completion_tokens': 10}}
            guarded_call(provider, ledger, 'initial', {'model': 'gpt-4o-mini'})
            with sqlite3.connect(path) as db:
                self.assertEqual(db.execute('SELECT state, amount FROM reservations').fetchone(), ('reconciled', 9))

    def test_provider_not_called_when_over_budget(self):
        with tempfile.TemporaryDirectory() as d:
            ledger = Ledger(Path(d) / 'budget.db', cap_usd=.01, prior_usd=0)
            called = []
            with self.assertRaises(BudgetExceeded):
                guarded_call(lambda **kw: called.append(kw), ledger, 'initial', {'model': 'gpt-4o-mini'})
            self.assertEqual(called, [])

    def test_model_bounds_and_cached_usage(self):
        self.assertEqual(reservation_for('gpt-4.1-mini'), 419850)
        self.assertEqual(reservation_for('gpt-4o'), 325120)
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / 'budget.db'
            ledger = Ledger(path)
            usage = {'prompt_tokens': 2000, 'completion_tokens': 10,
                     'prompt_tokens_details': {'cached_tokens': 1024}}
            guarded_call(lambda **_: {'usage': usage}, ledger, 'cached', {'model': 'gpt-4o'})
            with sqlite3.connect(path) as db:
                self.assertEqual(db.execute('SELECT amount FROM reservations').fetchone(), (3820,))
                self.assertEqual(db.execute('SELECT bound FROM dispatches').fetchone(), (325120,))

    def test_missing_usage_retains_bound(self):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / 'budget.db'
            guarded_call(lambda **_: {}, Ledger(path), 'missing', {'model': 'gpt-4o'})
            with sqlite3.connect(path) as db:
                self.assertEqual(db.execute('SELECT amount, state FROM reservations').fetchone(),
                                 (325120, 'reserved'))

    def test_ambiguous_exception_retains_reservation(self):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / 'budget.db'
            ledger = Ledger(path, cap_usd=1, prior_usd=0)
            def provider(**kwargs): raise TimeoutError()
            with self.assertRaisesRegex(GuardError, "TimeoutError"):
                guarded_call(provider, ledger, 'retry', {'model': 'gpt-4o-mini'})
            with sqlite3.connect(path) as db:
                self.assertEqual(db.execute('SELECT state FROM reservations').fetchone(), ('reserved',))

if __name__ == '__main__': unittest.main()

import tempfile
import unittest
from pathlib import Path
from ledger import BudgetExceeded, Ledger

class LedgerTests(unittest.TestCase):
    def test_persistence_and_limit(self):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / 'ledger.sqlite'
            ledger = Ledger(path, cap_usd=1, prior_usd=.1)
            first = ledger.reserve('first attempt', 600_000)
            with self.assertRaises(BudgetExceeded):
                Ledger(path, cap_usd=1, prior_usd=.1).reserve('retry', 400_000)
            ledger.reconcile(first, 100_000)
            Ledger(path, cap_usd=1, prior_usd=.1).reserve('retry', 400_000)
            with self.assertRaises(ValueError):
                ledger.reconcile(first, 0)

    def test_unknown_outcome_remains_reserved(self):
        with tempfile.TemporaryDirectory() as d:
            ledger = Ledger(Path(d) / 'ledger.sqlite', cap_usd=1, prior_usd=0)
            ledger.reserve('timeout', 900_000)
            with self.assertRaises(BudgetExceeded):
                ledger.reserve('fallback', 100_001)

if __name__ == '__main__': unittest.main()

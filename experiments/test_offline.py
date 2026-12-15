import json
import unittest
from pathlib import Path
from score import score

class OfflineTests(unittest.TestCase):
    def test_split_disjoint(self):
        def read(name):
            return [json.loads(line) for line in (Path(__file__).parent / 'data' / f'{name}.jsonl').read_text().splitlines()]
        a, b = read('calibration'), read('heldout')
        self.assertEqual((len(a), len(b)), (12, 72))
        for key in ('id', 'input'):
            self.assertTrue({x[key].casefold().strip() for x in a}.isdisjoint({x[key].casefold().strip() for x in b}))

    def test_semantics_not_schema(self):
        row = {'category': 'structured', 'gold': {'name': 'A', 'quantity': 2}}
        self.assertEqual(score(row, {'name': 'A', 'quantity': 3})['correct'], False)
        self.assertTrue(score(row, {'name': 'A', 'quantity': 3})['schema_valid'])
        self.assertTrue(score(row, {'name': 'A', 'quantity': 2})['correct'])
        self.assertFalse(score(row, None)['correct'])

    def test_summary_constraints(self):
        row = {'category': 'summarization', 'gold': {'facts': ['12 units', '5 days'], 'max_sentences': 1}}
        self.assertTrue(score(row, 'Shipped 12 units and saved 5 days.')['correct'])
        self.assertFalse(score(row, 'Shipped 12 units. Saved 5 days.')['correct'])

    def test_float_from_typed_invoice(self):
        row = {'category': 'extraction', 'gold': {'total_amount': '12.10'}}
        self.assertTrue(score(row, {'total_amount': 12.1})['correct'])

if __name__ == '__main__': unittest.main()

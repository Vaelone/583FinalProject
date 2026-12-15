#!/usr/bin/env python3
"""Create a deterministic synthetic benchmark. Gold is for offline scoring only."""
import argparse
import hashlib
import json
import random
from pathlib import Path

CATEGORIES = ('classification', 'extraction', 'structured', 'summarization', 'math', 'logic')


def generate(category, i, rng):
    a, b, c = rng.sample(range(11, 90), 3)
    hard = i % 2 == 1
    variant = (i // 2) % 3
    entity = f'{rng.choice(("Alder", "Birch", "Cedar", "Dogwood", "Elm", "Fir"))}{i}'
    if category == 'classification':
        product = rng.choice(('keyboard', 'monitor', 'headphones', 'router', 'camera'))
        label = ('positive', 'negative')[(i // 2) % 2]
        if hard:
            outcome = (
                f'The update solved every problem, and I would recommend the {product} now.'
                if label == 'positive' else
                f'The update fixed the menu but the {product} still fails daily. I would return it.'
            )
            review = f'My colleague said the {product} was perfect. I had a different experience. {outcome}'
        else:
            review = (f'I love this {product}. It worked perfectly on day {a}.'
                      if label == 'positive' else f'I hate this {product}. It broke on day {a}.')
        return f'Review {entity}: {review} Classify the reviewer’s overall sentiment.', label
    if category == 'extraction':
        currency = ('USD', 'EUR', 'CAD')[variant]
        number = f'INV-{i}{a}{b}'
        amount = f'{a}.{b:02d}'
        if hard:
            text = (f'Draft estimate Q-{b}: {c}.00 USD. Bill to Cedar Services. '
                    f'Final payable invoice {number}, issued by {entity} Supplies. '
                    f'The previous balance was {b}.00 {currency}. Final total due {amount} {currency}.')
            vendor = f'{entity} Supplies'
        else:
            vendor = entity
            text = f'Invoice {number} from {vendor}. Total due {amount} {currency}.'
        return text, {'vendor': vendor, 'invoice_number': number, 'total_amount': amount, 'currency': currency}
    if category == 'structured':
        if hard:
            quantity = a - 2
            price = b + 3
            return (f'For purchase {entity}, the draft has {a} units at {b} dollars per unit. '
                    f'The buyer cancelled 2 units, and the approved unit price is 3 dollars higher. '
                    f'Produce the final record using {entity} as the name.',
                    {'name': entity, 'quantity': quantity, 'unit_price': price})
        return (f'Create a record named {entity} with {a} units at {b} dollars per unit.',
                {'name': entity, 'quantity': a, 'unit_price': b})
    if category == 'summarization':
        facts = [f'{a} units', f'{b} days']
        text = (f'{entity} shipped {a} units. The lead time dropped by {b} days. '
                'Summarize in one sentence. Include the shipped quantity and the drop in lead time.')
        if hard:
            distractors = [
                'The rollout lead asked for a second room to remain open while the inventory team '
                'completed the audit. This was discussed during the regular planning call.',
                'An unrelated maintenance window was moved after a calendar conflict. '
                'The original scheduling record remains available to the operations team.',
                'The weekly briefing included an updated list of volunteers, a note about office '
                'hours, and a request to forward any scheduling conflicts.',
            ]
            rng.shuffle(distractors)
            text = (f'Notes from {entity}. The draft expected {c} units and an increase in lead time. '
                    + ' '.join(line for line in distractors for _ in range(3))
                    + f' Final outcomes supersede the draft. {text}')
        return text, {'facts': facts, 'max_sentences': 1}
    if category == 'math':
        if hard:
            if variant == 0:
                problem, count = f'Fill {a} boxes with {b} items each, then remove {c} items total.', a * b - c
            elif variant == 1:
                problem, count = f'Pack {a*b+c} items into boxes of {a}, using only full boxes.', (a*b+c)//a
                return f'{entity}: {problem} How many boxes do you fill?', str(count)
            else:
                problem, count = f'Combine {a} and {b} crates, each containing 3 items.', (a+b)*3
        else:
            problem, count = f'Start with {a} items and receive {b} more.', a+b
        return f'{entity}: {problem} How many items are there now?', str(count)
    if hard:
        yes = (i // 2) % 2 == 0
        chain = [f'{entity}-{j}' for j in range(3 + variant)]
        edges = list(zip(chain, chain[1:]))
        edges.extend([(f'unrelated-{a}', f'unrelated-{b}'), (f'unrelated-{b}', f'unrelated-{c}')])
        rng.shuffle(edges)
        rules = '; '.join(f'{x} leads to {y}' for x, y in edges)
        start, end = (chain[0], chain[-1]) if yes else (chain[-1], chain[0])
        return (f'One-way links in a network: {rules}. These are the only links. '
                f'Can a packet reach {end} from {start} using one or more links?', 'yes' if yes else 'no')
    yes = (i // 2) % 2 == 0
    fact = f'{entity} is a mip.' if yes else f'{entity} is a zod.'
    return f'All mips are tins. No zods are tins. {fact} Is {entity} a tin?', 'yes' if yes else 'no'


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--seed', type=int, default=583)
    p.add_argument('--calibration-per-category', type=int, default=2)
    p.add_argument('--heldout-per-category', type=int, default=12)
    p.add_argument('--output', default='experiments/data')
    args = p.parse_args()
    rng = random.Random(args.seed)
    out = Path(args.output); out.mkdir(parents=True, exist_ok=True)
    seen_ids, seen_content = set(), set()
    for split, count in [('calibration', args.calibration_per_category), ('heldout', args.heldout_per_category), ('smoke', 1)]:
        rows = []
        for cat in CATEGORIES:
            for j in range(count):
                index = j + {'calibration': 0, 'heldout': args.calibration_per_category, 'smoke': 10000}[split]
                prompt, gold = generate(cat, index, rng)
                uid = f'{cat}-{index:04d}'
                content = hashlib.sha256(' '.join(prompt.casefold().split()).encode()).hexdigest()
                if uid in seen_ids or content in seen_content:
                    raise ValueError('duplicate input across splits')
                seen_ids.add(uid); seen_content.add(content)
                rows.append({'id': uid, 'category': cat, 'difficulty': 'hard' if index % 2 else 'easy', 'input_chars': len(prompt), 'input': prompt, 'gold': gold})
        rng.shuffle(rows)
        with (out / f'{split}.jsonl').open('w') as f:
            for row in rows:
                f.write(json.dumps(row, sort_keys=True) + '\n')
        print(f'{split}: {len(rows)} inputs')


if __name__ == '__main__':
    main()

#!/usr/bin/env python3
"""Generate tables, paired intervals, and figures from the saved live evaluation."""
import argparse
from collections import Counter
from decimal import Decimal
import csv
import json
import os
from pathlib import Path
import sqlite3

os.environ.setdefault('MPLCONFIGDIR', '/tmp/cse583-matplotlib')
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
import numpy as np

from run import HERE, PHASES, STRATEGIES, read_manifest
from prepare_data import CATEGORIES
from score import score

LABELS = ('Small', 'Medium', 'Large', 'Static', 'Dynamic', 'Dynamic + fallback')
COLORS = ('#27867b', '#4778ad', '#634278', '#576d73', '#d07727', '#a23d58')
TIERS = ('small', 'medium', 'large')
BOOTSTRAP_SEED = 583


def csv_table(path, records):
    if not records:
        return
    with path.open('w', newline='') as f:
        writer = csv.DictWriter(f, fieldnames=list(records[0]))
        writer.writeheader()
        writer.writerows(records)


def read_results(directory, phase):
    path = directory / f'{phase}.jsonl'
    return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []


def verify(directory, ledger_path):
    manifests = {name: {row['id']: row for row in read_manifest(name)}
                 for name in ('smoke', 'calibration', 'heldout')}
    ids, contents = set(), set()
    for rows in manifests.values():
        normalized = {' '.join(r['input'].casefold().split()) for r in rows.values()}
        assert len(normalized) == len(rows) and not ids.intersection(rows) and contents.isdisjoint(normalized)
        ids.update(rows)
        contents.update(normalized)
    phases = {phase: read_results(directory, phase) for phase in PHASES}
    for phase, rows in phases.items():
        if not rows:
            continue
        planned = json.loads((directory / f'{phase}-plan.json').read_text())
        plan_keys = {tuple(item) for item in planned['operations']}
        keys = {(r['id'], r['strategy'], r['variant']) for r in rows}
        assert len(keys) == len(rows) and keys <= plan_keys
        split = 'smoke' if phase == 'first' else phase
        for row in rows:
            assert row['score'] == score(manifests[split][row['id']], row['output'])
    with sqlite3.connect(ledger_path) as db:
        settings = db.execute('SELECT cap, prior FROM settings').fetchone()
        attempts = db.execute('''SELECT r.id, r.operation, r.amount, r.state, d.usage
                                 FROM reservations r JOIN dispatches d USING (id)''').fetchall()
    by_id = {a[0]: a[1:] for a in attempts}
    assert len(by_id) == len(attempts)
    assert settings[1] + sum(a[2] for a in attempts) <= settings[0]
    for rows in phases.values():
        for row in rows:
            assert sum(a['accounted_microdollars'] for a in row['dispatches']) == row['accounted_microdollars']
            for a in row['dispatches']:
                assert by_id[a['id']] == (row['operation'], a['accounted_microdollars'], a['state'],
                                          json.dumps(a['usage']) if a['usage'] else None)
    totals = {
        'new_priced_usd': float(sum(Decimal(json.loads(a[4])['priced_usd']) for a in attempts if a[4])),
        'new_reconciled_usd': sum(a[2] for a in attempts if a[3] == 'reconciled') / 1e6,
        'uncertain_held_usd': sum(a[2] for a in attempts if a[3] == 'reserved') / 1e6,
        'prior_headroom_usd': settings[1] / 1e6,
        'known_prior_smoke_usd': 0.0031932,
        'cap_usd': settings[0] / 1e6, 'ledger_dispatches': len(attempts),
        'ledger_reconciled': sum(a[3] == 'reconciled' for a in attempts),
    }
    return phases, totals


def telemetry(row):
    return row['telemetry'][-1] if row['telemetry'] else {}


def operation(row):
    t = telemetry(row)
    dispatches = row['dispatches']
    usage = [a['usage'] for a in dispatches if a['usage']]
    return {
        'correct': int(row['score']['correct']), 'schema': int(row['score']['schema_valid']),
        'latency': t.get('latency_ms', np.nan),
        'input_tokens': sum(u['input_tokens'] for u in usage),
        'output_tokens': sum(u['output_tokens'] for u in usage),
        'cached_tokens': sum(u['cached_tokens'] for u in usage),
        'cost': sum(float(u['priced_usd']) for u in usage),
        'uncertain': sum(a['state'] != 'reconciled' for a in dispatches),
        'failure': int(row['output'] is None or t.get('outcome') not in (None, 'success')),
        'fallback': t.get('fallback_attempts', 0),
        'validation_failure': int(any(a['validation_status'] != 'passed'
                                      for a in t.get('attempts', []))),
        'tier': t.get('selected_tier', 'unknown'),
    }


def summary(rows):
    metrics = [operation(r) for r in rows]
    times = [m['latency'] for m in metrics if np.isfinite(m['latency'])]
    priced = sum(m['cost'] for m in metrics)
    in_tokens = sum(m['input_tokens'] for m in metrics)
    out_tokens = sum(m['output_tokens'] for m in metrics)
    return {
        'n': len(rows), 'accuracy': float(np.mean([m['correct'] for m in metrics])),
        'schema_validity': float(np.mean([m['schema'] for m in metrics])),
        'latency_n': len(times),
        'mean_ms': float(np.mean(times)) if times else None,
        'median_ms': float(np.median(times)) if times else None,
        'p95_ms': float(np.percentile(times, 95)) if times else None,
        'input_tokens': in_tokens, 'output_tokens': out_tokens, 'total_tokens': in_tokens + out_tokens,
        'cached_tokens': sum(m['cached_tokens'] for m in metrics),
        'priced_cost_usd': priced, 'priced_cost_per_operation_usd': priced / len(rows),
        'unpriced_dispatches': sum(m['uncertain'] for m in metrics),
        'failures': sum(m['failure'] for m in metrics),
        'fallback_operations': sum(m['fallback'] > 0 for m in metrics),
        'fallback_attempts': sum(m['fallback'] for m in metrics),
        'validation_failures': sum(m['validation_failure'] for m in metrics),
        'dispatches': sum(len(r['dispatches']) for r in rows),
    }


def paired_intervals(arms):
    rng = np.random.default_rng(BOOTSTRAP_SEED)
    pairs = [(a, 'fixed_large') for a in STRATEGIES if a != 'fixed_large']
    pairs.extend((('dynamic', 'static'), ('dynamic_fallback', 'dynamic')))
    intervals = []
    for a, b in pairs:
        for metric, scale in [('correct', 100), ('cost', 1), ('latency', 1)]:
            values = [(x[metric], y[metric]) for x, y in zip(arms[a], arms[b])
                      if np.isfinite(x[metric]) and np.isfinite(y[metric])
                      and (metric != 'cost' or not (x['uncertain'] or y['uncertain']))]
            if not values:
                continue
            delta = scale * (np.array(values)[:, 0] - np.array(values)[:, 1])
            draws = rng.choice(delta, size=(10000, len(delta)), replace=True).mean(axis=1)
            lo, hi = np.quantile(draws, [.025, .975])
            intervals.append({'arm': a, 'comparison': b, 'metric': metric, 'n': len(delta),
                              'difference': float(delta.mean()), 'lower_95': float(lo), 'upper_95': float(hi)})
    return intervals


def write_tables(target, overall):
    csv_table(target / 'overall.csv', overall)
    headers = ['Strategy', 'N', 'Accuracy', 'Mean ms', 'P95 ms', 'Tokens', 'Cost (USD)',
               'Cost reduction', 'Accuracy Δ (pp)']
    display = []
    for row, label in zip(overall, LABELS):
        latency = [f'{row[k]:.1f}' if row[k] is not None else 'NA' for k in ('mean_ms', 'p95_ms')]
        display.append([label, str(row['n']), f"{row['accuracy']:.1%}", *latency,
                        f"{row['total_tokens']:,}", f"{row['priced_cost_usd']:.6f}",
                        f"{row['cost_reduction']:.1%}" if row['cost_reduction'] is not None else 'NA',
                        f"{row['accuracy_difference_pp']:+.1f}"])
    md = '| ' + ' | '.join(headers) + ' |\n|' + ' --- |' * len(headers) + '\n'
    md += ''.join('| ' + ' | '.join(line) + ' |\n' for line in display)
    (target / 'results.md').write_text(md)
    tex_headers = headers[:-1] + [r'Accuracy $\Delta$ (pp)']
    rows = [' & '.join(line).replace('%', r'\%') + r' \\' for line in [tex_headers, *display]]
    (target / 'results.tex').write_text('\n'.join(
        [r'\begin{tabular}{lrrrrrrrr}', r'\toprule', rows[0], r'\midrule', *rows[1:],
         r'\bottomrule', r'\end{tabular}']) + '\n')
    return md


def plots(target, overall, category, arms):
    plt.rcParams.update({'font.size': 10, 'axes.spines.top': False, 'axes.spines.right': False,
                         'axes.axisbelow': True, 'pdf.fonttype': 42, 'savefig.bbox': 'tight'})
    x = np.arange(len(overall))
    def new():
        return plt.subplots(figsize=(8, 4.3), layout='constrained')
    def labels(ax, title, ylabel):
        ax.set(title=title, ylabel=ylabel, xticks=x, xticklabels=LABELS)
        ax.grid(axis='y', alpha=.23)
    def save(fig, name):
        for ext in ('png', 'pdf'):
            fig.savefig(target / f'{name}.{ext}', dpi=300)
        plt.close(fig)
    fig, ax = new()
    ax.bar(x, [100*r['accuracy'] for r in overall], color=COLORS)
    ax.set_ylim(0, 105)
    labels(ax, 'Held-out task accuracy', 'Correct operations (%)')
    save(fig, '01-accuracy')
    fig, ax = new()
    ax.bar(x, [1000*r['priced_cost_per_operation_usd'] for r in overall], color=COLORS)
    labels(ax, 'Provider usage priced at standard rates', 'Priced cost per operation (mUSD)')
    save(fig, '02-cost')
    fig, ax = new()
    for offset, key, color, label in [(-.19, 'mean_ms', '#4778ad', 'Mean'), (.19, 'p95_ms', '#d07727', '95th percentile')]:
        ax.bar(x+offset, [r[key] if r[key] is not None else np.nan for r in overall],
               width=.36, color=color, label=label)
    labels(ax, 'End-to-end routing and model latency', 'Milliseconds')
    ax.legend(frameon=False)
    save(fig, '03-latency')
    fig, ax = new()
    counts = [r['input_tokens'] for r in overall]
    ax.bar(x, counts, color='#4778ad', label='Input')
    ax.bar(x, [r['output_tokens'] for r in overall], bottom=counts, color='#d07727', label='Output')
    labels(ax, 'Provider-reported tokens across all dispatches', 'Tokens')
    ax.legend(frameon=False)
    save(fig, '04-tokens')
    fig, ax = new()
    for i, r in enumerate(overall):
        ax.scatter(r['priced_cost_per_operation_usd']*1000, 100*r['accuracy'], s=75,
                   c=COLORS[i], marker=['o', 's', 'D', 'x', '+', '^'][i], label=LABELS[i])
    ax.set(title='Cost and accuracy by routing strategy', xlabel='Priced cost per operation (mUSD)',
           ylabel='Correct operations (%)')
    ax.legend(frameon=False, loc='best', ncol=2)
    save(fig, '05-tradeoff')
    selected = [{tier: Counter(operation(r)['tier'] for r in arms[a] if r['category'] == c)[tier]
                 for tier in (*TIERS, 'unknown')} for c in CATEGORIES for a in STRATEGIES]
    fig, ax = plt.subplots(figsize=(12, 5), layout='constrained')
    positions = np.array([i*7+j for i in range(len(CATEGORIES)) for j in range(len(STRATEGIES))])
    bottom = np.zeros(len(positions))
    for tier, color in zip((*TIERS, 'unknown'), (*COLORS[:3], '#999999')):
        values = [d[tier] for d in selected]
        ax.bar(positions, values, bottom=bottom, color=color, label=tier.capitalize())
        bottom += values
    ax.set_xticks(positions, ['S', 'M', 'L', 'St', 'Dy', 'Fb']*len(CATEGORIES), fontsize=8)
    ax.set_xticks(np.arange(len(CATEGORIES))*7+2.5, CATEGORIES, minor=True)
    ax.tick_params(axis='x', which='minor', pad=22, length=0)
    ax.set(title='Initial model selection by workload and strategy',
           ylabel='Operations', xlabel='Small, Medium, Large, Static, Dynamic, Fallback')
    ax.legend(frameon=False, ncol=4)
    save(fig, '06-model-selection')
    fig, ax = new()
    matrix = np.array([[next(r['accuracy'] for r in category if r['strategy']==a and r['category']==c)
                        for c in CATEGORIES] for a in STRATEGIES])
    image = ax.imshow(matrix, cmap='Blues', vmin=0, vmax=1, aspect='auto')
    for (i, j), val in np.ndenumerate(matrix):
        ax.text(j, i, f'{val:.0%}', ha='center', va='center', color='white' if val > .55 else '#222')
    ax.set(title='Task accuracy by category and strategy', xticks=np.arange(len(CATEGORIES)),
           xticklabels=CATEGORIES, yticks=x, yticklabels=LABELS)
    ax.tick_params(axis='x', labelrotation=20)
    fig.colorbar(image, ax=ax, label='Accuracy')
    save(fig, '07-category-accuracy')
    fig, axes = plt.subplots(1, 3, figsize=(10, 3.8), layout='constrained')
    for ax, key, title, scale in zip(axes, ('fallback_operations', 'accuracy', 'priced_cost_per_operation_usd'),
                                     ('Operations escalated', 'Accuracy (%)', 'Cost per operation (mUSD)'),
                                     (1, 100, 1000)):
        ax.bar([0, 1], [scale*r[key] for r in overall[-2:]], color=list(COLORS[-2:]))
        ax.set(title=title, xticks=[0, 1], xticklabels=['Dynamic', '+ Fallback'])
    axes[0].set_ylim(0, max(1, 1.15*overall[-1]['fallback_operations']))
    axes[1].set_ylim(0, 105)
    save(fig, '08-fallback')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--directory', type=Path, default=HERE / 'live' / 'verified')
    parser.add_argument('--output', type=Path, default=HERE / 'results')
    args = parser.parse_args()
    target = args.output
    target.mkdir(parents=True, exist_ok=True)
    phases, totals = verify(args.directory, HERE / 'live' / 'budget.sqlite')
    (target / 'accounting.json').write_text(json.dumps(totals, indent=2) + '\n')
    rows = phases['heldout']
    counts = Counter(r['strategy'] for r in rows)
    ids_by_arm = [{r['id'] for r in rows if r['strategy'] == arm} for arm in STRATEGIES]
    complete = sorted(set.intersection(*ids_by_arm))
    if not complete:
        raise SystemExit('No complete paired live inputs. Accounting saved; result figures require paired data.')
    arms = {arm: sorted([r for r in rows if r['strategy']==arm and r['id'] in complete],
                        key=lambda r: r['id']) for arm in STRATEGIES}
    overall = [{'strategy': a, **summary(arms[a])} for a in STRATEGIES]
    large = overall[2]
    for row in overall:
        row['cost_reduction'] = (1-row['priced_cost_usd']/large['priced_cost_usd']
                                 if large['priced_cost_usd'] else None)
        row['accuracy_difference_pp'] = 100*(row['accuracy']-large['accuracy'])
    category = [{'strategy': a, 'category': c, **summary(rs)} for a in STRATEGIES for c in CATEGORIES
                if (rs := [r for r in arms[a] if r['category']==c])]
    difficulty = [{'strategy': a, 'difficulty': d, **summary(rs)} for a in STRATEGIES
                  for d in ('easy', 'hard') if (rs := [r for r in arms[a] if r['difficulty']==d])]
    intervals = paired_intervals({arm: [operation(r) for r in arms[arm]] for arm in STRATEGIES})
    table = write_tables(target, overall)
    csv_table(target / 'category.csv', category)
    csv_table(target / 'difficulty.csv', difficulty)
    csv_table(target / 'paired_intervals.csv', intervals)
    csv_table(target / 'model-selection.csv', [
        {'strategy': arm, 'category': category_name, 'selected_tier': tier, 'n': count}
        for arm in STRATEGIES for category_name in CATEGORIES
        for tier, count in Counter(operation(r)['tier'] for r in arms[arm]
                                   if r['category'] == category_name).items()])
    csv_table(target / 'field-metrics.csv', [
        {'strategy': arm, 'category': category_name, 'field': field,
         'n': len(subset), 'accuracy': sum(r['score'].get('fields', {}).get(field, False)
                                          for r in subset) / len(subset)}
        for arm in STRATEGIES for category_name in ('extraction', 'structured')
        for subset in [[r for r in arms[arm] if r['category'] == category_name]] if subset
        for field in sorted({field for r in subset for field in r['score'].get('fields', {})})])
    diagnostics = []
    for arm, records in arms.items():
        extraction = [r for r in records if r['category'] == 'extraction']
        summaries = [r for r in records if r['category'] == 'summarization']
        if extraction and summaries:
            tp = sum(sum(r['score'].get('fields', {}).values()) for r in extraction)
            predicted = sum(len(r['output']) for r in extraction if isinstance(r['output'], dict))
            gold = 4 * len(extraction)
            diagnostics.append({
                'strategy': arm,
                'extraction_micro_precision': tp/predicted if predicted else 0,
                'extraction_micro_recall': tp/gold,
                'extraction_micro_f1': 2*tp/(predicted+gold),
                'summary_mean_fact_coverage': sum(r['score'].get('fact_coverage', 0) for r in summaries)/len(summaries),
                'summary_constraint_rate': sum(r['score'].get('constraint_satisfied', False) for r in summaries)/len(summaries),
            })
    csv_table(target / 'task-diagnostics.csv', diagnostics)
    if len(category) == len(STRATEGIES)*len(CATEGORIES):
        plots(target, overall, category, arms)
    plan = json.loads((args.directory / 'heldout-plan.json').read_text())
    report(target, phases, totals, counts, complete, overall, intervals, table, plan, arms)


def report(target, phases, totals, counts, complete, overall, intervals, table, plan, arms):
    by_arm = {r['strategy']: r for r in overall}
    dynamic, static, fallback, large = (by_arm[name] for name in
                                        ('dynamic', 'static', 'dynamic_fallback', 'fixed_large'))
    def interval(a, b, metric):
        data = next((r for r in intervals if r['arm']==a and r['comparison']==b and r['metric']==metric), None)
        if data is None:
            return 'unavailable'
        factor = 1000 if metric == 'cost' else 1
        precision = 4 if metric == 'cost' else 2
        values = [f'{factor*data[key]:+.{precision}f}' for key in ('difference', 'lower_95', 'upper_95')]
        return f'{values[0]} (95% CI {values[1]} to {values[2]})'
    models = ', '.join(sorted({a['usage']['resolved_model'] for rows in phases.values() for r in rows
                              for a in r['dispatches'] if a['usage'] and a['usage']['resolved_model']}))
    changed = sum(operation(d)['tier'] != operation(s)['tier']
                  for d, s in zip(arms['dynamic'], arms['static']))
    arm_names = dict(zip(STRATEGIES, LABELS))
    route_summary = ', '.join(f"{tier} {count}" for tier, count in
                              sorted(Counter(operation(r)['tier'] for r in arms['dynamic']).items()))
    differences = {c: sum(r['score']['correct'] for r in arms['dynamic'] if r['category'] == c)
                      - sum(r['score']['correct'] for r in arms['fixed_large'] if r['category'] == c)
                   for c in CATEGORIES}
    nonzero = [f'{c} {difference:+d}' for c, difference in differences.items() if difference]
    failures = ', '.join(f"{arm_names[r['strategy']]} {r['failures']}" for r in overall)
    planned = len(plan['operations'])
    completed = sum(counts.values())
    cal = plan['calibration']
    n_cat = Counter(r['category'] for r in arms['fixed_large'])
    costs = totals['new_priced_usd'] + totals['known_prior_smoke_usd']
    lines = [
        '# Task-Aware Model Selection for LLM Operations in Jac',
        '',
        f'The held-out analysis includes **{len(complete)} complete paired inputs** across six categories. '
        f'The runner saved {completed}/{planned} planned held-out operations. '
        f'Dynamic routing cost {dynamic["cost_reduction"]:.1%} less than fixed large at published rates. '
        f'Its observed accuracy was {dynamic["accuracy"]:.1%}, compared with {large["accuracy"]:.1%} for fixed large.',
        '',
        '## Method',
        '',
        f'Each paired input ran with the six arms in seeded, shuffled order at concurrency one. '
        f'Category counts were {", ".join(f"{k} {n}" for k,n in sorted(n_cat.items()))}. '
        f'The prespecified 72-input sample is a pilot-sized evaluation. The six categories use original synthetic templates with typed Jac return values. '
        f'Gold answers are used only by the offline scorer. '
        f'Difficulty varies via sentiment attribution, competing fields, arithmetic transforms, '
        f'distracting notes, arithmetic depth, or graph reachability. The dataset also records input length.',
        '',
        f'The resolved models were {models}. The runner used OpenAI standard Chat Completions and the '
        f'provider’s reported usage, with cached input priced separately. '
        f'The guard reserved the full model context at the uncached rate plus 512 output tokens. '
        f'It priced reconciled usage using standard rates and retained uncertain reservations. '
        f'See [provider bounds](../provider_bounds.md) for the date, rates, and sources.',
        '',
        f'Calibration used separate inputs. The default thresholds scored {cal["default"]["correct"]}/{cal["default"]["n"]} '
        f'at ${cal["default"]["accounted_usd"]:.6f}. The lower thresholds scored '
        f'{cal["lower"]["correct"]}/{cal["lower"]["n"]} at ${cal["lower"]["accounted_usd"]:.6f}. '
        f'The prespecified rule selected most correct, then lowest accounted cost, then variant name. '
        f'The runner froze **{plan["frozen"]}** for the held-out dynamic arms. Static retained its default thresholds.',
        '',
        '## Results',
        '',
        table,
        f'Dynamic minus fixed large accuracy was {interval("dynamic", "fixed_large", "correct")} percentage points. '
        f'The difference in average latency was {interval("dynamic", "fixed_large", "latency")} ms, '
        f'a relative change of {100*(dynamic["mean_ms"]/large["mean_ms"]-1):+.1f}%. '
        f'The difference in priced cost per operation was {interval("dynamic", "fixed_large", "cost")} mUSD.',
        '',
        f'Dynamic and static selected different initial tiers on {changed}/{len(complete)} paired inputs. '
        f'Dynamic minus static accuracy was {interval("dynamic", "static", "correct")} percentage points, '
        f'with a latency difference of {interval("dynamic", "static", "latency")} ms and a priced cost difference '
        f'of {interval("dynamic", "static", "cost")} mUSD per operation. '
        f'Observed accuracy was {dynamic["accuracy"]:.1%} versus {static["accuracy"]:.1%}. '
        f'The dynamic initial model distribution was {route_summary}. The workload provides no evidence that input awareness improved on static routing under these thresholds.',
        '',
        ('Dynamic minus fixed large differences in the number correct by category were '
         + ', '.join(nonzero) + '. The other categories matched.' if nonzero
         else 'Dynamic and fixed large had the same number correct in every category.')
        + f' Execution failures by strategy were {failures}. See the difficulty CSV for the easy and hard subsets.',
        '',
        f'Fallback escalated {fallback["fallback_operations"]}/{fallback["n"]} operations and '
        f'added {fallback["fallback_attempts"]} router attempts. '
        f'Fallback minus dynamic accuracy was {interval("dynamic_fallback", "dynamic", "correct")} percentage points. '
        f'Latency changed by {interval("dynamic_fallback", "dynamic", "latency")} ms and priced cost '
        f'by {interval("dynamic_fallback", "dynamic", "cost")} mUSD per operation. '
        f'The runtime uses structural validation for this workload. Zero escalations leave the cost and accuracy contribution of actual escalation unmeasured. First rejected candidates are unavailable for semantic scoring.',
        '',
        f'Across phases, recorded usage priced at published rates was **${costs:.8f}** including the '
        f'earlier smoke estimate of ${totals["known_prior_smoke_usd"]:.7f}. '
        f'The ledger reconciled ${totals["new_reconciled_usd"]:.6f} in new spend after rounding up per dispatch, '
        f'held ${totals["uncertain_held_usd"]:.6f} for uncertain requests, and reserved '
        f'${totals["prior_headroom_usd"]:.2f} for previous activity including the earlier smoke. '
        f'The ledger recorded {totals["ledger_dispatches"]} new dispatch reservations, of which '
        f'{totals["ledger_reconciled"]} reconciled. Total cap obligation was ${totals["new_reconciled_usd"] + totals["uncertain_held_usd"] + totals["prior_headroom_usd"]:.6f}. Provider invoices were unavailable.',
        '',
        '## Interpretation and limitations',
        '',
        'The complete pairs include failures in the accuracy denominator. Measured token and cost totals '
        'cover dispatches with returned usage. The CSV records any unpriced dispatches separately. '
        'Latency uses router telemetry including attempts and excludes Jac startup, and the table lists '
        'the number of usable latency records by arm in the CSV. Paired percentile bootstrap intervals '
        'resample operation input IDs 10,000 times. They describe variability within this workload. '
        'Category estimates and P95 are less stable than overall averages. The synthetic inputs and single provider '
        'limit generalization. A high accuracy ceiling or low fallback count limits any inference about harder '
        'inputs or validation efficacy. Input-only routing was deferred in favor of the full six-arm comparison.',
        '',
        'See [reproduction instructions](../README.md), [per-category results](category.csv), '
        '[difficulty strata](difficulty.csv), [paired intervals](paired_intervals.csv), and '
        '[dispatch accounting](accounting.json).',
    ]
    (target / 'report.md').write_text('\n'.join(lines) + '\n')


if __name__ == '__main__':
    main()

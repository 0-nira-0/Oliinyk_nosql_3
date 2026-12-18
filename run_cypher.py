"""Виконує .cypher-файл запит за запитом і зберігає результати у текстовий файл.

Використання:
    python run_cypher.py queries/part3.cypher outputs/part3.txt

Запити у файлі розділяються крапкою з комою в кінці рядка.
Коментарі (//) перед запитом друкуються як його заголовок.
"""
import argparse
import os
import sys
import time

from neo4j import GraphDatabase
from neo4j.graph import Node, Path, Relationship

MAX_ROWS = 60  # скільки рядків результату друкувати


def split_statements(text):
    statements, buf = [], []
    for line in text.splitlines():
        buf.append(line)
        if line.rstrip().endswith(';') and not line.strip().startswith('//'):
            stmt = '\n'.join(buf).strip()
            buf = []
            body = [l for l in stmt.splitlines() if l.strip() and not l.strip().startswith('//')]
            if body:
                statements.append(stmt.rstrip(';').rstrip())
    return statements


def fmt(v):
    if isinstance(v, Node):
        props = ', '.join(f'{k}: {fmt(v[k])}' for k in sorted(v.keys()))
        return f"(:{':'.join(sorted(v.labels))} {{{props}}})"
    if isinstance(v, Relationship):
        props = ', '.join(f'{k}: {fmt(v[k])}' for k in sorted(v.keys()))
        return f'[:{v.type} {{{props}}}]'
    if isinstance(v, Path):
        parts = [fmt_short(v.nodes[0])]
        for rel, node in zip(v.relationships, v.nodes[1:]):
            arrow = f'-[:{rel.type} {rel.get("rating", "")}]-'.replace(' ]', ']')
            parts.append(arrow + fmt_short(node))
        return ''.join(parts)
    if isinstance(v, float):
        return f'{v:.4f}'.rstrip('0').rstrip('.') if v == v else 'NaN'
    if isinstance(v, str):
        return v
    if isinstance(v, list):
        return '[' + ', '.join(fmt(x) for x in v) + ']'
    if isinstance(v, dict):
        return '{' + ', '.join(f'{k}: {fmt(x)}' for k, x in v.items()) + '}'
    return 'null' if v is None else str(v)


def fmt_short(node):
    if 'User' in node.labels:
        return f'(User {node["userId"]})'
    if 'Movie' in node.labels:
        return f'(Movie "{node["title"]}")'
    if 'Genre' in node.labels:
        return f'(Genre {node["name"]})'
    return fmt(node)


def table(keys, rows):
    cells = [[fmt(r[k]) for k in keys] for r in rows]
    widths = [max([len(k)] + [len(c[i]) for c in cells]) for i, k in enumerate(keys)]
    line = '+' + '+'.join('-' * (w + 2) for w in widths) + '+'
    out = [line, '| ' + ' | '.join(k.ljust(w) for k, w in zip(keys, widths)) + ' |', line]
    out += ['| ' + ' | '.join(c.ljust(w) for c, w in zip(row, widths)) + ' |' for row in cells]
    out.append(line)
    return '\n'.join(out)


def total_db_hits(plan):
    hits = plan.get('dbHits', 0) if isinstance(plan, dict) else 0
    for child in (plan.get('children', []) if isinstance(plan, dict) else []):
        hits += total_db_hits(child)
    return hits


def plan_ops(plan, depth=0, acc=None):
    acc = [] if acc is None else acc
    acc.append(f"{'  ' * depth}{plan.get('operatorType')}  rows={plan.get('rows')}  dbHits={plan.get('dbHits')}")
    for child in plan.get('children', []):
        plan_ops(child, depth + 1, acc)
    return acc


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('cypher_file')
    ap.add_argument('output_file')
    ap.add_argument('--uri', default=os.getenv('NEO4J_URI', 'bolt://localhost:7687'))
    ap.add_argument('--user', default=os.getenv('NEO4J_USER', 'neo4j'))
    ap.add_argument('--password', default=os.getenv('NEO4J_PASSWORD', 'password123'))
    args = ap.parse_args()

    with open(args.cypher_file, encoding='utf-8') as f:
        statements = split_statements(f.read())

    driver = GraphDatabase.driver(args.uri, auth=(args.user, args.password))
    out = []
    with driver.session(database='neo4j') as session:
        for i, stmt in enumerate(statements, 1):
            out.append(f'=== [{i}/{len(statements)}] ' + '=' * 60)
            out.append(stmt + ';')
            out.append('')
            t0 = time.perf_counter()
            result = session.run(stmt)
            rows = list(result)
            summary = result.consume()
            elapsed = (time.perf_counter() - t0) * 1000
            keys = list(rows[0].keys()) if rows else list(result.keys())
            if keys:
                out.append(table(keys, rows[:MAX_ROWS]))
                shown = min(len(rows), MAX_ROWS)
                out.append(f'рядків: {len(rows)}' + (f' (показано {shown})' if shown < len(rows) else ''))
            counters = {k: v for k, v in vars(summary.counters).items() if v and not k.startswith('_')}
            if counters:
                out.append('зміни: ' + ', '.join(f'{k}={v}' for k, v in sorted(counters.items())))
            if summary.profile:
                out.append(f'PROFILE: total dbHits = {total_db_hits(summary.profile)}')
                out.extend('  ' + op for op in plan_ops(summary.profile))
            out.append(f'час: {elapsed:.0f} ms')
            out.append('')
            print(f'[{i}/{len(statements)}] {elapsed:.0f} ms', file=sys.stderr)
    driver.close()

    with open(args.output_file, 'w', encoding='utf-8') as f:
        f.write('\n'.join(out))


if __name__ == '__main__':
    main()

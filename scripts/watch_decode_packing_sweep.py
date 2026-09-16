#!/usr/bin/env python3
"""Serve an auto-refreshing dashboard for one isolated decode sweep directory.

Reads results.json and short log tails. Writes only live.html/live.md and failure
excerpts inside that run directory; never reads or rewrites historical tables.
"""
import argparse
from collections import Counter, deque
from functools import partial
import gzip
import html
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import threading
import time


def tail(path, size=32768):
    try:
        with path.open('rb') as stream:
            stream.seek(max(0, path.stat().st_size - size))
            return stream.read().decode(errors='replace')
    except FileNotFoundError:
        return ''


def failure_note(case, row):
    excerpt = case / 'failure_excerpt.txt'
    if not excerpt.exists():
        text = tail(case / 'simulation.log') or tail(case / 'pnr.log') or tail(case / 'compile.log')
        chip = re.search(r'Error: chiplet (\d+):', text)
        if chip:
            path = case / f'sim/chip_{chip[1]}.log.gz'
            if path.exists():
                with gzip.open(path, 'rt', errors='replace') as stream:
                    text += '\n' + ''.join(deque(stream, maxlen=40))
            else:
                text += '\n' + tail(case / f'sim/chip_{chip[1]}.log', 16384)
        excerpt.write_text(text)
    text = excerpt.read_text()
    error = re.search(r'^ERROR: (.+)', text, re.M)
    return error[1] if error else row.get('error', 'See logs')


def snapshot(root):
    manifest = json.loads((root / 'manifest.json').read_text())
    try:
        results = json.loads((root / 'results.json').read_text())
    except FileNotFoundError:
        results = {}
    rows = []
    for scale in manifest['scales']:
        for chunk in [None] + manifest['chunks']:
            key = f's{scale}_' + (f'c{chunk}' if chunk else 'naive')
            case = root / key
            row = dict(results.get(key, {}), case=key, scale=scale,
                       config=f'C={chunk}' if chunk else 'Naive', note='')
            status = row.get('status', 'PENDING')
            if status.endswith('FAIL'):
                row['note'] = failure_note(case, row)
                status = 'FAIL'
            elif status == 'COMPILING':
                status = 'ENCODING' if (case / 'encode.log').exists() else 'COMPILING'
            elif status == 'SIMULATING':
                status = 'RUNNING' if (case / 'simulation.log').exists() else 'QUEUED'
                report = case / 'sim/report.json'
                if report.exists():
                    row['cycles'] = json.loads(report.read_text())['execution_cycles']
                    status = 'COLLECTING'
                else:
                    cc = re.findall(r'\[CC:\s*(\d+)\]|\[OC_CREDIT\] cc=(\d+)', tail(case / 'sim/chip_0.log'))
                    row['progress'] = max((int(a or b) for a, b in cc), default=0)
            row['display_status'] = status
            rows.append(row)
    return manifest, rows


def write_views(root):
    manifest, rows = snapshot(root)
    counts = Counter(r['display_status'] for r in rows)
    stamp = time.strftime('%Y-%m-%d %H:%M:%S %Z')
    esc = html.escape
    def number(value, decimals=0):
        return '—' if value is None else f'{value:,.{decimals}f}'
    def links(row):
        case = root / row['case']
        candidates = [('Result', 'result.json'), ('Simulation', 'simulation.log'),
                      ('Failure', 'failure_excerpt.txt'), ('PnR', 'pnr.log'),
                      ('Config', 'hwsim/graph/PackedConfigs.bsv')]
        return ' · '.join(f'<a href="{esc(row["case"] + "/" + path)}">{label}</a>'
                          for label, path in candidates if (case / path).exists())
    matrix = []
    for scale in manifest['scales']:
        cells = []
        for row in (r for r in rows if r['scale'] == scale):
            status = row['display_status']
            cycles = number(row.get('cycles'))
            if row.get('cycles') is None and row.get('progress'):
                cycles = 'at ' + number(row['progress'])
            cells.append(f'<td class="{status.lower()}"><a href="#{row["case"]}"><b>{cycles}</b><small>{status}</small></a></td>')
        matrix.append(f'<tr><th>Scale {scale}</th>{"".join(cells)}</tr>')
    details, markdown = [], [f'# Live decode sweep — {stamp}', '',
        f'Batch {manifest["batch"]}; default seed 42; 4×4 chiplets; every first attempt retained.', '',
        '| Scale | Config | Status | Cycles / live progress | KV tiles | Cycles/tile | Reads/tile | Read util* | Stall |',
        '|---:|---|---|---:|---:|---:|---:|---:|---:|']
    for row in rows:
        status = row['display_status']
        cycles = number(row.get('cycles'))
        if row.get('cycles') is None and row.get('progress'):
            cycles = 'at ' + number(row['progress'])
        values = [str(row['scale']), row['config'], status, cycles,
                  number(row.get('tiles_walked')), number(row.get('cycles_per_tile'), 2),
                  number(row.get('reads_per_tile'), 2), number(row.get('read_util_percent'), 2),
                  number(row.get('read_stall_percent'), 2)]
        markdown.append('| ' + ' | '.join(values) + ' |')
        cells = ''.join(f'<td>{esc(v)}</td>' for v in values)
        note = f'<div class="note">{esc(row["note"])}</div>' if row['note'] else ''
        details.append(f'<tr id="{row["case"]}" class="{status.lower()}">{cells}<td>{links(row)}{note}</td></tr>')
    summary = f'{counts["PASS"]} passed · {counts["FAIL"]} failed · {counts["RUNNING"]} running · {counts["QUEUED"]} queued · {counts["COMPILING"] + counts["ENCODING"]} preparing'
    body = f'''<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1"><meta http-equiv="refresh" content="5">
<title>Live decode packing sweep</title><style>
:root{{color-scheme:light}}body{{font:15px system-ui,sans-serif;background:#f5f7fa;color:#182332;margin:32px auto;padding:0 24px;max-width:1450px}}
h1{{font-size:28px;margin-bottom:8px}}p{{line-height:1.5}}.muted{{color:#536376}}.summary{{font-size:18px;font-weight:600;padding:18px;background:white;border:1px solid #dbe2eb;border-radius:10px}}
.scroll{{overflow-x:auto}}table{{width:100%;border-collapse:collapse;background:white;margin:20px 0;font-variant-numeric:tabular-nums}}th,td{{padding:12px;border:1px solid #dbe2eb;text-align:right;white-space:nowrap}}th{{background:#eaf0f7}}th:first-child,td:nth-child(2),td:last-child{{text-align:left}}td:last-child{{white-space:normal;min-width:180px}}a{{color:#225c9b}}small{{display:block;font-size:11px;margin-top:5px}}.pass{{background:#ecf8ee}}.fail{{background:#ffeded}}.running,.collecting{{background:#eaf3ff}}.queued,.pending{{color:#65758b}}.note{{font-size:12px;color:#a02020;margin-top:7px}}.matrix td{{text-align:center;min-width:115px}}.matrix a{{text-decoration:none;color:inherit}}.matrix b{{font-size:21px}}
</style><h1>Decode packing sweep</h1><p class="muted">Batch {manifest['batch']} · scales 1/2/4 · compiler defaults · frozen 4×4 GRID_N=1 hardware<br>Updated {esc(stamp)} · refreshes every 5 seconds</p>
<div class="summary">{summary}</div><div class="scroll"><table class="matrix"><thead><tr><th></th><th>Naive</th><th>C=1</th><th>C=2</th><th>C=4</th><th>C=8</th><th>C=16</th></tr></thead><tbody>{''.join(matrix)}</tbody></table></div>
<p>Completed counts are <b>execution cycles</b>. “At” counts are live simulator progress, not completed measurements. Queued cases have compiled but have not started simulation.</p>
<div class="scroll"><table><thead><tr><th>Scale</th><th>Config</th><th>Status</th><th>Cycles / progress</th><th>KV tiles</th><th>Cycles/tile</th><th>Reads/tile</th><th>Read util %*</th><th>Stall %</th><th>Artifacts / failure</th></tr></thead><tbody>{''.join(details)}</tbody></table></div>
<p class="muted">*Read utilization uses all 16 modeled credit pools (32 grants/cycle), not a single chip-wide HBM budget; see issue #49. Hardware checks use mocked tensor payloads. Every first-attempt failure remains visible. Historical results are untouched.</p>
<p><a href="results.json">Results JSON</a> · <a href="results.md">Results Markdown</a> · <a href="manifest.json">Provenance</a></p></html>'''
    for name, content in [('live.html', body), ('live.md', '\n'.join(markdown) + '\n')]:
        temporary = root / (name + '.tmp')
        temporary.write_text(content)
        temporary.replace(root / name)
    return summary


class Handler(SimpleHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def end_headers(self):
        self.send_header('Cache-Control', 'no-store')
        super().end_headers()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('run_dir', type=Path)
    parser.add_argument('--port', type=int, default=8766)
    parser.add_argument('--once', action='store_true')
    args = parser.parse_args()
    root = args.run_dir.resolve()
    print(write_views(root), flush=True)
    if args.once:
        return
    server = ThreadingHTTPServer(('127.0.0.1', args.port), partial(Handler, directory=str(root)))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    print(f'Live table: http://127.0.0.1:{server.server_port}/live.html', flush=True)
    try:
        while True:
            time.sleep(5)
            write_views(root)
    except KeyboardInterrupt:
        server.shutdown()


if __name__ == '__main__':
    main()

#!/usr/bin/env python3
"""Analyze IC_STATS backpressure chains from simulation output.

Parses interconnect statistics, traces backpressure chains through the mesh,
and generates an HTML visualization report with heatmaps and time series.

Usage:
    python3 analyze_backpressure.py <sim_output.txt> [-o report.html] [--text] [--snapshot CC]
"""

import argparse
import re
import sys
from collections import defaultdict

# Port 0=North, 1=South, 2=West, 3=East.
# Adjust these if your architecture uses a different mapping.
PORT_NAME = {0: 'N', 1: 'S', 2: 'W', 3: 'E'}
PORT_DELTA = {0: (0, -1), 1: (0, 1), 2: (-1, 0), 3: (1, 0)}
PORT_OPPOSITE = {0: 1, 1: 0, 2: 3, 3: 2}

_RE_IC = re.compile(r'\[IC_STATS\s+CC:(\d+)\]\s+(.*)')
_RE_KV = re.compile(r'([A-Za-z_]\w*):(\d+)')


def _parse_kv(text):
    return {m.group(1): int(m.group(2)) for m in _RE_KV.finditer(text)}


# ── Parsing ────────────────────────────────────────────────────────────────

def parse_file(path):
    output = {}
    inp = {}
    link = {}
    router = {}
    snapshots = set()
    max_x = max_y = max_p = 0
    has_cs = has_rtr = False

    with open(path) as f:
        for line in f:
            m = _RE_IC.search(line)
            if not m:
                continue
            cc = int(m.group(1))
            rest = m.group(2).strip()
            snapshots.add(cc)
            tok = rest.split()
            kind = tok[0]

            try:
                if kind == 'OUTPUT':
                    x, y, p = int(tok[1]), int(tok[2]), int(tok[3])
                    kv = _parse_kv(rest)
                    output[(cc, x, y, p)] = {
                        'starved': kv.get('STARVED', 0),
                        'delivered': kv.get('DELIVERED', 0),
                        'cons_stall': kv.get('CONS_STALL', 0),
                        'cred_stall': kv.get('CRED_STALL', 0),
                    }
                    if 'CONS_STALL' in kv:
                        has_cs = True
                    max_x = max(max_x, x)
                    max_y = max(max_y, y)
                    max_p = max(max_p, p)

                elif kind == 'INPUT':
                    x, y, p = int(tok[1]), int(tok[2]), int(tok[3])
                    kv = _parse_kv(rest)
                    inp[(cc, x, y, p)] = {'blocked': kv.get('BLOCKED', 0)}
                    max_x = max(max_x, x)
                    max_y = max(max_y, y)
                    max_p = max(max_p, p)

                elif kind == 'LINK':
                    x, y = int(tok[1]), int(tok[2])
                    link[(cc, x, y)] = _parse_kv(rest)
                    max_x = max(max_x, x)
                    max_y = max(max_y, y)

                elif kind == 'ROUTER':
                    x, y = int(tok[1]), int(tok[2])
                    has_rtr = True
                    tail = ' '.join(tok[3:])
                    if 'CONTENTION' in tail:
                        dp, cp = tail.split('CONTENTION', 1)
                    else:
                        dp, cp = tail, ''
                    router[(cc, x, y)] = {
                        'demand': _parse_kv(dp),
                        'contention': _parse_kv(cp),
                    }
                    max_x = max(max_x, x)
                    max_y = max(max_y, y)
            except (IndexError, ValueError):
                continue

    ss = sorted(snapshots)
    window = (ss[1] - ss[0]) if len(ss) >= 2 else 256

    return {
        'output': output, 'input': inp, 'link': link, 'router': router,
        'snapshots': ss,
        'grid_w': max_x + 1, 'grid_h': max_y + 1, 'num_ports': max_p + 1,
        'has_cons_stall': has_cs, 'has_router': has_rtr, 'window': window,
    }


# ── Chain Tracing ──────────────────────────────────────────────────────────

def trace_chains(data, cc, threshold_frac=0.1):
    out, inp = data['output'], data['input']
    window = data['window']
    threshold = max(1, int(window * threshold_frac))
    has_cs = data['has_cons_stall']
    np = data['num_ports']

    entries = []
    if has_cs:
        for (c, x, y, p), s in out.items():
            if c == cc and s['cons_stall'] > threshold:
                entries.append((x, y, p, s['cons_stall']))
    else:
        # Old format: high DELIVERED on output + high BLOCKED on an input at same node
        for (c, x, y, p), s in out.items():
            if c != cc or s['delivered'] <= threshold:
                continue
            for pp in range(np):
                if (cc, x, y, pp) in inp and inp[(cc, x, y, pp)]['blocked'] > threshold:
                    entries.append((x, y, p, s['delivered']))
                    break

    entries.sort(key=lambda e: -e[3])
    seen = set()
    chains = []
    for ex, ey, ep, _ in entries:
        if (ex, ey) in seen:
            continue
        seen.add((ex, ey))
        ch = _trace_one(data, cc, ex, ey, ep, threshold)
        if ch and len(ch) > 1:
            chains.append(ch)
    return chains


def _trace_one(data, cc, sx, sy, sp, threshold):
    out, inp = data['output'], data['input']
    gw, gh, np = data['grid_w'], data['grid_h'], data['num_ports']

    chain = []
    visited = set()
    x, y = sx, sy

    chain.append({
        'type': 'ENTRY', 'x': x, 'y': y, 'port': sp,
        'stats': out.get((cc, x, y, sp), {}),
    })

    for _ in range(gw + gh + 4):
        if (x, y) in visited:
            chain.append({'type': 'CYCLE', 'x': x, 'y': y})
            break
        visited.add((x, y))

        blocked = [
            (pp, inp[(cc, x, y, pp)]['blocked'])
            for pp in range(min(np, 4))
            if (cc, x, y, pp) in inp and inp[(cc, x, y, pp)]['blocked'] > threshold
        ]

        if blocked:
            blocked.sort(key=lambda b: -b[1])
            bp, bcnt = blocked[0]
            chain.append({
                'type': 'OUTPUT_BLOCKED', 'x': x, 'y': y,
                'input_port': bp, 'blocked': bcnt,
                'other_blocked': blocked[1:],
            })

            if bp not in PORT_DELTA:
                break
            dx, dy = PORT_DELTA[bp]
            nx, ny = x + dx, y + dy
            if not (0 <= nx < gw and 0 <= ny < gh):
                chain.append({'type': 'EDGE', 'x': nx, 'y': ny})
                break

            src_p = PORT_OPPOSITE[bp]
            chain.append({
                'type': 'FOLLOW', 'to': (nx, ny, src_p),
                'stats': out.get((cc, nx, ny, src_p), {}),
            })
            x, y = nx, ny
        else:
            starved = [
                (pp, out[(cc, x, y, pp)]['starved'])
                for pp in range(np)
                if (cc, x, y, pp) in out and out[(cc, x, y, pp)].get('starved', 0) > threshold
            ]
            if starved:
                chain.append({
                    'type': 'ROOT_CAUSE', 'cause': 'SYNC_WAIT',
                    'x': x, 'y': y, 'starved_ports': starved,
                })
            else:
                chain.append({
                    'type': 'ROOT_CAUSE', 'cause': 'COMPUTE_LIMITED',
                    'x': x, 'y': y,
                })
            break

    return chain


def format_chain_text(chain):
    lines = []
    for s in chain:
        t = s['type']
        if t == 'ENTRY':
            st = s.get('stats', {})
            pn = PORT_NAME.get(s['port'], str(s['port']))
            lines.append(
                f"  ENTRY: ({s['x']},{s['y']}) port {pn}  "
                f"CONS_STALL={st.get('cons_stall', 0)} DELIVERED={st.get('delivered', 0)}")
        elif t == 'OUTPUT_BLOCKED':
            pn = PORT_NAME.get(s['input_port'], str(s['input_port']))
            extra = ''
            for op, ov in s.get('other_blocked', []):
                extra += f" +port {PORT_NAME.get(op, str(op))}={ov}"
            lines.append(
                f"    -> ({s['x']},{s['y']}) CU OUTPUT_BLOCKED  "
                f"input port {pn} BLOCKED={s['blocked']}{extra}")
        elif t == 'FOLLOW':
            nx, ny, np_ = s['to']
            pn = PORT_NAME.get(np_, str(np_))
            st = s.get('stats', {})
            lines.append(
                f"    -> follow to ({nx},{ny}) port {pn}  "
                f"CONS_STALL={st.get('cons_stall', 0)} DELIVERED={st.get('delivered', 0)}")
        elif t == 'ROOT_CAUSE':
            if s['cause'] == 'SYNC_WAIT':
                sp = ', '.join(
                    f"port {PORT_NAME.get(p, str(p))} STARVED={v}"
                    for p, v in s.get('starved_ports', []))
                lines.append(f"  ROOT_CAUSE: SYNC_WAIT at ({s['x']},{s['y']}) -- {sp}")
            else:
                lines.append(f"  ROOT_CAUSE: COMPUTE_LIMITED at ({s['x']},{s['y']})")
        elif t == 'CYCLE':
            lines.append(f"  CYCLE detected at ({s['x']},{s['y']})")
        elif t == 'EDGE':
            lines.append(f"  Hit EDGE of grid at ({s['x']},{s['y']})")
    return '\n'.join(lines)


# ── SVG / HTML Visualization ──────────────────────────────────────────────

def _color(frac):
    """Map [0..1] -> color string.  0 = light gray, 1 = red."""
    frac = max(0.0, min(1.0, frac))
    if frac == 0:
        return '#f0f0f0'
    if frac <= 0.5:
        t = frac * 2
        r = int(180 + 75 * t)
        g = int(220 - 20 * t)
        b = int(180 - 120 * t)
    else:
        t = (frac - 0.5) * 2
        r = 255
        g = int(200 - 140 * t)
        b = int(60 - 20 * t)
    return f'#{max(0, min(255, r)):02x}{max(0, min(255, g)):02x}{max(0, min(255, b)):02x}'


def _svg_heatmap(data, cc, metric_fn, title, gw, gh, nports):
    """SVG heatmap where each grid cell has 4 triangles (one per port direction)."""
    cell = 56
    half = cell // 2
    ml, mt = 50, 40
    w = ml + gw * cell + 20
    h = mt + gh * cell + 40

    mx = 0
    for gy in range(gh):
        for gx in range(gw):
            for p in range(min(nports, 4)):
                v = metric_fn(cc, gx, gy, p)
                if v > mx:
                    mx = v
    if mx == 0:
        mx = 1

    s = []
    s.append(f'<svg width="{w}" height="{h}" style="font-family:sans-serif;font-size:10px">\n')
    s.append(f'<text x="{w // 2}" y="18" text-anchor="middle" font-size="13" '
             f'font-weight="bold">{title}</text>\n')

    for gy in range(gh):
        py = mt + gy * cell
        s.append(f'<text x="{ml - 6}" y="{py + half + 4}" text-anchor="end" '
                 f'font-size="9">{gy}</text>\n')
        for gx in range(gw):
            px = ml + gx * cell
            if gy == 0:
                s.append(f'<text x="{px + half}" y="{mt - 8}" text-anchor="middle" '
                         f'font-size="9">{gx}</text>\n')
            cx, cy = px + half, py + half

            tris = [
                (0, f'{px},{py} {px + cell},{py} {cx},{cy}'),
                (1, f'{px},{py + cell} {px + cell},{py + cell} {cx},{cy}'),
                (2, f'{px},{py} {px},{py + cell} {cx},{cy}'),
                (3, f'{px + cell},{py} {px + cell},{py + cell} {cx},{cy}'),
            ]
            for port, pts in tris:
                if port >= nports:
                    continue
                v = metric_fn(cc, gx, gy, port)
                col = _color(v / mx)
                pn = PORT_NAME.get(port, str(port))
                tip = f'({gx},{gy}) {pn}: {v}'
                s.append(f'<polygon points="{pts}" fill="{col}" stroke="#aaa" '
                         f'stroke-width="0.4" data-tip="{tip}" '
                         f'onmouseover="showTip(evt)" onmouseout="hideTip()"/>\n')

            s.append(f'<rect x="{px}" y="{py}" width="{cell}" height="{cell}" '
                     f'fill="none" stroke="#999" stroke-width="0.5"/>\n')

    ly = mt + gh * cell + 6
    for i in range(20):
        col = _color(i / 19)
        s.append(f'<rect x="{ml + i * 12}" y="{ly}" width="12" height="10" fill="{col}"/>\n')
    s.append(f'<text x="{ml}" y="{ly + 22}" font-size="9">0</text>\n')
    s.append(f'<text x="{ml + 238}" y="{ly + 22}" font-size="9" '
             f'text-anchor="end">{mx}</text>\n')
    s.append('</svg>\n')
    return ''.join(s)


def _svg_timeseries(data, x, y, port, metrics_spec, w=720, h=190):
    snaps = data['snapshots']
    if len(snaps) < 2:
        return ''
    pn = PORT_NAME.get(port, str(port))
    title = f'({x},{y}) port {pn}'
    ml, mr, mt, mb = 60, 140, 28, 28
    pw, ph = w - ml - mr, h - mt - mb

    series = {}
    mx = 1
    for mname, src, key in metrics_spec:
        vals = []
        for cc in snaps:
            d = src.get((cc, x, y, port), {})
            v = d.get(key, 0) if d else 0
            vals.append(v)
            if v > mx:
                mx = v
        series[mname] = vals

    colors = {
        'BLOCKED': '#e53935', 'STARVED': '#ff9800', 'DELIVERED': '#43a047',
        'CONS_STALL': '#8e24aa', 'CRED_STALL': '#1e88e5',
    }
    n = len(snaps)

    s = []
    s.append(f'<svg width="{w}" height="{h}" style="font-family:sans-serif;font-size:10px">\n')
    s.append(f'<text x="{w // 2}" y="16" text-anchor="middle" font-size="12" '
             f'font-weight="bold">{title}</text>\n')
    s.append(f'<line x1="{ml}" y1="{mt}" x2="{ml}" y2="{mt + ph}" stroke="#ccc"/>\n')
    s.append(f'<line x1="{ml}" y1="{mt + ph}" x2="{ml + pw}" y2="{mt + ph}" stroke="#ccc"/>\n')

    for i in range(5):
        yv = mx * (4 - i) / 4
        yp = mt + ph * i / 4
        s.append(f'<text x="{ml - 4}" y="{yp + 3}" text-anchor="end" '
                 f'font-size="8">{int(yv)}</text>\n')
        s.append(f'<line x1="{ml}" y1="{yp:.0f}" x2="{ml + pw}" y2="{yp:.0f}" '
                 f'stroke="#f0f0f0"/>\n')

    step = max(1, n // 6)
    for i in range(0, n, step):
        xp = ml + pw * i / max(1, n - 1)
        s.append(f'<text x="{xp:.0f}" y="{mt + ph + 14}" text-anchor="middle" '
                 f'font-size="8">{snaps[i]}</text>\n')

    ly = mt + 2
    for mname, vals in series.items():
        col = colors.get(mname, '#333')
        pts = ' '.join(
            f'{ml + pw * i / max(1, n - 1):.1f},{mt + ph * (1 - v / mx):.1f}'
            for i, v in enumerate(vals))
        s.append(f'<polyline points="{pts}" fill="none" stroke="{col}" '
                 f'stroke-width="1.5"/>\n')
        s.append(f'<rect x="{ml + pw + 10}" y="{ly - 6}" width="8" height="8" '
                 f'fill="{col}"/>\n')
        s.append(f'<text x="{ml + pw + 22}" y="{ly + 1}" font-size="9">{mname}</text>\n')
        ly += 15

    s.append('</svg>\n')
    return ''.join(s)


def generate_html(data, chains, cc):
    gw, gh, np = data['grid_w'], data['grid_h'], data['num_ports']
    out, inp = data['output'], data['input']

    def blocked_fn(c, x, y, p):
        return inp.get((c, x, y, p), {}).get('blocked', 0)

    def starved_fn(c, x, y, p):
        return out.get((c, x, y, p), {}).get('starved', 0)

    def delivered_fn(c, x, y, p):
        return out.get((c, x, y, p), {}).get('delivered', 0)

    def cons_fn(c, x, y, p):
        return out.get((c, x, y, p), {}).get('cons_stall', 0)

    def link_fn(c, x, y, p):
        d = data['link'].get((c, x, y), {})
        return d.get({0: 'U', 1: 'D', 2: 'L', 3: 'R'}.get(p, ''), 0)

    hm_blocked = _svg_heatmap(data, cc, blocked_fn, f'BLOCKED (CC:{cc})', gw, gh, np)
    hm_starved = _svg_heatmap(data, cc, starved_fn, f'STARVED (CC:{cc})', gw, gh, np)
    hm_delivered = _svg_heatmap(data, cc, delivered_fn, f'DELIVERED (CC:{cc})', gw, gh, np)
    hm_link = _svg_heatmap(data, cc, link_fn, f'Link Utilization (CC:{cc})', gw, gh, min(np, 4))
    hm_cons = ''
    if data['has_cons_stall']:
        hm_cons = _svg_heatmap(data, cc, cons_fn, f'CONS_STALL (CC:{cc})', gw, gh, np)

    # Chain summary section
    ch_html = ''
    if chains:
        ch_html = '<div class="sec"><h2>Backpressure Chains</h2>\n'
        for i, ch in enumerate(chains):
            ch_html += (f'<div class="chain"><b>Chain {i + 1}</b>'
                        f'<pre>{format_chain_text(ch)}</pre></div>\n')
        ch_html += '</div>\n'
    else:
        ch_html = ('<div class="sec"><h2>Backpressure Chains</h2>'
                   '<p>No significant backpressure chains found at this snapshot.</p></div>\n')

    # Aggregate stats for the snapshot
    total_blocked = sum(
        inp.get((cc, x, y, p), {}).get('blocked', 0)
        for x in range(gw) for y in range(gh) for p in range(np))
    total_delivered = sum(
        out.get((cc, x, y, p), {}).get('delivered', 0)
        for x in range(gw) for y in range(gh) for p in range(np))
    total_starved = sum(
        out.get((cc, x, y, p), {}).get('starved', 0)
        for x in range(gw) for y in range(gh) for p in range(np))
    total_cs = sum(
        out.get((cc, x, y, p), {}).get('cons_stall', 0)
        for x in range(gw) for y in range(gh) for p in range(np))

    stats_row = (f'<p class="meta">Snapshot totals &mdash; '
                 f'BLOCKED: {total_blocked:,} &bull; '
                 f'STARVED: {total_starved:,} &bull; '
                 f'DELIVERED: {total_delivered:,}')
    if data['has_cons_stall']:
        stats_row += f' &bull; CONS_STALL: {total_cs:,}'
    stats_row += '</p>\n'

    # Time series for top-N most blocked/stalled ports
    scores = defaultdict(float)
    for (c, x, y, p), s in inp.items():
        scores[(x, y, p)] += s.get('blocked', 0)
    for (c, x, y, p), s in out.items():
        scores[(x, y, p)] += s.get('cons_stall', 0)
    top = sorted(scores, key=lambda k: -scores[k])[:10]

    ts_html = ''
    if top and len(data['snapshots']) > 1:
        ms = [
            ('BLOCKED', inp, 'blocked'),
            ('STARVED', out, 'starved'),
            ('DELIVERED', out, 'delivered'),
        ]
        if data['has_cons_stall']:
            ms.append(('CONS_STALL', out, 'cons_stall'))
        ts_html = '<div class="sec"><h2>Time Series &mdash; Top Blocked/Stalled Ports</h2>\n'
        for tx, ty, tp in top:
            ts_html += _svg_timeseries(data, tx, ty, tp, ms) + '\n'
        ts_html += '</div>\n'

    return f'''<!DOCTYPE html>
<html><head><meta charset="utf-8">
<title>Backpressure Analysis CC:{cc}</title>
<style>
body{{font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif;
  margin:0;padding:20px;background:#fafafa;color:#333}}
h1{{border-bottom:2px solid #1976d2;padding-bottom:8px}}
h2{{color:#1976d2;margin-top:28px}}
.sec{{background:#fff;border-radius:8px;padding:20px;margin:16px 0;
  box-shadow:0 1px 3px rgba(0,0,0,.1)}}
.chain{{background:#f8f8f8;border-left:4px solid #e53935;
  padding:10px 14px;margin:8px 0;border-radius:0 4px 4px 0}}
.chain pre{{margin:4px 0;white-space:pre-wrap;font-size:13px;line-height:1.5}}
.hm{{display:flex;flex-wrap:wrap;gap:20px;justify-content:center}}
.hm svg{{background:#fff;border-radius:4px}}
.meta{{color:#666;font-size:13px}}
#tt{{position:fixed;background:#333;color:#fff;padding:5px 10px;border-radius:4px;
  font-size:12px;pointer-events:none;display:none;z-index:999;
  max-width:300px;white-space:nowrap}}
</style></head><body>
<h1>Backpressure Analysis Report</h1>
<p class="meta">Grid: {gw}&times;{gh} &bull; Ports/node: {np} &bull;
Snapshot: CC {cc} &bull; Window: {data['window']} cycles &bull;
Total snapshots: {len(data['snapshots'])} &bull;
CONS_STALL: {"available" if data['has_cons_stall'] else "not available (old format)"}
</p>
{stats_row}
{ch_html}
<div class="sec">
<h2>Heatmaps (CC:{cc})</h2>
<p class="meta">Each cell is divided into 4 triangles: N (top), S (bottom), W (left), E (right).
Hover for exact values.</p>
<div class="hm">
{hm_blocked}
{hm_starved}
{hm_delivered}
{hm_cons}
{hm_link}
</div></div>
{ts_html}
<div id="tt"></div>
<script>
function showTip(e){{
  var t=document.getElementById('tt');
  t.textContent=e.target.getAttribute('data-tip');
  t.style.left=(e.clientX+14)+'px';
  t.style.top=(e.clientY+14)+'px';
  t.style.display='block';
}}
function hideTip(){{document.getElementById('tt').style.display='none';}}
</script></body></html>'''


# ── Main ───────────────────────────────────────────────────────────────────

def main():
    ap = argparse.ArgumentParser(
        description='Analyze IC_STATS backpressure chains from simulation output.')
    ap.add_argument('input', help='Simulation output file containing IC_STATS lines')
    ap.add_argument('-o', '--output', default='backpressure_report.html',
                    help='Output HTML file (default: backpressure_report.html)')
    ap.add_argument('--text', action='store_true',
                    help='Print text chain summary to stdout and exit (no HTML)')
    ap.add_argument('--snapshot', type=int, default=None,
                    help='Analyze a specific CC snapshot (default: last available)')
    ap.add_argument('--threshold', type=float, default=0.1,
                    help='Fraction of dump window for "high" threshold (default: 0.1 = 10%%)')
    args = ap.parse_args()

    print(f'Parsing {args.input} ...', file=sys.stderr)
    data = parse_file(args.input)

    if not data['snapshots']:
        print('ERROR: No IC_STATS lines found in input file.', file=sys.stderr)
        sys.exit(1)

    cc = args.snapshot if args.snapshot is not None else data['snapshots'][-1]
    if cc not in set(data['snapshots']):
        closest = min(data['snapshots'], key=lambda s: abs(s - cc))
        print(f'WARNING: CC {cc} not found in data; using closest CC {closest}.',
              file=sys.stderr)
        cc = closest

    print(f'Grid {data["grid_w"]}x{data["grid_h"]}  Ports {data["num_ports"]}  '
          f'Window {data["window"]}  Snapshots {len(data["snapshots"])}',
          file=sys.stderr)
    print(f'Tracing backpressure chains at CC:{cc} (threshold {args.threshold:.0%} '
          f'of window = {max(1, int(data["window"] * args.threshold))} cycles) ...',
          file=sys.stderr)

    chains = trace_chains(data, cc, args.threshold)

    if args.text:
        print(f'\n=== Backpressure Chains (CC:{cc}) ===')
        if chains:
            for i, ch in enumerate(chains):
                print(f'\nChain {i + 1}:')
                print(format_chain_text(ch))
        else:
            print('No significant backpressure chains found.')
        return

    html = generate_html(data, chains, cc)
    with open(args.output, 'w') as f:
        f.write(html)
    print(f'Wrote {args.output}  ({len(html):,} bytes)', file=sys.stderr)


if __name__ == '__main__':
    main()

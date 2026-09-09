"""Render compiler placement JSON as an HTML viewer and standalone SVG.

Open the SVG directly in a browser for controls. Image previews show the first
phase's final placement. No HTML wrapper or external assets are required.
"""
import argparse
import html
import json
import re
import textwrap
from pathlib import Path


COLORS = {'IO': '#bfdbfe', 'PMU': '#fef08a', 'MMU': '#ddd6fe',
          'PM': '#fef08a', 'MM': '#ddd6fe',
          'CU': '#fed7aa', 'MU': '#bbf7d0', 'Reserved': '#e5e7eb'}


def esc(value):
    return html.escape(str(value), quote=True)


def annotate_groups(phases, packed_path):
    """Read the actual emitted SID, location and active slots (not target SIDs)."""
    if not packed_path.exists():
        return
    configs = {}
    for match in re.finditer(r'^\w+\s+config_(\d+)\s*=.*?^\s*};',
                             packed_path.read_text(), re.M | re.S):
        body = match.group()
        sid = re.search(r'^\s*id:\s*StreamID\{\s*id:\s*(\d+)', body, re.M)
        loc = re.search(r'placement:.*?x:\s*fromInteger\((\d+)\),\s*y:\s*fromInteger\((\d+)\)', body)
        if not sid or not loc:
            continue
        contents, details = [], []
        for line in body.splitlines():
            slot = re.match(r'\s*(\w+):\s*tagged Valid\s*\(tagged Tag_(\w+)', line)
            if slot and slot[1] not in ('targets', 'placement'):
                opcode = re.search(r'\bopc:\s*(\w+)', line)
                contents.append(f'{slot[1]}: {slot[2]}' + (f' ({opcode[1]})' if opcode else ''))
                details.append(line.strip())
        configs[int(match[1])] = dict(sid=int(sid[1]), col=int(loc[1]), row=int(loc[2]),
                                      contents=contents, details='\n'.join(details))
    for _, data in phases:
        final = {g['id']: g for g in data['final']['groups']}
        for state in ('initial', 'final'):
            for group in data[state]['groups']:
                location = final[group['id']]
                gid = group.get('global_id')
                candidates = [(i, c) for i, c in configs.items()
                              if (c['row'], c['col']) == (location['row'], location['col'])
                              and (gid is None or i == gid)]
                # Older single-phase exports can be identified by unique location.
                if len(candidates) == 1:
                    gid, config = candidates[0]
                    group.update(global_id=gid, sid=config['sid'], contents=config['contents'],
                                 details=config['details'])


def group_lines(group, state):
    gid = group.get('global_id', group['id'])
    sid = group.get('sid', '?')
    lines = [f'g{gid} · sid: {sid}' + (' (final)' if state == 'initial' else '')]
    if group.get('owner'):
        owner = group['owner']
        lines.append(f'd{owner["domain"]}/s{owner["shard"]}')
    for content in group.get('contents', []):
        lines.extend(textwrap.wrap(content, width=32))
    return lines


def render_placements(phases, destination):
    if not phases:
        raise ValueError('no placement phases found')
    max_lines = 1
    for _, data in phases:
        for state in ('initial', 'final'):
            sizes = {}
            for g in data[state]['groups']:
                key = g['row'], g['col']
                sizes[key] = sizes.get(key, 0) + len(group_lines(g, state)) + 1
            max_lines = max(max_lines, max(sizes.values(), default=1))
    cell_w, cell_h, left, top = 250, max(120, 50 + 16 * max_lines), 35, 145
    width = max(900, max(p['cols'] for _, p in phases) * cell_w + 2 * left)
    height = max(p['rows'] for _, p in phases) * cell_h + top + 65
    parts = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {width} {height}" '
             'tabindex="0" role="img" aria-label="Chiplet placement by phase">',
             '<title>Placement — phase and annealing comparison</title>',
             '<style>text{font-family:Arial,sans-serif;fill:#172033;font-size:12px}'
             '.button{cursor:pointer}.button:hover rect{fill:#dbeafe}'
             '.route{stroke:#64748b;stroke-width:1.5;opacity:.3;fill:none}'
             '.cross{stroke:#dc2626;stroke-width:2;opacity:.6}'
             '.boundary{fill:none;stroke:#0f172a;stroke-width:3;stroke-dasharray:9 5;pointer-events:none}'
             '</style>',
             f'<rect width="{width}" height="{height}" fill="white"/>',
             '<text x="35" y="28" style="font-size:20px;font-weight:bold">Physical placement</text>']
    for x, label, action, w in [(35, '← Previous phase', 'step(-1)', 145),
                               (190, 'Next phase →', 'step(1)', 130),
                               (330, 'Initial / final', 'toggle()', 130)]:
        parts.append(f'<g class="button" onclick="{action}"><rect x="{x}" y="42" '
                     f'width="{w}" height="30" rx="5" fill="#f1f5f9" stroke="#94a3b8"/>'
                     f'<text x="{x+10}" y="62">{label}</text></g>')
    parts.append('<text x="35" y="94">Arrow keys: phase · I/F: initial/final · '
                 'Red routes cross chiplets · Hover tiles for group ownership</text>')
    for index, (name, data) in enumerate(phases):
        topology = data.get('chiplets')
        for state in ('initial', 'final'):
            show = index == 0 and state == 'final'
            parts.append(f'<g id="phase-{index}-{state}" style="display:{"inline" if show else "none"}">')
            cost = data[state]['cost']
            parts.append(f'<text x="35" y="123" style="font-size:16px;font-weight:bold">'
                         f'Phase {index+1}/{len(phases)}: {esc(name)} · {state} · Cost {cost:.1f}</text>')
            by_tile = {}
            positions = {}
            for group in data[state]['groups']:
                if group['row'] is None or group['col'] is None:
                    continue
                key = group['row'], group['col']
                by_tile.setdefault(key, []).append(group)
                positions[group['id']] = key
            for tile in data['tiles']:
                row, col = tile['row'], tile['col']
                x, y = left + col * cell_w, top + row * cell_h
                groups = by_tile.get((row, col), [])
                descriptions = [f'({row},{col}) {tile["type"]}']
                for g in groups:
                    owner = g.get('owner')
                    descriptions.append('\n'.join(group_lines(g, state)) + '\n' + g.get('details', ''))
                parts.append(f'<g><title>{esc("; ".join(descriptions))}</title>'
                             f'<rect x="{x+8}" y="{y+12}" width="{cell_w-16}" height="{cell_h-24}" rx="6" '
                             f'fill="{COLORS.get(tile["type"], "#e5e7eb")}" stroke="#94a3b8"/>'
                             f'<text x="{x+14}" y="{y+29}">{esc(tile["type"])} ({row},{col})</text>')
                line_y = y + 47
                for group in groups:
                    for line in group_lines(group, state):
                        parts.append(f'<text x="{x+14}" y="{line_y}">{esc(line)}</text>')
                        line_y += 16
                    line_y += 16
                parts.append('</g>')
            for edge in data['connections']:
                a, b = positions.get(edge['src']), positions.get(edge['dst'])
                if a is None or b is None or a == b:
                    continue
                crossing = topology and (a[0] // topology['local_height'], a[1] // topology['local_width']) != (
                    b[0] // topology['local_height'], b[1] // topology['local_width'])
                x1, y1 = left + (a[1]+.5)*cell_w, top + (a[0]+.5)*cell_h
                x2, y2 = left + (b[1]+.5)*cell_w, top + (b[0]+.5)*cell_h
                parts.append(f'<path class="route{" cross" if crossing else ""}" d="M{x1},{y1} L{x2},{y2}">'
                             f'<title>g{edge["src"]} → g{edge["dst"]}, weight {edge["weight"]}</title></path>')
            if topology:
                for cy in range(topology['grid_y']):
                    for cx in range(topology['grid_x']):
                        x = left + cx * topology['local_width'] * cell_w
                        y = top + cy * topology['local_height'] * cell_h
                        w, h = topology['local_width'] * cell_w, topology['local_height'] * cell_h
                        parts.append(f'<rect class="boundary" x="{x}" y="{y}" width="{w}" height="{h}"/>'
                                     f'<text x="{x+4}" y="{y+10}" style="font-size:10px;font-weight:bold">Chiplet ({cx},{cy})</text>')
            parts.append('</g>')
    parts.append(f'''<script><![CDATA[let phase=0, state="final", count={len(phases)};
function show(){{document.querySelectorAll("g[id^=phase-]").forEach(g=>g.style.display="none");
document.getElementById("phase-"+phase+"-"+state).style.display="inline";}}
function step(delta){{phase=(phase+delta+count)%count;show();}}
function toggle(){{state=state==="final"?"initial":"final";show();}}
document.addEventListener("keydown",e=>{{if(e.key==="ArrowRight")step(1);
else if(e.key==="ArrowLeft")step(-1);else if(e.key.toLowerCase()==="i"){{state="initial";show();}}
else if(e.key.toLowerCase()==="f"){{state="final";show();}}}});
]]></script></svg>''')
    Path(destination).write_text('\n'.join(parts))


def render_directory(directory):
    directory = Path(directory)
    manifest = directory / 'placement_phases.json'
    files = ([directory / name for name in json.loads(manifest.read_text())]
             if manifest.exists() else sorted(directory.glob('graph_phase_*_placement.json'),
                   key=lambda p: [int(s) if s.isdigit() else s for s in re.split(r'(\d+)', p.name)])
             )
    if not files and not manifest.exists():
        files = sorted(directory.glob('*_placement.json'))
    if not files:
        return None
    phases = [(p.stem.removeprefix('graph_phase_').removesuffix('_placement'),
               json.loads(p.read_text())) for p in files]
    annotate_groups(phases, directory / 'graph' / 'PackedConfigs.bsv')
    destination = directory / 'placement.svg'
    render_placements(phases, destination)
    viewer = directory / 'placement.html'
    viewer.write_text('''<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Chiplet placement</title>
<style>body{margin:0;background:#f8fafc;font-family:Arial,sans-serif}
header{padding:12px 24px;border-bottom:1px solid #cbd5e1;background:white}
main{padding:12px;overflow:auto}svg{display:block;width:100%;min-width:850px;height:auto}
a{color:#1d4ed8}</style></head><body>
<header><strong>Chiplet placement viewer</strong> ·
<a href="placement.svg" download>Download SVG</a> ·
<button onclick="document.querySelector('svg').style.width='100%'">Fit</button>
<button onclick="document.querySelector('svg').style.width=document.querySelector('svg').viewBox.baseVal.width+'px'">Readable size</button>
 · Initial placement displays final assigned SIDs.</header><main>'''
                      + destination.read_text() + '</main></body></html>')
    return viewer


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    args = parser.parse_args()
    result = render_directory(args.directory)
    if result is None:
        parser.error('No placement JSON found; rerun PnR with the updated compiler')
    print(result)

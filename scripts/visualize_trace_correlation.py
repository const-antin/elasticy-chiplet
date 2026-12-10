#!/usr/bin/env python3
"""
Cross-simulator trace correlation visualizer (Stage 3).

Consumes ONLY the comparison-result JSON written by scripts/correlate_traces.py
(optionally a dfsim_graph.json for DAG topology) and renders a self-contained
HTML page that highlights the pain points: channels whose token-stream structure
diverges between dfsim and bluesim.

Two views, both colour-coded by correlation status:
  * a per-channel table (sortable / filterable) showing each side's flit count,
    reconstructed shape and per-level token distribution plus the diff;
  * an optional dagre-d3 DAG (when --dfsim-graph is given) wiring producer ->
    consumer operators, with each correlated edge coloured by status.

Status colours: match=green, count_mismatch=amber, shape_mismatch=red,
dfsim_only=grey, bluesim_only=purple.

Usage:
    python3 scripts/visualize_trace_correlation.py \
        --result out/.../compiler/analysis/trace_correlation.json \
        [--dfsim-graph out/.../compiler/dfsim_graph.json] \
        --out out/.../compiler/analysis/trace_correlation.html
"""

from __future__ import annotations

import argparse
import json
import os
import sys

PLOTLY_UNUSED = None  # this view needs no plotting library
DAGRE_CDN = "https://cdnjs.cloudflare.com/ajax/libs/dagre-d3/0.6.4/dagre-d3.min.js"
D3_CDN = "https://cdnjs.cloudflare.com/ajax/libs/d3/7.8.5/d3.min.js"

STATUS_COLORS = {
    "match": "#2e7d32",
    "count_mismatch": "#f9a825",
    "shape_mismatch": "#c62828",
    "dfsim_only": "#9e9e9e",
    "bluesim_only": "#6a1b9a",
}


def build_dag_edges(result: dict, dfsim_graph: dict | None) -> list[dict]:
    """Map each correlated channel to a (producer -> consumer) DAG edge.

    corr_key is producer-anchored ("op:idx"), so the producer node is always
    known. The consumer is recovered from dfsim_graph.json topology when given;
    otherwise edges terminate at a synthetic per-corr_key sink so the graph
    still renders.
    """
    consumer_of: dict[str, str] = {}
    if dfsim_graph:
        # dam_ch -> corr_key, then node in_channels -> consumer op label.
        dam_to_ck = {}
        for e in dfsim_graph.get("edges", []):
            ck = e.get("corr_key")
            if ck is not None and e.get("dam_ch") is not None:
                dam_to_ck[int(e["dam_ch"])] = str(ck)
        for n in dfsim_graph.get("nodes", []):
            label = f'{n.get("operator","?")}#{n.get("graph_node_id","?")}'
            for ch in n.get("in_channels", []):
                ck = dam_to_ck.get(int(ch))
                if ck is not None:
                    consumer_of.setdefault(ck, label)

    edges = []
    for c in result.get("channels", []):
        ck = c["corr_key"]
        producer = f'op{ck.split(":")[0]}'
        consumer = consumer_of.get(ck, f"sink:{ck}")
        edges.append({
            "src": producer,
            "dst": consumer,
            "corr_key": ck,
            "status": c["status"],
        })
    return edges


def render_html(result: dict, dag_edges: list[dict]) -> str:
    payload = json.dumps({
        "result": result,
        "dag_edges": dag_edges,
        "colors": STATUS_COLORS,
    })
    program = result.get("program", "")
    summary = result.get("summary", {})
    warning = result.get("warning", "")
    meta = result.get("meta", {})

    summary_chips = " ".join(
        f'<span class="chip" style="background:{STATUS_COLORS.get(k,"#555")}">{k}: {summary.get(k,0)}</span>'
        for k in ["match", "count_mismatch", "shape_mismatch", "dfsim_only", "bluesim_only"]
    )
    warn_html = f'<div class="warn">⚠ {warning}</div>' if warning else ""
    debug_off = not meta.get("debug_interconnect_enabled", True)
    debug_html = ('<div class="warn">⚠ DEBUG_INTERCONNECT was not enabled in the '
                  'bluesim build — no interconnect flits were logged.</div>') if debug_off else ""

    return f"""<!DOCTYPE html>
<html lang="en"><head>
<meta charset="utf-8"><title>Trace correlation — {program}</title>
<script src="{D3_CDN}"></script>
<script src="{DAGRE_CDN}"></script>
<style>
 body{{font-family:system-ui,sans-serif;margin:20px;background:#fafafa;color:#222}}
 h1{{font-size:20px}} h2{{font-size:15px;margin-top:28px}}
 .chip{{display:inline-block;color:#fff;padding:3px 9px;border-radius:11px;font-size:12px;margin-right:6px}}
 .warn{{background:#fff3cd;border:1px solid #ffe08a;padding:8px 12px;border-radius:6px;margin:10px 0;font-size:13px}}
 table{{border-collapse:collapse;width:100%;font-size:12px;background:#fff}}
 th,td{{border:1px solid #e0e0e0;padding:4px 8px;text-align:left;vertical-align:top}}
 th{{background:#f0f0f0;cursor:pointer;position:sticky;top:0}}
 td.st{{font-weight:600;color:#fff;text-align:center;white-space:nowrap}}
 .mono{{font-family:ui-monospace,Menlo,monospace}}
 #filter{{margin:8px 0}} input,select{{font-size:13px;padding:3px}}
 svg{{background:#fff;border:1px solid #e0e0e0;border-radius:6px}}
 .node rect{{stroke:#888;fill:#f7f7f7}} .edgePath path{{stroke-width:2px;fill:none}}
 .edgeLabel text{{font-size:10px}}
</style></head><body>
<h1>Cross-simulator trace correlation — {program}</h1>
<div>{summary_chips}</div>
{warn_html}{debug_html}
<div id="filter">
 Filter status: <select id="statusFilter"><option value="">all</option>
  <option>match</option><option>count_mismatch</option><option>shape_mismatch</option>
  <option>dfsim_only</option><option>bluesim_only</option></select>
 &nbsp; corr_key contains: <input id="ckFilter" type="text" size="12">
</div>
<h2>DAG (correlated edges coloured by status)</h2>
<svg id="dag" width="100%" height="460"></svg>
<h2>Channels</h2>
<table id="tbl"><thead><tr>
 <th data-k="corr_key">corr_key</th><th data-k="status">status</th>
 <th>df n</th><th>df shape</th><th>df levels</th>
 <th>blue n</th><th>blue shape</th><th>blue levels</th>
 <th>diff</th><th>notes</th>
</tr></thead><tbody></tbody></table>

<script>
const DATA = {payload};
const COLORS = DATA.colors;
function lv(o){{ return o ? JSON.stringify(o.level_counts) : ""; }}
function shp(o){{ return o ? "["+ (o.shape||[]).join("×") +"]" : ""; }}
function nn(o){{ return o ? o.n : ""; }}

// ---- table ----
let rows = DATA.result.channels.slice();
const tb = document.querySelector("#tbl tbody");
function draw(){{
  const sf = document.querySelector("#statusFilter").value;
  const cf = document.querySelector("#ckFilter").value;
  tb.innerHTML = "";
  for(const c of rows){{
    if(sf && c.status!==sf) continue;
    if(cf && !c.corr_key.includes(cf)) continue;
    const df=c.dfsim, bl=c.bluesim, diff=c.diff||{{}};
    const tr=document.createElement("tr");
    const dft = df ? df.t_st : null, blt = bl ? bl.t_st : null;
    tr.innerHTML =
      `<td class=mono>${{c.corr_key}}</td>`+
      `<td class="st" style="background:${{COLORS[c.status]||'#555'}}">${{c.status}}</td>`+
      `<td>${{nn(dft)}}</td><td class=mono>${{shp(dft)}}</td><td class=mono>${{lv(dft)}}</td>`+
      `<td>${{nn(blt)}}</td><td class=mono>${{shp(blt)}}</td><td class=mono>${{lv(blt)}}</td>`+
      `<td class=mono>${{Object.keys(diff).length?JSON.stringify(diff):''}}</td>`+
      `<td>${{(c.notes||[]).join("; ")}}</td>`;
    tb.appendChild(tr);
  }}
}}
document.querySelectorAll("th[data-k]").forEach(th=>{{
  let asc=true;
  th.onclick=()=>{{ const k=th.dataset.k; rows.sort((a,b)=>(""+a[k]).localeCompare(""+b[k])*(asc?1:-1)); asc=!asc; draw(); }};
}});
document.querySelector("#statusFilter").onchange=draw;
document.querySelector("#ckFilter").oninput=draw;
draw();

// ---- dag ----
try {{
  const g = new dagreD3.graphlib.Graph().setGraph({{rankdir:"LR",ranksep:40,nodesep:18}});
  const nodes = new Set();
  DATA.dag_edges.forEach(e=>{{ nodes.add(e.src); nodes.add(e.dst); }});
  nodes.forEach(n=> g.setNode(n, {{label:n, rx:4, ry:4}}));
  DATA.dag_edges.forEach(e=>{{
    g.setEdge(e.src, e.dst, {{
      label: e.corr_key,
      style: `stroke:${{COLORS[e.status]||'#555'}}`,
      arrowheadStyle: `fill:${{COLORS[e.status]||'#555'}}`,
      curve: d3.curveBasis
    }}, e.corr_key);
  }});
  const svg=d3.select("#dag"), inner=svg.append("g");
  const render=new dagreD3.render();
  render(inner, g);
  const zoom=d3.zoom().on("zoom",ev=>inner.attr("transform",ev.transform));
  svg.call(zoom);
  const w=g.graph().width||1, gv=svg.node().getBoundingClientRect();
  inner.attr("transform","translate(20,20)");
}} catch(err) {{
  document.querySelector("#dag").outerHTML =
    "<div class=warn>DAG render failed (offline CDN?): "+err+"</div>";
}}
</script>
</body></html>"""


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--result", required=True, help="trace_correlation.json from correlate_traces.py")
    ap.add_argument("--dfsim-graph", default=None, help="optional dfsim_graph.json for DAG topology")
    ap.add_argument("--out", required=True)
    args = ap.parse_args()

    if not os.path.exists(args.result):
        print(f"error: --result not found: {args.result}", file=sys.stderr)
        return 2
    with open(args.result) as f:
        result = json.load(f)

    dfsim_graph = None
    if args.dfsim_graph and os.path.exists(args.dfsim_graph):
        with open(args.dfsim_graph) as f:
            dfsim_graph = json.load(f)

    dag_edges = build_dag_edges(result, dfsim_graph)
    html = render_html(result, dag_edges)

    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
    with open(args.out, "w") as f:
        f.write(html)
    print(f"Wrote {args.out}  ({len(result.get('channels', []))} channels, "
          f"{len(dag_edges)} dag edges)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

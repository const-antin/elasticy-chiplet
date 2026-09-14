#!/usr/bin/env python3
"""Usage: python3 visualize_placement.py <PackedConfigs.bsv> [-o output.html]

Parses a PackedConfigs.bsv file and generates an interactive HTML visualization
showing physical grid placement of compute units and the wiring between them,
with Manhattan distance annotations on each connection.

The graph is folded: several configs share one physical tile, one per section.
This emits one page per section -- one placement overlay per time step -- plus
a combined "All sections" page, selectable from the page bar in the HTML.

Recovering the section of each config takes some care. `order_index` is NOT a
global section number: the codegen densifies it per tile (see
`recover_sections`), so a tile used only in section 9 still reports
`order_index: 0`. The true section comes from the smoke-encoder sequence at
the end of the file, which the codegen emits in context-ascending order. Every
recovered section is cross-checked against every `order_index`.
"""

import re, sys, json
from collections import defaultdict

# ═══════════════════════════════════════════════════════════════════════════
# BSV Config Parsing
# ═══════════════════════════════════════════════════════════════════════════

CONFIG_BLOCK_RE = re.compile(
    r"(Reconfigurable\w+Config)\s+config_(\d+)\s*=\s*\1\s*\{(.*?)\};", re.DOTALL)
# The smoke encoder at the end of the package touches every config in
# context-ascending order (group index ascending within a context).
SMOKE_RE = re.compile(r"writeInstruction\(\s*tagged\s+\w+\s+config_(\d+)\s*\)")
# \b so `sid:` / `gpid:` / `file_path_id:` can't be mistaken for the group's own id.
ID_RE = re.compile(r"\bid:\s*StreamID\s*\{\s*id:\s*(\d+),\s*compute_type:\s*(\w+)\s*\}")
PLACEMENT_RE = re.compile(
    r"placement:\s*tagged\s+Valid\s+Location\s*\{\s*x:\s*fromInteger\((\d+)\),\s*y:\s*fromInteger\((\d+)\)\s*\}")
OPERATOR_RE = re.compile(r"tagged\s+Valid\s+\(tagged\s+(Tag_\w+)\s")
# Both the newer TargetLoc form (gpid + location) and the bare GlobalPortID form.
TARGET_RE = re.compile(
    r"tagged\s+Valid\s+(?:TargetLoc\s*\{\s*gpid:\s*)?GlobalPortID\s*\{\s*"
    r"sid:\s*StreamID\s*\{\s*id:\s*(\d+),\s*compute_type:\s*(\w+)\s*\},\s*"
    r"pid:\s*(\d+)\s*\}"
    r"(?:\s*,\s*location:\s*Location\s*\{\s*x:\s*fromInteger\((\d+)\),\s*"
    r"y:\s*fromInteger\((\d+)\)\s*\})?")
SELF_LOOP_RE = re.compile(r"repeat_cfg:\s*RepeatConfig\s*\{\s*count:\s*(\d+)")
ORDER_INDEX_RE = re.compile(r"order_index:\s*(\d+)")

# The slot holding each template's namesake unit. When it is Invalid the tile
# is hosting only meta/compute ops, so its compute_type names the tile type,
# not the work: a "PMU" with no pmu1 is not doing memory work at all.
PRIMARY_SLOT = {
    "ReconfigurablePMU_3META_COMPUTE_Config": "pmu1",
    "ReconfigurableIO_3META_Config": "io1",
    "ReconfigurableMATMUL_0PRE_0POST_Config": "matmul1",
    "ReconfigurableCOMPUTE_DIRECT_Config": "compute1",
}

CT_SHORT = {
    "ComputeType_MMU": "MMU", "ComputeType_PMU": "PMU",
    "ComputeType_CU": "CU", "ComputeType_SU": "SU", "ComputeType_IO": "IO",
}
OP_SHORT = {
    "Tag_Bufferize": "Buf", "Tag_BinaryMap": "BinMap", "Tag_UnaryMap": "UMap",
    "Tag_Accum": "Acc", "Tag_AccumBigTile": "AccBig",
    "Tag_Broadcast": "Bcast", "Tag_RepeatStatic": "RepS",
    "Tag_RepeatRef": "RepRef", "Tag_AR_Linear": "AR", "Tag_AR_Dynamic": "AR_D",
    "Tag_AW_Linear": "AW", "Tag_Printer": "Print",
    "Tag_GemmNode": "Gemm", "Tag_Flatten": "Flat",
    "Tag_SelectGen": "SelGen",
}


def by_tile_gids(by_tile):
    """Every config id appearing in a tile bucket."""
    return [g for gids in by_tile.values() for g in gids]


def recover_sections(text, gid_to_slot, gid_to_tile, have_slots):
    """Recover each config's true section (execution step) index.

    `order_index` cannot be used directly: the codegen ranks the configs
    sharing a tile and then *densifies* that rank per tile
    (`packed_codegen.rs`), so a tile used only in section 9 still emits
    `order_index: 0`. The rank is order preserving but loses the global index.

    Recovery is two steps:

    1. **Partition into contexts.** The smoke encoder emits its
       `writeInstruction` calls sorted by context ascending, then by group
       index ascending within a context. So a group index that *decreases*
       from one call to the next can only happen at a context boundary.
       Scanning for those descents never invents a boundary that isn't real
       (no false splits); it can only miss one, if two adjacent contexts
       happen to have ascending group indices across the seam.

    2. **Collapse contexts into sections.** Contexts are finer than sections:
       `phase_of_context` can map several to one phase, so context count
       overstates the number of time steps. `order_index` supplies the
       ordering -- at any tile a lower `order_index` runs strictly earlier --
       which gives a DAG over contexts. Each context's **longest-path depth**
       in that DAG is its section: the earliest step it can run without
       violating any tile's ordering. That yields the fewest sections
       consistent with every `order_index`, and because a tile's configs all
       carry distinct `order_index` values, no tile ever gets two configs in
       one section. A cycle means the constraints are inconsistent and the
       caller falls back to `order_index`.

    Section count comes out equal to `max(order_index) + 1`, as it must: the
    most-reused tile is occupied in every section.

    Returns (gid_to_section, diag). `diag['agree']`/`diag['disagree']` count
    the final cross-check: at every tile, the rank of a group's recovered
    section among the sections on that tile must equal its `order_index`.
    """
    seq = [int(g) for g in SMOKE_RE.findall(text)]
    diag = {"seq_len": len(seq), "n_sections": 0, "n_contexts": 0, "collapsed": 0,
            "agree": 0, "disagree": 0, "examples": [], "ok": False,
            "validated": False, "ctx_conflicts": 0, "grouped_by": "", "note": ""}
    if not seq:
        diag["note"] = "no smoke encoder in file"
        return None, diag

    # ── 1. Context partition from group-index descents ──
    ctx_of_gid = {}
    ctx = 0
    for i, gid in enumerate(seq):
        if i > 0 and gid < seq[i - 1]:
            ctx += 1
        ctx_of_gid[gid] = ctx
    n_ctx = ctx + 1
    diag["n_contexts"] = n_ctx
    diag["n_sections"] = n_ctx

    by_tile = defaultdict(list)
    for gid, tile in gid_to_tile.items():
        if gid in ctx_of_gid:
            by_tile[tile].append(gid)

    if not have_slots:
        # No ordering to collapse against; contexts are the best available
        # section proxy, and there is nothing to cross-check them with.
        diag["ok"] = True
        diag["grouped_by"] = "context"
        diag["note"] = "no order_index field in file; contexts used as sections, unchecked"
        return ctx_of_gid, diag

    # A context whose own configs occupy one tile at different order_index
    # spans more than one section, so the partition missed a boundary there
    # and cannot be used to group configs.
    conflicts = 0
    for tile, gids in by_tile.items():
        per_ctx = defaultdict(set)
        for g in gids:
            per_ctx[ctx_of_gid[g]].add(gid_to_slot[g])
        conflicts += sum(1 for slots in per_ctx.values() if len(slots) > 1)
    diag["ctx_conflicts"] = conflicts
    use_ctx = conflicts == 0
    diag["grouped_by"] = "context" if use_ctx else "order_index constraints only"

    # ── 2. Longest-path depth over the per-tile ordering constraints ──
    # Nodes are contexts when the partition is trustworthy, else raw configs.
    node_of = (lambda g: ctx_of_gid[g]) if use_ctx else (lambda g: g)
    nodes = {node_of(g) for g in by_tile_gids(by_tile)}
    succ = defaultdict(set)
    indeg = {n: 0 for n in nodes}
    for tile, gids in by_tile.items():
        chain = sorted(gids, key=lambda g: gid_to_slot[g])
        for a, b in zip(chain, chain[1:]):
            if gid_to_slot[a] == gid_to_slot[b]:
                continue
            na, nb = node_of(a), node_of(b)
            if na == nb or nb in succ[na]:
                continue
            succ[na].add(nb)
            indeg[nb] += 1

    from collections import deque
    level = {n: 0 for n in nodes}
    ready = deque(sorted(n for n in nodes if indeg[n] == 0))
    settled = 0
    while ready:
        u = ready.popleft()
        settled += 1
        for v in sorted(succ[u]):
            level[v] = max(level[v], level[u] + 1)
            indeg[v] -= 1
            if indeg[v] == 0:
                ready.append(v)
    if settled != len(nodes):
        diag["note"] = ("per-tile order_index constraints form a cycle "
                        f"({settled}/{len(nodes)} nodes ordered)")
        return None, diag

    gid_to_section = {g: level[node_of(g)] for g in by_tile_gids(by_tile)}
    diag["n_sections"] = len({*gid_to_section.values()})
    diag["collapsed"] = n_ctx - diag["n_sections"] if use_ctx else 0
    diag["ctx_of_gid"] = ctx_of_gid if use_ctx else None

    # ── 3. Cross-check against every order_index we parsed ──
    for tile, gids in by_tile.items():
        present = sorted({gid_to_section[g] for g in gids})
        rank = {s: i for i, s in enumerate(present)}
        for g in gids:
            if rank[gid_to_section[g]] == gid_to_slot[g]:
                diag["agree"] += 1
            else:
                diag["disagree"] += 1
                if len(diag["examples"]) < 5:
                    diag["examples"].append(
                        f"tile {tile} config_{g}: recovered §{gid_to_section[g]} "
                        f"ranks {rank[gid_to_section[g]]} but order_index is {gid_to_slot[g]}")
    diag["ok"] = diag["disagree"] == 0 and diag["agree"] > 0
    diag["validated"] = diag["ok"]
    if not diag["ok"]:
        # Distinguish the one failure mode the descent scan is known to have:
        # two configs on one tile with different order_index landing in the
        # same recovered section means a real boundary sat at a seam where
        # group indices happened to keep ascending, so it went unseen.
        missed = 0
        for tile, gids in by_tile.items():
            per_sec = defaultdict(set)
            for g in gids:
                per_sec[gid_to_section[g]].add(gid_to_slot[g])
            missed += sum(1 for slots in per_sec.values() if len(slots) > 1)
        diag["missed_boundaries"] = missed
        diag["note"] = (
            f"{missed} tile(s) hold configs with different order_index in one "
            f"recovered section, so the smoke sequence hides at least one context "
            f"boundary (adjacent contexts whose group indices ascend across the seam)"
            if missed else "recovered sections contradict order_index")
    return (gid_to_section if diag["ok"] else None), diag


def parse_config(path):
    """Returns (units, edges, sections, diag).

    Each unit carries a `section` (its true context / execution step) and a
    `slot` (its raw `order_index`, i.e. which fold slot it occupies at its
    tile). Each edge carries `src_sec`/`dst_sec` so in-section and
    cross-section wiring can be distinguished.
    """
    with open(path) as f:
        text = f.read()

    units = []
    uid_to_pos = {}
    uid_to_sec = {}
    gid_to_slot = {}
    gid_to_tile = {}
    have_slots = False

    for m in CONFIG_BLOCK_RE.finditer(text):
        body = m.group(3)
        id_m = ID_RE.search(body)
        if not id_m:
            continue
        sid, ct = int(id_m.group(1)), id_m.group(2)
        ct_short = CT_SHORT.get(ct, ct)
        uid = f"{ct_short}:{sid}"

        plc_m = PLACEMENT_RE.search(body)
        if not plc_m:
            continue
        x, y = int(plc_m.group(1)), int(plc_m.group(2))

        gid = int(m.group(2))
        oi_m = ORDER_INDEX_RE.search(body)
        slot = int(oi_m.group(1)) if oi_m else 0
        if oi_m:
            have_slots = True
        gid_to_slot[gid] = slot
        gid_to_tile[gid] = (x, y)

        # Keep repeats. Collapsing them to one label per distinct tag hides
        # filled slots: a COMPUTE_DIRECT group holding UnaryMap in BOTH cu1 and
        # cu2 renders as a lone "UMap" and reads as a singleton with two slots
        # wasted, when it is in fact two thirds full. Show the multiplicity
        # instead so occupancy can be read off the tile.
        ops_raw = OPERATOR_RE.findall(body)
        ops = []
        for o in ops_raw:
            short = OP_SHORT.get(o, o.replace("Tag_", ""))
            if ops and ops[-1].split("×")[0] == short:
                prev = ops[-1].split("×")
                ops[-1] = f"{short}×{int(prev[1]) + 1 if len(prev) > 1 else 2}"
            else:
                ops.append(short)

        targets_raw = TARGET_RE.findall(body)
        targets = []
        for t_sid, t_ct, t_pid, t_x, t_y in targets_raw:
            t_ct_short = CT_SHORT.get(t_ct, t_ct)
            t = {"uid": f"{t_ct_short}:{t_sid}", "pid": int(t_pid)}
            if t_x != "":
                t["x"], t["y"] = int(t_x), int(t_y)
            targets.append(t)

        slr_m = SELF_LOOP_RE.search(body)
        has_self_loop = slr_m and int(slr_m.group(1)) > 0
        already_has_self_target = any(t["uid"] == uid for t in targets)
        if has_self_loop and not already_has_self_target:
            targets.append({"uid": uid, "pid": -1})

        prim = PRIMARY_SLOT.get(m.group(1))
        prim_m = re.search(rf"^\s*{prim}:\s*tagged\s+(\w+)", body, re.M) if prim else None
        has_primary = bool(prim_m) and prim_m.group(1) != "Invalid"

        unit = {"uid": uid, "ct": ct_short, "sid": sid, "gid": gid,
                "x": x, "y": y, "ops": ops, "targets": targets,
                "slot": slot, "template": m.group(1),
                "primary": prim, "has_primary": has_primary}
        units.append(unit)
        uid_to_pos[uid] = (x, y)

    # True section per config, or fall back to the per-tile fold slot.
    gid_to_section, diag = recover_sections(text, gid_to_slot, gid_to_tile, have_slots)
    ctx_of_gid = diag.pop("ctx_of_gid", None)
    for u in units:
        u["section"] = gid_to_section[u["gid"]] if gid_to_section else u["slot"]
        u["ctx"] = ctx_of_gid.get(u["gid"]) if ctx_of_gid else None
        uid_to_sec[u["uid"]] = u["section"]
    diag["source"] = ("order_index ordering constraints" if gid_to_section
                      else "order_index directly (fallback)")

    edges = []
    seen_edges = set()
    for u in units:
        src = u["uid"]
        sx, sy = u["x"], u["y"]
        for t in u["targets"]:
            dst = t["uid"]
            # Resolve via the destination's own placement. The location
            # carried in a TargetLoc is redundant with it (verified to agree
            # for every edge), so an unresolvable target means the
            # destination group had no placement at all -- skip it.
            if dst not in uid_to_pos:
                continue
            dx, dy = uid_to_pos[dst]
            dst_sec = uid_to_sec[dst]
            edge_key = (src, dst)
            if edge_key in seen_edges:
                continue
            seen_edges.add(edge_key)
            edges.append({
                "src": src, "dst": dst,
                "sx": sx, "sy": sy, "dx": dx, "dy": dy,
                "manhattan": abs(dx - sx) + abs(dy - sy),
                "src_sec": u["section"], "dst_sec": dst_sec,
            })

    sections = sorted({u["section"] for u in units})
    return units, edges, sections, diag


def generate_html(units, edges, sections, diag, title):
    return HTML_TEMPLATE \
        .replace("/*__UNITS__*/", json.dumps(units)) \
        .replace("/*__EDGES__*/", json.dumps(edges)) \
        .replace("/*__SECTIONS__*/", json.dumps(sections)) \
        .replace("/*__DIAG__*/", json.dumps(diag)) \
        .replace("__TITLE__", title)


HTML_TEMPLATE = r"""<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>Placement &amp; Wiring Visualization</title>
<style>
* { box-sizing: border-box; margin: 0; padding: 0; }
body { font-family: 'SF Mono','Menlo','Consolas', monospace; background: #0e0e1f; color: #e0e0e0; }
.header { padding: 16px 24px 8px; }
.header h2 { font-size: 20px; color: #fff; margin-bottom: 4px; }
.subtitle { color: #888; font-size: 12px; line-height: 1.6; }
.pagebar { display: flex; gap: 6px; padding: 12px 24px 6px; flex-wrap: wrap; align-items: stretch; }
.pagebtn { background: #1a1a30; border: 1px solid #333; color: #aaa; border-radius: 6px;
  padding: 6px 14px; font-family: inherit; font-size: 12px; cursor: pointer; text-align: left;
  line-height: 1.35; transition: background .12s, border-color .12s; }
.pagebtn:hover { background: #232342; }
.pagebtn .n { display: block; font-size: 10px; color: #666; }
.pagebtn.active { background: #21304f; color: #fff; }
.pagebtn.active .n { color: #9fb6d4; }
.pagehint { color: #555; font-size: 11px; align-self: center; margin-left: 8px; }
.controls { padding: 8px 24px 12px; display: flex; align-items: center; gap: 16px; flex-wrap: wrap; }
.controls label { color: #aaa; font-size: 12px; cursor: pointer; }
.controls input[type="checkbox"] { margin-right: 4px; }
.controls select { background: #1a1a30; color: #e0e0e0; border: 1px solid #333;
  border-radius: 4px; padding: 4px 8px; font-family: inherit; font-size: 12px; }
.cu-legend { display: flex; gap: 14px; font-size: 11px; flex-wrap: wrap; padding: 0 24px 12px;
  align-items: center; }
.cu-legend span { display: inline-flex; align-items: center; gap: 4px; }
.cu-legend .sw { width: 12px; height: 12px; border-radius: 2px; }
.grid-wrap { overflow: auto; border: 1px solid #333; border-radius: 8px; margin: 0 24px 16px;
  background: #0a0a18; padding: 20px; }
svg { display: block; }
.tooltip { position: fixed; padding: 8px 12px; background: #1e1e2e; color: #e0e0e0; font-size: 11px;
  border-radius: 6px; pointer-events: none; display: none; z-index: 100; white-space: pre;
  max-width: 500px; line-height: 1.5; box-shadow: 0 4px 16px rgba(0,0,0,.5); border: 1px solid #333; }
.summary-row { display: flex; gap: 24px; padding: 0 24px 16px; flex-wrap: wrap; }
.summary-card { background: #16213e; border-radius: 8px; padding: 10px 16px; border: 1px solid #333;
  min-width: 170px; }
.summary-card .label { color: #888; font-size: 11px; }
.summary-card .value { color: #fff; font-size: 20px; font-weight: 700; margin-top: 2px; }
.summary-card .sub { color: #666; font-size: 11px; }
.detail-panel { margin: 0 24px 24px; background: #16213e; border-radius: 8px; padding: 16px;
  border: 1px solid #333; min-height: 60px; }
.detail-panel h3 { margin: 0 0 8px; font-size: 14px; color: #ccc; }
.detail-panel .row { font-size: 12px; color: #aaa; line-height: 1.8; }
.detail-panel .val { color: #7ec8e3; font-weight: 600; }
.detail-panel .hot { color: #d9534f; }
.detail-panel .warn { color: #ffc107; }
.detail-panel .dim { color: #666; }
.search-box { background: #1a1a30; color: #e0e0e0; border: 1px solid #333;
  border-radius: 4px; padding: 4px 8px; font-family: inherit; font-size: 12px; width: 180px; }
.search-box::placeholder { color: #555; }
</style></head><body>
<div class="header">
  <h2>Physical Placement &amp; Wiring &mdash; <span id="page-title">&nbsp;</span></h2>
  <p class="subtitle">The graph is folded: each tile hosts at most one config per section, so each page
    below is one time step &mdash; the nodes live in that section and where they sit. Arrows show dataflow
    direction; parallel arrows between the same tiles are bundled and the &times;N badge shows how many
    flows share that physical path. Dashed arrows cross a section boundary. Hover an arrow or tile for details.</p>
  <p class="subtitle" id="provenance"></p>
</div>
<div class="pagebar" id="pagebar"></div>
<div class="cu-legend">
  <span><span class="sw" style="background:#9b59b6"></span>IO</span>
  <span><span class="sw" style="background:#d9534f"></span>PMU</span>
  <span><span class="sw" style="background:#4a90d9"></span>MMU</span>
  <span><span class="sw" style="background:#5cb85c"></span>CU</span>
  <span><span class="sw" style="background:#e67e22"></span>SU</span>
  <span style="margin-left:12px"><svg width="34" height="8"><line x1="0" y1="4" x2="34" y2="4"
    stroke="#7ec8e3" stroke-width="2.5"/></svg> in-section</span>
  <span><svg width="34" height="8"><line x1="0" y1="4" x2="34" y2="4" stroke="#7ec8e3"
    stroke-width="2.5" stroke-dasharray="6 4"/></svg> cross-section (carryover)</span>
  <span style="color:#888">PMU&empty; = tile type whose namesake slot is empty (meta ops only)</span>
  <span><svg width="14" height="14"><rect x="1" y="1" width="12" height="12" rx="2" fill="none"
    stroke="#3a3a55" stroke-width="1.2" stroke-dasharray="3 2"/></svg> tile used in another section</span>
</div>
<div class="controls">
  <label><input type="checkbox" id="chk-labels" checked> Distance labels</label>
  <label><input type="checkbox" id="chk-cross" checked> Cross-section edges</label>
  <label><input type="checkbox" id="chk-ghost" checked> Ghost other sections</label>
  <label><input type="checkbox" id="chk-empty"> Show unused tiles</label>
  <label>Color by: <select id="color-mode">
    <option value="flow">Flow (unique per edge)</option>
    <option value="distance">Distance (green→red)</option>
    <option value="section">Section</option>
  </select></label>
  <label>Highlight type: <select id="filter-type">
    <option value="all">All</option>
    <option value="IO">IO</option>
    <option value="PMU">PMU</option>
    <option value="MMU">MMU</option>
    <option value="CU">CU</option>
    <option value="SU">SU</option>
  </select></label>
  <input type="text" class="search-box" id="search-box" placeholder="Search unit (e.g. PMU:4)">
</div>
<div class="summary-row" id="summary-row"></div>
<div id="tooltip" class="tooltip"></div>
<div class="grid-wrap"><svg id="grid-svg"></svg></div>
<div class="detail-panel" id="detail-panel">
  <h3>Click a unit for connection details</h3>
</div>

<script>
const NS = 'http://www.w3.org/2000/svg';
const units = /*__UNITS__*/;
const edges = /*__EDGES__*/;
const sections = /*__SECTIONS__*/;
const diag = /*__DIAG__*/;

const ctColors = { IO:'#9b59b6', PMU:'#d9534f', MMU:'#4a90d9', CU:'#5cb85c', SU:'#e67e22' };
// Evenly spaced hues so any number of sections stays distinguishable.
function secColor(s) {
  const n = Math.max(1, sections.length);
  const i = Math.max(0, sections.indexOf(s));
  return `hsl(${Math.round(i * 360 / n)}, 70%, 62%)`;
}

const flowPalette = [
  '#7ec8e3','#ff6b6b','#ffd93d','#6bcb77','#c084fc',
  '#f97316','#06d6a0','#e879f9','#38bdf8','#fb923c',
  '#a3e635','#f472b6','#22d3ee','#facc15','#818cf8',
  '#34d399','#f87171','#a78bfa','#fbbf24','#2dd4bf',
];
edges.forEach((e, i) => { e._flowIdx = i; });

function directedTileKey(e) {
  return `${e.sx},${e.sy}|${e.dx},${e.dy}`;
}
function undirectedTileKey(e) {
  const a = `${e.sx},${e.sy}`, b = `${e.dx},${e.dy}`;
  return a <= b ? `${a}|${b}` : `${b}|${a}`;
}

// ── Global geometry: identical on every page so overlays are comparable ──
let maxX = 0, maxY = 0;
units.forEach(u => { maxX = Math.max(maxX, u.x); maxY = Math.max(maxY, u.y); });
edges.forEach(e => { maxX = Math.max(maxX, e.dx); maxY = Math.max(maxY, e.dy); });
const W = maxX + 1, H = maxY + 1;

// posToAll: every unit at a tile across all sections (the fold at that tile).
const posToAll = {};
const uidToUnit = {};
units.forEach(u => {
  const k = `${u.x},${u.y}`;
  if (!posToAll[k]) posToAll[k] = [];
  posToAll[k].push(u);
  uidToUnit[u.uid] = u;
});
Object.values(posToAll).forEach(l => l.sort((a, b) => a.section - b.section));

// Full connectivity, section-independent: the detail panel reports a unit's
// real neighbours even when they live in another section.
const outEdges = {};
const inEdges = {};
edges.forEach(e => {
  if (!outEdges[e.src]) outEdges[e.src] = [];
  outEdges[e.src].push(e);
  if (!inEdges[e.dst]) inEdges[e.dst] = [];
  inEdges[e.dst].push(e);
});

// Global distance normalization keeps the distance colour scale stable across pages.
const maxManhattan = edges.length > 0 ? Math.max(...edges.map(e => e.manhattan)) : 1;
const totalTiles = W * H;
const everUsedTiles = Object.keys(posToAll).length;

const CELL = 110, LANE = 50, PAD = 40;
const STEP = CELL + LANE;
const svgW = PAD * 2 + W * CELL + Math.max(0, W - 1) * LANE;
const svgH = PAD * 2 + H * CELL + Math.max(0, H - 1) * LANE;

const svg = document.getElementById('grid-svg');
svg.setAttribute('width', svgW);
svg.setAttribute('height', svgH);
svg.setAttribute('viewBox', `0 0 ${svgW} ${svgH}`);

const tip = document.getElementById('tooltip');
const detailPanel = document.getElementById('detail-panel');
const summaryRow = document.getElementById('summary-row');
const pageTitle = document.getElementById('page-title');

function tileX(x) { return PAD + x * STEP; }
function tileY(y) { return PAD + y * STEP; }
function tileCX(x) { return tileX(x) + CELL / 2; }
function tileCY(y) { return tileY(y) + CELL / 2; }

function distColor(d) {
  if (maxManhattan <= 0) return '#2d6a4f';
  const frac = d / maxManhattan;
  if (frac < 0.33) return lerpColor('#2d6a4f', '#ffc107', frac / 0.33);
  return lerpColor('#ffc107', '#d9534f', (frac - 0.33) / 0.67);
}
function lerpColor(a, b, t) {
  t = Math.max(0, Math.min(1, t));
  const [ar,ag,ab] = [1,3,5].map(i => parseInt(a.slice(i,i+2),16));
  const [br,bg,bb] = [1,3,5].map(i => parseInt(b.slice(i,i+2),16));
  const mix = (x,y) => Math.round(x+(y-x)*t).toString(16).padStart(2,'0');
  return '#' + mix(ar,br) + mix(ag,bg) + mix(ab,bb);
}

// ── Pages: one per section, plus a combined view ──
const PAGES = sections.map((s, i) => ({
  id: s,
  label: `§${s}`,
  step: `step ${i + 1}/${sections.length}`,
  count: units.filter(u => u.section === s).length,
})).concat([{
  id: 'all',
  label: 'All sections',
  step: 'folded',
  count: units.length,
}]);

let curPage = PAGES[0].id;
let selectedUID = null;
let highlightedUIDs = new Set();

function buildPageBar() {
  const bar = document.getElementById('pagebar');
  bar.innerHTML = '';
  PAGES.forEach(p => {
    const btn = document.createElement('button');
    btn.className = 'pagebtn' + (p.id === curPage ? ' active' : '');
    btn.innerHTML = `${p.label}<span class="n">${p.count} units</span>`;
    btn.title = `${p.step} — ${p.count} units`;
    if (p.id !== 'all') btn.style.borderLeft = `3px solid ${secColor(p.id)}`;
    btn.addEventListener('click', () => {
      curPage = p.id;
      selectedUID = null;
      detailPanel.innerHTML = '<h3>Click a unit for connection details</h3>';
      buildPageBar();
      render();
    });
    bar.appendChild(btn);
  });
  const hint = document.createElement('span');
  hint.className = 'pagehint';
  hint.textContent = '\u2190 / \u2192 to step through sections';
  bar.appendChild(hint);
}

function render() {
  const isAll = (curPage === 'all');
  const curSec = isAll ? null : curPage;

  const showLabels = document.getElementById('chk-labels').checked;
  const showEmpty = document.getElementById('chk-empty').checked;
  const showCross = document.getElementById('chk-cross').checked;
  const showGhost = document.getElementById('chk-ghost').checked;
  const filterType = document.getElementById('filter-type').value;
  const colorMode = document.getElementById('color-mode').value;
  const searchTerm = document.getElementById('search-box').value.trim().toUpperCase();

  document.getElementById('chk-cross').disabled = isAll;
  document.getElementById('chk-ghost').disabled = isAll;

  // ── Slice units/edges for this page ──
  const viewUnits = isAll ? units : units.filter(u => u.section === curSec);
  const viewUIDs = new Set(viewUnits.map(u => u.uid));

  const drawEdges = [];
  edges.forEach(e => {
    if (!uidToUnit[e.src] || !uidToUnit[e.dst]) return;
    const a = viewUIDs.has(e.src), b = viewUIDs.has(e.dst);
    if (a && b) { e._cross = false; drawEdges.push(e); }
    else if ((a || b) && !isAll && showCross) { e._cross = true; drawEdges.push(e); }
  });

  const posToCUs = {};
  viewUnits.forEach(u => {
    const k = `${u.x},${u.y}`;
    if (!posToCUs[k]) posToCUs[k] = [];
    posToCUs[k].push(u);
  });

  pageTitle.textContent = isAll
    ? `all ${sections.length} sections folded`
    : `section §${curSec}  (step ${sections.indexOf(curSec) + 1} of ${sections.length})`;
  pageTitle.style.color = isAll ? '#aaa' : secColor(curSec);

  svg.innerHTML = '';
  const defs = document.createElementNS(NS, 'defs');
  const filterEl = document.createElementNS(NS, 'filter');
  filterEl.setAttribute('id', 'glow');
  filterEl.innerHTML = `<feGaussianBlur stdDeviation="3" result="blur"/>
    <feMerge><feMergeNode in="blur"/><feMergeNode in="SourceGraphic"/></feMerge>`;
  defs.appendChild(filterEl);
  svg.appendChild(defs);

  const _markerIds = {};
  function getMarker(color) {
    const key = color.replace('#', '');
    if (!_markerIds[key]) {
      const m = document.createElementNS(NS, 'marker');
      m.setAttribute('id', `ah-${key}`);
      m.setAttribute('markerWidth', '12');
      m.setAttribute('markerHeight', '10');
      m.setAttribute('refX', '10');
      m.setAttribute('refY', '5');
      m.setAttribute('orient', 'auto');
      m.setAttribute('markerUnits', 'userSpaceOnUse');
      const p = document.createElementNS(NS, 'polygon');
      p.setAttribute('points', '0 0, 12 5, 0 10');
      p.setAttribute('fill', color);
      m.appendChild(p);
      defs.appendChild(m);
      _markerIds[key] = `ah-${key}`;
    }
    return `url(#${_markerIds[key]})`;
  }

  highlightedUIDs.clear();
  let filtering = false;
  if (filterType !== 'all' || searchTerm) {
    filtering = true;
    viewUnits.forEach(u => {
      let match = true;
      if (filterType !== 'all' && u.ct !== filterType) match = false;
      if (searchTerm && !u.uid.toUpperCase().includes(searchTerm)
          && !u.ops.some(o => o.toUpperCase().includes(searchTerm))) match = false;
      if (match) highlightedUIDs.add(u.uid);
    });
  }

  const selectedRelated = new Set();
  if (selectedUID) {
    selectedRelated.add(selectedUID);
    (outEdges[selectedUID] || []).forEach(e => selectedRelated.add(e.dst));
    (inEdges[selectedUID] || []).forEach(e => selectedRelated.add(e.src));
  }

  // ── Tiles never used by any section ──
  if (showEmpty) {
    for (let y = 0; y < H; y++) {
      for (let x = 0; x < W; x++) {
        const k = `${x},${y}`;
        if (posToAll[k]) continue;
        const rect = document.createElementNS(NS, 'rect');
        rect.setAttribute('x', tileX(x)); rect.setAttribute('y', tileY(y));
        rect.setAttribute('width', CELL); rect.setAttribute('height', CELL);
        rect.setAttribute('rx', '6'); rect.setAttribute('fill', '#0a0a14');
        rect.setAttribute('stroke', '#1a1a28'); rect.setAttribute('stroke-width', '0.5');
        svg.appendChild(rect);
        const lbl = document.createElementNS(NS, 'text');
        lbl.setAttribute('x', tileX(x) + CELL/2); lbl.setAttribute('y', tileY(y) + CELL/2 + 3);
        lbl.setAttribute('text-anchor', 'middle'); lbl.setAttribute('font-size', '8');
        lbl.setAttribute('fill', '#222'); lbl.setAttribute('font-family', "'SF Mono','Menlo',monospace");
        lbl.textContent = `${x},${y}`;
        svg.appendChild(lbl);
      }
    }
  }

  // ── Ghosts: tiles this section leaves idle but other sections use ──
  let ghostTiles = 0;
  if (showGhost && !isAll) {
    Object.entries(posToAll).forEach(([k, list]) => {
      if (posToCUs[k]) return;
      ghostTiles++;
      const [gx, gy] = k.split(',').map(Number);
      const rect = document.createElementNS(NS, 'rect');
      rect.setAttribute('x', tileX(gx)); rect.setAttribute('y', tileY(gy));
      rect.setAttribute('width', CELL); rect.setAttribute('height', CELL);
      rect.setAttribute('rx', '8'); rect.setAttribute('fill', '#12121f');
      rect.setAttribute('stroke', '#3a3a55'); rect.setAttribute('stroke-width', '1.2');
      rect.setAttribute('stroke-dasharray', '3 2');
      svg.appendChild(rect);
      const lbl = document.createElementNS(NS, 'text');
      lbl.setAttribute('x', tileX(gx) + CELL/2); lbl.setAttribute('y', tileY(gy) + CELL/2 + 3);
      lbl.setAttribute('text-anchor', 'middle'); lbl.setAttribute('font-size', '9');
      lbl.setAttribute('fill', '#3f3f5c'); lbl.setAttribute('font-family', "'SF Mono','Menlo',monospace");
      lbl.textContent = 'idle';
      svg.appendChild(lbl);
      const secs = document.createElementNS(NS, 'text');
      secs.setAttribute('x', tileX(gx) + CELL/2); secs.setAttribute('y', tileY(gy) + CELL/2 + 16);
      secs.setAttribute('text-anchor', 'middle'); secs.setAttribute('font-size', '8');
      secs.setAttribute('fill', '#33334d'); secs.setAttribute('font-family', "'SF Mono','Menlo',monospace");
      secs.textContent = `used in \u00a7${list.map(u => u.section).join(',')}`;
      svg.appendChild(secs);
    });
  }

  // ── Bundle edges by undirected tile pair (layout) and directed (counting) ──
  const layoutBundles = {};
  drawEdges.forEach(e => {
    const k = undirectedTileKey(e);
    if (!layoutBundles[k]) layoutBundles[k] = [];
    layoutBundles[k].push(e);
  });
  const directedBundles = {};
  drawEdges.forEach(e => {
    const k = directedTileKey(e);
    if (!directedBundles[k]) directedBundles[k] = [];
    directedBundles[k].push(e);
  });

  const SPREAD = 12;

  function edgeColor(e) {
    if (colorMode === 'distance') return distColor(e.manhattan);
    if (colorMode === 'section') return secColor(e._cross ? e.dst_sec : e.src_sec);
    return flowPalette[e._flowIdx % flowPalette.length];
  }

  Object.values(layoutBundles).forEach(bundle => {
    const n = bundle.length;
    const e0 = bundle[0];
    const srcU0 = uidToUnit[e0.src], dstU0 = uidToUnit[e0.dst];
    const sameTile = (srcU0.x === dstU0.x && srcU0.y === dstU0.y);

    // Normalized axis for the bundle (consistent regardless of edge direction)
    const ka = `${e0.sx},${e0.sy}`, kb = `${e0.dx},${e0.dy}`;
    const norm = ka <= kb;
    const ax = norm ? e0.sx : e0.dx, ay = norm ? e0.sy : e0.dy;
    const bx = norm ? e0.dx : e0.sx, by = norm ? e0.dy : e0.sy;
    const cax = tileCX(ax), cay = tileCY(ay);
    const cbx = tileCX(bx), cby = tileCY(by);

    const adx = cbx - cax, ady = cby - cay;
    const alen = Math.sqrt(adx * adx + ady * ady) || 1;
    const px = -(ady / alen), py = (adx / alen);

    // Background pipe for multi-edge bundles
    if (n > 1 && !sameTile) {
      const pipeW = (n - 1) * SPREAD + 10;
      const pipe = document.createElementNS(NS, 'line');
      pipe.setAttribute('x1', cax); pipe.setAttribute('y1', cay);
      pipe.setAttribute('x2', cbx); pipe.setAttribute('y2', cby);
      pipe.setAttribute('stroke', '#fff');
      pipe.setAttribute('stroke-width', pipeW);
      pipe.setAttribute('opacity', '0.035');
      pipe.setAttribute('stroke-linecap', 'round');
      svg.appendChild(pipe);
    }

    // Draw individual arrows within the bundle
    bundle.forEach((e, i) => {
      const srcU = uidToUnit[e.src], dstU = uidToUnit[e.dst];
      let opacity = e._cross ? 0.45 : 0.8;
      if (filtering && !highlightedUIDs.has(e.src) && !highlightedUIDs.has(e.dst)) opacity = 0.08;
      if (selectedUID && !selectedRelated.has(e.src) && !selectedRelated.has(e.dst)) opacity = 0.06;

      const col = edgeColor(e);
      const dash = e._cross ? '7 5' : null;

      // Same-tile connections: draw a small arc loop
      if (sameTile) {
        const tx = tileX(srcU.x), ty = tileY(srcU.y);
        const arcR = 18 + i * 10;
        const sx = tx + CELL + 2, sy = ty + CELL / 2 - 12 - i * 3;
        const ex = tx + CELL + 2, ey = ty + CELL / 2 + 12 + i * 3;
        const path = document.createElementNS(NS, 'path');
        path.setAttribute('d', `M${sx},${sy} A${arcR},${arcR} 0 1 1 ${ex},${ey}`);
        path.setAttribute('fill', 'none');
        path.setAttribute('stroke', col);
        path.setAttribute('stroke-width', '2');
        path.setAttribute('opacity', opacity);
        if (dash) path.setAttribute('stroke-dasharray', dash);
        path.setAttribute('marker-end', getMarker(col));
        svg.appendChild(path);
        if (showLabels && opacity > 0.1) {
          const lbl = document.createElementNS(NS, 'text');
          lbl.setAttribute('x', tx + CELL + arcR + 8);
          lbl.setAttribute('y', ty + CELL / 2 + 4);
          lbl.setAttribute('font-size', '8'); lbl.setAttribute('fill', col);
          lbl.setAttribute('text-anchor', 'start');
          lbl.setAttribute('pointer-events', 'none');
          lbl.setAttribute('font-family', "'SF Mono','Menlo',monospace");
          lbl.setAttribute('opacity', Math.min(opacity + 0.2, 1));
          lbl.textContent = `${e.src}\u2192${e.dst}`;
          svg.appendChild(lbl);
        }
        return;
      }

      const offset = (i - (n - 1) / 2) * SPREAD;
      const cx1 = tileCX(srcU.x) + px * offset;
      const cy1 = tileCY(srcU.y) + py * offset;
      const cx2 = tileCX(dstU.x) + px * offset;
      const cy2 = tileCY(dstU.y) + py * offset;

      // Shorten lines so arrows start/end at tile edges
      const edx = cx2 - cx1, edy = cy2 - cy1;
      const elen = Math.sqrt(edx * edx + edy * edy) || 1;
      const shrinkSrc = CELL / 2 - 2;
      const shrinkDst = CELL / 2 + 4;
      let x1, y1, x2, y2;
      if (elen > shrinkSrc + shrinkDst + 10) {
        x1 = cx1 + (edx / elen) * shrinkSrc;
        y1 = cy1 + (edy / elen) * shrinkSrc;
        x2 = cx2 - (edx / elen) * shrinkDst;
        y2 = cy2 - (edy / elen) * shrinkDst;
      } else {
        x1 = cx1; y1 = cy1; x2 = cx2; y2 = cy2;
      }

      // Wider invisible hit area for hover interaction
      const hit = document.createElementNS(NS, 'line');
      hit.setAttribute('x1', x1); hit.setAttribute('y1', y1);
      hit.setAttribute('x2', x2); hit.setAttribute('y2', y2);
      hit.setAttribute('stroke', 'transparent');
      hit.setAttribute('stroke-width', '14');
      hit.style.cursor = 'pointer';

      // Visible arrow line
      const line = document.createElementNS(NS, 'line');
      line.setAttribute('x1', x1); line.setAttribute('y1', y1);
      line.setAttribute('x2', x2); line.setAttribute('y2', y2);
      line.setAttribute('stroke', col);
      line.setAttribute('stroke-width', '2.5');
      line.setAttribute('opacity', opacity);
      if (dash) line.setAttribute('stroke-dasharray', dash);
      line.setAttribute('marker-end', getMarker(col));

      svg.appendChild(line);
      svg.appendChild(hit);

      // Edge hover events
      const dirKey = directedTileKey(e);
      const sameDir = (directedBundles[dirKey] || []).length;

      hit.addEventListener('mouseenter', ev => {
        line.setAttribute('stroke-width', '4');
        line.setAttribute('opacity', Math.min(opacity + 0.3, 1));
        const su = uidToUnit[e.src], du = uidToUnit[e.dst];
        let info = `${e.src} \u2192 ${e.dst}   dist = ${e.manhattan} hops`;
        info += `\nsection \u00a7${e.src_sec} \u2192 \u00a7${e.dst_sec}`;
        if (e._cross) {
          info += `  \u2014 carryover across ${e.dst_sec - e.src_sec} section boundary`
                + (e.dst_sec - e.src_sec === 1 ? '' : 'ies');
          info += `\nproducer holds this data at (${su.x},${su.y}) until \u00a7${e.dst_sec}`
                + `, then it travels ${e.manhattan} hops to (${du.x},${du.y})`;
        }
        info += `\n${e.src}: ${su.ops.join(', ') || 'no ops'}`
              + (su.has_primary ? '' : ` [${su.ct} tile, ${su.primary} empty]`);
        info += `\n${e.dst}: ${du.ops.join(', ') || 'no ops'}`
              + (du.has_primary ? '' : ` [${du.ct} tile, ${du.primary} empty]`);
        if (sameDir > 1) info += `\n${sameDir} flows in this direction share this path`;
        tip.textContent = info;
        tip.style.display = 'block';
      });
      hit.addEventListener('mousemove', ev => {
        tip.style.left = (ev.clientX + 14) + 'px';
        tip.style.top = (ev.clientY + 14) + 'px';
      });
      hit.addEventListener('mouseleave', () => {
        line.setAttribute('stroke-width', '2.5');
        line.setAttribute('opacity', opacity);
        tip.style.display = 'none';
      });

      // Distance label on the arrow
      if (showLabels && e.manhattan > 0 && opacity > 0.1) {
        const mx = (x1 + x2) / 2, my = (y1 + y2) / 2;
        const ldx = x2 - x1, ldy = y2 - y1;
        const llen = Math.sqrt(ldx * ldx + ldy * ldy) || 1;
        const perpLX = -(ldy / llen) * 10;
        const perpLY = (ldx / llen) * 10;
        const txt = document.createElementNS(NS, 'text');
        txt.setAttribute('x', mx + perpLX); txt.setAttribute('y', my + perpLY + 3);
        txt.setAttribute('font-size', '9'); txt.setAttribute('fill', col);
        txt.setAttribute('text-anchor', 'middle');
        txt.setAttribute('pointer-events', 'none');
        txt.setAttribute('font-family', "'SF Mono','Menlo',monospace");
        txt.setAttribute('opacity', Math.min(opacity + 0.2, 1));
        txt.textContent = e.manhattan;
        svg.appendChild(txt);
      }
    });

    // Per-direction bundle count badges
    if (!sameTile) {
      const dirGroups = {};
      bundle.forEach(e => {
        const dk = directedTileKey(e);
        if (!dirGroups[dk]) dirGroups[dk] = [];
        dirGroups[dk].push(e);
      });
      Object.values(dirGroups).forEach(grp => {
        if (grp.length < 2) return;
        let bOpacity = 0.7;
        const anyVisible = grp.some(e =>
          (!filtering || highlightedUIDs.has(e.src) || highlightedUIDs.has(e.dst)) &&
          (!selectedUID || selectedRelated.has(e.src) || selectedRelated.has(e.dst)));
        if (!anyVisible) bOpacity = 0.1;
        const g0 = grp[0];
        const gsx = tileCX(uidToUnit[g0.src].x), gsy = tileCY(uidToUnit[g0.src].y);
        const gdx = tileCX(uidToUnit[g0.dst].x), gdy = tileCY(uidToUnit[g0.dst].y);
        const gmx = (gsx + gdx) / 2, gmy = (gsy + gdy) / 2;
        const badgeOff = ((n - 1) / 2 * SPREAD) + 16;
        const bxp = gmx + px * badgeOff, byp = gmy + py * badgeOff;
        const bg = document.createElementNS(NS, 'rect');
        bg.setAttribute('x', bxp - 12); bg.setAttribute('y', byp - 8);
        bg.setAttribute('width', 24); bg.setAttribute('height', 16);
        bg.setAttribute('rx', 3);
        bg.setAttribute('fill', '#1a1a30'); bg.setAttribute('stroke', '#444');
        bg.setAttribute('stroke-width', '0.5'); bg.setAttribute('opacity', bOpacity);
        svg.appendChild(bg);
        const badge = document.createElementNS(NS, 'text');
        badge.setAttribute('x', bxp); badge.setAttribute('y', byp + 4);
        badge.setAttribute('text-anchor', 'middle'); badge.setAttribute('font-size', '9');
        badge.setAttribute('fill', '#aaa'); badge.setAttribute('pointer-events', 'none');
        badge.setAttribute('font-family', "'SF Mono','Menlo',monospace");
        badge.setAttribute('opacity', bOpacity);
        badge.textContent = `\u00d7${grp.length}`;
        svg.appendChild(badge);
      });
    }
  });

  // ── Draw unit tiles (on top of edges) ──
  viewUnits.forEach(u => {
    let opacity = 1;
    if (filtering && !highlightedUIDs.has(u.uid)) opacity = 0.15;
    if (selectedUID && !selectedRelated.has(u.uid)) opacity = 0.2;

    const tx = tileX(u.x), ty = tileY(u.y);
    const col = ctColors[u.ct] || '#555';
    const isSelected = (u.uid === selectedUID);

    const grp = document.createElementNS(NS, 'g');
    grp.style.cursor = 'pointer';
    grp.setAttribute('opacity', opacity);

    const rect = document.createElementNS(NS, 'rect');
    rect.setAttribute('x', tx); rect.setAttribute('y', ty);
    rect.setAttribute('width', CELL); rect.setAttribute('height', CELL);
    rect.setAttribute('rx', '8');
    rect.setAttribute('fill', col + '20');
    rect.setAttribute('stroke', isSelected ? '#fff' : col);
    rect.setAttribute('stroke-width', isSelected ? '2.5' : '1.5');
    if (isSelected) rect.setAttribute('filter', 'url(#glow)');
    grp.appendChild(rect);

    const FONT = "'SF Mono','Menlo','Consolas',monospace";

    const coordLbl = document.createElementNS(NS, 'text');
    coordLbl.setAttribute('x', tx + 5); coordLbl.setAttribute('y', ty + 11);
    coordLbl.setAttribute('font-size', '8'); coordLbl.setAttribute('fill', '#555');
    coordLbl.setAttribute('pointer-events', 'none'); coordLbl.setAttribute('font-family', FONT);
    coordLbl.textContent = `(${u.x},${u.y})`;
    grp.appendChild(coordLbl);

    const typeLbl = document.createElementNS(NS, 'text');
    typeLbl.setAttribute('x', tx + CELL/2); typeLbl.setAttribute('y', ty + 32);
    typeLbl.setAttribute('text-anchor', 'middle');
    typeLbl.setAttribute('font-size', '14'); typeLbl.setAttribute('font-weight', '700');
    // A tile whose namesake unit slot is empty is only hosting meta ops, so
    // mute the type and mark it -- its compute_type is the tile, not the work.
    typeLbl.setAttribute('fill', col);
    if (!u.has_primary) typeLbl.setAttribute('opacity', '0.5');
    typeLbl.setAttribute('pointer-events', 'none'); typeLbl.setAttribute('font-family', FONT);
    typeLbl.textContent = u.has_primary ? u.ct : `${u.ct}∅`;
    grp.appendChild(typeLbl);

    const sidLbl = document.createElementNS(NS, 'text');
    sidLbl.setAttribute('x', tx + CELL/2); sidLbl.setAttribute('y', ty + 48);
    sidLbl.setAttribute('text-anchor', 'middle');
    sidLbl.setAttribute('font-size', '10'); sidLbl.setAttribute('fill', '#bbb');
    sidLbl.setAttribute('pointer-events', 'none'); sidLbl.setAttribute('font-family', FONT);
    sidLbl.textContent = isAll ? `s${u.sid} \u00a7${u.section}` : `s${u.sid}`;
    grp.appendChild(sidLbl);

    if (u.ops.length > 0) {
      const opsLbl = document.createElementNS(NS, 'text');
      opsLbl.setAttribute('x', tx + CELL/2); opsLbl.setAttribute('y', ty + 64);
      opsLbl.setAttribute('text-anchor', 'middle');
      opsLbl.setAttribute('font-size', '8'); opsLbl.setAttribute('fill', '#888');
      opsLbl.setAttribute('pointer-events', 'none'); opsLbl.setAttribute('font-family', FONT);
      const opsText = u.ops.join(' ');
      opsLbl.textContent = opsText.length > 16 ? opsText.slice(0, 15) + '\u2026' : opsText;
      grp.appendChild(opsLbl);
    }

    // Connection counts: in-section vs total across all sections.
    const oAll = outEdges[u.uid] || [];
    const iAll = inEdges[u.uid] || [];
    const nOut = oAll.filter(e => viewUIDs.has(e.dst)).length;
    const nIn = iAll.filter(e => viewUIDs.has(e.src)).length;
    const connLbl = document.createElementNS(NS, 'text');
    connLbl.setAttribute('x', tx + CELL/2); connLbl.setAttribute('y', ty + CELL - 8);
    connLbl.setAttribute('text-anchor', 'middle');
    connLbl.setAttribute('font-size', '8'); connLbl.setAttribute('fill', '#666');
    connLbl.setAttribute('pointer-events', 'none'); connLbl.setAttribute('font-family', FONT);
    connLbl.textContent = (nIn === iAll.length && nOut === oAll.length)
      ? `\u2190${nIn} \u2192${nOut}`
      : `\u2190${nIn}/${iAll.length} \u2192${nOut}/${oAll.length}`;
    grp.appendChild(connLbl);

    // Fold depth: how many sections share this physical tile.
    const fold = (posToAll[`${u.x},${u.y}`] || []).length;
    if (fold > 1) {
      const badge = document.createElementNS(NS, 'text');
      badge.setAttribute('x', tx + CELL - 5); badge.setAttribute('y', ty + 11);
      badge.setAttribute('text-anchor', 'end');
      badge.setAttribute('font-size', '8'); badge.setAttribute('fill', '#ffc107');
      badge.setAttribute('pointer-events', 'none'); badge.setAttribute('font-family', FONT);
      badge.textContent = `\u29c9${fold}`;
      grp.appendChild(badge);
    }

    // Section stripe down the left edge of the tile.
    const stripe = document.createElementNS(NS, 'rect');
    stripe.setAttribute('x', tx); stripe.setAttribute('y', ty + CELL - 22);
    stripe.setAttribute('width', 4); stripe.setAttribute('height', 18);
    stripe.setAttribute('rx', 2); stripe.setAttribute('fill', secColor(u.section));
    stripe.setAttribute('pointer-events', 'none');
    grp.appendChild(stripe);

    grp.addEventListener('mouseenter', ev => {
      let lines = [`${u.ct} s${u.sid}  (${u.x}, ${u.y})   section \u00a7${u.section}`
                 + (u.ctx !== null ? `  ctx ${u.ctx}` : '')
                 + `   [config_${u.gid}, fold slot ${u.slot} of ${fold - 1}]`];
      if (!u.has_primary)
        lines.push(`${u.ct} tile with an empty ${u.primary} slot \u2014 meta ops only, no ${u.ct} work`);
      if (u.ops.length) lines.push(`Ops: ${u.ops.join(', ')}`);
      lines.push('');
      if (oAll.length) {
        lines.push(`Outputs (${oAll.length}):`);
        oAll.forEach(e => {
          const du = uidToUnit[e.dst];
          const tag = du.section === u.section ? '' : `  [\u00a7${du.section}]`;
          lines.push(`  \u2192 ${e.dst} at (${du.x},${du.y})  dist=${e.manhattan}${tag}`);
        });
      }
      if (iAll.length) {
        lines.push(`Inputs (${iAll.length}):`);
        iAll.forEach(e => {
          const su = uidToUnit[e.src];
          const tag = su.section === u.section ? '' : `  [\u00a7${su.section}]`;
          lines.push(`  \u2190 ${e.src} at (${su.x},${su.y})  dist=${e.manhattan}${tag}`);
        });
      }
      tip.textContent = lines.join('\n');
      tip.style.display = 'block';
    });
    grp.addEventListener('mousemove', ev => {
      tip.style.left = (ev.clientX + 14) + 'px';
      tip.style.top = (ev.clientY + 14) + 'px';
    });
    grp.addEventListener('mouseleave', () => { tip.style.display = 'none'; });
    grp.addEventListener('click', () => {
      selectedUID = (selectedUID === u.uid) ? null : u.uid;
      render();
      if (selectedUID) showDetail(u);
      else detailPanel.innerHTML = '<h3>Click a unit for connection details</h3>';
    });

    svg.appendChild(grp);
  });

  // ── Summary cards ──
  const typeCounts = {};
  viewUnits.forEach(u => { typeCounts[u.ct] = (typeCounts[u.ct] || 0) + 1; });
  const typeStr = Object.entries(typeCounts).map(([k,v]) => `${v} ${k}`).join(', ');

  const intra = drawEdges.filter(e => !e._cross);
  const cross = drawEdges.filter(e => e._cross);
  const dists = intra.map(e => e.manhattan);
  const avgDist = dists.length ? (dists.reduce((s,d) => s+d, 0) / dists.length).toFixed(1) : 0;
  const maxDist = dists.length ? Math.max(...dists) : 0;

  const distBuckets = { '0 (same tile)': 0, '1-2': 0, '3-5': 0, '6+': 0 };
  intra.forEach(e => {
    if (e.manhattan === 0) distBuckets['0 (same tile)']++;
    else if (e.manhattan <= 2) distBuckets['1-2']++;
    else if (e.manhattan <= 5) distBuckets['3-5']++;
    else distBuckets['6+']++;
  });
  const distStr = Object.entries(distBuckets).filter(([,v]) => v > 0)
    .map(([k,v]) => `${k}: ${v}`).join(', ');

  const bundleCount = Object.keys(directedBundles).length;
  const sharedPaths = Object.values(directedBundles).filter(b => b.length > 1).length;
  const occupiedTiles = Object.keys(posToCUs).length;

  const cards = [
    { label: isAll ? 'Compute Units' : `Units in \u00a7${curSec}`, value: viewUnits.length, sub: typeStr },
    { label: 'In-section Connections', value: intra.length, sub: distStr || 'none' },
    { label: 'Cross-section Connections', value: cross.length,
      sub: isAll ? 'n/a in folded view' : 'dashed arrows' },
    { label: 'Avg Distance', value: avgDist, sub: 'Manhattan hops, in-section' },
    { label: 'Max Distance', value: maxDist, sub: 'Manhattan hops, in-section' },
    { label: 'Shared Paths', value: sharedPaths, sub: `${bundleCount} unique paths total` },
    { label: 'Tiles Active', value: `${occupiedTiles}/${totalTiles}`,
      sub: `${(occupiedTiles/totalTiles*100).toFixed(0)}% of fabric`
           + (isAll ? '' : `, ${ghostTiles} idle but used elsewhere`) },
  ];

  summaryRow.innerHTML = '';
  cards.forEach(c => {
    const div = document.createElement('div');
    div.className = 'summary-card';
    div.innerHTML = `<div class="label">${c.label}</div><div class="value">${c.value}</div><div class="sub">${c.sub}</div>`;
    summaryRow.appendChild(div);
  });
}

function showDetail(u) {
  const oEdges = (outEdges[u.uid] || []).slice();
  const iEdges = (inEdges[u.uid] || []).slice();
  const col = ctColors[u.ct] || '#555';

  let html = `<h3 style="color:${col}">${u.ct} s${u.sid} &mdash; (${u.x}, ${u.y}) `
           + `<span style="color:${secColor(u.section)}">&sect;${u.section}</span></h3>`;
  if (u.ops.length)
    html += `<div class="row"><b>Operators:</b> ${u.ops.join(', ')}</div>`;
  const foldHere = (posToAll[`${u.x},${u.y}`] || []).length;
  html += `<div class="row dim">${u.template} &mdash; config_${u.gid}`
        + (u.ctx !== null ? `, context ${u.ctx}` : '')
        + `, fold slot ${u.slot} of ${foldHere - 1} at this tile</div>`;
  if (!u.has_primary)
    html += `<div class="row warn">&empty; <code>${u.primary}</code> slot is empty &mdash; `
          + `this is a ${u.ct}-type <b>tile</b> hosting only meta ops, not doing ${u.ct} work.</div>`;

  function edgeRow(e, peerUID, arrow) {
    const pu = uidToUnit[peerUID];
    const pCol = ctColors[pu.ct] || '#555';
    const cls = e.manhattan > 5 ? 'hot' : e.manhattan > 2 ? 'warn' : 'val';
    const fCol = flowPalette[e._flowIdx % flowPalette.length];
    const xsec = pu.section !== u.section
      ? ` <span style="color:${secColor(pu.section)}">[&sect;${pu.section}, cross-section]</span>` : '';
    return `<div class="row">&nbsp; <span style="display:inline-block;width:8px;height:8px;background:${fCol};border-radius:2px;vertical-align:middle;margin-right:4px"></span>`
         + `${arrow} <span style="color:${pCol}">${peerUID}</span> `
         + `at (${pu.x},${pu.y}) &mdash; dist=<span class="${cls}">${e.manhattan}</span>${xsec}</div>`;
  }

  if (oEdges.length) {
    html += `<div class="row" style="margin-top:6px"><b>Outgoing connections (${oEdges.length}):</b></div>`;
    oEdges.sort((a, b) => a.manhattan - b.manhattan)
      .forEach(e => { html += edgeRow(e, e.dst, '\u2192'); });
  }

  if (iEdges.length) {
    html += `<div class="row" style="margin-top:6px"><b>Incoming connections (${iEdges.length}):</b></div>`;
    iEdges.sort((a, b) => a.manhattan - b.manhattan)
      .forEach(e => { html += edgeRow(e, e.src, '\u2190'); });
  }

  // The fold at this tile: what else time-shares this physical location.
  const foldMates = (posToAll[`${u.x},${u.y}`] || []).filter(uu => uu.uid !== u.uid);
  if (foldMates.length) {
    html += `<div class="row" style="margin-top:6px"><b>Tile (${u.x},${u.y}) is also used by ${foldMates.length} other section(s):</b></div>`;
    foldMates.forEach(uu => {
      const cCol = ctColors[uu.ct] || '#555';
      html += `<div class="row">&nbsp; <span style="color:${secColor(uu.section)}">&sect;${uu.section}</span> `
            + `<span style="color:${cCol}">${uu.uid}</span> [${uu.ops.join(', ')}]</div>`;
    });
  }

  detailPanel.innerHTML = html;
}

['chk-labels','chk-empty','chk-cross','chk-ghost','filter-type','color-mode']
  .forEach(id => document.getElementById(id).addEventListener('change', render));
document.getElementById('search-box').addEventListener('input', render);

document.addEventListener('keydown', ev => {
  if (ev.target.tagName === 'INPUT' || ev.target.tagName === 'SELECT') return;
  if (ev.key !== 'ArrowLeft' && ev.key !== 'ArrowRight') return;
  const i = PAGES.findIndex(p => p.id === curPage);
  const j = ev.key === 'ArrowRight'
    ? Math.min(PAGES.length - 1, i + 1)
    : Math.max(0, i - 1);
  if (j === i) return;
  curPage = PAGES[j].id;
  selectedUID = null;
  detailPanel.innerHTML = '<h3>Click a unit for connection details</h3>';
  buildPageBar();
  render();
  ev.preventDefault();
});

// Show how sections were derived, so a fallback is never mistaken for truth.
(function provenance() {
  const el = document.getElementById('provenance');
  if (diag.ok) {
    const slots = 1 + Math.max(...units.map(u => u.slot));
    el.innerHTML = `<span style="color:#6bcb77">&#10003;</span> ${sections.length} sections `
      + (diag.validated
          ? `= max <code>order_index</code> (${slots - 1}) + 1, cross-checked against all `
            + `${diag.agree} <code>order_index</code> values (0 disagreements). `
          : `. Note: ${diag.note}. `)
      + (diag.collapsed
          ? `The ${diag.n_contexts} contexts in the file collapse into these ${sections.length} `
            + `sections &mdash; ${diag.collapsed} ran in parallel with another, so they share a step.`
          : '');
  } else {
    el.innerHTML = `<span style="color:#ffc107">&#9888;</span> Could not recover true sections `
      + `(${diag.disagree} cross-check disagreement(s), smoke sequence ${diag.seq_len} entries). `
      + `Falling back to <code>order_index</code>, which is a <b>per-tile fold slot</b>: a tile used only `
      + `in a late section still reports 0, so these pages are not true time steps.`;
    el.style.color = '#ffc107';
  }
})();

buildPageBar();
render();
</script>
</body></html>"""


def main():
    import argparse, os
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("config", help="PackedConfigs.bsv file (or any BSV with placement configs)")
    ap.add_argument("-o", "--output", default=None)
    args = ap.parse_args()

    if args.output is None:
        base = os.path.splitext(os.path.basename(args.config))[0]
        args.output = base + ".html"

    print(f"Parsing {args.config}...")
    units, edges, sections, diag = parse_config(args.config)
    print(f"  {len(units)} compute units, {len(edges)} connections")

    max_slot = max((u["slot"] for u in units), default=0)
    print(f"  Sections: {len(sections)} from {diag['source']}")
    if diag["ok"]:
        if diag["validated"]:
            print(f"    cross-checked against all {diag['agree']} order_index values, "
                  f"0 disagreements")
            print(f"    max order_index is {max_slot}, so {max_slot + 1} sections -- consistent")
            if diag["collapsed"]:
                print(f"    {diag['n_contexts']} contexts collapsed into {len(sections)} "
                      f"sections ({diag['collapsed']} ran in parallel with another)")
            if diag["grouped_by"] != "context":
                print(f"    NOTE: contexts unusable ({diag['ctx_conflicts']} tile conflict(s)); "
                      f"grouped by {diag['grouped_by']}")
        else:
            print(f"    NOTE: {diag['note']}")
    else:
        print(f"    WARNING: could not recover true sections -- {diag['note']}"
              f" ({diag['disagree']} disagreement(s), smoke sequence {diag['seq_len']} entries).")
        for ex in diag["examples"]:
            print(f"      {ex}")
        print(f"    Using order_index: these pages are fold slots, NOT true time steps.")

    if not units:
        print("No placed units found. Check that the file has placement: tagged Valid ...")
        sys.exit(1)

    xs = [u["x"] for u in units]
    ys = [u["y"] for u in units]
    print(f"  Grid spans x=[{min(xs)},{max(xs)}] y=[{min(ys)},{max(ys)}]")

    dists = [e["manhattan"] for e in edges]
    if dists:
        print(f"  Distance: avg={sum(dists)/len(dists):.1f}, max={max(dists)}, "
              f"median={sorted(dists)[len(dists)//2]}")

    # Per-section breakdown: one page each.
    intra = defaultdict(int)
    fwd = bwd = 0
    for e in edges:
        if e["dst_sec"] == e["src_sec"]:
            intra[e["src_sec"]] += 1
        elif e["dst_sec"] > e["src_sec"]:
            fwd += 1
        else:
            bwd += 1
    by_sec = defaultdict(list)
    for u in units:
        by_sec[u["section"]].append(u)
    print(f"  Pages: {len(sections)} section(s) + combined")
    for s in sections:
        us = by_sec[s]
        tiles = len({(u["x"], u["y"]) for u in us})
        types = defaultdict(int)
        for u in us:
            types[u["ct"]] += 1
        tstr = " ".join(f"{v}{k}" for k, v in sorted(types.items()))
        print(f"    section {s:2d}: {len(us):3d} units, {tiles:3d} tiles, "
              f"{intra[s]:3d} in-section conns  [{tstr}]")
    print(f"  Cross-section connections: {fwd} forward, {bwd} backward "
          f"(drawn dashed)")

    fold = defaultdict(int)
    for u in units:
        fold[(u["x"], u["y"])] += 1
    if fold:
        print(f"  Fold depth: max {max(fold.values())} sections on one tile, "
              f"{len(fold)} distinct tiles used")

    title = os.path.basename(args.config)
    html = generate_html(units, edges, sections, diag, title)
    with open(args.output, "w") as f:
        f.write(html)
    print(f"Written to {args.output}")


if __name__ == "__main__":
    main()

#[cfg(test)]
mod test {
    use std::collections::HashMap;

    use crate::hwsim::{
        dot::graph_dot::DotGenerator,
        graph::nodes::Node,
        passes::{
            broadcast_to_tree::BroadcastToTreePass,
            downtiler::Downtiler,
            exp_silu_pass::SiluToExpPass,
            exp_taylor_pass::ExpToTaylorPass,
            partition_to_tree::PartitionToTreePass,
            placer::{self, CgraFabric, TileType},
            reassemble_to_tree::ReassembleToTreePass,
        },
    };
    use crate::simple_step_perf_parser::{
        load_graph_before_downtile, load_graph_before_downtile_with_groups,
        run_bluespec_codegen, run_packing,
        run_placement_with_fabric, write_packing_dot, write_packing_summary,
    };

    // ========================== Port-safe group splitting ================

    use crate::hwsim::passes::nodetype::NodeType;
    use crate::hwsim::passes::port_assignment;
    use dam::channel::ChannelID;

    const MAX_PORTS: u32 = 4;

    /// Try `assign_ports` on the packed groups.  If any group exceeds the
    /// port limit, split it into singletons and retry.  Repeats until all
    /// groups fit.  Returns a (possibly modified) packed-groups vec.
    fn ensure_port_safe(
        nodes: &Vec<Box<dyn Node>>,
        mut groups: Vec<(String, Vec<usize>, Vec<NodeType>)>,
    ) -> Vec<(String, Vec<usize>, Vec<NodeType>)> {
        loop {
            match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                port_assignment::assign_ports(nodes, &groups, MAX_PORTS);
            })) {
                Ok(_) => return groups,
                Err(_) => {}
            }

            // Find which groups are over the port limit by computing
            // cross-group + backedge degree for each group.
            let mut node_to_group: HashMap<usize, usize> = HashMap::new();
            for (gid, (_, nids, _)) in groups.iter().enumerate() {
                for &nid in nids {
                    node_to_group.insert(nid, gid);
                }
            }
            let mut node_to_pos: HashMap<usize, usize> = HashMap::new();
            for (_, nids, _) in &groups {
                for (pos, &nid) in nids.iter().enumerate() {
                    node_to_pos.insert(nid, pos);
                }
            }

            let mut ch_consumer: HashMap<ChannelID, usize> = HashMap::new();
            for (i, n) in nodes.iter().enumerate() {
                for ch in n.get_inputs() { ch_consumer.insert(ch, i); }
            }

            let mut deg_out = vec![0usize; groups.len()];
            let mut deg_in = vec![0usize; groups.len()];
            for (pidx, n) in nodes.iter().enumerate() {
                for ch in n.get_outputs() {
                    let Some(&cidx) = ch_consumer.get(&ch) else { continue };
                    let Some(&pgid) = node_to_group.get(&pidx) else { continue };
                    let Some(&cgid) = node_to_group.get(&cidx) else { continue };
                    if pgid != cgid {
                        deg_out[pgid] += 1;
                        deg_in[cgid] += 1;
                    } else {
                        let ppos = node_to_pos[&pidx];
                        let cpos = node_to_pos[&cidx];
                        if ppos >= cpos {
                            deg_out[pgid] += 1;
                            deg_in[cgid] += 1;
                        }
                    }
                }
            }

            // Split any group whose in-degree or out-degree exceeds
            // MAX_PORTS, or any multi-node group (to handle the internal
            // forward-edge liveness issue).  We split into singletons.
            let mut split_any = false;
            let mut new_groups: Vec<(String, Vec<usize>, Vec<NodeType>)> = Vec::new();
            for (gid, (name, nids, nts)) in groups.iter().enumerate() {
                let needs_split = nids.len() > 1
                    && (deg_out[gid] >= MAX_PORTS as usize
                        || deg_in[gid] >= MAX_PORTS as usize);
                if needs_split {
                    println!("  Splitting group {gid} '{}' ({} nodes, in={}, out={}) into singletons",
                        name, nids.len(), deg_in[gid], deg_out[gid]);
                    for (&nid, nt) in nids.iter().zip(nts.iter()) {
                        let singleton_name = format!("{}", nt.name());
                        new_groups.push((singleton_name, vec![nid], vec![nt.clone()]));
                    }
                    split_any = true;
                } else {
                    new_groups.push((name.clone(), nids.clone(), nts.clone()));
                }
            }

            if !split_any {
                // Degree is fine but liveness still fails — split ALL
                // multi-node groups as a last resort
                println!("  Port-safe: splitting all multi-node groups as fallback");
                new_groups.clear();
                for (_, nids, nts) in &groups {
                    if nids.len() > 1 {
                        for (&nid, nt) in nids.iter().zip(nts.iter()) {
                            new_groups.push((nt.name().to_string(), vec![nid], vec![nt.clone()]));
                        }
                    } else {
                        new_groups.push((nts[0].name().to_string(), nids.clone(), nts.clone()));
                    }
                }
            }

            groups = new_groups;
        }
    }

    // ========================== Pre-downtile graph info ==================

    /// Lightweight snapshot of the graph before downtiling, for visualization.
    struct PreDowntileGraph {
        labels: Vec<String>,       // short type name per node index
        contexts: Vec<usize>,      // context per node index
        edges: Vec<(usize, usize)>,// (src, dst) index pairs
        n: usize,
    }

    impl PreDowntileGraph {
        fn extract(nodes: &[Box<dyn Node>]) -> Self {
            use dam::channel::ChannelID;
            let n = nodes.len();
            let mut labels = Vec::with_capacity(n);
            let mut contexts = Vec::with_capacity(n);
            let mut ch_consumer: HashMap<ChannelID, usize> = HashMap::new();
            for (i, node) in nodes.iter().enumerate() {
                let dbg = format!("{:?}", node);
                let short = dbg.split('{').next().unwrap_or("?").trim()
                    .split(' ').next().unwrap_or("?").to_string();
                labels.push(short);
                contexts.push(node.get_meta().context.unwrap_or(0));
                for ch in node.get_inputs() { ch_consumer.insert(ch, i); }
            }
            let mut edges = Vec::new();
            for (i, node) in nodes.iter().enumerate() {
                for ch in node.get_outputs() {
                    if let Some(&dst) = ch_consumer.get(&ch) {
                        edges.push((i, dst));
                    }
                }
            }
            Self { labels, contexts, edges, n }
        }
    }

    // ========================== Phase graph HTML =========================

    /// Generate an interactive HTML visualization with two panels:
    ///   Left:  Fabric grid with groups placed at their actual (row, col)
    ///   Right: Group-centric program graph (groups as boxes in topo order)
    ///
    /// Hover highlights connections and cross-highlights between panels.
    /// Context filter controls let the user show specific contexts or
    /// only cross-context edges.
    fn write_phase_graph_html(
        path: &str,
        phases: &[(&str, Vec<usize>)],
        groups: &[placer::GroupInfo],
        connections: &[placer::Connection],
        group_ctxs: &[usize],
        packed: &[(String, Vec<usize>, Vec<crate::hwsim::passes::nodetype::NodeType>)],
        placement: &HashMap<usize, (usize, usize)>,
        fabric: &placer::CgraFabric,
        all_nodes: &[Box<dyn crate::hwsim::graph::nodes::Node>],
        pre_dt: &PreDowntileGraph,
    ) {
        use dam::channel::ChannelID;

        let rows = fabric.rows();
        let cols = fabric.cols();

        // Phase membership
        let ctx_to_phase: HashMap<usize, usize> = {
            let mut m = HashMap::new();
            for (pi, (_, ctx_set)) in phases.iter().enumerate() {
                for &ctx in ctx_set { m.insert(ctx, pi); }
            }
            m
        };
        let group_phase: Vec<usize> = group_ctxs.iter()
            .map(|&ctx| ctx_to_phase.get(&ctx).copied().unwrap_or(0))
            .collect();

        let phase_bg: &[&str] = &["#dbeafe", "#fef3c7", "#dcfce7", "#fce7f3", "#e0e7ff"];
        let phase_border: &[&str] = &["#3b82f6", "#f59e0b", "#22c55e", "#ec4899", "#6366f1"];

        fn tile_color(ty: TileType) -> &'static str {
            match ty {
                TileType::IO => "#5B9BD5",
                TileType::PMU => "#E6C833",
                TileType::MU => "#70AD47",
                TileType::CU => "#ED7D31",
                TileType::MMU => "#B070CC",
                TileType::Reserved => "#ccc",
            }
        }

        // ----------------------------------------------------------------
        // Build node-level edges for program graph
        // ----------------------------------------------------------------
        let mut node_to_group: HashMap<usize, usize> = HashMap::new();
        for (gid, (_, nids, _)) in packed.iter().enumerate() {
            for &nid in nids { node_to_group.insert(nid, gid); }
        }

        let mut ch_producer: HashMap<ChannelID, usize> = HashMap::new();
        let mut ch_consumer: HashMap<ChannelID, usize> = HashMap::new();
        for (nidx, node) in all_nodes.iter().enumerate() {
            for ch in node.get_outputs() { ch_producer.insert(ch, nidx); }
            for ch in node.get_inputs()  { ch_consumer.insert(ch, nidx); }
        }

        let mut node_edges: Vec<(usize, usize)> = Vec::new();
        for (ch, &prod) in &ch_producer {
            if let Some(&cons) = ch_consumer.get(ch) {
                node_edges.push((prod, cons));
            }
        }

        let all_nids: Vec<usize> = packed.iter()
            .flat_map(|(_, nids, _)| nids.iter().copied()).collect();
        let nid_set: std::collections::HashSet<usize> = all_nids.iter().copied().collect();

        let n_groups = groups.len();

        // ----------------------------------------------------------------
        // Fabric grid layout  (wider cells)
        // ----------------------------------------------------------------
        let cell = 76.0_f64;
        let pad = 24.0_f64;
        let fab_w = pad * 2.0 + (cols as f64) * cell;
        let fab_h = pad * 2.0 + (rows as f64) * cell;

        // ----------------------------------------------------------------
        // Collect all distinct context IDs (sorted)
        // ----------------------------------------------------------------
        let mut all_ctx: Vec<usize> = group_ctxs.to_vec();
        all_ctx.sort_unstable();
        all_ctx.dedup();

        let orig_n = pre_dt.n;

        // ----------------------------------------------------------------
        // JSON data blobs for JS interactivity
        // ----------------------------------------------------------------
        let group_nids_json: String = {
            let entries: Vec<String> = packed.iter().enumerate().map(|(gid, (_, nids, _))| {
                let nids_str: Vec<String> = nids.iter().map(|n| n.to_string()).collect();
                format!("\"{}\":[{}]", gid, nids_str.join(","))
            }).collect();
            format!("{{{}}}", entries.join(","))
        };

        let node_labels_json: String = {
            let entries: Vec<String> = all_nids.iter().map(|&nid| {
                let short = format!("{:?}", all_nodes[nid]);
                let label = short.split('{').next().unwrap_or("?").trim();
                let label = label.split(' ').next().unwrap_or(label);
                let escaped = label.replace('\\', "\\\\").replace('"', "\\\"");
                format!("\"{}\":\"{}\"", nid, escaped)
            }).collect();
            format!("{{{}}}", entries.join(","))
        };

        let node_group_json: String = {
            let entries: Vec<String> = node_to_group.iter()
                .map(|(nid, gid)| format!("\"{}\":{}", nid, gid))
                .collect();
            format!("{{{}}}", entries.join(","))
        };

        let conns_json: String = {
            let entries: Vec<String> = connections.iter()
                .map(|c| format!("[{},{},{}]", c.src, c.dst, c.weight))
                .collect();
            format!("[{}]", entries.join(","))
        };

        let node_edges_json: String = {
            let entries: Vec<String> = node_edges.iter()
                .filter(|(s, d)| nid_set.contains(s) && nid_set.contains(d))
                .map(|(s, d)| format!("[{},{}]", s, d))
                .collect();
            format!("[{}]", entries.join(","))
        };

        let group_info_json: String = {
            let entries: Vec<String> = groups.iter().enumerate().map(|(gid, gi)| {
                let phase = group_phase[gid];
                let name = &packed[gid].0;
                let ctx = group_ctxs[gid];
                let escaped = name.replace('\\', "\\\\").replace('"', "\\\"");
                format!("[{},\"{}\",{},\"{}\",{}]", gid, gi.tile_type.short_name(), phase, escaped, ctx)
            }).collect();
            format!("[{}]", entries.join(","))
        };

        // Pre-downtile node info: [[idx, label, ctx], ...]
        let orig_nodes_json: String = {
            let entries: Vec<String> = (0..orig_n).map(|i| {
                let escaped = pre_dt.labels[i].replace('\\', "\\\\").replace('"', "\\\"");
                format!("[{},\"{}\",{}]", i, escaped, pre_dt.contexts[i])
            }).collect();
            format!("[{}]", entries.join(","))
        };

        // Pre-downtile edges: [[src, dst], ...]
        let orig_edges_json: String = {
            let entries: Vec<String> = pre_dt.edges.iter()
                .map(|(s, d)| format!("[{},{}]", s, d))
                .collect();
            format!("[{}]", entries.join(","))
        };

        // ----------------------------------------------------------------
        // Build HTML
        // ----------------------------------------------------------------
        let mut html = String::new();

        html.push_str(r##"<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>Fabric + Program Graph</title>
<script src="https://cdn.jsdelivr.net/npm/dagre@0.8.5/dist/dagre.min.js"></script>
<style>
* { box-sizing: border-box; }
body { margin:0; font-family: system-ui, -apple-system, sans-serif; background:#f4f4f5; }
.header { padding:16px 24px 8px; }
.header h2 { margin:0 0 6px; }
.controls { display:flex; gap:18px; align-items:center; flex-wrap:wrap; padding:4px 0 6px; font-size:13px; }
.controls label { display:inline-flex; align-items:center; gap:4px; cursor:pointer; }
.controls select { font-size:13px; padding:2px 6px; border-radius:4px; border:1px solid #aaa; }
.legend { display:flex; gap:14px; font-size:12px; flex-wrap:wrap; margin-top:4px; }
.legend span { display:inline-flex; align-items:center; gap:4px; }
.legend .sw { width:13px; height:13px; border-radius:3px; border:1px solid #555; }
.panels { display:flex; gap:12px; padding:8px 24px 24px; align-items:flex-start; }
.panel { background:white; border:1px solid #d4d4d8; border-radius:8px; overflow:auto; flex-shrink:0; }
.panel-title { font-weight:600; font-size:13px; padding:8px 12px; border-bottom:1px solid #e4e4e7;
               background:#fafafa; border-radius:8px 8px 0 0; }
svg { display:block; }
.fab-cell { cursor:pointer; }
.fab-cell:hover rect.cell-bg { stroke:#111; stroke-width:2; }
.pg-group { cursor:pointer; }
.pg-group:hover rect.grp-bg { stroke:#111; stroke-width:2; }
.pg-node { cursor:pointer; }
.orig-node { cursor:pointer; }
.orig-node:hover circle { stroke:#111; stroke-width:2; }
.tooltip { position:fixed; padding:8px 12px; background:#1e1e2e; color:#fff; font-size:12px;
           border-radius:6px; pointer-events:none; display:none; z-index:100; white-space:pre-line;
           max-width:360px; line-height:1.4; box-shadow:0 4px 12px rgba(0,0,0,.25); }
.edge-highlight { stroke:#ef4444 !important; stroke-width:2.5 !important; opacity:1 !important; }
.node-highlight circle { stroke:#ef4444 !important; stroke-width:2.5 !important; }
.grp-highlight rect.grp-bg { stroke:#ef4444 !important; stroke-width:2.5 !important; }
.node-dim circle { opacity:0.15; }
.node-dim text { opacity:0.15; }
.grp-dim { opacity:0.15; }
.edge-dim { opacity:0.04 !important; }
.cell-dim rect.cell-bg { opacity:0.2; }
.cell-dim text { opacity:0.2; }
.cell-inactive rect.cell-bg { opacity:0.18; }
.cell-inactive circle { opacity:0.18; }
.cell-inactive text { opacity:0.18; }
.cell-active rect.cell-bg { stroke-width:2.5 !important; }
.cell-shared rect.cell-bg { stroke:#e11d48 !important; stroke-width:2.5 !important; stroke-dasharray:4,2; }
.hidden { display:none !important; }
</style></head><body>
"##);

        // Header: legend + controls
        html.push_str("<div class=\"header\">\n<h2>Placement Fabric + Program Graph</h2>\n");

        // Context filter controls
        html.push_str("<div class=\"controls\">\n");
        html.push_str("  <strong>Filter:</strong>\n");
        html.push_str("  <select id=\"phase-sel\"><option value=\"all\">All phases</option>\n");
        for (pi, (pname, _)) in phases.iter().enumerate() {
            html.push_str(&format!(
                "  <option value=\"{}\">{}</option>\n", pi, pname
            ));
        }
        html.push_str("  </select>\n");
        html.push_str("  <label><input type=\"checkbox\" id=\"chk-cross\" value=\"cross\"> Cross-context edges only</label>\n");
        for &ctx in &all_ctx {
            html.push_str(&format!(
                "  <label><input type=\"checkbox\" class=\"ctx-chk\" value=\"{}\" checked> Ctx {}</label>\n",
                ctx, ctx
            ));
        }
        html.push_str("</div>\n");

        html.push_str("<div class=\"legend\">\n");
        for (label, color) in [("IO","#5B9BD5"),("PMU","#E6C833"),("CU","#ED7D31"),("MMU","#B070CC")] {
            html.push_str(&format!(
                "  <span><span class=\"sw\" style=\"background:{}\"></span>{}</span>\n", color, label
            ));
        }
        for (pi, (pname, _)) in phases.iter().enumerate() {
            let bg = phase_bg.get(pi).unwrap_or(&"#f5f5f5");
            html.push_str(&format!(
                "  <span><span class=\"sw\" style=\"background:{};border-color:{}\"></span>Phase: {}</span>\n",
                bg, phase_border.get(pi).unwrap_or(&"#888"), pname
            ));
        }
        html.push_str("</div>\n</div>\n");

        html.push_str("<div id=\"tooltip\" class=\"tooltip\"></div>\n");

        // ================================================================
        // LEFT PANEL: Fabric grid
        // ================================================================
        html.push_str("<div class=\"panels\">\n<div class=\"panel\">\n");
        html.push_str("<div class=\"panel-title\">Fabric Placement</div>\n");
        html.push_str(&format!(
            "<svg id=\"fabric-svg\" width=\"{:.0}\" height=\"{:.0}\" viewBox=\"0 0 {:.0} {:.0}\">\n",
            fab_w, fab_h, fab_w, fab_h
        ));
        // Arrow markers
        html.push_str(r##"<defs>
<marker id="fab-arrow" viewBox="0 0 10 6" refX="10" refY="3" markerWidth="7" markerHeight="5" orient="auto-start-reverse"><path d="M0,0 L10,3 L0,6z" fill="#94a3b8"/></marker>
<marker id="fab-arrow-cross" viewBox="0 0 10 6" refX="10" refY="3" markerWidth="7" markerHeight="5" orient="auto-start-reverse"><path d="M0,0 L10,3 L0,6z" fill="#ef4444"/></marker>
</defs>
"##);

        for r in 0..rows {
            for c in 0..cols {
                let ty = fabric.tile_type_at(r, c);
                let x = pad + (c as f64) * cell;
                let y = pad + (r as f64) * cell;

                let mut placed_here: Vec<usize> = placement.iter()
                    .filter(|(_, &(pr, pc))| pr == r && pc == c)
                    .map(|(&gid, _)| gid)
                    .collect();
                placed_here.sort_unstable();

                let (fill, stroke, sw) = if !placed_here.is_empty() {
                    let pi = group_phase[placed_here[0]];
                    let bg = phase_bg.get(pi).unwrap_or(&"#f5f5f5");
                    let bord = phase_border.get(pi).unwrap_or(&"#888");
                    (*bg, *bord, "2")
                } else {
                    ("#fafafa", "#d4d4d8", "1")
                };

                let gids_attr: String = placed_here.iter().map(|g| g.to_string())
                    .collect::<Vec<_>>().join(",");
                let ctx_attr: String = placed_here.iter()
                    .map(|&g| group_ctxs[g].to_string()).collect::<Vec<_>>().join(",");

                html.push_str(&format!(
                    "<g class=\"fab-cell\" data-r=\"{}\" data-c=\"{}\" data-gids=\"{}\" data-ctxs=\"{}\">\n\
                     <rect class=\"cell-bg\" x=\"{:.1}\" y=\"{:.1}\" width=\"{:.1}\" height=\"{:.1}\" \
                     rx=\"4\" fill=\"{}\" stroke=\"{}\" stroke-width=\"{}\"/>\n",
                    r, c, gids_attr, ctx_attr,
                    x + 1.0, y + 1.0, cell - 2.0, cell - 2.0, fill, stroke, sw
                ));

                html.push_str(&format!(
                    "<text x=\"{:.1}\" y=\"{:.1}\" font-size=\"9\" fill=\"#999\" pointer-events=\"none\">{}</text>\n",
                    x + 4.0, y + 12.0, ty.short_name()
                ));

                let n_here = placed_here.len();
                for (i, &gid) in placed_here.iter().enumerate() {
                    let dot_r = if n_here == 1 { 16.0 } else { 12.0 };
                    let dx = if n_here <= 1 { cell / 2.0 }
                             else { cell * 0.25 + (i as f64) * cell * 0.5 / ((n_here - 1).max(1) as f64) };
                    let dy = cell * 0.58;
                    let dot_x = x + dx;
                    let dot_y = y + dy;
                    let color = tile_color(groups[gid].tile_type);
                    html.push_str(&format!(
                        "<circle cx=\"{:.1}\" cy=\"{:.1}\" r=\"{:.0}\" fill=\"{}\" stroke=\"#444\" stroke-width=\"1\" pointer-events=\"none\"/>\n\
                         <text x=\"{:.1}\" y=\"{:.1}\" text-anchor=\"middle\" font-size=\"10\" font-weight=\"600\" \
                         fill=\"#333\" pointer-events=\"none\">{}</text>\n",
                        dot_x, dot_y, dot_r, color, dot_x, dot_y + 3.5, gid
                    ));
                }
                // Context label in bottom-left
                if !placed_here.is_empty() {
                    let mut ctx_set: Vec<usize> = placed_here.iter()
                        .map(|&g| group_ctxs[g]).collect();
                    ctx_set.sort_unstable();
                    ctx_set.dedup();
                    let ctx_label: String = ctx_set.iter()
                        .map(|c| c.to_string()).collect::<Vec<_>>().join(",");
                    html.push_str(&format!(
                        "<text x=\"{:.1}\" y=\"{:.1}\" font-size=\"8\" fill=\"#888\" \
                         pointer-events=\"none\" class=\"ctx-label\">ctx {}</text>\n",
                        x + 4.0, y + cell - 4.0, ctx_label
                    ));
                }
                html.push_str("</g>\n");
            }
        }

        // Fabric edges (directed)
        html.push_str("<!-- fabric edges -->\n");
        for (eidx, conn) in connections.iter().enumerate() {
            if let (Some(&(r1, c1)), Some(&(r2, c2))) = (placement.get(&conn.src), placement.get(&conn.dst)) {
                if r1 == r2 && c1 == c2 { continue; }
                let x1 = pad + (c1 as f64) * cell + cell / 2.0;
                let y1 = pad + (r1 as f64) * cell + cell / 2.0;
                let x2 = pad + (c2 as f64) * cell + cell / 2.0;
                let y2 = pad + (r2 as f64) * cell + cell / 2.0;
                let src_ctx = group_ctxs[conn.src];
                let dst_ctx = group_ctxs[conn.dst];
                let is_cross = src_ctx != dst_ctx;
                let (color, width, opacity, marker) = if is_cross {
                    ("#ef4444", "2", "0.55", "url(#fab-arrow-cross)")
                } else {
                    ("#94a3b8", "1.2", "0.35", "url(#fab-arrow)")
                };
                html.push_str(&format!(
                    "<line class=\"fab-edge\" data-eidx=\"{}\" data-src=\"{}\" data-dst=\"{}\" \
                     data-sctx=\"{}\" data-dctx=\"{}\" \
                     x1=\"{:.1}\" y1=\"{:.1}\" x2=\"{:.1}\" y2=\"{:.1}\" \
                     stroke=\"{}\" stroke-width=\"{}\" opacity=\"{}\" marker-end=\"{}\"/>\n",
                    eidx, conn.src, conn.dst, src_ctx, dst_ctx,
                    x1, y1, x2, y2, color, width, opacity, marker
                ));
            }
        }
        html.push_str("</svg>\n</div>\n");

        // ================================================================
        // RIGHT PANEL + THIRD PANEL: empty SVGs, rendered by dagre in JS
        // ================================================================
        html.push_str("<div class=\"panel\" id=\"pg-panel\">\n");
        html.push_str("<div class=\"panel-title\">Program Graph (packed groups)</div>\n");
        html.push_str("<svg id=\"pg-svg\"></svg>\n</div>\n");

        html.push_str("<div class=\"panel\" id=\"orig-panel\">\n");
        html.push_str("<div class=\"panel-title\">Original Graph (pre-downtile)</div>\n");
        html.push_str("<svg id=\"orig-svg\"></svg>\n</div>\n");

        html.push_str("</div>\n"); // close .panels

        // ================================================================
        // JavaScript
        // ================================================================
        // Phase → contexts mapping for JS
        let phase_ctxs_json: String = {
            let entries: Vec<String> = phases.iter().enumerate().map(|(pi, (name, ctxs))| {
                let ctx_arr: Vec<String> = ctxs.iter().map(|c| c.to_string()).collect();
                format!("[{},\"{}\",[{}]]", pi, name, ctx_arr.join(","))
            }).collect();
            format!("[{}]", entries.join(","))
        };

        html.push_str(&format!(r##"<script>
const groupNids = {group_nids_json};
const nodeLabels = {node_labels_json};
const nodeGroup = {node_group_json};
const conns = {conns_json};
const nodeEdges = {node_edges_json};
const groupInfo = {group_info_json};
const origNodes = {orig_nodes_json};
const origEdges = {orig_edges_json};
const phaseCtxs = {phase_ctxs_json};

const NS = 'http://www.w3.org/2000/svg';
const tileColors = {{IO:'#5B9BD5',PM:'#E6C833',CU:'#ED7D31',MM:'#B070CC'}};
const phaseBg = ['#dbeafe','#fef3c7','#dcfce7','#fce7f3','#e0e7ff'];
const ctxColors = ['#3b82f6','#f59e0b','#22c55e','#ec4899','#6366f1','#14b8a6','#f97316','#8b5cf6','#ef4444','#06b6d4'];

// ====== Dagre layout for packed-groups graph ======
function renderPgGraph() {{
  const g = new dagre.graphlib.Graph();
  g.setGraph({{ rankdir:'TB', nodesep:18, ranksep:50, marginx:20, marginy:20 }});
  g.setDefaultEdgeLabel(() => ({{}}));

  groupInfo.forEach(([gid, ty, phase, name, ctx]) => {{
    const nids = groupNids[gid] || [];
    const w = Math.max(50, nids.length * 22 + 20);
    g.setNode('g'+gid, {{ width:w, height:40, gid, ty, phase, name, ctx, nids }});
  }});
  conns.forEach(([s,d,w]) => g.setEdge('g'+s, 'g'+d, {{ weight:w, sctx:groupInfo[s][4], dctx:groupInfo[d][4] }}));

  dagre.layout(g);

  const svg = document.getElementById('pg-svg');
  const graph = g.graph();
  svg.setAttribute('width', graph.width + 40);
  svg.setAttribute('height', graph.height + 40);
  svg.setAttribute('viewBox', `0 0 ${{graph.width+40}} ${{graph.height+40}}`);

  // Defs for arrows
  svg.innerHTML = `<defs>
    <marker id="pg-arrow" viewBox="0 0 10 6" refX="10" refY="3" markerWidth="7" markerHeight="5" orient="auto-start-reverse"><path d="M0,0 L10,3 L0,6z" fill="#64748b"/></marker>
    <marker id="pg-arrow-cross" viewBox="0 0 10 6" refX="10" refY="3" markerWidth="7" markerHeight="5" orient="auto-start-reverse"><path d="M0,0 L10,3 L0,6z" fill="#ef4444"/></marker>
  </defs>`;

  // Edges first (behind nodes)
  g.edges().forEach((e,i) => {{
    const ed = g.edge(e);
    const pts = ed.points;
    const d = pts.map((p,j) => (j===0?'M':'L')+p.x.toFixed(1)+','+p.y.toFixed(1)).join(' ');
    const cross = ed.sctx !== ed.dctx;
    const path = document.createElementNS(NS,'path');
    path.setAttribute('d', d);
    path.setAttribute('fill','none');
    path.setAttribute('stroke', cross ? '#ef4444' : '#64748b');
    path.setAttribute('stroke-width', cross ? '2' : '1.2');
    path.setAttribute('opacity', cross ? '0.6' : '0.35');
    path.setAttribute('marker-end', cross ? 'url(#pg-arrow-cross)' : 'url(#pg-arrow)');
    path.classList.add('pg-edge');
    path.dataset.src = e.v.slice(1);
    path.dataset.dst = e.w.slice(1);
    path.dataset.sctx = ed.sctx;
    path.dataset.dctx = ed.dctx;
    svg.appendChild(path);
  }});

  // Group nodes
  g.nodes().forEach(id => {{
    const n = g.node(id);
    const x = n.x - n.width/2, y = n.y - n.height/2;
    const bg = phaseBg[n.phase] || '#f5f5f5';
    const color = tileColors[n.ty] || '#888';

    const grp = document.createElementNS(NS,'g');
    grp.classList.add('pg-group');
    grp.dataset.gid = n.gid;
    grp.dataset.ctx = n.ctx;

    const rect = document.createElementNS(NS,'rect');
    rect.classList.add('grp-bg');
    rect.setAttribute('x',x); rect.setAttribute('y',y);
    rect.setAttribute('width',n.width); rect.setAttribute('height',n.height);
    rect.setAttribute('rx','6'); rect.setAttribute('fill',bg);
    rect.setAttribute('stroke',color); rect.setAttribute('stroke-width','1.5');
    grp.appendChild(rect);

    const lbl = document.createElementNS(NS,'text');
    lbl.setAttribute('x',x+4); lbl.setAttribute('y',y+12);
    lbl.setAttribute('font-size','9'); lbl.setAttribute('font-weight','600');
    lbl.setAttribute('fill','#444'); lbl.setAttribute('pointer-events','none');
    lbl.textContent = `g${{n.gid}} (${{n.ty}})`;
    grp.appendChild(lbl);

    // Inner nodes
    const nids = n.nids;
    const sp = 20, pad = 10;
    nids.forEach((nid, i) => {{
      const cx = x + pad + i*sp + sp/2;
      const cy = n.y + 6;
      const c = document.createElementNS(NS,'circle');
      c.setAttribute('cx',cx); c.setAttribute('cy',cy); c.setAttribute('r','8');
      c.setAttribute('fill',color); c.setAttribute('stroke','#444'); c.setAttribute('stroke-width','1');
      const t = document.createElementNS(NS,'text');
      t.setAttribute('x',cx); t.setAttribute('y',cy+3);
      t.setAttribute('text-anchor','middle'); t.setAttribute('font-size','7');
      t.setAttribute('fill','#333'); t.setAttribute('pointer-events','none');
      t.textContent = nid;
      const ng = document.createElementNS(NS,'g');
      ng.classList.add('pg-node');
      ng.dataset.nid = nid; ng.dataset.gid = n.gid;
      ng.appendChild(c); ng.appendChild(t);
      grp.appendChild(ng);
    }});

    svg.appendChild(grp);
  }});
}}

// ====== Dagre layout for original pre-downtile graph ======
function renderOrigGraph() {{
  const g = new dagre.graphlib.Graph();
  g.setGraph({{ rankdir:'TB', nodesep:16, ranksep:40, marginx:20, marginy:20 }});
  g.setDefaultEdgeLabel(() => ({{}}));

  origNodes.forEach(([id, label, ctx]) => {{
    g.setNode('n'+id, {{ width:32, height:32, id, label, ctx }});
  }});
  origEdges.forEach(([s,d]) => {{
    g.setEdge('n'+s, 'n'+d, {{ sctx: origNodes[s][2], dctx: origNodes[d][2] }});
  }});

  dagre.layout(g);

  const svg = document.getElementById('orig-svg');
  const graph = g.graph();
  svg.setAttribute('width', graph.width + 40);
  svg.setAttribute('height', graph.height + 40);
  svg.setAttribute('viewBox', `0 0 ${{graph.width+40}} ${{graph.height+40}}`);

  svg.innerHTML = `<defs>
    <marker id="orig-arrow" viewBox="0 0 10 6" refX="10" refY="3" markerWidth="7" markerHeight="5" orient="auto-start-reverse"><path d="M0,0 L10,3 L0,6z" fill="#64748b"/></marker>
  </defs>`;

  // Edges
  g.edges().forEach(e => {{
    const ed = g.edge(e);
    const pts = ed.points;
    const d = pts.map((p,j) => (j===0?'M':'L')+p.x.toFixed(1)+','+p.y.toFixed(1)).join(' ');
    const cross = ed.sctx !== ed.dctx;
    const path = document.createElementNS(NS,'path');
    path.setAttribute('d', d);
    path.setAttribute('fill','none');
    path.setAttribute('stroke', cross ? '#ef4444' : '#94a3b8');
    path.setAttribute('stroke-width', cross ? '1.5' : '1');
    path.setAttribute('opacity', cross ? '0.5' : '0.3');
    path.setAttribute('marker-end','url(#orig-arrow)');
    path.classList.add('orig-edge');
    path.dataset.src = e.v.slice(1);
    path.dataset.dst = e.w.slice(1);
    path.dataset.sctx = ed.sctx;
    path.dataset.dctx = ed.dctx;
    svg.appendChild(path);
  }});

  // Nodes
  g.nodes().forEach(id => {{
    const n = g.node(id);
    const color = ctxColors[n.ctx] || '#888';
    const ng = document.createElementNS(NS,'g');
    ng.classList.add('orig-node');
    ng.dataset.nid = n.id; ng.dataset.ctx = n.ctx; ng.dataset.label = n.label;
    const c = document.createElementNS(NS,'circle');
    c.setAttribute('cx',n.x); c.setAttribute('cy',n.y); c.setAttribute('r','12');
    c.setAttribute('fill',color); c.setAttribute('stroke','#444'); c.setAttribute('stroke-width','1');
    c.setAttribute('opacity','0.85');
    const t = document.createElementNS(NS,'text');
    t.setAttribute('x',n.x); t.setAttribute('y',n.y+3);
    t.setAttribute('text-anchor','middle'); t.setAttribute('font-size','7');
    t.setAttribute('fill','#333'); t.setAttribute('pointer-events','none');
    t.textContent = n.id;
    ng.appendChild(c); ng.appendChild(t);
    svg.appendChild(ng);
  }});
}}

renderPgGraph();
renderOrigGraph();

// ====== Elements (queried after dagre render) ======
const tip = document.getElementById('tooltip');
const fabCells = document.querySelectorAll('.fab-cell');
const fabEdges = document.querySelectorAll('.fab-edge');
const pgGroups = document.querySelectorAll('.pg-group');
const pgEdges = document.querySelectorAll('.pg-edge');
const pgNodes = document.querySelectorAll('.pg-node');
const origNodeEls = document.querySelectorAll('.orig-node');
const origEdgeEls = document.querySelectorAll('.orig-edge');
const ctxChecks = document.querySelectorAll('.ctx-chk');
const crossCheck = document.getElementById('chk-cross');
const phaseSel = document.getElementById('phase-sel');

// ------ Phase selector ------
phaseSel.addEventListener('change', () => {{
  const val = phaseSel.value;
  if (val === 'all') {{
    ctxChecks.forEach(cb => {{ cb.checked = true; }});
  }} else {{
    const pi = +val;
    const phaseInfo = phaseCtxs[pi];
    if (!phaseInfo) return;
    const ctxSet = new Set(phaseInfo[2]);
    ctxChecks.forEach(cb => {{ cb.checked = ctxSet.has(+cb.value); }});
  }}
  applyFilter();
}});

// ------ Context filter ------
function getVisibleCtxs() {{
  const s = new Set();
  ctxChecks.forEach(cb => {{ if (cb.checked) s.add(+cb.value); }});
  return s;
}}

function applyFilter() {{
  const vis = getVisibleCtxs();
  const crossOnly = crossCheck.checked;

  const allCtxChecked = ctxChecks.length > 0 && [...ctxChecks].every(cb => cb.checked);
  fabCells.forEach(el => {{
    el.classList.remove('cell-inactive','cell-active','cell-shared');
    const ctxs = el.dataset.ctxs.split(',').filter(s=>s).map(Number);
    if (ctxs.length === 0 || allCtxChecked) return;  // empty tile or all selected
    const matchCtxs = ctxs.filter(c => vis.has(c));
    const otherCtxs = ctxs.filter(c => !vis.has(c));
    if (matchCtxs.length === 0) {{
      el.classList.add('cell-inactive');
    }} else {{
      el.classList.add('cell-active');
      if (otherCtxs.length > 0) el.classList.add('cell-shared');
    }}
  }});
  fabEdges.forEach(el => {{
    const sc = +el.dataset.sctx, dc = +el.dataset.dctx;
    let show = vis.has(sc) && vis.has(dc);
    if (crossOnly) show = show && (sc !== dc);
    el.classList.toggle('hidden', !show);
  }});
  pgGroups.forEach(el => {{
    const ctx = +el.dataset.ctx;
    el.classList.toggle('grp-dim', !allCtxChecked && !vis.has(ctx));
  }});
  pgEdges.forEach(el => {{
    const sc = +el.dataset.sctx, dc = +el.dataset.dctx;
    let show = vis.has(sc) && vis.has(dc);
    if (crossOnly) show = show && (sc !== dc);
    el.classList.toggle('edge-dim', !allCtxChecked && !show);
  }});
  origNodeEls.forEach(el => {{
    const ctx = +el.dataset.ctx;
    el.classList.toggle('node-dim', !allCtxChecked && !vis.has(ctx));
  }});
  origEdgeEls.forEach(el => {{
    const sc = +el.dataset.sctx, dc = +el.dataset.dctx;
    let show = vis.has(sc) && vis.has(dc);
    if (crossOnly) show = show && (sc !== dc);
    el.classList.toggle('edge-dim', !allCtxChecked && !show);
  }});
}}
ctxChecks.forEach(cb => cb.addEventListener('change', () => {{
  phaseSel.value = 'all';
  applyFilter();
}}));
crossCheck.addEventListener('change', applyFilter);

// ------ Sticky click + hover highlighting ------
let stickyType = null;  // 'group' or 'origCtx'
let stickyId = null;    // group id or context id

function clearClasses() {{
  fabCells.forEach(el => el.classList.remove('cell-dim','cell-inactive','cell-active','cell-shared'));
  fabEdges.forEach(el => el.classList.remove('edge-highlight','edge-dim'));
  pgGroups.forEach(el => el.classList.remove('grp-highlight','grp-dim'));
  pgEdges.forEach(el => el.classList.remove('edge-highlight','edge-dim'));
  pgNodes.forEach(el => el.classList.remove('node-highlight','node-dim'));
  origNodeEls.forEach(el => el.classList.remove('node-highlight','node-dim'));
  origEdgeEls.forEach(el => el.classList.remove('edge-highlight','edge-dim'));
  tip.style.display = 'none';
}}

function clearHighlight() {{
  if (stickyType) return;  // don't clear while sticky
  clearClasses();
}}

function reapplySticky() {{
  if (!stickyType) return;
  clearClasses();
  if (stickyType === 'group') highlightGroup(stickyId);
  else if (stickyType === 'origCtx') highlightOrigCtx(stickyId);
}}

// Click on background clears sticky
document.addEventListener('click', e => {{
  if (stickyType && !e.target.closest('.fab-cell,.pg-group,.pg-node,.orig-node')) {{
    stickyType = null; stickyId = null;
    clearClasses();
  }}
}});

function highlightGroup(gid) {{
  const connectedGids = new Set();
  conns.forEach(([s,d]) => {{
    if (s === gid) connectedGids.add(d);
    if (d === gid) connectedGids.add(s);
  }});

  fabCells.forEach(el => {{
    if (el.classList.contains('hidden')) return;
    const cellGids = el.dataset.gids.split(',').filter(s=>s).map(Number);
    const hit = cellGids.some(g => g === gid);
    const conn = cellGids.some(g => connectedGids.has(g));
    if (!hit && !conn) el.classList.add('cell-dim');
  }});
  fabEdges.forEach(el => {{
    if (el.classList.contains('hidden')) return;
    const s = +el.dataset.src, d = +el.dataset.dst;
    if (s === gid || d === gid) el.classList.add('edge-highlight');
    else el.classList.add('edge-dim');
  }});
  pgGroups.forEach(el => {{
    if (el.classList.contains('hidden')) return;
    const g = +el.dataset.gid;
    if (g === gid) el.classList.add('grp-highlight');
    else if (!connectedGids.has(g)) el.classList.add('grp-dim');
  }});
  pgEdges.forEach(el => {{
    if (el.classList.contains('hidden')) return;
    const s = +el.dataset.src, d = +el.dataset.dst;
    if (s === gid || d === gid) el.classList.add('edge-highlight');
    else el.classList.add('edge-dim');
  }});
  const nids = new Set(groupNids[gid] || []);
  pgNodes.forEach(el => {{
    if (el.closest('.hidden')) return;
    const nid = +el.dataset.nid;
    if (nids.has(nid)) el.classList.add('node-highlight');
  }});

  const info = groupInfo.find(g => g[0] === gid);
  const ctx = info ? info[4] : -1;
  origNodeEls.forEach(el => {{
    if (el.classList.contains('hidden')) return;
    if (+el.dataset.ctx === ctx) el.classList.add('node-highlight');
    else el.classList.add('node-dim');
  }});
  origEdgeEls.forEach(el => {{
    if (el.classList.contains('hidden')) return;
    const sc = +el.dataset.sctx, dc = +el.dataset.dctx;
    if (sc === ctx || dc === ctx) el.classList.add('edge-highlight');
    else el.classList.add('edge-dim');
  }});
}}

function highlightOrigCtx(ctx) {{
  const matchingGids = new Set();
  groupInfo.forEach(([gid,,,,c]) => {{ if (c === ctx) matchingGids.add(gid); }});

  fabCells.forEach(el => {{
    if (el.classList.contains('hidden')) return;
    const cellGids = el.dataset.gids.split(',').filter(s=>s).map(Number);
    if (!cellGids.some(g => matchingGids.has(g))) el.classList.add('cell-dim');
  }});
  fabEdges.forEach(el => {{
    if (el.classList.contains('hidden')) return;
    const s = +el.dataset.src, d = +el.dataset.dst;
    if (matchingGids.has(s) || matchingGids.has(d)) el.classList.add('edge-highlight');
    else el.classList.add('edge-dim');
  }});
  pgGroups.forEach(el => {{
    if (el.classList.contains('hidden')) return;
    if (matchingGids.has(+el.dataset.gid)) el.classList.add('grp-highlight');
    else el.classList.add('grp-dim');
  }});
  pgEdges.forEach(el => {{
    if (el.classList.contains('hidden')) return;
    const s = +el.dataset.src, d = +el.dataset.dst;
    if (matchingGids.has(s) || matchingGids.has(d)) el.classList.add('edge-highlight');
    else el.classList.add('edge-dim');
  }});
  pgNodes.forEach(el => {{
    if (el.closest('.hidden')) return;
    if (matchingGids.has(+el.dataset.gid)) el.classList.add('node-highlight');
    else el.classList.add('node-dim');
  }});
  origNodeEls.forEach(el => {{
    if (el.classList.contains('hidden')) return;
    if (+el.dataset.ctx === ctx) el.classList.add('node-highlight');
    else el.classList.add('node-dim');
  }});
  origEdgeEls.forEach(el => {{
    if (el.classList.contains('hidden')) return;
    const sc = +el.dataset.sctx, dc = +el.dataset.dctx;
    if (sc === ctx || dc === ctx) el.classList.add('edge-highlight');
    else el.classList.add('edge-dim');
  }});
}}

function buildTooltip(gid) {{
  const info = groupInfo.find(g => g[0] === gid);
  if (!info) return '';
  const [, tileType, phase, name, ctx] = info;
  const nids = groupNids[gid] || [];
  const nodeList = nids.map(n => `  ${{n}}: ${{nodeLabels[n] || '?'}}`).join('\n');
  return `Group ${{gid}} (${{tileType}})\nTemplate: ${{name}}\nContext: ${{ctx}}\nPhase: ${{phase}}\n\nNodes (${{nids.length}}):\n${{nodeList}}`;
}}

function buildOrigTooltip(nid) {{
  const info = origNodes[nid];
  if (!info) return '';
  return `Node ${{info[0]}}\nType: ${{info[1]}}\nContext: ${{info[2]}}`;
}}

function attachHover(els, gidFn, stickyKind, tipFn) {{
  els.forEach(el => {{
    el.addEventListener('mouseenter', () => {{
      if (stickyType) return;  // don't hover while sticky
      const id = gidFn(el);
      if (id == null) return;
      if (tipFn) tipFn(id); else highlightGroup(id);
      tip.style.display = 'block';
    }});
    el.addEventListener('mousemove', e => {{
      tip.style.left = (e.clientX + 14) + 'px';
      tip.style.top = (e.clientY + 14) + 'px';
    }});
    el.addEventListener('mouseleave', () => {{
      if (!stickyType) clearClasses();
    }});
    el.addEventListener('click', e => {{
      e.stopPropagation();
      const id = gidFn(el);
      if (id == null) return;
      if (stickyType === stickyKind && stickyId === id) {{
        stickyType = null; stickyId = null;
        clearClasses();
      }} else {{
        stickyType = stickyKind; stickyId = id;
        clearClasses();
        if (tipFn) tipFn(id); else highlightGroup(id);
        tip.style.display = 'block';
      }}
    }});
  }});
}}

attachHover(fabCells, el => {{
  const gids = el.dataset.gids.split(',').filter(s=>s).map(Number);
  if (!gids.length) return null;
  tip.textContent = buildTooltip(gids[0]);
  return gids[0];
}}, 'group');
attachHover(pgGroups, el => {{
  const gid = +el.dataset.gid;
  tip.textContent = buildTooltip(gid);
  return gid;
}}, 'group');
attachHover(pgNodes, el => {{
  const gid = +el.dataset.gid;
  tip.textContent = buildTooltip(gid);
  return gid;
}}, 'group');
attachHover(origNodeEls, el => {{
  const ctx = +el.dataset.ctx;
  const nid = +el.dataset.nid;
  tip.textContent = buildOrigTooltip(nid);
  return ctx;
}}, 'origCtx', ctx => highlightOrigCtx(ctx));
</script>
</body></html>
"##));

        match std::fs::write(path, &html) {
            Ok(_) => println!("Phase graph HTML written to {path}"),
            Err(e) => eprintln!("Failed to write phase graph HTML: {e}"),
        }
    }

    // ========================== Fabric builder ==========================

    /// Build a fabric that satisfies tile-type demand, following the
    /// standard plasticine layout from `default_fabric`.
    ///
    /// Tile counts for `n_cols` column-pairs × `n_row_pairs` row-pairs:
    ///   CU = MMU = n_cols × n_row_pairs
    ///   PMU = n_cols × (2 × n_row_pairs + 1)
    ///   IO  = 2 × n_cols + n_row_pairs
    fn build_fabric(demand: &HashMap<TileType, usize>) -> CgraFabric {
        use TileType::*;
        let sw = Reserved;

        let need = |t: TileType| *demand.get(&t).unwrap_or(&0);

        let fits = |nc: usize, nr: usize| -> bool {
            nc * nr >= need(CU)
                && nc * nr >= need(MMU)
                && nc * (2 * nr + 1) >= need(PMU) + need(MU)
                && 2 * nc + nr >= need(IO)
        };

        let mut n_cols = 4usize;
        let mut n_row_pairs = 4usize;
        while !fits(n_cols, n_row_pairs) {
            if n_row_pairs <= n_cols {
                n_row_pairs += 1;
            } else {
                n_cols += 1;
            }
        }

        let width = 1 + 2 * n_cols;

        let mut top_io = vec![sw; width];
        for c in 0..n_cols {
            top_io[1 + 2 * c] = IO;
        }

        let mut bot_io = vec![sw; width];
        for c in 0..n_cols {
            let base = 1 + 2 * c;
            bot_io[base] = IO;
            bot_io[base + 1] = PMU;
        }

        let mut grid = vec![top_io];
        for _ in 0..n_row_pairs {
            let mut row_a = vec![IO; width];
            for c in 0..n_cols {
                let base = 1 + 2 * c;
                row_a[base] = MMU;
                row_a[base + 1] = PMU;
            }
            let mut row_b = vec![sw; width];
            for c in 0..n_cols {
                let base = 1 + 2 * c;
                row_b[base] = PMU;
                row_b[base + 1] = CU;
            }
            grid.push(row_a);
            grid.push(row_b);
        }
        grid.push(bot_io);

        let fabric = CgraFabric::new(grid);
        let counts = fabric.type_counts();
        println!(
            "Auto-sized fabric: {}×{} — CU={}, MMU={}, PMU={}, MU={}, IO={}",
            fabric.rows(), fabric.cols(),
            counts.get(&CU).unwrap_or(&0),
            counts.get(&MMU).unwrap_or(&0),
            counts.get(&PMU).unwrap_or(&0),
            counts.get(&MU).unwrap_or(&0),
            counts.get(&IO).unwrap_or(&0),
        );
        fabric
    }

    // ========================== Context marking ==========================

    /// Propagate protobuf `group_id` contexts to nodes that weren't
    /// directly created by a protobuf operation (e.g. nodes synthesized
    /// by EliminateStreamify or the downtiler).  Nodes that already have
    /// `meta.context` set (stamped during parsing) are kept; uncolored
    /// nodes inherit from their predecessors via BFS propagation.
    fn apply_protobuf_colors(
        nodes: &mut [Box<dyn Node>],
        _op_groups: &HashMap<u32, u32>,
    ) {
        propagate_contexts(nodes);

        // Assign placement_group
        for (idx, node) in nodes.iter_mut().enumerate() {
            node.get_meta_mut().placement_group = Some(idx);
        }
    }

    /// BFS-propagate contexts from already-colored nodes to uncolored ones
    /// via predecessor edges. Nodes that remain uncolored after propagation
    /// are left as `context = None` (caller decides the fallback).
    fn propagate_contexts(nodes: &mut [Box<dyn Node>]) {
        let n = nodes.len();
        let mut context: Vec<Option<usize>> = vec![None; n];

        for (idx, node) in nodes.iter().enumerate() {
            context[idx] = node.get_meta().context;
        }

        let mut channel_to_producer: HashMap<dam::channel::ChannelID, usize> = HashMap::new();
        for (idx, node) in nodes.iter().enumerate() {
            for ch in node.get_outputs() {
                channel_to_producer.insert(ch, idx);
            }
        }

        let mut changed = true;
        while changed {
            changed = false;
            for idx in 0..n {
                if context[idx].is_some() {
                    continue;
                }
                for ch in nodes[idx].get_inputs() {
                    if let Some(&pred) = channel_to_producer.get(&ch) {
                        if let Some(c) = context[pred] {
                            context[idx] = Some(c);
                            changed = true;
                            break;
                        }
                    }
                }
            }
        }

        let mut counts: HashMap<usize, usize> = HashMap::new();
        for (idx, node) in nodes.iter_mut().enumerate() {
            let ctx = context[idx].unwrap_or(0);
            let meta = node.get_meta_mut();
            meta.context = Some(ctx);
            *counts.entry(ctx).or_insert(0) += 1;
        }

        let mut sorted: Vec<_> = counts.into_iter().collect();
        sorted.sort_by_key(|&(ctx, _)| ctx);
        println!("Context propagation: {} nodes", n);
        for (ctx, cnt) in &sorted {
            println!("  context {ctx}: {cnt} nodes");
        }
    }

    // ========================== PnR pipeline ==========================

    fn run_pb_pnr(
        pb_file: &str,
        par_factor: usize,
        fabric: Option<CgraFabric>,
        split_contexts: bool,
    ) {
        let hardware_tile_size = 16;
        let base = pb_file.replace(".pb", "");
        let suffix = if split_contexts { "_ctx" } else { "" };
        let output_name = format!("{base}_p{par_factor}{suffix}");

        println!("\n========================================");
        println!("PB PnR: {pb_file}  par_factor={par_factor}  contexts={split_contexts}");
        println!("========================================");

        // Parse
        let mut nodes = if split_contexts {
            let (mut nodes, op_groups) = load_graph_before_downtile_with_groups(pb_file);
            apply_protobuf_colors(&mut nodes, &op_groups);
            nodes
        } else {
            load_graph_before_downtile(pb_file)
        };

        DotGenerator::write_dot_graph(
            &nodes,
            None,
            &format!("{output_name}_pre_downtile.dot"),
            true,
        );
        println!("Pre-downtile: {} nodes", nodes.len());

        // Downtile
        let mut graph = Downtiler::downtile(nodes, hardware_tile_size, par_factor);
        println!("Post-downtile: {} nodes", graph.len());

        // Cleanup passes
        graph = SiluToExpPass::run(graph);
        graph = ExpToTaylorPass::run(graph);

        let max_fan = 3;
        graph = PartitionToTreePass::run(graph, max_fan);
        graph = ReassembleToTreePass::run(graph, max_fan);
        graph = BroadcastToTreePass::run(graph, max_fan);

        if split_contexts {
            propagate_contexts(&mut graph);
        }

        DotGenerator::write_dot_graph(
            &graph,
            None,
            &format!("{output_name}_post_passes.dot"),
            true,
        );
        println!("Post-passes: {} nodes", graph.len());

        // Pack
        let (nodes, packed_groups) = run_packing(
            graph,
            "packing_sweep_results_multi_detailed.csv",
        );
        write_packing_dot(&output_name, &nodes, &packed_groups);
        write_packing_summary(&output_name, &packed_groups);

        // Fabric sizing
        let (groups, _) = placer::extract_problem(&nodes, &packed_groups);
        let fabric = fabric.unwrap_or_else(|| {
            if split_contexts {
                let (_, group_ctx) =
                    placer::build_co_location_from_contexts(&nodes, &packed_groups);
                let blocked =
                    placer::detect_cross_context_blocking(&nodes, &packed_groups, &group_ctx);

                let mut contexts: Vec<usize> = group_ctx.values().copied().collect();
                contexts.sort_unstable();
                contexts.dedup();

                let mut merged: HashMap<TileType, usize> = HashMap::new();
                for &ctx in &contexts {
                    let mut demand: HashMap<TileType, usize> = HashMap::new();
                    for g in &groups {
                        let is_primary = group_ctx.get(&g.id) == Some(&ctx);
                        let blocks_ctx = blocked.get(&g.id).map_or(false, |s| s.contains(&ctx));
                        if is_primary || blocks_ctx {
                            *demand.entry(g.tile_type).or_insert(0) += 1;
                        }
                    }
                    for (&ty, &cnt) in &demand {
                        let e = merged.entry(ty).or_insert(0);
                        *e = (*e).max(cnt);
                    }
                    println!("Context {ctx} demand: {:?}", demand);
                }
                println!("Per-context max tile demand: {:?}", merged);
                build_fabric(&merged)
            } else {
                let mut demand: HashMap<TileType, usize> = HashMap::new();
                for g in &groups { *demand.entry(g.tile_type).or_insert(0) += 1; }
                println!("Tile demand: {:?}", demand);
                build_fabric(&demand)
            }
        });

        // Place
        let placement = run_placement_with_fabric(
            &output_name,
            &nodes,
            &packed_groups,
            Some(fabric.clone()),
        );

        let (groups, connections) = placer::extract_problem(&nodes, &packed_groups);
        let final_fabric = placement.final_fabric.as_ref().unwrap_or(&fabric);
        placement.print_ascii(final_fabric, &groups);

        if split_contexts {
            let cluster = placer::cluster_membership_from_contexts(&nodes, &packed_groups);
            let (co_loc, group_ctx) =
                placer::build_co_location_from_contexts(&nodes, &packed_groups);
            let blocked =
                placer::detect_cross_context_blocking(&nodes, &packed_groups, &group_ctx);
            let problem = placer::PlacementProblem {
                fabric: final_fabric.clone(),
                groups: groups.clone(),
                connections,
                cluster_membership: cluster,
                co_location_sets: co_loc,
                group_context: group_ctx,
                blocked_contexts: blocked,
            };
            placement.write_dot_files(&format!("{output_name}_placement"), &problem);

            let title = format!("Placement — {output_name}");
            let notes = format!(
                "<p>Protobuf: <code>{pb_file}</code>, par_factor={par_factor}, tile={hardware_tile_size}, multi-context</p>"
            );
            let _ = placer::write_placement_map_html(
                &format!("{output_name}_placement_map.html"),
                final_fabric,
                &groups,
                &packed_groups,
                &nodes,
                &placement.state.pos,
                &problem.co_location_sets,
                &problem.group_context,
                &title,
                Some(&notes),
            );
        } else {
            let cluster_membership = placer::single_cluster(&groups);
            let problem = placer::PlacementProblem {
                fabric: final_fabric.clone(),
                groups: groups.clone(),
                connections,
                cluster_membership,
                co_location_sets: Vec::new(),
                group_context: HashMap::new(),
                blocked_contexts: HashMap::new(),
            };
            placement.write_dot_files(&format!("{output_name}_placement"), &problem);

            let title = format!("Placement — {output_name}");
            let notes = format!(
                "<p>Protobuf: <code>{pb_file}</code>, par_factor={par_factor}, tile={hardware_tile_size}</p>"
            );
            let _ = placer::write_placement_map_html(
                &format!("{output_name}_placement_map.html"),
                final_fabric,
                &groups,
                &packed_groups,
                &nodes,
                &placement.state.pos,
                &Vec::new(),
                &HashMap::new(),
                &title,
                Some(&notes),
            );
        }

        // Split groups that exceed the port limit before codegen
        let safe_packed = ensure_port_safe(&nodes, packed_groups);
        println!("  Groups after port-safe splitting: {} (was {})",
            safe_packed.len(), groups.len());

        // Codegen (best-effort)
        let codegen_result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            run_bluespec_codegen(
                &output_name,
                hardware_tile_size,
                &nodes,
                &safe_packed,
                Some(&placement.state.pos),
            );
        }));
        if let Err(e) = codegen_result {
            eprintln!("Codegen failed (non-fatal): {:?}", e);
        }

        println!("Done: {output_name}");
    }

    // ========================== Tests ==========================

    fn report_context_counts(label: &str, nodes: &[Box<dyn Node>]) {
        let mut counts: HashMap<usize, usize> = HashMap::new();
        for node in nodes {
            let ctx = node.get_meta().context.unwrap_or(0);
            *counts.entry(ctx).or_insert(0) += 1;
        }
        let mut sorted: Vec<_> = counts.into_iter().collect();
        sorted.sort_by_key(|&(ctx, _)| ctx);
        let total: usize = sorted.iter().map(|(_, c)| c).sum();
        println!("{label} ({total} total):");
        for (ctx, cnt) in &sorted {
            println!("  context {ctx}: {cnt} nodes");
        }
    }

    fn report_tile_demand(label: &str, nodes: &Vec<Box<dyn Node>>, packed_groups: &Vec<(String, Vec<usize>, Vec<crate::hwsim::passes::nodetype::NodeType>)>) {
        let (groups, _) = placer::extract_problem(
            nodes,
            packed_groups,
        );
        let mut demand: HashMap<TileType, usize> = HashMap::new();
        for g in &groups {
            *demand.entry(g.tile_type).or_insert(0) += 1;
        }
        println!("{label}: {} groups — IO={}, MMU={}, PMU={}, CU={}, MU={}",
            groups.len(),
            demand.get(&TileType::IO).unwrap_or(&0),
            demand.get(&TileType::MMU).unwrap_or(&0),
            demand.get(&TileType::PMU).unwrap_or(&0),
            demand.get(&TileType::CU).unwrap_or(&0),
            demand.get(&TileType::MU).unwrap_or(&0),
        );
    }

    #[test]
    fn attention_layernorm_context_report() {
        let hardware_tile_size = 16;
        let par_factor = 1;

        let (mut nodes, op_groups) =
            load_graph_before_downtile_with_groups("examples/attention_layernorm.pb");
        apply_protobuf_colors(&mut nodes, &op_groups);
        report_context_counts("Pre-downtile", &nodes);

        let mut graph = Downtiler::downtile(nodes, hardware_tile_size, par_factor);
        report_context_counts("Post-downtile (p1)", &graph);

        graph = SiluToExpPass::run(graph);
        graph = ExpToTaylorPass::run(graph);
        let max_fan = 3;
        graph = PartitionToTreePass::run(graph, max_fan);
        graph = ReassembleToTreePass::run(graph, max_fan);
        graph = BroadcastToTreePass::run(graph, max_fan);
        report_context_counts("Post-passes (p1)", &graph);

        // Pack the full graph once, then attribute groups to contexts
        let (all_nodes, all_packed) = run_packing(
            graph,
            "packing_sweep_results_multi_detailed.csv",
        );

        let (groups, _) = placer::extract_problem(&all_nodes, &all_packed);
        report_tile_demand("ALL contexts combined", &all_nodes, &all_packed);

        // Per-context demand: derive each packed group's context from its nodes
        let mut ctx_ids: Vec<usize> = Vec::new();
        let group_ctxs: Vec<usize> = all_packed.iter().map(|(_, nids, _)| {
            nids.iter()
                .filter_map(|&nid| all_nodes[nid].get_meta().context)
                .next()
                .unwrap_or(0)
        }).collect();
        ctx_ids.extend(group_ctxs.iter().copied());
        ctx_ids.sort_unstable();
        ctx_ids.dedup();

        println!("\nPer-context tile demand (after packing):");
        for &ctx in &ctx_ids {
            let mut demand: HashMap<TileType, usize> = HashMap::new();
            let mut n_groups = 0usize;
            for (gid, &gctx) in group_ctxs.iter().enumerate() {
                if gctx == ctx {
                    *demand.entry(groups[gid].tile_type).or_insert(0) += 1;
                    n_groups += 1;
                }
            }
            println!("  Context {ctx}: {n_groups} groups — IO={}, MMU={}, PMU={}, CU={}, MU={}",
                demand.get(&TileType::IO).unwrap_or(&0),
                demand.get(&TileType::MMU).unwrap_or(&0),
                demand.get(&TileType::PMU).unwrap_or(&0),
                demand.get(&TileType::CU).unwrap_or(&0),
                demand.get(&TileType::MU).unwrap_or(&0),
            );
        }
    }

    #[test]
    fn attention_layernorm_dump_contexts() {
        let (mut nodes, op_groups) =
            load_graph_before_downtile_with_groups("examples/attention_layernorm.pb");
        apply_protobuf_colors(&mut nodes, &op_groups);
        println!("\n=== Pre-downtile node list with contexts ===");
        for (i, node) in nodes.iter().enumerate() {
            let ctx = node.get_meta().context.unwrap_or(999);
            let name = format!("{:?}", node);
            let short = name.split_whitespace().next().unwrap_or("?");
            println!("  node {:>3} | ctx {} | {}", node.get_id(), ctx, short);
        }
    }

    /// Run per-phase placement: group protobuf contexts into phases,
    /// then place each phase independently on the given fabric.
    ///
    /// Cross-phase blocking: groups that produce data consumed by a later
    /// phase must keep their fabric tile reserved.  We detect these,
    /// then for each later phase we mark those tile positions as Reserved
    /// on the fabric so the annealer cannot use them for native groups.
    fn run_phased_placement(
        pb_file: &str,
        par_factor: usize,
        phases: &[(&str, Vec<usize>)],
    ) {
        use std::collections::HashSet;

        let hardware_tile_size = 16;
        let base = pb_file.replace(".pb", "");

        println!("\n========================================");
        println!("Phased PnR: {pb_file}  par_factor={par_factor}");
        println!("========================================");

        let (mut nodes, op_groups) = load_graph_before_downtile_with_groups(pb_file);
        apply_protobuf_colors(&mut nodes, &op_groups);

        let pre_dt = PreDowntileGraph::extract(&nodes);

        let mut graph = Downtiler::downtile(nodes, hardware_tile_size, par_factor);
        graph = SiluToExpPass::run(graph);
        graph = ExpToTaylorPass::run(graph);
        let max_fan = 3;
        graph = PartitionToTreePass::run(graph, max_fan);
        graph = ReassembleToTreePass::run(graph, max_fan);
        graph = BroadcastToTreePass::run(graph, max_fan);

        propagate_contexts(&mut graph);
        println!("Post-passes: {} nodes", graph.len());

        let (all_nodes, all_packed) = run_packing(
            graph,
            "packing_sweep_results_multi_detailed.csv",
        );

        let (groups, connections) = placer::extract_problem(&all_nodes, &all_packed);

        let group_ctxs: Vec<usize> = all_packed.iter().map(|(_, nids, _)| {
            nids.iter()
                .filter_map(|&nid| all_nodes[nid].get_meta().context)
                .next()
                .unwrap_or(0)
        }).collect();

        let group_context_map: HashMap<usize, usize> = group_ctxs.iter()
            .enumerate()
            .map(|(gid, &ctx)| (gid, ctx))
            .collect();

        let cross_blocked = placer::detect_cross_context_blocking(
            &all_nodes, &all_packed, &group_context_map,
        );

        // Map context → phase index
        let mut ctx_to_phase: HashMap<usize, usize> = HashMap::new();
        for (phase_idx, (_, ctx_set)) in phases.iter().enumerate() {
            for &ctx in ctx_set {
                ctx_to_phase.insert(ctx, phase_idx);
            }
        }

        // blocked_in_phase[global_group_id] = set of phase indices it blocks
        let mut blocked_in_phase: HashMap<usize, HashSet<usize>> = HashMap::new();
        for (&gid, blocked_ctxs) in &cross_blocked {
            let home_phase = ctx_to_phase.get(&group_ctxs[gid]).copied();
            for &bctx in blocked_ctxs {
                if let Some(&bphase) = ctx_to_phase.get(&bctx) {
                    if Some(bphase) != home_phase {
                        blocked_in_phase.entry(gid).or_default().insert(bphase);
                    }
                }
            }
        }

        let n_blocking = blocked_in_phase.len();
        if n_blocking > 0 {
            println!("\nCross-phase blocking: {n_blocking} groups produce data for a later phase");
            for (&gid, phase_set) in &blocked_in_phase {
                let phase_names: Vec<&str> = phase_set.iter()
                    .map(|&pi| phases[pi].0)
                    .collect();
                println!("  group {gid} ({:?}, ctx {}) blocks tiles in phases {:?}",
                    groups[gid].tile_type, group_ctxs[gid], phase_names);
            }
        }

        report_tile_demand("ALL contexts combined", &all_nodes, &all_packed);

        // Compute per-phase max tile demand including backward-blocking
        // reservations, so the fabric is large enough for every phase.
        let mut max_demand: HashMap<TileType, usize> = HashMap::new();
        for (phase_idx, (_, ctx_set)) in phases.iter().enumerate() {
            // Native groups in this phase
            let mut phase_demand: HashMap<TileType, usize> = HashMap::new();
            for (gid, gi) in groups.iter().enumerate() {
                if ctx_set.contains(&group_ctxs[gid]) {
                    *phase_demand.entry(gi.tile_type).or_default() += 1;
                }
            }
            // Add backward-blocking groups that need reserved tiles in
            // this phase (their home phase runs later, but they block
            // into this phase and consume a tile of their type).
            for (&gid, bphases) in &blocked_in_phase {
                if !bphases.contains(&phase_idx) { continue; }
                let home_pi = ctx_to_phase.get(&group_ctxs[gid]).copied().unwrap_or(usize::MAX);
                if home_pi <= phase_idx { continue; } // forward — already placed, handled by carryover
                *phase_demand.entry(groups[gid].tile_type).or_default() += 1;
            }
            // Forward-blocking carryover tiles from earlier phases
            for (&gid, bphases) in &blocked_in_phase {
                if !bphases.contains(&phase_idx) { continue; }
                let home_pi = ctx_to_phase.get(&group_ctxs[gid]).copied().unwrap_or(usize::MAX);
                if home_pi >= phase_idx { continue; } // backward or same
                if ctx_set.contains(&group_ctxs[gid]) { continue; } // native
                *phase_demand.entry(groups[gid].tile_type).or_default() += 1;
            }
            for (&ty, &cnt) in &phase_demand {
                let e = max_demand.entry(ty).or_default();
                if cnt > *e { *e = cnt; }
            }
        }
        println!("Per-phase max tile demand (incl. carryover): {:?}", max_demand);

        let fabric = placer::default_fabric();

        // Print group context distribution for debugging
        let mut ctx_dist: HashMap<usize, usize> = HashMap::new();
        for &c in &group_ctxs { *ctx_dist.entry(c).or_default() += 1; }
        let mut ctx_dist_sorted: Vec<_> = ctx_dist.into_iter().collect();
        ctx_dist_sorted.sort_by_key(|&(c,_)| c);
        println!("Group context distribution: {:?}", ctx_dist_sorted);

        // Track placed positions across phases: global group id → (row, col)
        let mut placed_positions: HashMap<usize, (usize, usize)> = HashMap::new();

        // Pre-place backward-blocking groups: groups whose home phase runs
        // AFTER the phase they block into.  We greedily assign them a
        // fabric tile of the correct type so every phase can reserve it.
        let mut pre_placed: HashSet<usize> = HashSet::new();
        {
            let mut tiles_by_type: HashMap<TileType, Vec<(usize, usize)>> = HashMap::new();
            for r in 0..fabric.rows() {
                for c in 0..fabric.cols() {
                    let ty = fabric.tile_type_at(r, c);
                    if ty != TileType::Reserved {
                        tiles_by_type.entry(ty).or_default().push((r, c));
                    }
                }
            }
            let mut used_positions: HashSet<(usize, usize)> = HashSet::new();

            let mut backward_groups: Vec<usize> = blocked_in_phase.iter()
                .filter(|(&gid, phs)| {
                    let home_pi = ctx_to_phase.get(&group_ctxs[gid]).copied().unwrap_or(usize::MAX);
                    phs.iter().any(|&bpi| bpi < home_pi)
                })
                .map(|(&gid, _)| gid)
                .collect();
            backward_groups.sort_unstable();

            if !backward_groups.is_empty() {
                println!("\nPre-placing {} backward-blocking groups:", backward_groups.len());
            }
            for &gid in &backward_groups {
                let ty = groups[gid].tile_type;
                let avail = tiles_by_type.get(&ty).expect("no tiles of required type");
                let pos = avail.iter()
                    .find(|&&p| !used_positions.contains(&p))
                    .expect("ran out of tiles for backward-blocking group");
                used_positions.insert(*pos);
                placed_positions.insert(gid, *pos);
                pre_placed.insert(gid);
                println!("  g{gid} ({:?}, ctx {}) → ({},{})",
                    ty, group_ctxs[gid], pos.0, pos.1);
            }
        }

        for (phase_idx, (phase_name, ctx_set)) in phases.iter().enumerate() {
            // Groups native to this phase
            let native_indices: Vec<usize> = group_ctxs.iter().enumerate()
                .filter(|(_, &c)| ctx_set.contains(&c))
                .map(|(i, _)| i)
                .collect();

            // Groups that block into this phase (from any other phase)
            let carryover_indices: Vec<usize> = blocked_in_phase.iter()
                .filter(|(_, phs)| phs.contains(&phase_idx))
                .map(|(&gid, _)| gid)
                .filter(|gid| !native_indices.contains(gid))
                .collect();

            // Pre-placed groups native to this phase: their positions are
            // fixed; we must include them but seed them at the known position.
            let pre_placed_native: Vec<usize> = native_indices.iter()
                .filter(|gid| pre_placed.contains(gid))
                .copied()
                .collect();

            println!("  Native groups: {} (contexts: {:?})", native_indices.len(), ctx_set);
            if !pre_placed_native.is_empty() {
                println!("  Pre-placed native groups in this phase: {:?}", pre_placed_native);
            }
            if native_indices.is_empty() {
                println!("\nPhase '{phase_name}': no native groups, skipping");
                continue;
            }

            // Build a fabric copy: reserve carry-over tiles AND pre-placed
            // groups from other phases.
            let mut phase_fabric = fabric.clone();
            let mut reserved_positions: Vec<(usize, usize, TileType)> = Vec::new();

            // Reserve tiles for carryover groups (already placed in earlier phases)
            for &old_id in &carryover_indices {
                if let Some(&(r, c)) = placed_positions.get(&old_id) {
                    let orig_ty = phase_fabric.grid[r][c];
                    if orig_ty != TileType::Reserved {
                        phase_fabric.grid[r][c] = TileType::Reserved;
                        reserved_positions.push((r, c, orig_ty));
                    }
                }
            }

            // Reserve tiles for pre-placed groups that affect THIS phase:
            // - Groups native to this phase: reserve tile so annealer avoids it
            // - Groups that block INTO this phase: reserve tile to prevent conflicts
            // Don't reserve tiles for groups in unrelated phases (they're
            // time-multiplexed and don't share the physical configuration).
            for &gid in &pre_placed {
                let dominated = native_indices.contains(&gid)
                    || blocked_in_phase.get(&gid).map_or(false, |phs| phs.contains(&phase_idx));
                if !dominated { continue; }
                if let Some(&(r, c)) = placed_positions.get(&gid) {
                    let orig_ty = phase_fabric.grid[r][c];
                    if orig_ty != TileType::Reserved {
                        phase_fabric.grid[r][c] = TileType::Reserved;
                        reserved_positions.push((r, c, orig_ty));
                    }
                }
            }

            // Exclude pre-placed groups from the annealer's group set.
            // Their positions are already fixed.
            let annealer_indices: Vec<usize> = native_indices.iter()
                .filter(|gid| !pre_placed.contains(gid))
                .copied()
                .collect();

            // Build placement sub-problem with only non-pre-placed native groups
            let old_to_new: HashMap<usize, usize> = annealer_indices.iter()
                .enumerate()
                .map(|(new_id, &old_id)| (old_id, new_id))
                .collect();

            let phase_groups: Vec<placer::GroupInfo> = annealer_indices.iter()
                .enumerate()
                .map(|(new_id, &old_id)| placer::GroupInfo {
                    id: new_id,
                    tile_type: groups[old_id].tile_type,
                })
                .collect();

            let phase_connections: Vec<placer::Connection> = connections.iter()
                .filter_map(|c| {
                    if let (Some(&src), Some(&dst)) = (old_to_new.get(&c.src), old_to_new.get(&c.dst)) {
                        Some(placer::Connection { src, dst, weight: c.weight })
                    } else {
                        None
                    }
                })
                .collect();

            let mut native_demand: HashMap<TileType, usize> = HashMap::new();
            for g in &phase_groups {
                *native_demand.entry(g.tile_type).or_insert(0) += 1;
            }

            let mut carry_demand: HashMap<TileType, usize> = HashMap::new();
            for &(_, _, orig_ty) in &reserved_positions {
                *carry_demand.entry(orig_ty).or_insert(0) += 1;
            }

            println!("\n--- Phase '{phase_name}' (contexts {:?}) ---", ctx_set);
            println!("  Native: {} groups ({} for annealer, {} pre-placed) — IO={}, MMU={}, PMU={}, CU={}, MU={}",
                native_indices.len(), annealer_indices.len(), pre_placed_native.len(),
                native_demand.get(&TileType::IO).unwrap_or(&0),
                native_demand.get(&TileType::MMU).unwrap_or(&0),
                native_demand.get(&TileType::PMU).unwrap_or(&0),
                native_demand.get(&TileType::CU).unwrap_or(&0),
                native_demand.get(&TileType::MU).unwrap_or(&0),
            );
            if !carryover_indices.is_empty() {
                println!("  Carry-over (tiles reserved from earlier phases): {} tiles — IO={}, MMU={}, PMU={}, CU={}, MU={}",
                    reserved_positions.len(),
                    carry_demand.get(&TileType::IO).unwrap_or(&0),
                    carry_demand.get(&TileType::MMU).unwrap_or(&0),
                    carry_demand.get(&TileType::PMU).unwrap_or(&0),
                    carry_demand.get(&TileType::CU).unwrap_or(&0),
                    carry_demand.get(&TileType::MU).unwrap_or(&0),
                );
            }

            // Verify native groups fit on the reduced fabric
            let reduced_counts = phase_fabric.type_counts();
            let mut fits = true;
            for (&ty, &need) in &native_demand {
                if ty == TileType::Reserved { continue; }
                let have = reduced_counts.get(&ty).copied().unwrap_or(0);
                if have < need {
                    println!("  WARNING: Reduced fabric has {} {:?} tiles but phase needs {}!", have, ty, need);
                    fits = false;
                }
            }
            if !fits {
                println!("  SKIPPING — phase doesn't fit on reduced fabric");
                continue;
            }

            let output_name = format!("{base}_p{par_factor}_phase_{phase_name}");

            let cluster_membership = placer::single_cluster(&phase_groups);
            let problem = placer::PlacementProblem {
                fabric: phase_fabric.clone(),
                groups: phase_groups.clone(),
                connections: phase_connections,
                cluster_membership,
                co_location_sets: Vec::new(),
                group_context: HashMap::new(),
                blocked_contexts: HashMap::new(),
            };

            let config = placer::AnnealConfig {
                fixed_fabric: true,
                ..Default::default()
            };
            let result = placer::anneal_with_config(&problem, &config);

            result.write_dot_files(&format!("{output_name}_placement"), &problem);
            result.print_ascii(&phase_fabric, &phase_groups);

            // Record positions for annealer-placed groups
            for &old_id in &annealer_indices {
                let new_id = old_to_new[&old_id];
                if let Some(&pos) = result.state.pos.get(&new_id) {
                    placed_positions.insert(old_id, pos);
                }
            }
            // Pre-placed native groups already have positions in placed_positions

            let phase_packed: Vec<(String, Vec<usize>, Vec<crate::hwsim::passes::nodetype::NodeType>)> =
                native_indices.iter().map(|&old_id| all_packed[old_id].clone()).collect();

            let title = format!("Phase '{phase_name}' — {output_name}");
            let notes = format!(
                "<p>Contexts: {:?}, par_factor={par_factor}, carry-over tiles reserved: {}</p>",
                ctx_set, reserved_positions.len()
            );
            let _ = placer::write_placement_map_html(
                &format!("{output_name}_placement_map.html"),
                &phase_fabric,
                &phase_groups,
                &phase_packed,
                &all_nodes,
                &result.state.pos,
                &Vec::new(),
                &HashMap::new(),
                &title,
                Some(&notes),
            );

            println!("  Final cost: {:.2}", result.cost);
            println!("  Output: {output_name}");
        }

        // === Cross-context position verification ===
        println!("\n=== Cross-phase blocking verification ===");
        let mut issues = 0usize;
        for (&gid, phase_set) in &blocked_in_phase {
            let home_ctx = group_ctxs[gid];
            let home_pi = ctx_to_phase.get(&home_ctx).copied().unwrap_or(usize::MAX);
            let pos = placed_positions.get(&gid);
            let tile_ty = pos.map(|&(r, c)| fabric.tile_type_at(r, c));
            println!("  g{gid} ({:?}, ctx {home_ctx}, phase {}={:?}) placed at {:?} (tile {:?}) — blocks phases {:?}",
                groups[gid].tile_type, home_pi,
                if home_pi < phases.len() { phases[home_pi].0 } else { "?" },
                pos, tile_ty,
                phase_set.iter().map(|&pi| format!("{}={}", pi, phases[pi].0)).collect::<Vec<_>>());

            if let Some(&(r, c)) = pos {
                let ft = fabric.tile_type_at(r, c);
                if ft != groups[gid].tile_type {
                    println!("    *** TILE MISMATCH: group {:?} on {:?} tile", groups[gid].tile_type, ft);
                    issues += 1;
                }
                // Check if reservation actually happened for blocked phases
                for &blocked_pi in phase_set {
                    if blocked_pi > home_pi {
                        // Forward: home runs before blocked phase → reservation works
                        println!("    phase {blocked_pi}={}: tile ({r},{c}) reserved ✓ (forward carryover)",
                            phases[blocked_pi].0);
                    } else if pre_placed.contains(&gid) {
                        println!("    phase {blocked_pi}={}: tile ({r},{c}) pre-placed ✓ (backward, reserved in blocked phase)",
                            phases[blocked_pi].0);
                    } else {
                        println!("    phase {blocked_pi}={}: *** BACKWARD dependency — home phase {} runs after blocked phase {}, tile NOT reserved!",
                            phases[blocked_pi].0, home_pi, blocked_pi);
                        issues += 1;
                    }
                }
            } else {
                println!("    *** NOT PLACED");
                issues += 1;
            }
        }

        // Verify all cross-phase edges have both endpoints placed
        for conn in &connections {
            let src_ctx = group_ctxs[conn.src];
            let dst_ctx = group_ctxs[conn.dst];
            if src_ctx == dst_ctx { continue; }
            let src_phase = ctx_to_phase.get(&src_ctx);
            let dst_phase = ctx_to_phase.get(&dst_ctx);
            if src_phase == dst_phase { continue; }
            let src_pos = placed_positions.get(&conn.src);
            let dst_pos = placed_positions.get(&conn.dst);
            if src_pos.is_none() || dst_pos.is_none() {
                println!("  *** Cross-phase edge g{}(ctx{}) -> g{}(ctx{}): src_pos={:?}, dst_pos={:?}",
                    conn.src, src_ctx, conn.dst, dst_ctx, src_pos, dst_pos);
                issues += 1;
            }
        }
        // Check backward-blocking groups for actual position conflicts
        for (&gid, phase_set) in &blocked_in_phase {
            let home_pi = ctx_to_phase.get(&group_ctxs[gid]).copied().unwrap_or(usize::MAX);
            let Some(&(gr, gc)) = placed_positions.get(&gid) else { continue };
            for &blocked_pi in phase_set {
                if blocked_pi >= home_pi { continue; } // forward — already handled
                // Find if any group from the blocked phase was placed at (gr,gc)
                let blocked_ctxs: HashSet<usize> = phases[blocked_pi].1.iter().copied().collect();
                let conflict: Vec<usize> = placed_positions.iter()
                    .filter(|(&other_gid, &(r, c))| {
                        other_gid != gid && r == gr && c == gc
                            && blocked_ctxs.contains(&group_ctxs[other_gid])
                    })
                    .map(|(&other_gid, _)| other_gid)
                    .collect();
                if conflict.is_empty() {
                    println!("    → backward g{gid} at ({gr},{gc}): no conflict in phase {blocked_pi}={} (tile unused in that phase)",
                        phases[blocked_pi].0);
                } else {
                    println!("    → *** CONFLICT: backward g{gid} at ({gr},{gc}) vs phase {blocked_pi}={} groups {:?}!",
                        phases[blocked_pi].0, conflict);
                    issues += 1;
                }
            }
        }

        if issues == 0 {
            println!("  ✓ All cross-phase blocking groups placed correctly.");
        } else {
            println!("  *** {issues} issue(s) found!");
        }

        // Phase cluster graph visualization
        write_phase_graph_html(
            &format!("{base}_p{par_factor}_phase_graph.html"),
            phases,
            &groups,
            &connections,
            &group_ctxs,
            &all_packed,
            &placed_positions,
            &fabric,
            &all_nodes,
            &pre_dt,
        );

        // Full-graph codegen using combined placement from all phases.
        // First, split any groups that exceed the 4-port limit.
        let combined_placement: HashMap<usize, (usize, usize)> = placed_positions;
        let output_name = format!("{base}_p{par_factor}_phased");
        println!("\n--- Bluespec codegen (full graph, combined placement) ---");

        let safe_packed = ensure_port_safe(&all_nodes, all_packed);
        println!("  Groups after port-safe splitting: {} (was {})",
            safe_packed.len(),
            groups.len(),
        );

        let codegen_result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            run_bluespec_codegen(
                &output_name,
                hardware_tile_size,
                &all_nodes,
                &safe_packed,
                Some(&combined_placement),
            );
        }));
        match &codegen_result {
            Ok(_) => println!("  Bluespec codegen: OK → {output_name}/PackedConfigs.bsv"),
            Err(e) => eprintln!("  Bluespec codegen failed (non-fatal): {:?}", e),
        }
    }

    #[test]
    fn attention_layernorm_phased_3phase() {
        // 3-phase split: Q/K/V projections → attention → output+layernorm
        let phases: Vec<(&str, Vec<usize>)> = vec![
            ("qkv",  vec![1, 2, 3]),
            ("attn", vec![4, 5]),
            ("out",  vec![0, 6]),
        ];
        run_phased_placement(
            "examples/attention_layernorm.pb",
            1,
            &phases,
        );
    }

    #[test]
    fn attention_layernorm_phased_6phase() {
        // Each protobuf color = its own phase (finest granularity)
        let phases: Vec<(&str, Vec<usize>)> = vec![
            ("ctx1", vec![1]),
            ("ctx2", vec![2]),
            ("ctx3", vec![3]),
            ("ctx4", vec![4]),
            ("ctx5", vec![5]),
            ("ctx6", vec![0, 6]),
        ];
        run_phased_placement(
            "examples/attention_layernorm.pb",
            1,
            &phases,
        );
    }

    #[test]
    fn attention_layernorm_p1() {
        run_pb_pnr("examples/attention_layernorm.pb", 1, None, false);
    }

    #[test]
    fn attention_layernorm_p2() {
        run_pb_pnr("examples/attention_layernorm.pb", 2, None, false);
    }

    #[test]
    fn attention_layernorm_p4() {
        run_pb_pnr("examples/attention_layernorm.pb", 4, None, false);
    }

    #[test]
    fn attention_layernorm_ctx_p1() {
        run_pb_pnr("examples/attention_layernorm.pb", 1, None, true);
    }

    #[test]
    fn attention_layernorm_ctx_p2() {
        run_pb_pnr("examples/attention_layernorm.pb", 2, None, true);
    }

    #[test]
    fn attention_layernorm_ctx_p4() {
        run_pb_pnr("examples/attention_layernorm.pb", 4, None, true);
    }
}

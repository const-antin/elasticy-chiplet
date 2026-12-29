//! Independent local searches with fixed COMM endpoints and deterministic seeds.
//! The local-stage budget is per chiplet; independent searches run concurrently.
use super::*;
use rayon::prelude::*;

fn local_problem(p:&PlacementProblem,s:&PlacementState,chip:(usize,usize))->(PlacementProblem,PlacementState) {
    let t=p.fabric.chiplets.as_ref().unwrap();let (cr,cc)=t.comm_offset.unwrap();
    let gateway=(chip.0*t.local_height+cr,chip.1*t.local_width+cc);
    let mut groups:Vec<GroupInfo>=p.groups.iter()
        .filter(|g|p.fabric.chiplet_at(s.pos[&g.id])==chip && s.pos[&g.id]!=gateway)
        .cloned().collect();
    groups.sort_by_key(|g|g.id);
    let ids:HashSet<_>=groups.iter().map(|g|g.id).collect();
    let co_location_sets:Vec<Vec<usize>>=p.co_location_sets.iter()
        .filter(|set|set.iter().any(|g|ids.contains(g)))
        .cloned().collect();
    let mut local=PlacementState::new();
    let mut cluster_membership:HashMap<usize,Vec<usize>>=HashMap::new();
    for (&g,&pos) in &s.pos {
        if p.fabric.chiplet_at(pos)==chip {
            local.place(g,pos.0,pos.1);
            if let Some(cm)=p.cluster_membership.get(&g) {
                cluster_membership.insert(g,cm.clone());
            }
        }
    }
    let mut connections=Vec::new();
    let mut aliases=HashMap::new();let mut next=s.pos.keys().max().copied().unwrap_or(0)+1;
    for e in &p.connections {
        let a=p.fabric.chiplet_at(s.pos[&e.src]);let b=p.fabric.chiplet_at(s.pos[&e.dst]);
        if a!=chip && b!=chip {continue;}
        let mut edge=e.clone();
        for id in [&mut edge.src,&mut edge.dst] {
            if p.fabric.chiplet_at(s.pos[id])!=chip {
                let alias=*aliases.entry(*id).or_insert_with(|| {let n=next;next+=1;n});
                cluster_membership.insert(alias,p.cluster_membership[id].clone());
                local.place(alias,gateway.0,gateway.1);*id=alias;
            }
        }
        connections.push(edge);
    }
    let q=PlacementProblem {
        fabric: p.fabric.clone(),
        groups,
        connections,
        cluster_membership,
        co_location_sets,
        group_context: p.group_context.clone(),
        blocked_contexts: p.blocked_contexts.clone(),
    };
    assert!(legal(&q,&local,true));
    (q,local)
}

fn use_local_v5() -> bool {
    std::env::var("HWSIM_CHIPLET_LOCAL_V5").as_deref() != Ok("0")
}

/// Evaluate exact local Manhattan wirelength (including edges to fixed gateway aliases).
fn local_exact_wl(
    local_q: &PlacementProblem,
    state: &PlacementState,
    fixed_positions: &HashMap<usize, (usize, usize)>,
) -> u64 {
    let pos_of = |id: usize| -> Option<(usize, usize)> {
        state.pos.get(&id).copied().or_else(|| fixed_positions.get(&id).copied())
    };
    let mut wl = 0u64;
    for e in &local_q.connections {
        if let (Some((r1, c1)), Some((r2, c2))) = (pos_of(e.src), pos_of(e.dst)) {
            wl += (r1.abs_diff(r2) + c1.abs_diff(c2)) as u64 * e.weight as u64;
        }
    }
    wl
}

/// Deterministic weighted-median local WL polish anchored to fixed gateway endpoints.
fn local_median_polish(
    state: &mut PlacementState,
    local_q: &PlacementProblem,
    fixed_positions: &HashMap<usize, (usize, usize)>,
    passes: usize,
) -> u64 {
    let h = local_q.fabric.rows();
    let w = local_q.fabric.cols();
    if h == 0 || w == 0 || local_q.groups.is_empty() {
        return local_exact_wl(local_q, state, fixed_positions);
    }
    let mut adj: HashMap<usize, Vec<(usize, u32)>> = HashMap::new();
    for e in &local_q.connections {
        if e.src == e.dst { continue; }
        adj.entry(e.src).or_default().push((e.dst, e.weight.max(1)));
        adj.entry(e.dst).or_default().push((e.src, e.weight.max(1)));
    }
    let mut occ = vec![usize::MAX; h * w];
    let mut gtype: HashMap<usize, TileType> = HashMap::new();
    for g in &local_q.groups {
        gtype.insert(g.id, g.tile_type);
        if let Some(&(r, c)) = state.pos.get(&g.id) {
            occ[r * w + c] = g.id;
        }
    }
    let mut gids: Vec<usize> = local_q.groups.iter().map(|g| g.id).collect();
    gids.sort_unstable();

    let pos_of = |id: usize, st: &PlacementState| -> Option<(usize, usize)> {
        st.pos.get(&id).copied().or_else(|| fixed_positions.get(&id).copied())
    };
    let incident_wl = |g: usize, p: (usize, usize), other: Option<(usize, (usize, usize))>, st: &PlacementState| -> i64 {
        let Some(nbs) = adj.get(&g) else { return 0; };
        let mut s = 0i64;
        for &(nb, wt) in nbs {
            let np = if let Some((og, op)) = other {
                if nb == og { op } else if let Some(q) = pos_of(nb, st) { q } else { continue; }
            } else if let Some(q) = pos_of(nb, st) {
                q
            } else {
                continue;
            };
            s += (p.0.abs_diff(np.0) + p.1.abs_diff(np.1)) as i64 * wt as i64;
        }
        s
    };

    for _ in 0..passes {
        let mut improved = false;
        for &g1 in &gids {
            let ty = gtype[&g1];
            let p1 = state.pos[&g1];
            let Some(nbs) = adj.get(&g1) else { continue; };
            let mut rs: Vec<(usize, u32)> = Vec::with_capacity(nbs.len());
            let mut cs: Vec<(usize, u32)> = Vec::with_capacity(nbs.len());
            let mut tot_w = 0u64;
            for &(nb, wt) in nbs {
                if let Some((nr, nc)) = pos_of(nb, state) {
                    rs.push((nr, wt));
                    cs.push((nc, wt));
                    tot_w += wt as u64;
                }
            }
            if tot_w == 0 { continue; }
            rs.sort_unstable_by_key(|x| x.0);
            cs.sort_unstable_by_key(|x| x.0);
            let half = (tot_w + 1) / 2;
            let mut acc = 0u64;
            let mut mr = p1.0;
            for &(r, wt) in &rs { acc += wt as u64; if acc >= half { mr = r; break; } }
            acc = 0;
            let mut mc = p1.1;
            for &(c, wt) in &cs { acc += wt as u64; if acc >= half { mc = c; break; } }

            let r_lo = mr.saturating_sub(3);
            let r_hi = (mr + 3).min(h - 1);
            let c_lo = mc.saturating_sub(3);
            let c_hi = (mc + 3).min(w - 1);
            let mut best_delta = 0i64;
            let mut best_cand: Option<(usize, usize, usize)> = None;
            let base1 = incident_wl(g1, p1, None, state);
            for rr in r_lo..=r_hi {
                for cc in c_lo..=c_hi {
                    if (rr, cc) == p1 || local_q.fabric.grid[rr][cc] != ty { continue; }
                    let g2 = occ[rr * w + cc];
                    let delta = if g2 == usize::MAX {
                        incident_wl(g1, (rr, cc), None, state) - base1
                    } else if g2 != g1 {
                        let base2 = incident_wl(g2, (rr, cc), None, state);
                        let new1 = incident_wl(g1, (rr, cc), Some((g2, p1)), state);
                        let new2 = incident_wl(g2, p1, Some((g1, (rr, cc))), state);
                        (new1 + new2) - (base1 + base2)
                    } else {
                        0
                    };
                    if delta < best_delta {
                        best_delta = delta;
                        best_cand = Some((rr, cc, g2));
                    }
                }
            }
            if let Some((rr, cc, g2)) = best_cand {
                if g2 == usize::MAX {
                    occ[p1.0 * w + p1.1] = usize::MAX;
                    occ[rr * w + cc] = g1;
                    state.place(g1, rr, cc);
                } else {
                    occ[p1.0 * w + p1.1] = g2;
                    occ[rr * w + cc] = g1;
                    state.swap(g1, g2);
                }
                improved = true;
            }
        }
        if !improved { break; }
    }
    local_exact_wl(local_q, state, fixed_positions)
}

/// Build a gateway-anchored local seed (max-connected-first barycenter + median polish)
/// and keep whichever of {gateway-anchored seed, polished translated Stage-1 init} has lower WL.
fn seed_local_gateway_anchored(
    local_q: &PlacementProblem,
    fixed_positions: &HashMap<usize, (usize, usize)>,
    translated_init: &PlacementState,
) -> PlacementState {
    let h = local_q.fabric.rows();
    let w = local_q.fabric.cols();
    let mut adj: HashMap<usize, Vec<(usize, u32)>> = HashMap::new();
    let mut total_deg: HashMap<usize, u64> = HashMap::new();
    for e in &local_q.connections {
        if e.src == e.dst { continue; }
        let wt = e.weight.max(1);
        adj.entry(e.src).or_default().push((e.dst, wt));
        adj.entry(e.dst).or_default().push((e.src, wt));
        *total_deg.entry(e.src).or_default() += wt as u64;
        *total_deg.entry(e.dst).or_default() += wt as u64;
    }

    let mut free_by_type: HashMap<TileType, Vec<(usize, usize)>> = HashMap::new();
    for r in 0..h {
        for c in 0..w {
            let ty = local_q.fabric.grid[r][c];
            if ty != TileType::Reserved {
                free_by_type.entry(ty).or_default().push((r, c));
            }
        }
    }

    let mut placed_pos: HashMap<usize, (usize, usize)> = fixed_positions.clone();
    let mut conn_to_placed: HashMap<usize, u64> = HashMap::new();
    for (&fg, _) in fixed_positions {
        if let Some(nbs) = adj.get(&fg) {
            for &(nb, wt) in nbs {
                *conn_to_placed.entry(nb).or_default() += wt as u64;
            }
        }
    }

    let mut unplaced: Vec<(usize, TileType)> = local_q.groups.iter().map(|g| (g.id, g.tile_type)).collect();
    unplaced.sort_by_key(|x| x.0);
    let mut gw_state = PlacementState::new();
    let mut gw_ok = true;

    while !unplaced.is_empty() {
        let mut best_idx = 0usize;
        let mut best_key = (0u64, 0u64, std::cmp::Reverse(usize::MAX));
        for (i, &(gid, _)) in unplaced.iter().enumerate() {
            let cp = conn_to_placed.get(&gid).copied().unwrap_or(0);
            let td = total_deg.get(&gid).copied().unwrap_or(0);
            let key = (cp, td, std::cmp::Reverse(gid));
            if key > best_key {
                best_key = key;
                best_idx = i;
            }
        }
        let (gid, ty) = unplaced.swap_remove(best_idx);
        let (mut sr, mut sc, mut sw) = (0.0f64, 0.0f64, 0.0f64);
        if let Some(nbs) = adj.get(&gid) {
            for &(nb, wt) in nbs {
                if let Some(&(nr, nc)) = placed_pos.get(&nb) {
                    sr += nr as f64 * wt as f64;
                    sc += nc as f64 * wt as f64;
                    sw += wt as f64;
                }
            }
        }
        let (tr, tc) = if sw > 0.0 {
            ((sr / sw).round().clamp(0.0, (h - 1) as f64) as usize,
             (sc / sw).round().clamp(0.0, (w - 1) as f64) as usize)
        } else {
            (h / 2, w / 2)
        };
        let Some(slots) = free_by_type.get_mut(&ty) else { gw_ok = false; break; };
        if slots.is_empty() { gw_ok = false; break; }
        let mut pick_i = 0usize;
        let mut best_score = (usize::MAX, usize::MAX, usize::MAX);
        for (i, &(r, c)) in slots.iter().enumerate() {
            let d = r.abs_diff(tr) + c.abs_diff(tc);
            let sc_key = (d, r, c);
            if sc_key < best_score {
                best_score = sc_key;
                pick_i = i;
            }
        }
        let chosen = slots.swap_remove(pick_i);
        gw_state.place(gid, chosen.0, chosen.1);
        placed_pos.insert(gid, chosen);
        if let Some(nbs) = adj.get(&gid) {
            for &(nb, wt) in nbs {
                if !placed_pos.contains_key(&nb) {
                    *conn_to_placed.entry(nb).or_default() += wt as u64;
                }
            }
        }
    }

    let mut pol_init = translated_init.clone();
    let wl_init = local_median_polish(&mut pol_init, local_q, fixed_positions, 5);
    if gw_ok {
        let wl_gw = local_median_polish(&mut gw_state, local_q, fixed_positions, 10);
        if wl_gw < wl_init {
            return gw_state;
        }
    }
    pol_init
}

fn search_v5(
    p: &PlacementProblem,
    s: &PlacementState,
    chip: (usize, usize),
    budget: usize,
    seed: u64,
    tmin: f64,
    start: std::time::Instant,
) -> Outcome {
    let (q, initial) = local_problem(p, s, chip);
    let ids: Vec<_> = q.groups.iter().map(|g| g.id).collect();
    if ids.is_empty() {
        return Outcome { chip, state: initial, ids, records: Vec::new() };
    }
    let movable: HashSet<_> = ids.iter().copied().collect();
    let fixed: HashMap<_, _> = initial
        .pos
        .iter()
        .filter(|(g, _)| !movable.contains(g))
        .map(|(&g, &pos)| (g, pos))
        .collect();
    let valid = |candidate: &PlacementState| {
        legal(&q, candidate, true) && fixed.iter().all(|(g, pos)| candidate.pos.get(g) == Some(pos))
    };

    let t = q.fabric.chiplets.as_ref().unwrap();
    let h = t.local_height;
    let w = t.local_width;
    let r0 = chip.0 * h;
    let c0 = chip.1 * w;

    // Slice local h x w flat sub-fabric with fixed/gateway tiles marked Reserved.
    let mut local_grid = vec![vec![TileType::Reserved; w]; h];
    for lr in 0..h {
        for lc in 0..w {
            local_grid[lr][lc] = q.fabric.grid[r0 + lr][c0 + lc];
        }
    }
    let movable_tiles: HashSet<(usize, usize)> = ids.iter().map(|g| initial.pos[g]).collect();
    let mut fixed_positions: HashMap<usize, (usize, usize)> = HashMap::new();
    let mut local_cluster_membership = q.cluster_membership.clone();
    for (&gid, &(gr, gc)) in &fixed {
        if movable_tiles.contains(&(gr, gc)) {
            // Rare multi-ctx overlap between a fixed and movable group: fall back safely.
            return search_legacy(p, s, chip, budget, seed, tmin, start);
        }
        let lr = gr - r0;
        let lc = gc - c0;
        fixed_positions.insert(gid, (lr, lc));
        local_grid[lr][lc] = TileType::Reserved;
        let cm = local_cluster_membership.entry(gid).or_insert_with(|| vec![0]);
        if cm.is_empty() {
            cm.push(0);
        }
    }

    let local_groups: Vec<GroupInfo> = q
        .groups
        .iter()
        .map(|g| GroupInfo {
            id: g.id,
            tile_type: g.tile_type,
            chiplet_placement: None,
        })
        .collect();

    let mut local_connections: Vec<Connection> = q
        .connections
        .iter()
        .map(|e| {
            let mut c = e.clone();
            c.weight = c.weight.max(1);
            c
        })
        .collect();
    let nc = q.num_clusters().max(1) as u64;
    let max_hops = (h + w).max(1) as u64;
    let sum_w: u64 = local_connections.iter().map(|e| e.weight as u64).sum();
    let max_total = sum_w.saturating_mul(max_hops).saturating_mul(nc);
    if max_total > (u32::MAX as u64) / 4 {
        let div = (max_total / ((u32::MAX as u64) / 8)).max(1);
        for e in &mut local_connections {
            e.weight = ((e.weight as u64 + div - 1) / div).max(1) as u32;
        }
    }

    let local_q = PlacementProblem {
        fabric: CgraFabric {
            grid: local_grid,
            chiplets: None,
        },
        groups: local_groups,
        connections: local_connections,
        cluster_membership: local_cluster_membership,
        co_location_sets: q.co_location_sets.clone(),
        group_context: q.group_context.clone(),
        blocked_contexts: q.blocked_contexts.clone(),
    };

    let mut translated_init = PlacementState::new();
    for &g in &ids {
        let (gr, gc) = initial.pos[&g];
        translated_init.place(g, gr - r0, gc - c0);
    }
    let chosen_init = if local_q.group_context.is_empty() && local_q.co_location_sets.is_empty() {
        seed_local_gateway_anchored(&local_q, &fixed_positions, &translated_init)
    } else {
        translated_init
    };

    let local_cfg = AnnealConfig {
        t_min: tmin,
        max_iterations: budget,
        fixed_fabric: true,
        fixed_positions,
        ..AnnealConfig::default()
    };

    let obj = PhysicalObjective::new(&q);
    let init_cache = IncrementalCost::new(&q, &initial);
    let init_val = obj.evaluate(&init_cache);

    let res = super::super::anneal_local_v5(&local_q, &local_cfg, chosen_init, seed, budget);

    let mut candidate = initial.clone();
    for &g in &ids {
        let (lr, lc) = res.state.pos[&g];
        candidate.place(g, r0 + lr, c0 + lc);
    }
    assert!(valid(&candidate));

    let cand_cache = IncrementalCost::new(&q, &candidate);
    let cand_val = obj.evaluate(&cand_cache);
    let (best_state, best_val) = if cand_val <= init_val {
        (candidate, cand_val)
    } else {
        (initial, init_val)
    };
    assert!(valid(&best_state));

    let records = vec![
        serde_json::json!({"event":"stage_start","chiplet":chip,"seed":seed,"stage_iteration":0,
            "stage_budget":budget,"epoch":0,"temperature":0.0,"initial_temperature":0.0,
            "minimum_temperature":tmin,"current":init_val,"best":init_val,"elapsed_seconds":start.elapsed().as_secs_f64(),
            "scope":"local_v5 flat-XY SA with gateway-anchored seed"}),
        serde_json::json!({"event":"stage_end","chiplet":chip,"seed":seed,"stage_iteration":budget,
            "stage_budget":budget,"epoch":0,"temperature":tmin,"initial_temperature":0.0,
            "minimum_temperature":tmin,"current":cand_val,"best":best_val,"elapsed_seconds":start.elapsed().as_secs_f64(),
            "scope":"local_v5 flat-XY SA with gateway-anchored seed"}),
    ];
    Outcome { chip, state: best_state, ids, records }
}

struct Outcome { chip:(usize,usize), state:PlacementState, ids:Vec<usize>, records:Vec<serde_json::Value> }
fn search(p:&PlacementProblem,s:&PlacementState,chip:(usize,usize),budget:usize,seed:u64,tmin:f64,start:std::time::Instant)->Outcome {
    if use_local_v5() {
        return search_v5(p,s,chip,budget,seed,tmin,start);
    }
    search_legacy(p,s,chip,budget,seed,tmin,start)
}

fn search_legacy(p:&PlacementProblem,s:&PlacementState,chip:(usize,usize),budget:usize,seed:u64,tmin:f64,start:std::time::Instant)->Outcome {
    let (q,initial)=local_problem(p,s,chip);
    let ids:Vec<_>=q.groups.iter().map(|g|g.id).collect();
    let movable:HashSet<_>=ids.iter().copied().collect();
    let fixed:HashMap<_,_>=initial.pos.iter().filter(|(g,_)|!movable.contains(g)).map(|(&g,&pos)|(g,pos)).collect();
    let fixed_tiles:HashSet<(usize,usize)>=fixed.values().copied().collect();
    let t=q.fabric.chiplets.as_ref().unwrap();
    let mut local_sites:HashMap<TileType,Vec<(usize,usize)>>=HashMap::new();
    let r0=chip.0*t.local_height;let c0=chip.1*t.local_width;
    for r in r0..r0+t.local_height {
        for c in c0..c0+t.local_width {
            local_sites.entry(q.fabric.tile_type_at(r,c)).or_default().push((r,c));
        }
    }
    let mut rng=rand::rngs::StdRng::seed_from_u64(seed);
    let valid=|candidate:&PlacementState|legal(&q,candidate,true)
        && fixed.iter().all(|(g,pos)|candidate.pos.get(g)==Some(pos));
    let obj=PhysicalObjective::new(&q);let mut state=initial;
    let mut cache=IncrementalCost::new(&q,&state);let mut current=obj.evaluate(&cache);
    let mut best=current;let mut best_state=state.clone();let mut deltas=Vec::new();
    for _ in 0..if budget>0 {64}else{0} {
        let Some(&g)=ids.choose(&mut rng) else {continue;};
        let a=state.pos[&g];
        let sites=&local_sites[&q.fabric.tile_type_at(a.0,a.1)];
        let Some(&b)=sites.choose(&mut rng) else {continue;};
        if a==b {continue;}
        if fixed_tiles.contains(&a) || fixed_tiles.contains(&b) {continue;}
        cache.apply_same_chiplet_swap(&q,&mut state,a,b);
        let v=obj.evaluate(&cache);
        cache.undo_last_same_chiplet_swap(&q,&mut state,a,b);
        let d=obj.score(v)-obj.score(current);
        if d>0. {deltas.push(d);}
    }
    let raw_hot=if deltas.is_empty(){10.}else{deltas.iter().sum::<f64>()/deltas.len() as f64/-0.8f64.ln()};
    let hot=(raw_hot*super::super::seeding::sa_temp_scale_for(true)).max(tmin);
    let mut records=Vec::new();
    let mut trace=|event:&str,step:usize,epoch:usize,temp:f64,current:(u64,u64,u64),best:(u64,u64,u64)|{
        records.push(serde_json::json!({"event":event,"chiplet":chip,"seed":seed,"stage_iteration":step,
            "stage_budget":budget,"epoch":epoch,"temperature":temp,"initial_temperature":hot,
            "minimum_temperature":tmin,"current":current,"best":best,"elapsed_seconds":start.elapsed().as_secs_f64(),
            "scope":"local directed links including fixed anchors and COMM stubs; upper links fixed"}));
    };
    trace("stage_start",0,0,hot,current,best);let mut epoch=0;let mut temperature=hot;
    for step in 0..budget {
        let (ep,temp)=reheat_schedule(step as f64/budget as f64,hot,tmin);temperature=temp;
        if ep!=epoch {epoch=ep;state=best_state.clone();current=best;cache.reset_state(&q,&state);trace("reheat",step,epoch,temp,current,best);}
        if step%100==0 {trace("sample",step,epoch,temp,current,best);}
        let Some(&g)=ids.choose(&mut rng) else {continue;};
        let a=state.pos[&g];
        let sites=&local_sites[&q.fabric.tile_type_at(a.0,a.1)];
        let Some(&b)=sites.choose(&mut rng) else {continue;};
        if a==b || fixed_tiles.contains(&a) || fixed_tiles.contains(&b) {continue;}
        if state.groups_at(a.0,a.1).is_empty() && state.groups_at(b.0,b.1).is_empty() {continue;}
        cache.apply_same_chiplet_swap(&q,&mut state,a,b);
        let trial=obj.evaluate(&cache);
        let delta=obj.score(trial)-obj.score(current);
        if trial<=current || rng.gen::<f64>()<(-delta/temp).exp() {
            current=trial;
            if current<best {best=current;best_state=state.clone();trace("improvement",step+1,epoch,temp,current,best);}
        }else{cache.undo_last_same_chiplet_swap(&q,&mut state,a,b);}
    }
    trace("stage_end",budget,epoch,temperature,current,best);
    assert!(valid(&best_state));Outcome{chip,state:best_state,ids,records}
}

pub(super) fn run(p:&PlacementProblem,s:&PlacementState,budget:usize,rng:&mut dyn rand::RngCore,config:&AnnealConfig,start:std::time::Instant,workers:usize,trace:bool)->PlacementState {
    let mut chips:Vec<_>=p.groups.iter().map(|g|p.fabric.chiplet_at(s.pos[&g.id])).collect();chips.sort_unstable();chips.dedup();
    if chips.is_empty(){return s.clone();}
    let tasks:Vec<_>=chips.iter().map(|&chip|(chip,budget,rng.next_u64())).collect();
    let pool=rayon::ThreadPoolBuilder::new().num_threads(workers.max(1).min(chips.len())).build().unwrap();
    let outcomes:Vec<_>=pool.install(||tasks.par_iter().map(|&(chip,n,seed)|search(p,s,chip,n,seed,config.t_min,start)).collect());
    println!("CHIPLET_PARALLEL {}",serde_json::json!({"workers":pool.current_num_threads(),"chiplets":chips.len(),"total_proposals":budget*chips.len(),"budget_scope":"per_chiplet","proposals_per_chiplet":tasks.iter().map(|x|x.1).collect::<Vec<_>>(),"merge":"deterministic full-objective nonregression; upper routes invariant"}));
    let obj=PhysicalObjective::new(p);let mut result=s.clone();
    let mut cache=IncrementalCost::new(p,s);
    let upper_from_maps=|maps:&[CongestionMap]| -> Vec<HashMap<Link,u32>> {
        maps.iter().map(|m|m.usage.iter().filter(|(l,_)|p.fabric.chiplet_at((l.r1,l.c1))!=p.fabric.chiplet_at((l.r2,l.c2))).map(|(&l,&w)|(l,w)).collect()).collect()
    };
    let initial_upper=upper_from_maps(&cache.maps);
    let mut best=obj.evaluate(&cache);
    for out in outcomes {
        if trace {for row in out.records {println!("CHIPLET_LOCAL_PROGRESS {}",row);}}
        let mut candidate=result.clone();for &g in &out.ids {let (r,c)=out.state.pos[&g];candidate.place(g,r,c);}
        assert!(legal(p,&candidate,true) && anchors_unchanged(config,&candidate));
        assert!(s.pos.iter().all(|(g,pos)|p.fabric.chiplet_at(*pos)==p.fabric.chiplet_at(candidate.pos[g])));
        cache.transition_moved(p,&result,&candidate,&out.ids);
        let trial=obj.evaluate(&cache);let accepted=trial<=best;
        if accepted {result=candidate;best=trial;}
        else {cache.transition_moved(p,&candidate,&result,&out.ids);}
        println!("CHIPLET_LOCAL_MERGE {}",serde_json::json!({"chiplet":out.chip,"accepted":accepted,"candidate":trial,"best":best,"elapsed_seconds":start.elapsed().as_secs_f64()}));
    }
    assert_eq!(initial_upper,upper_from_maps(&cache.maps),"local optimization changed upper routes");result
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn hierarchical_paths_use_gateways_and_do_not_cross_transit_local_meshes() {
        let mut m=CongestionMap::new();m.hierarchy=Some((4,4,0,3,0,0));
        let path=m.path((3,0),(3,8));
        assert_eq!(path.len(),10); // three local hops at each end, two attachments, two upper hops
        assert_eq!(path[4],Link{r1:0,c1:3,r2:0,c2:7});
        assert_eq!(path[5],Link{r1:0,c1:7,r2:0,c2:11});
        assert!(path.iter().filter(|l|l.c1>=4 && l.c1<8).all(|l|l.c2==11 || l.c2==8));
        m.route(3,0,3,8,2);m.route(3,8,3,0,3);
        assert_eq!(m.usage[&path[4]],2);assert_eq!(m.distance(3,0,3,8),10);
        m.unroute(3,0,3,8,2);m.unroute(3,8,3,0,3);assert!(m.usage.is_empty());
        assert_eq!(m.path((3,0),(3,2)).len(),2);
        assert_eq!(m.distance(0,3,3,2),6); // COMM -> gateway -> local destination
        assert_eq!(m.distance(0,3,0,11),2); // COMM -> remote COMM stays in upper network
        assert_eq!(m.distance(0,0,0,3),1); // gateway attachment is one link
        assert_eq!(CongestionMap::new().path((3,0),(3,8)).len(),8);
    }

    #[test]
    fn fixed_traffic_is_preserved_in_local_incremental_cost() {
        let mut p=super::super::tests::problem(4);
        p.fabric.chiplets.as_mut().unwrap().comm_offset=Some((0,0));
        let mut rng=rand::rngs::StdRng::seed_from_u64(91);let mut s=initial(&p,&mut rng);
        let pos=(3,2);assert!(s.groups_at(pos.0,pos.1).is_empty());
        p.fabric.grid[pos.0][pos.1]=TileType::Reserved;s.place(100,pos.0,pos.1);
        p.cluster_membership.insert(100,vec![0]);
        p.connections=vec![Connection{src:100,dst:0,weight:5,traffic_volume:15},Connection{src:0,dst:2,weight:2,traffic_volume:4}];
        let mut config=AnnealConfig::default();config.fixed_positions.insert(100,pos);config.fixed_fabric=true;
        let mut rng=rand::rngs::StdRng::seed_from_u64(27);
        let x=run(&p,&s,200,&mut rng,&config,std::time::Instant::now(),4,false);
        assert_eq!(x.pos[&100],pos);
        let mut cache=IncrementalCost::new(&p,&s);cache.transition(&p,&s,&x);
        let full=IncrementalCost::new(&p,&x);assert_eq!(cache.wl,full.wl);
        for (a,b) in cache.maps.iter().zip(&full.maps){assert_eq!(a.usage,b.usage);}
        let (_,metrics)=compute_cost(&p,&x);assert_eq!(metrics.total_wirelength,cache.wl.iter().sum::<u32>());
    }

    #[test]
    fn separate_comm_address_and_gateway_decompose_exactly() {
        let mut p=super::super::tests::problem(4);
        p.fabric.chiplets.as_mut().unwrap().comm_offset=Some((0,2));
        let mut rng=rand::rngs::StdRng::seed_from_u64(91);let mut s=initial(&p,&mut rng);
        for (i,chip) in [(0,0),(0,1),(1,0),(1,1)].into_iter().enumerate() {
            let pos=(chip.0*4,chip.1*3+2);p.fabric.grid[pos.0][pos.1]=TileType::Collective;
            s.place(100+i,pos.0,pos.1);p.cluster_membership.insert(100+i,vec![0]);
            p.groups.push(GroupInfo{id:100+i,tile_type:TileType::Collective,chiplet_placement:None});
        }
        p.connections=vec![Connection{src:0,dst:100,weight:3,traffic_volume:9},Connection{src:100,dst:101,weight:2,traffic_volume:2},Connection{src:102,dst:7,weight:1,traffic_volume:3}];
        let whole=IncrementalCost::new(&p,&s);let mut merged=HashMap::<Link,u32>::new();
        for chip in [(0,0),(0,1),(1,0),(1,1)] {
            let (q,local)=local_problem(&p,&s,chip);let c=IncrementalCost::new(&q,&local);
            for (&l,&w) in &c.maps[0].usage {*merged.entry(l).or_default()+=w;}
        }
        let expected:HashMap<_,_>=whole.maps[0].usage.iter().filter(|(l,_)|p.fabric.chiplet_at((l.r1,l.c1))==p.fabric.chiplet_at((l.r2,l.c2))).map(|(&l,&w)|(l,w)).collect();
        assert_eq!(merged,expected);
        let config=AnnealConfig::default();let x=run(&p,&s,100,&mut rng,&config,std::time::Instant::now(),4,false);
        for g in 100..104 {assert_eq!(s.pos[&g],x.pos[&g]);}
    }

    #[test]
    fn gateway_stubs_and_parallel_seed_are_exact() {
        let mut p=super::super::tests::problem(4);
        p.connections=vec![Connection{src:0,dst:2,weight:3,traffic_volume:9},Connection{src:1,dst:0,weight:2,traffic_volume:2},Connection{src:4,dst:7,weight:1,traffic_volume:3}];
        p.fabric.chiplets.as_mut().unwrap().comm_offset=Some((0,0));
        let mut rng=rand::rngs::StdRng::seed_from_u64(91);let s=initial(&p,&mut rng);
        let config=AnnealConfig::default();let start=std::time::Instant::now();
        let mut a=rand::rngs::StdRng::seed_from_u64(27);let mut b=a.clone();
        let x=run(&p,&s,400,&mut a,&config,start,1,false);let y=run(&p,&s,400,&mut b,&config,start,4,false);
        assert_eq!(x.pos,y.pos);assert!(legal(&p,&x,true));
        let whole=IncrementalCost::new(&p,&s);
        let mut merged=vec![HashMap::<Link,u32>::new();whole.maps.len()];
        for chip in [(0,0),(0,1),(1,0),(1,1)] {
            let (q,local)=local_problem(&p,&s,chip);let c=IncrementalCost::new(&q,&local);
            for (i,m) in c.maps.iter().enumerate() {for (&l,&w) in &m.usage {*merged[i].entry(l).or_default()+=w;}}
        }
        for (i,m) in whole.maps.iter().enumerate() {
            let expected:HashMap<_,_>=m.usage.iter().filter(|(l,_)|p.fabric.chiplet_at((l.r1,l.c1))==p.fabric.chiplet_at((l.r2,l.c2))).map(|(&l,&w)|(l,w)).collect();
            assert_eq!(expected,merged[i]);
        }
    }
}

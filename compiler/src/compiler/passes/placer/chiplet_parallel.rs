//! Independent local searches with fixed COMM endpoints and deterministic seeds.
//! The local-stage budget is per chiplet; independent searches run concurrently.
use super::*;
use rayon::prelude::*;

fn local_problem(p:&PlacementProblem,s:&PlacementState,chip:(usize,usize))->(PlacementProblem,PlacementState) {
    let t=p.fabric.chiplets.as_ref().unwrap();
    let gateway=t.comm_offset.map(|(cr,cc)|(chip.0*t.local_height+cr,chip.1*t.local_width+cc));
    let mut groups:Vec<GroupInfo>=p.groups.iter()
        .filter(|g|p.fabric.chiplet_at(s.pos[&g.id])==chip && Some(s.pos[&g.id])!=gateway)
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
                let remote_pos=gateway.unwrap_or(s.pos[id]);
                let alias=*aliases.entry(*id).or_insert_with(|| {let n=next;next+=1;n});
                cluster_membership.insert(alias,p.cluster_membership[id].clone());
                local.place(alias,remote_pos.0,remote_pos.1);*id=alias;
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

struct Outcome { chip:(usize,usize), state:PlacementState, ids:Vec<usize>, records:Vec<serde_json::Value> }
fn search(p:&PlacementProblem,s:&PlacementState,chip:(usize,usize),budget:usize,seed:u64,tmin:f64,start:std::time::Instant)->Outcome {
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
    let mut best=current;let mut best_state=state.clone();
    let sched_mode = std::env::var("HWSIM_CHIPLET_SCHEDULE").unwrap_or_else(|_| "vtr8".to_string());
    let use_vpr = sched_mode == "vpr";
    let use_vtr8 = sched_mode == "vtr8";
    let smooth_energy = |c: &IncrementalCost| -> f64 {
        let mut pk: u64 = 0;
        let mut cube: u64 = 0;
        let mut quad: u64 = 0;
        let mut pf: u64 = 0;
        let mut lin: u64 = 0;
        for m in &c.maps {
            pk = pk.max(m.max_congestion() as u64);
            cube += m.usage.cube_congestion;
            quad += m.usage.quad_congestion;
            pf += m.usage.pf_congestion;
            lin += m.usage.total_congestion as u64;
        }
        let wl: u64 = c.wl.iter().map(|&w| w as u64).sum();
        4096.0 * (pk * pk) as f64 + 128.0 * cube as f64 + 32.0 * (quad + pf) as f64 + 8.0 * lin as f64 + wl as f64
    };
    let mut current_e = if use_vtr8 { smooth_energy(&cache) } else { obj.score(current) };
    // Precompute per-movable-group neighbor lists (zero alloc in hot loop) for VTR-8 median-directed moves.
    let id_to_idx: HashMap<usize, usize> = ids.iter().enumerate().map(|(i, &g)| (g, i)).collect();
    let mut neighbors: Vec<Vec<(usize, u32)>> = vec![Vec::new(); ids.len()];
    if use_vtr8 {
        for e in &q.connections {
            if let Some(&i) = id_to_idx.get(&e.src) {
                neighbors[i].push((e.dst, e.weight.max(1)));
            }
            if let Some(&j) = id_to_idx.get(&e.dst) {
                neighbors[j].push((e.src, e.weight.max(1)));
            }
        }
    }
    let mut deltas=Vec::new();
    for _ in 0..if budget>0 {64}else{0} {
        let Some(&g)=ids.choose(&mut rng) else {continue;};
        let a=state.pos[&g];
        let sites=&local_sites[&q.fabric.tile_type_at(a.0,a.1)];
        let Some(&b)=sites.choose(&mut rng) else {continue;};
        if a==b {continue;}
        if fixed_tiles.contains(&a) || fixed_tiles.contains(&b) {continue;}
        cache.apply_same_chiplet_swap(&q,&mut state,a,b);
        let d = if use_vtr8 {
            smooth_energy(&cache) - current_e
        } else {
            obj.score(obj.evaluate(&cache)) - obj.score(current)
        };
        cache.undo_last_same_chiplet_swap(&q,&mut state,a,b);
        if d>0. {deltas.push(d);}
    }
    let hot=if deltas.is_empty(){10.}else{deltas.iter().sum::<f64>()/deltas.len() as f64/-0.8f64.ln()};
    let mut records=Vec::new();
    let mut trace=|event:&str,step:usize,epoch:usize,temp:f64,current:(u64,u64,u64),best:(u64,u64,u64)|{
        records.push(serde_json::json!({"event":event,"chiplet":chip,"seed":seed,"stage_iteration":step,
            "stage_budget":budget,"epoch":epoch,"temperature":temp,"initial_temperature":hot,
            "minimum_temperature":tmin,"current":current,"best":best,"elapsed_seconds":start.elapsed().as_secs_f64(),
            "scope":"local directed links including fixed anchors and COMM stubs; upper links fixed"}));
    };
    trace("stage_start",0,0,hot,current,best);let mut epoch=0;let mut temperature=hot;
    let vpr_window = (budget / 250).clamp(50, 400);
    let mut win_proposed: usize = 0;
    let mut win_accepted: usize = 0;
    let max_dim = (t.local_height + t.local_width) as f64;
    let mut rlim: f64 = max_dim;
    let pf_r1 = (budget * 40) / 100;
    let pf_r2 = (budget * 75) / 100;
    for step in 0..budget {
        if use_vtr8 {
            if step == pf_r1 || step == pf_r2 {
                epoch += 1;
                state = best_state.clone();
                current = best;
                cache.reset_state(&q, &state);
                for m in &mut cache.maps { m.usage.update_pf_history(); }
                current_e = smooth_energy(&cache);
                // Gentle reheat to ~15% / 7% of initial smooth scale (escapes local congestion barriers without melting).
                temperature = (hot * if step == pf_r1 { 0.15 } else { 0.07 }).max(tmin);
                rlim = (max_dim * 0.6).max(2.0);
                win_proposed = 0;
                win_accepted = 0;
                trace("reheat",step,epoch,temperature,current,best);
            } else if win_proposed >= vpr_window {
                let r_acc = win_accepted as f64 / win_proposed as f64;
                let alpha = if r_acc > 0.96 { 0.50 } else if r_acc > 0.80 { 0.88 } else if r_acc > 0.15 { 0.94 } else { 0.78 };
                temperature = (temperature * alpha).max(tmin);
                rlim = (rlim * (1.0 - 0.44 + r_acc)).clamp(2.0, max_dim);
                win_proposed = 0;
                win_accepted = 0;
            }
        } else if use_vpr {
            if win_proposed >= vpr_window {
                let r_acc = win_accepted as f64 / win_proposed as f64;
                let alpha = if r_acc > 0.96 { 0.50 } else if r_acc > 0.80 { 0.90 } else if r_acc > 0.15 { 0.95 } else { 0.80 };
                temperature = (temperature * alpha).max(tmin);
                win_proposed = 0;
                win_accepted = 0;
            }
        } else {
            let (ep,temp)=reheat_schedule(step as f64/budget as f64,hot,tmin);temperature=temp;
            if ep!=epoch {epoch=ep;state=best_state.clone();current=best;cache.reset_state(&q,&state);trace("reheat",step,epoch,temp,current,best);}
        }
        if step%100==0 {trace("sample",step,epoch,temperature,current,best);}
        if ids.is_empty() {continue;}
        let g_idx = rng.gen_range(0..ids.len());
        let g = ids[g_idx];
        let a=state.pos[&g];
        let sites=&local_sites[&q.fabric.tile_type_at(a.0,a.1)];
        let b = if use_vtr8 {
            let rlim_i = rlim.ceil() as usize;
            if !neighbors[g_idx].is_empty() && rng.gen_bool(0.5) {
                // Directed median/centroid move toward neighbor center of gravity (with small jitter).
                let mut sr: f64 = 0.0;
                let mut sc: f64 = 0.0;
                let mut sw: f64 = 0.0;
                for &(nb, w) in &neighbors[g_idx] {
                    if let Some(&(nr, nc)) = state.pos.get(&nb) {
                        let wf = w as f64;
                        sr += nr as f64 * wf;
                        sc += nc as f64 * wf;
                        sw += wf;
                    }
                }
                if sw > 0.0 {
                    let tr = (sr / sw) + rng.gen_range(-1.5..=1.5);
                    let tc = (sc / sw) + rng.gen_range(-1.5..=1.5);
                    let mut best_site = a;
                    let mut best_dist = f64::INFINITY;
                    for &cand in sites {
                        if cand == a || fixed_tiles.contains(&cand) { continue; }
                        let d = (cand.0 as f64 - tr).abs() + (cand.1 as f64 - tc).abs();
                        if d < best_dist { best_dist = d; best_site = cand; }
                    }
                    best_site
                } else {
                    *sites.choose(&mut rng).unwrap_or(&a)
                }
            } else {
                // Range-limited random swap within rlim.
                let mut chosen = a;
                for _ in 0..4 {
                    if let Some(&cand) = sites.choose(&mut rng) {
                        if cand != a && !fixed_tiles.contains(&cand)
                            && cand.0.abs_diff(a.0) + cand.1.abs_diff(a.1) <= rlim_i
                        {
                            chosen = cand;
                            break;
                        }
                    }
                }
                if chosen == a { *sites.choose(&mut rng).unwrap_or(&a) } else { chosen }
            }
        } else {
            let Some(&cand)=sites.choose(&mut rng) else {continue;};
            cand
        };
        if a==b || fixed_tiles.contains(&a) || fixed_tiles.contains(&b) {continue;}
        if state.groups_at(a.0,a.1).is_empty() && state.groups_at(b.0,b.1).is_empty() {continue;}
        win_proposed += 1;
        cache.apply_same_chiplet_swap(&q,&mut state,a,b);
        let trial=obj.evaluate(&cache);
        let (accept, trial_e) = if use_vtr8 {
            let te = smooth_energy(&cache);
            let delta = te - current_e;
            (delta <= 0.0 || rng.gen::<f64>() < (-delta / temperature).exp(), te)
        } else {
            let delta = obj.score(trial) - obj.score(current);
            (trial <= current || rng.gen::<f64>() < (-delta / temperature).exp(), 0.0)
        };
        if accept {
            win_accepted += 1;
            current=trial;
            current_e=trial_e;
            if current<best {best=current;best_state=state.clone();trace("improvement",step+1,epoch,temperature,current,best);}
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
    if p.fabric.chiplets.as_ref().is_some_and(|t|t.comm_offset.is_some()) {
        assert_eq!(initial_upper,upper_from_maps(&cache.maps),"local optimization changed upper routes");
    }
    result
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

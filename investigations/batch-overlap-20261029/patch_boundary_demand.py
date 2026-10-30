from pathlib import Path
p=Path('/tmp/phased_pnr_batch.rs');s=p.read_text()
needle='''    use crate::hwsim::graph::nodes::{Bufferize, Select};
    use crate::hwsim::passes::port_assignment::CandidatePortChecker;
'''
pos=s.index(needle,s.index('fn reuse_boundary_pmu_slots('))
s=s[:pos]+'''    let chips = if std::env::var("HWSIM_BOUNDARY_DEMAND_AWARE").as_deref() == Ok("1") {
        let x: usize = std::env::var("HWSIM_CHIPLET_GRID_X").expect("chiplet grid X").parse().expect("grid X integer");
        let y: usize = std::env::var("HWSIM_CHIPLET_GRID_Y").expect("chiplet grid Y").parse().expect("grid Y integer");
        assert!(x > 0 && y > 0);
        Some(x * y)
    } else { None };
    reuse_boundary_pmu_slots_with_demand(packed, phases, reservations, boundary_groups, capacity, chips)
}

fn reuse_boundary_pmu_slots_with_demand(
    packed: &mut PackedPhaseGraph, phases: &[PhaseSpec],
    reservations: &mut Vec<ReservedGroup>, boundary_groups: &[usize],
    capacity: &HashMap<TileType, usize>, chiplets: Option<usize>,
) -> usize {
'''+s[pos:]
needle='''    let feedback: HashSet<_> = packed.all_nodes.iter().filter_map(|n|'''
pos=s.index(needle,s.index('fn reuse_boundary_pmu_slots_with_demand('))
s=s[:pos]+'''    // Count live native and carry groups per owner, over their complete lifetimes.
    // Global slack cannot satisfy a buffer pinned to one chiplet. The fabric
    // is homogeneous, so its physical type counts divide by physical chiplets.
    let mut owned = vec![HashMap::new(); phases.len()];
    if chiplets.is_some() {
        for g in 0..count {
            if let Some(owner) = owners[g] {
                for p in spans[g].0..=spans[g].1 {
                    *owned[p].entry((owner, types[g])).or_insert(0usize) += 1;
                }
            }
        }
    }
'''+s[pos:]
needle='''            if !fits { continue; }
            for p in spans[source].0..=spans[source].1 {'''
replacement='''            if !fits { continue; }
            if let (Some(chips), Some(owner)) = (chiplets, owners[host]) {
                let total = capacity.get(&types[host]).copied().unwrap_or(0);
                assert_eq!(total % chips, 0, "boundary reuse requires homogeneous chiplets");
                let local_cap = total / chips;
                let fits_owner = (spans[host].1 + 1..=end).all(|p| {
                    let removal = usize::from(p >= spans[source].0 && p <= spans[source].1
                        && types[source] == types[host]);
                    owned[p].get(&(owner, types[host])).copied().unwrap_or(0) + 1 - removal <= local_cap
                });
                if !fits_owner { continue; }
                for p in spans[source].0..=spans[source].1 {
                    *owned[p].get_mut(&(owner, types[source])).unwrap() -= 1;
                }
                for p in spans[host].1 + 1..=end {
                    *owned[p].entry((owner, types[host])).or_default() += 1;
                }
            }
            for p in spans[source].0..=spans[source].1 {'''
assert s.count(needle)==1;s=s.replace(needle,replacement)
# Add meaningful regression: two different owners have independent local capacity.
pos=s.index('    #[test]\n    fn boundary_slot_reuse_rejects_full_ports')
s=s[:pos]+'''    #[test]
    fn boundary_reuse_respects_chiplet_mmu_demand() {
        use crate::hwsim::graph::nodes::{Bufferize, ChipletPlacement};
        let owner = ChipletPlacement { domain: 1, shard: 0, grid_rows: 1, grid_cols: 2 };
        for local_mmu_capacity in [1, 2] {
            let mut nodes: NodeVec = (0..3).map(|_| Box::new(Bufferize::new(
                ChannelID::new(), ChannelID::new(), 15)) as Box<dyn Node>).collect();
            for n in &mut nodes { n.get_meta_mut().chiplet_placement = Some(owner); }
            attach_test_endpoints(&mut nodes);
            let mmu = hardware_groups().into_iter().find(|t| t.name == "MATMUL_2BUF_1BUF").unwrap();
            let pmu = hardware_groups().into_iter().find(|t| t.name == "PMU_3META_COMPUTE").unwrap();
            let mut packed = PackedPhaseGraph { all_nodes: nodes, group_ctxs: vec![0,1,0],
                safe_packed: vec![(mmu.name.clone(), vec![0], mmu.types.clone()),
                    (mmu.name, vec![1], mmu.types), (pmu.name, vec![2], pmu.types)] };
            let mut holds = vec![ReservedGroup { gid:2, tile_type:TileType::PMU,
                anneal_phase:0, hold_through_phase:1 }];
            let phases = vec![bundle("projection", &[0]), bundle("attention", &[1])];
            let cap = HashMap::from([(TileType::PMU, 8), (TileType::MMU, 2*local_mmu_capacity)]);
            let reused = reuse_boundary_pmu_slots_with_demand(&mut packed, &phases, &mut holds, &[2], &cap, Some(2));
            assert_eq!(reused, usize::from(local_mmu_capacity == 2));
            assert_eq!(holds[0].tile_type, if local_mmu_capacity == 2 { TileType::MMU } else { TileType::PMU });
        }
    }

'''+s[pos:]
p.write_text(s)

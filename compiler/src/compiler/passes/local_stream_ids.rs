use std::collections::HashMap;

/// Assign scheduler slots in stable group order, independently at each placed
/// physical location. Graph IDs remain global; only emitted stream slots change.
pub fn allocate_local_stream_ids(
    group_count: usize,
    placement: &HashMap<usize, (usize, usize)>,
    capacity: u32,
) -> Result<Vec<u32>, String> {
    if capacity == 0 || capacity > 65536 {
        return Err("stream slot capacity must be in 1..=65536 (16-bit stream IDs)".into());
    }
    let mut next: HashMap<(usize, usize), u32> = HashMap::new();
    let mut ids = Vec::with_capacity(group_count);
    for group in 0..group_count {
        let location = *placement.get(&group)
            .ok_or_else(|| format!("group {group} has no physical placement for stream ID allocation"))?;
        let slot = next.entry(location).or_default();
        if *slot >= capacity {
            return Err(format!("stream slot capacity {capacity} exceeded at (row={}, col={}) by group {group}",
                location.0, location.1));
        }
        ids.push(*slot);
        *slot += 1;
    }
    Ok(ids)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;

    #[test]
    fn chiplet_default_matches_hardware_and_accepts_folded_phases() {
        let capacity=crate::compiler::elasticy::params::MAX_STREAM_IDS_PER_TYPE as u32;
        let hardware=include_str!(concat!(env!("CARGO_MANIFEST_DIR"), "/../hardware/src/Parameters.bsv"));
        assert!(hardware.lines().any(|line|line.trim()==format!("`define CHIPLET_STREAM_SLOTS {capacity}")));
        assert_eq!(capacity,16);
        let placement=(0..16).map(|id|(id,(23,5))).collect();
        assert_eq!(allocate_local_stream_ids(16,&placement,capacity).unwrap(),(0..16).collect::<Vec<_>>());
        let overloaded=(0..17).map(|id|(id,(23,5))).collect();
        assert!(allocate_local_stream_ids(17,&overloaded,capacity).unwrap_err().contains("capacity 16"));
    }

    #[test]
    fn local_stream_ids_restart_at_each_location() {
        let placement = HashMap::from([(0, (1, 1)), (1, (1, 4)), (2, (1, 1))]);
        assert_eq!(allocate_local_stream_ids(3, &placement, 10).unwrap(), vec![0, 0, 1]);
    }

    #[test]
    fn local_stream_ids_capacity_is_per_location() {
        let placement = (0..20).map(|id| (id, (0, id / 10))).collect();
        assert_eq!(allocate_local_stream_ids(20, &placement, 10).unwrap(),
            vec![0,1,2,3,4,5,6,7,8,9,0,1,2,3,4,5,6,7,8,9]);
        let overloaded = (0..11).map(|id| (id, (0, 0))).collect();
        assert!(allocate_local_stream_ids(11, &overloaded, 10).unwrap_err().contains("capacity"));
    }

    #[test]
    fn local_stream_ids_reject_missing_placement_and_invalid_capacity() {
        assert!(allocate_local_stream_ids(1, &HashMap::new(), 10).is_err());
        assert!(allocate_local_stream_ids(0, &HashMap::new(), 0).is_err());
        assert!(allocate_local_stream_ids(0, &HashMap::new(), 65537).is_err());
    }
}

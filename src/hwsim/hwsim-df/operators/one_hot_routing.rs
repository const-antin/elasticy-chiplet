//! Selector decode on 128-bit `Tile::data`.
//! - **Partition**: multi-hot — any non-zero mask; each set bit `g` selects output `g - min_sel_idx`.
//! - **Reassemble**: one-hot only — [`global_one_hot_index`] + [`reassemble_port`].

/// Global bit index of a valid one-hot in `bits`, or `None` if not exactly one bit set.
#[inline]
pub fn global_one_hot_index(bits: u128) -> Option<u32> {
    if bits == 0 {
        return None;
    }
    if (bits & (bits - 1)) != 0 {
        return None;
    }
    Some(bits.trailing_zeros())
}

/// Output ports selected by a multi-hot mask (in increasing global bit index).
///
/// Each set bit at global index `g` routes to local port `g - min_sel_idx`. Panics if `bits == 0`,
/// any selected port is out of range, or the port is inactive.
pub fn partition_multi_hot_ports(
    bits: u128,
    min_sel_idx: usize,
    outputs_len: usize,
    active: &[bool],
) -> Vec<usize> {
    if bits == 0 {
        panic!("Partition: selector Tile.data must have at least one bit set");
    }
    let mut ports = Vec::new();
    let mut remaining = bits;
    while remaining != 0 {
        let g = remaining.trailing_zeros() as usize;
        remaining &= remaining - 1;
        let local = match g.checked_sub(min_sel_idx) {
            Some(l) => l,
            None => continue,
        };
        if local >= outputs_len {
            continue;
        }
        if !active.get(local).copied().unwrap_or(false) {
            continue;
        }
        ports.push(local);
    }
    ports.sort_unstable();
    ports.dedup();
    ports
}

/// Map global selector index `g` to a reassemble input port using graph metadata.
pub fn reassemble_port(
    g: usize,
    inputs_len: usize,
    partition_indices: &[usize],
    idx_lo: usize,
) -> Option<usize> {
    if inputs_len == 0 {
        return None;
    }
    if partition_indices.len() == inputs_len {
        partition_indices.iter().position(|&pg| pg == g)
    } else if g == idx_lo {
        Some(0)
    } else {
        partition_indices
            .iter()
            .enumerate()
            .find(|(_, &pg)| pg == g)
            .map(|(pi, _)| pi + 1)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn one_hot_ok() {
        assert_eq!(global_one_hot_index(1 << 0), Some(0));
        assert_eq!(global_one_hot_index(1 << 63), Some(63));
        assert_eq!(global_one_hot_index(1 << 127), Some(127));
    }

    #[test]
    fn one_hot_reject() {
        assert_eq!(global_one_hot_index(0), None);
        assert_eq!(global_one_hot_index(3), None);
        assert_eq!(global_one_hot_index(1 | (1 << 5)), None);
    }

    #[test]
    fn reassemble_direct_map() {
        let pi = [0usize, 1];
        assert_eq!(reassemble_port(0, 2, &pi, 0), Some(0));
        assert_eq!(reassemble_port(1, 2, &pi, 0), Some(1));
        assert_eq!(reassemble_port(2, 2, &pi, 0), None);
    }

    #[test]
    fn reassemble_tree_style() {
        // 4 inputs, partition_indices for globals 1,2,3; port 0 is idx_lo
        let pi = [1usize, 2, 3];
        assert_eq!(reassemble_port(0, 4, &pi, 0), Some(0));
        assert_eq!(reassemble_port(1, 4, &pi, 0), Some(1));
        assert_eq!(reassemble_port(2, 4, &pi, 0), Some(2));
        assert_eq!(reassemble_port(3, 4, &pi, 0), Some(3));
        assert_eq!(reassemble_port(4, 4, &pi, 0), None);
    }

    #[test]
    fn partition_multi_hot_two_bits() {
        let active = [true, true, true];
        let ports = partition_multi_hot_ports((1 << 0) | (1 << 2), 0, 3, &active);
        assert_eq!(ports, vec![0, 2]);
    }

    #[test]
    #[should_panic(expected = "below min_sel_idx")]
    fn partition_multi_hot_below_min() {
        let active = [true];
        let _ = partition_multi_hot_ports(1 << 0, 1, 1, &active);
    }
}

//! Selector decode on 128-bit `Tile::data`.
//! - **Partition**: multi-hot — any non-zero mask; each set bit `g` selects output `g - min_sel_idx`.
//! - **Reassemble**: multi-hot — every set bit `g` in `[idx_lo, idx_hi]` is mapped to the local
//!   input port whose **half-open range** contains `g` ([`reassemble_port`]).
//!   At a leaf level the per-port range is a single bit (so the mapping degenerates to exact match);
//!   at an inner tree level each port covers a contiguous chunk of bits owned by one child subtree,
//!   so multiple set bits can resolve to the **same** input port — the caller is expected to drain
//!   that port that many times. [`global_one_hot_index`] remains a convenience for one-hot bursts.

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
    partition_multi_hot_ports_wide(crate::hwsim::hwsim_df::data::Tile {data:bits,..Default::default()},min_sel_idx,outputs_len,active)
}
pub fn partition_multi_hot_ports_wide(bits: crate::hwsim::hwsim_df::data::Tile,min_sel_idx:usize,outputs_len:usize,active:&[bool])->Vec<usize> {
    if bits.data == 0 && bits.upper==0 {
        panic!("Partition: selector Tile.data must have at least one bit set");
    }
    let mut ports = Vec::new();
    for g in 0..256 {
        if !bits.selected(g) {continue;}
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

/// Map a global selector bit `g` to a Reassemble input port using graph metadata.
///
/// Each port owns a contiguous half-open range `[lo, hi)` of selector bits.
/// The per-port boundaries are derived from `partition_indices`, `idx_lo` and
/// `idx_hi` according to one of two layouts:
///
/// * `partition_indices.len() == inputs_len`
///   — `partition_indices[i]` is the **start** of port `i`'s range. Port `0`'s
///   start should equal `idx_lo`. The last port's range ends at `idx_hi + 1`.
/// * `partition_indices.len() + 1 == inputs_len`
///   — port `0` starts implicitly at `idx_lo`; `partition_indices[i]` is the
///   start of port `i + 1`. The last port's range ends at `idx_hi + 1`.
///
/// Bits outside `[idx_lo, idx_hi]` and unrecognised layouts return `None`.
/// At a hierarchical inner level multiple set bits may all fall inside the
/// same port's range — they will all return the same `Some(port)` and the
/// caller is expected to drain that input that many times.
pub fn reassemble_port(
    g: usize,
    inputs_len: usize,
    partition_indices: &[usize],
    idx_lo: usize,
    idx_hi: usize,
) -> Option<usize> {
    if inputs_len == 0 || g < idx_lo || g > idx_hi {
        return None;
    }
    let pi = partition_indices;

    // Resolve the boundary at index `k` (k in 0..=inputs_len). Port `i`'s
    // half-open range is [boundary(i), boundary(i + 1)).
    let boundary = |k: usize| -> Option<usize> {
        if k == inputs_len {
            return Some(idx_hi.saturating_add(1));
        }
        if pi.len() == inputs_len {
            pi.get(k).copied()
        } else if pi.len() + 1 == inputs_len {
            if k == 0 {
                Some(idx_lo)
            } else {
                pi.get(k - 1).copied()
            }
        } else {
            None
        }
    };

    for i in 0..inputs_len {
        let lo = boundary(i)?;
        let hi = boundary(i + 1)?;
        if lo <= g && g < hi {
            return Some(i);
        }
    }
    None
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
        // Layout: pi.len() == inputs_len; pi[i] is the start of port i.
        let pi = [0usize, 1];
        assert_eq!(reassemble_port(0, 2, &pi, 0, 1), Some(0));
        assert_eq!(reassemble_port(1, 2, &pi, 0, 1), Some(1));
        assert_eq!(reassemble_port(2, 2, &pi, 0, 1), None);
    }

    #[test]
    fn reassemble_tree_style() {
        // 4 inputs, partition_indices for globals 1,2,3; port 0 is idx_lo.
        // Layout: pi.len() + 1 == inputs_len.
        let pi = [1usize, 2, 3];
        assert_eq!(reassemble_port(0, 4, &pi, 0, 3), Some(0));
        assert_eq!(reassemble_port(1, 4, &pi, 0, 3), Some(1));
        assert_eq!(reassemble_port(2, 4, &pi, 0, 3), Some(2));
        assert_eq!(reassemble_port(3, 4, &pi, 0, 3), Some(3));
        assert_eq!(reassemble_port(4, 4, &pi, 0, 3), None);
    }

    #[test]
    fn reassemble_inner_layer_multi_hot() {
        // Inner reassemble of 4 children, stride = 4, idx_lo = 0, idx_hi = 15.
        // Port 0: [0,4)  Port 1: [4,8)  Port 2: [8,12)  Port 3: [12,16)
        let pi = [4usize, 8, 12];
        for g in 0..4 {
            assert_eq!(reassemble_port(g, 4, &pi, 0, 15), Some(0), "g={g} → port 0");
        }
        for g in 4..8 {
            assert_eq!(reassemble_port(g, 4, &pi, 0, 15), Some(1), "g={g} → port 1");
        }
        for g in 8..12 {
            assert_eq!(reassemble_port(g, 4, &pi, 0, 15), Some(2), "g={g} → port 2");
        }
        for g in 12..16 {
            assert_eq!(reassemble_port(g, 4, &pi, 0, 15), Some(3), "g={g} → port 3");
        }
        // Out of range below / above.
        assert_eq!(reassemble_port(16, 4, &pi, 0, 15), None);
        // idx_lo > 0: shifts everything.
        let pi2 = [104usize, 108, 112];
        assert_eq!(reassemble_port(101, 4, &pi2, 100, 115), Some(0));
        assert_eq!(reassemble_port(99, 4, &pi2, 100, 115), None);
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

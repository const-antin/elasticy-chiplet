//! Cycle-accurate permission state from ChipletBandwidth.bsv (not flow credits).
#[derive(Clone, Debug)]
pub struct Budget {
    held: Vec<bool>,
    phase: u32,
    pool: u32,
    next_port: usize,
    credits: u32,
    period: u32,
    bypass: bool,
}

impl Budget {
    pub fn new(ports: usize, credits: u32, period: u32, bypass: bool) -> Self {
        assert!(ports > 0 && period > 0);
        Self {
            held: vec![false; ports],
            phase: 0,
            pool: 0,
            next_port: 0,
            credits,
            period,
            bypass,
        }
    }

    pub fn available(&self, port: usize) -> bool {
        self.bypass || self.held[port]
    }

    /// Requests reflect OLD queue occupancy, and used reflects actual transfers.
    /// New allocations become available next cycle, including used replacements.
    pub fn advance(&mut self, wants: &[bool], used: &[bool]) {
        assert_eq!(wants.len(), self.held.len());
        assert_eq!(used.len(), self.held.len());
        for (i, taken) in used.iter().enumerate() {
            assert!(
                !taken || self.available(i),
                "consumed unavailable bandwidth"
            );
        }
        // One shared bucket per side. Unassigned credits remain available
        // between refills, so a single requesting channel can use the full
        // link budget. Cap idle accumulation at one refill batch.
        let mut remaining = if self.phase == 0 {
            self.pool.saturating_add(self.credits).min(self.credits)
        } else {
            self.pool
        };
        let mut cursor = self.next_port;
        for (held, used) in self.held.iter_mut().zip(used) {
            *held &= !used;
        }
        for k in 0..self.held.len() {
            let port = (self.next_port + k) % self.held.len();
            if wants[port] && !self.held[port] && remaining > 0 {
                self.held[port] = true;
                remaining -= 1;
                cursor = (port + 1) % self.held.len();
            }
        }
        self.pool = remaining;
        self.next_port = cursor;
        self.phase = if self.phase + 1 >= self.period {
            0
        } else {
            self.phase + 1
        };
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn production_budget_fixture_counts() {
        // Same stimuli/checkpoints as ChipletBandwidthTest.bsv, cycles 0..32.
        let mut slow = Budget::new(4, 1, 4, false);
        let mut fast = Budget::new(4, 2, 1, false);
        let mut held = Budget::new(1, 1, 1, false);
        let mut counts = [0; 4];
        let mut fast_count = 0;
        let mut held_count = 0;
        for cycle in 0..33 {
            let slow_used: Vec<_> = (0..4).map(|p| slow.available(p)).collect();
            let fast_used: Vec<_> = (0..4).map(|p| fast.available(p)).collect();
            for p in 0..4 {
                counts[p] += usize::from(slow_used[p]);
            }
            fast_count += fast_used.iter().filter(|&&v| v).count();
            let held_used = [cycle >= 12 && held.available(0)];
            held_count += usize::from(held_used[0]);
            slow.advance(&[true; 4], &slow_used);
            fast.advance(&[true; 4], &fast_used);
            held.advance(&[cycle < 10], &held_used);
        }
        assert_eq!(counts, [2, 2, 2, 2]);
        assert_eq!(fast_count, 64);
        assert_eq!(held_count, 1);
    }

    #[test]
    fn requested_sweep_rates_are_exact_under_saturation() {
        for (credits, period, expected) in [(1,1,1000), (1,2,500), (1,4,250), (16,125,128)] {
            let mut budget = Budget::new(38, credits, period, false);
            let mut consumed = 0;
            for _ in 0..=1000 {
                let used: Vec<_> = (0..38).map(|p| budget.available(p)).collect();
                consumed += used.iter().filter(|&&b| b).count();
                budget.advance(&vec![true;38], &used);
            }
            assert_eq!(consumed, expected);
        }
    }

    #[test]
    fn demand_shares_full_side_budget_evenly() {
        for active in [1usize, 2, 4, 8, 16, 38] {
            let mut b = Budget::new(38, 16, 125, false);
            let mut counts = vec![0usize; 38];
            let wants: Vec<_> = (0..38).map(|p| p < active).collect();
            for _ in 0..=125_000 {
                let used: Vec<_> = (0..38).map(|p| wants[p] && b.available(p)).collect();
                for p in 0..38 { counts[p] += usize::from(used[p]); }
                b.advance(&wants, &used);
            }
            assert_eq!(counts.iter().sum::<usize>(), 16_000);
            assert!(counts[..active].iter().max().unwrap() - counts[..active].iter().min().unwrap() <= 1);
            assert!(counts[active..].iter().all(|&n| n == 0));
        }
    }

    #[test]
    fn late_demand_uses_saved_pool_and_idle_accumulation_is_bounded() {
        let mut b = Budget::new(4, 16, 125, false);
        for _ in 0..10_003 { b.advance(&[false;4], &[false;4]); }
        assert_eq!(b.pool, 16);
        let mut count = 0;
        for _ in 0..=16 {
            let used = [b.available(0), false, false, false];
            count += usize::from(used[0]);
            b.advance(&[true,false,false,false], &used);
        }
        assert_eq!(count, 16);
        assert_eq!(b.pool, 0);
    }

    #[test]
    fn changing_demand_and_backpressure_conserve_credits() {
        let mut b = Budget::new(4, 16, 125, false);
        let mut consumed = 0u64;
        let mut issued = 0u64;
        for cycle in 0..10_000 {
            let wants: Vec<_> = (0..4).map(|p| cycle % 257 < 30 + p*40).collect();
            let used: Vec<_> = (0..4).map(|p| wants[p] && cycle % (p+2) == 0 && b.available(p)).collect();
            consumed += used.iter().filter(|&&x| x).count() as u64;
            if b.phase == 0 { issued += 16; }
            b.advance(&wants, &used);
            assert!(consumed + b.pool as u64 + b.held.iter().filter(|&&x| x).count() as u64 <= issued);
            assert!(b.pool <= 16);
        }
    }

    #[test]
    fn zero_and_bypass() {
        for bypass in [false, true] {
            let mut b = Budget::new(4, 0, 7, bypass);
            for _ in 0..50 {
                assert_eq!(
                    (0..4).map(|p| b.available(p)).collect::<Vec<_>>(),
                    vec![bypass; 4]
                );
                b.advance(&[true; 4], &[bypass; 4]);
            }
        }
    }
}

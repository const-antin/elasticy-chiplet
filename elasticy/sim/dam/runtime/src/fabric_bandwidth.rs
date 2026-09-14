//! Cycle-accurate permission state from ChipletBandwidth.bsv (not flow credits).
#[derive(Clone, Debug)]
pub struct Budget {
    held: Vec<bool>,
    phase: u32,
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
        let mut remaining = if self.phase == 0 { self.credits } else { 0 };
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

#[derive(Debug, Clone)]
pub struct AccessRange {
    pub start: usize,
    pub end: usize,
    pub step: usize,
    pub current: usize,
}

impl Default for AccessRange {
    fn default() -> Self {
        AccessRange {
            start: 0,
            end: 0,
            step: 1,
            current: 0,
        }
    }
}

impl AccessRange {
    pub fn new(start: usize, end: usize, step: usize, current: usize) -> AccessRange {
        AccessRange {
            start,
            end,
            step,
            current,
        }
    }

    pub fn next(&mut self) -> Option<usize> {
        if self.current < self.end {
            let val = self.current;
            self.current += self.step;
            Some(val)
        } else {
            None
        }
    }
}
pub struct Bitmap {
    pub data: Vec<u8>,
    size: usize, // Number of bits in the bitmap
}

impl Bitmap {
    pub fn new(size: usize) -> Self {
        let num_bytes = (size + 7) / 8;
        Self {
            data: vec![0; num_bytes],
            size,
        }
    }

    pub fn set(&mut self, index: usize) {
        if index < self.size {
            self.data[index / 8] |= 1 << (index % 8);
        }
    }

    pub fn clear(&mut self, index: usize) {
        if index < self.size {
            self.data[index / 8] &= !(1 << (index % 8));
        }
    }

    pub fn get(&self, index: usize) -> bool {
        if index < self.size {
            (self.data[index / 8] & (1 << (index % 8))) != 0
        } else {
            false
        }
    }

    // Returns Some(empty frame id) if it finds a free frame, else None
    pub fn find_free(&self) -> Option<usize> {
        for i in 0..self.size {
            if !self.get(i) {
                return Some(i);
            }
        }
        None
    }

    pub fn get_set_count(&self) -> usize {
    let mut count = 0;
    for i in 0..self.size {
        if self.get(i) {
            count += 1;
        }
    }
    count
}
}
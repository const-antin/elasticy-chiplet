use dam::types::StaticallySized;

/// Full 16x16 BF16 payload; selectors occupy the low 256 bits.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Tile {
    pub data: u128,
    pub upper: u128,
    pub rest: [u128; 30],
}

type StopToken = u8;

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct TaggedTile {
    pub tile: Tile,
    pub st: StopToken,
    pub t_st: StopToken,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Ref {
    pub id: usize,
    /// Stop-token rank carried on ref messages (round-trip with bufferize).
    pub st: u8,
    pub t_st: u8,
    pub stop: bool,
    pub dealloc: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Message {
    Tile(TaggedTile),
    Ref(Ref),
    /// End-of-sub-stream delimiter (carries no data payload).
    End,
}

impl Default for Message {
    fn default() -> Self {
        Message::Tile(TaggedTile::default())
    }
}

impl StaticallySized for Message {
    const SIZE: usize = std::mem::size_of::<Self>() * 8;
}

impl Tile {
    pub fn word(&self, i: usize) -> u128 {
        match i {
            0 => self.data,
            1 => self.upper,
            _ => self.rest[i - 2],
        }
    }
    pub fn set_word(&mut self, i: usize, x: u128) {
        match i {
            0 => self.data = x,
            1 => self.upper = x,
            _ => self.rest[i - 2] = x,
        }
    }
    pub fn set_bf16_lane(&mut self, i: usize, x: u16) {
        assert!(i < 256);
        let shift = 16 * (i % 8);
        let w = self.word(i / 8);
        self.set_word(i / 8, (w & !(0xffffu128 << shift)) | ((x as u128) << shift));
    }
    pub fn selected(&self, i: usize) -> bool {
        assert!(i < 256);
        self.word(i / 128) & (1u128 << (i % 128)) != 0
    }
    pub fn select(&mut self, i: usize) {
        assert!(i < 256);
        self.set_word(i / 128, self.word(i / 128) | (1u128 << (i % 128)));
    }

    pub fn from_bf16_row(scores: &[u16]) -> Self {
        assert!(scores.len() <= 256);
        let mut tile = Self::default();
        for (i, &bits) in scores.iter().enumerate() {
            tile.set_bf16_lane(i, bits);
        }
        tile
    }
    pub fn bf16_lane(&self, i: usize) -> u16 {
        assert!(i < 256);
        let word = self.word(i / 8);
        (word >> (16 * (i % 8))) as u16
    }
}

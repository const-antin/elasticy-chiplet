use dam::types::StaticallySized;

/// Opaque 128-bit payload carried on dataflow tiles (e.g. hex sidecars, one-hot select).
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Tile {
    pub data: u128,
}

type StopToken = u8;

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct TaggedTile {
    pub tile: Tile,
    pub st: StopToken,
    pub t_st: StopToken,
    pub end: bool,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Ref {
    pub id: usize,
    /// Stop-token rank carried on ref messages (round-trip with bufferize).
    pub st: u8,
    pub t_st: u8,
    pub stop: bool,
    pub end: bool,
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

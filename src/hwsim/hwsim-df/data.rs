use dam::types::StaticallySized;

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Tile {}

type StopToken = u8;

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct TaggedTile {
    pub tile: Tile,
    pub st: StopToken,
    pub end: bool,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Ref {
    pub id: usize,
    /// Stop-token rank carried on ref messages (round-trip with bufferize).
    pub st: u8,
    pub stop: bool,
    pub end: bool,
    pub dealloc: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Message {
    Tile(TaggedTile),
    Ref(Ref),
}

impl Default for Message {
    fn default() -> Self {
        Message::Tile(TaggedTile::default())
    }
}

impl StaticallySized for Message {
    const SIZE: usize = std::mem::size_of::<Self>() * 8;
}

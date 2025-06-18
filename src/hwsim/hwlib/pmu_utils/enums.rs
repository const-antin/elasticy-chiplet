use crate::hwsim::types::Storage;
use dam::types::DAMType;

#[derive(PartialEq, Debug, Clone)]
pub enum MessageType {
    Deallocate(usize, usize, usize), // (x, y, frame)
    ChannelMessage, // Sends Data, Empty, or End
    FreeSpaceRequest(usize, usize, usize, usize), // (orig_x, orig_y, time, bfs_depth)
    FreeSpaceResponseNo(usize, usize, usize), // (orig_x, orig_y, time)
    FreeSpaceResponseYes(usize, usize, usize, usize, usize, usize), // (orig_x, orig_y, time, free_x, free_y, free_frame)
    Store(usize, usize, usize, Storage), // (x, y, frame, data)
    RequestData(usize, usize, i32, usize, usize, usize, usize), // (tar_x, tar_y, frame, orig_x, orig_y, stop_token, location_in_frame)
    SendData(usize, usize, Vec<Storage>), // (tar_x, tar_y, data)
    Empty,
}

impl DAMType for MessageType {
    fn dam_size(&self) -> usize {
        std::mem::size_of::<Self>()
    }
}

impl Default for MessageType {
    fn default() -> Self {
        MessageType::Empty
    }
}

#[derive(PartialEq, Debug, Clone)]
pub enum StorageLocations {
    OnChip(usize, usize, i32, usize), // (x, y, frame, location in frame)
    OffChip(usize), // offset
    End, // so we know that we've seen all of the data up to the bufferize rank
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Direction {
    Left,
    Right, 
    Up,
    Down,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum PMURepeatConfig {
    Repeat(usize), // along bufferize rank - essentially repeats the token
    RepeatN, // repeats token N times at bufferize rank - should handle 0s - grabs reference value from existing channel
    RepeatRef(usize), // rank of the repeat - grabs reference value from existing channel
    NoRepeat, // No repeat
}
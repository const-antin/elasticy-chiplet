use std::collections::HashMap;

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
    RequestData(usize, usize, i32, usize, usize, usize), // (tar_x, tar_y, frame, orig_x, orig_y, stop_token)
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
    OnChip(usize, usize, i32), // (x, y, frame)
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

impl Direction {
    /// Get all possible directions
    pub fn all() -> [Direction; 4] {
        [Direction::Left, Direction::Right, Direction::Up, Direction::Down]
    }

    /// Get the coordinate offset for this direction
    pub fn offset(&self) -> (i32, i32) {
        match self {
            Direction::Left => (-1, 0),
            Direction::Right => (1, 0),
            Direction::Up => (0, -1),
            Direction::Down => (0, 1),
        }
    }

    /// Get the opposite direction
    pub fn opposite(&self) -> Direction {
        match self {
            Direction::Left => Direction::Right,
            Direction::Right => Direction::Left,
            Direction::Up => Direction::Down,
            Direction::Down => Direction::Up,
        }
    }
}

pub struct DirectionalChannels<T> {
    channels: HashMap<Direction, T>,
}

impl<T> DirectionalChannels<T> {
    pub fn new() -> Self {
        Self {
            channels: HashMap::new(),
        }
    }

    pub fn insert(&mut self, direction: Direction, channel: T) {
        self.channels.insert(direction, channel);
    }

    pub fn get(&self, direction: Direction) -> Option<&T> {
        self.channels.get(&direction)
    }

    pub fn get_mut(&mut self, direction: Direction) -> Option<&mut T> {
        self.channels.get_mut(&direction)
    }

    pub fn iter(&self) -> impl Iterator<Item = (&Direction, &T)> {
        self.channels.iter()
    }

    pub fn into_vec_ordered(self) -> Vec<T> {
        // Convert to vec in consistent order: Left, Right, Up, Down
        let mut result = Vec::new();
        for direction in Direction::all() {
            if let Some(channel) = self.channels.get(&direction) {
                // Note: This moves the channel, so we need to handle ownership carefully
                // You might want to adjust this based on your needs
            }
        }
        result
    }
}


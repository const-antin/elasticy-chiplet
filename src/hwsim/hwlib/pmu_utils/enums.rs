use crate::hwsim::types::Storage;
use dam::types::DAMType;
use std::fmt;

#[derive(PartialEq, Debug, Clone)]
pub enum MessageType {
    Deallocate(Coordinates, usize), // (x, y, frame)
    ChannelMessage, // Sends Data, Empty, or End
    FreeSpaceRequest(Coordinates, usize, usize), // (orig_x, orig_y, time, bfs_depth)
    FreeSpaceResponseNo(Coordinates, usize), // (orig_x, orig_y, time)
    FreeSpaceResponseYes(Coordinates, usize, Coordinates, usize), // (orig_x, orig_y, time, free_x, free_y, free_frame)
    Store(Coordinates, usize, Storage), // (x, y, frame, data)
    RequestData(Coordinates, i32, Coordinates, usize, usize), // (tar_x, tar_y, frame, orig_x, orig_y, stop_token, location_in_frame)
    SendData(Coordinates, Vec<Storage>), // (tar_x, tar_y, data)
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

/// Replace all (usize, usize) coordinate tuples with this
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct Coordinates {
    pub x: usize,
    pub y: usize,
}

impl Coordinates {
    pub fn new(x: usize, y: usize) -> Self {
        Self { x, y }
    }

    /// Direct replacement for your direction_to_target function
    pub fn direction_to(&self, target: Coordinates, grid_width: usize, grid_height: usize) -> Option<Direction> {
        let mut valid_directions = Vec::new();
        
        if target.x < self.x && self.x > 0 {
            valid_directions.push(Direction::Left);
        }
        if target.x > self.x && self.x < grid_width - 1 {
            valid_directions.push(Direction::Right);
        }
        if target.y < self.y && self.y > 0 {
            valid_directions.push(Direction::Up);
        }
        if target.y > self.y && self.y < grid_height - 1 {
            valid_directions.push(Direction::Down);
        }
        
        if valid_directions.is_empty() {
            return None;
        }
        
        // Your exact pseudo-random logic
        let x = self.x;
        let y = self.y;
        let target_x = target.x;
        let target_y = target.y;
        
        let pseudo_random = (x.wrapping_mul(73) ^ y.wrapping_mul(37) ^
            target_x.wrapping_mul(17) ^ target_y.wrapping_mul(13) ^
            (std::ptr::addr_of!(x) as usize >> 3)) % valid_directions.len();
            
            Some(valid_directions[pseudo_random])
        }

    /// Direct replacement for your direction_to_index function
    pub fn direction_to_index(&self, direction: Direction, grid_width: usize, grid_height: usize) -> Option<usize> {
        let mut index;
        match direction {
            Direction::Left => {
                if self.x == 0 { return None; }
                return Some(0);
            }
            Direction::Right => {
                if self.x == grid_width - 1 { return None; }
                index = if self.x == 0 { 0 } else { 1 };
                return Some(index);
            }
            Direction::Up => {
                if self.y == 0 { return None; }
                index = 0;
                if self.x > 0 { index += 1; }
                if self.x < grid_width - 1 { index += 1; }
                return Some(index);
            }
            Direction::Down => {
                if self.y == grid_height - 1 { return None; }
                index = 0;
                if self.x > 0 { index += 1; }
                if self.x < grid_width - 1 { index += 1; }
                if self.y > 0 { index += 1; }
                return Some(index);
            }
        }
    }

    /// Combines both functions - direct replacement for your routing logic
    pub fn routing_index_to(&self, target: Coordinates, grid_width: usize, grid_height: usize) -> Option<usize> {
        let direction = self.direction_to(target, grid_width, grid_height)?;
        self.direction_to_index(direction, grid_width, grid_height)
    }
}

impl fmt::Display for Coordinates {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "({}, {})", self.x, self.y)
    }
}

/// Clean replacement for your (usize, usize, usize) HashMap keys
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct Request {
    pub origin: Coordinates,
    pub timestamp: usize,
}

impl Request {
    pub fn new(origin: Coordinates, timestamp: usize) -> Self {
        Self { origin, timestamp }
    }
}

/// For space requests that include depth
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct SpaceRequest {
    pub origin: Coordinates,
    pub timestamp: usize,
    pub depth: usize,
}

impl SpaceRequest {
    pub fn new(origin: Coordinates, timestamp: usize, depth: usize) -> Self {
        Self { origin, timestamp, depth }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub enum StorageLocations {
    OnChip(Coordinates, i32, usize), // (coordinates, frame, position)
    OffChip(usize),
    End,
}

impl StorageLocations {
    pub fn on_chip(coords: Coordinates, frame: i32, position: usize) -> Self {
        Self::OnChip(coords, frame, position)
    }
    
    pub fn is_local(&self, local_coords: Coordinates) -> bool {
        match self {
            Self::OnChip(coords, _, _) => *coords == local_coords,
            _ => false,
        }
    }
}
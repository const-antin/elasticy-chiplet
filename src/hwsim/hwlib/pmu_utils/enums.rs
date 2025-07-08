use crate::hwsim::{hwlib::{pmu::RtConfig, pmu_utils::frame::FrameStorage}, types::{ChannelMessage, Data, Storage}};
use dam::{channel::{Receiver, Sender}, types::DAMType};
use std::{collections::{HashMap, HashSet, VecDeque}, fmt};

#[derive(PartialEq, Debug, Clone)]
pub enum MessageType {
    Deallocate(Coordinates, usize), // (x, y, frame)
    ChannelMessage, // Sends Data, Empty, or End
    FreeSpaceRequest(Coordinates, usize, usize), // (orig_x, orig_y, time, bfs_depth)
    FreeSpaceResponseNo(Coordinates, usize), // (orig_x, orig_y, time)
    FreeSpaceResponseYes(Coordinates, usize, Coordinates, usize), // (orig_x, orig_y, time, free_x, free_y, free_frame)
    Store(Coordinates, usize, Storage), // (x, y, frame, data)
    RequestData(Coordinates, i32, Coordinates, usize, usize, bool), // (tar_x, tar_y, frame, orig_x, orig_y, stop_token, location_in_frame, deallocate)
    SendData(Coordinates, DataMessage), // (tar_x, tar_y, data)
    Empty,
}

#[derive(Debug, Clone, PartialEq)]
pub enum DataMessage {
    Storage(Storage), // (data, stop_token)
    End,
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

impl DAMType for Coordinates {
    fn dam_size(&self) -> usize {
        std::mem::size_of::<Self>()
    }
}

impl Default for Coordinates {
    fn default() -> Self {
        Self { x: 0, y: 0 }
    }
}

impl fmt::Display for Coordinates {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "({}, {})", self.x, self.y)
    }
}

impl Default for Coordinates {
    fn default() -> Self {
        Self { x: 0, y: 0 }
    }
}

impl DAMType for Coordinates {
    fn dam_size(&self) -> usize {
        std::mem::size_of::<Self>()
    }
}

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

// ===============================================================================
// COMMUNICATION CHANNELS - Group all channel communication
// ===============================================================================
pub struct PMUChannels {

    // Data movement channels
    pub send_data: Vec<Sender<MessageType>>,
    pub receive_data: Vec<Receiver<MessageType>>,
    
    // Request channels
    pub send_data_request: Vec<Sender<MessageType>>,
    pub receive_data_request: Vec<Receiver<MessageType>>,
    
    // Space management channels
    pub send_free_space_request: Vec<Sender<MessageType>>,
    pub receive_free_space_request: Vec<Receiver<MessageType>>,
    pub send_free_space_response: Vec<Sender<MessageType>>,
    pub receive_free_space_response: Vec<Receiver<MessageType>>,
    
    // Deallocation channels
    pub send_deallocation_request: Vec<Sender<MessageType>>,
    pub receive_deallocation_request: Vec<Receiver<MessageType>>,
}

pub struct VPMUChannels {
    pub data_input_from_pcu: Option<Receiver<ChannelMessage>>,
    pub token_output: Option<Sender<ChannelMessage>>,
    pub token_input: Option<Receiver<ChannelMessage>>,
    pub data_output_to_pcu: Option<Sender<ChannelMessage>>, 
    pub receive_config: Option<Receiver<RtConfig>>,
    pub repeat_input: Option<Receiver<ChannelMessage>>,
}

impl Default for VPMUChannels {
    fn default() -> Self {
        Self {
            data_input_from_pcu: None,
            token_output: None,
            token_input: None,
            data_output_to_pcu: None,
            receive_config: None,
            repeat_input: None,
        }
    }
}

// ===============================================================================
// MEMORY MANAGEMENT - Handle storage and allocation
// ===============================================================================

pub struct MemoryManager {
    pub frame_storage: FrameStorage,
    pub off_chip_data: Vec<Storage>,
    pub off_chip_addresses: Vec<usize>,
    pub off_chip_addresses: Vec<usize>,
    pub store_to_dram: bool,
}

impl MemoryManager {
    pub fn new() -> Self {
        Self {
            frame_storage: FrameStorage::new(),
            off_chip_data: Vec::new(),
            off_chip_addresses: Vec::new(),
            off_chip_addresses: Vec::new(),
            store_to_dram: false,
        }
    }
    
    pub fn allocate_frame(&mut self) -> Option<usize> {
        self.frame_storage.allocate()
    }
    
    pub fn store_off_chip(&mut self, data: Storage, address: usize) {
        if self.off_chip_data.capacity() == 0 {
            self.off_chip_data = Vec::with_capacity(1_000_000);
            self.off_chip_addresses = Vec::with_capacity(1_000_000);
            self.off_chip_addresses = Vec::with_capacity(1_000_000);
        }
        self.off_chip_data.push(data);
        self.off_chip_addresses.push(address);
    }
}

// ===============================================================================
// REQUEST TRACKING - Handle request state and deduplication
// ===============================================================================

#[derive(Debug)]
pub struct RequestTracker {
    pub already_seen: HashMap<Coordinates, usize>,
    pub most_recent_time_seen: HashSet<Request>,
    pub most_recent_count_seen: HashMap<Request, usize>,
    pub request_source_channel: HashMap<Request, usize>,
    pub forwarded_request_count: HashMap<Request, usize>,
}

impl RequestTracker {
    pub fn new(grid_width: usize, grid_height: usize) -> Self {
        let mut already_seen = HashMap::new();
        for x in 0..grid_width {
            for y in 0..grid_height {
                already_seen.insert(Coordinates::new(x, y), 0);
            }
        }
        
        Self {
            already_seen,
            most_recent_time_seen: HashSet::new(),
            most_recent_count_seen: HashMap::new(),
            request_source_channel: HashMap::new(),
            forwarded_request_count: HashMap::new(),
        }
    }
}

// ===============================================================================
// LOAD/STORE QUEUE MANAGEMENT
// ===============================================================================

#[derive(Debug)]
pub struct LoadStoreBuffers {
    pub load_queue: VecDeque<(StorageLocations, usize, bool)>, // (location, stop_token, deallocate after load)
    pub data_out: Vec<Storage>,
    pub output_channel: usize,
    pub data_requested_in_flight: bool,
    pub data_collected_count: usize,
    pub space_request_in_flight: bool,
    pub requested_data: Vec<MessageType>,
}

impl LoadStoreBuffers {
    pub fn new() -> Self {
        Self {
            load_queue: VecDeque::new(),
            data_out: Vec::new(),
            output_channel: 0,
            data_requested_in_flight: false,
            data_collected_count: 0,
            space_request_in_flight: false,
            requested_data: Vec::new(),
        }
    }
}

// ===============================================================================
// FRAME STATE TRACKING
// ===============================================================================

#[derive(Debug, Clone)]
pub struct FrameState {
    pub valid: bool,
    pub frame_id: usize,
    pub coords: Coordinates,
    pub num_stores: usize,
}

impl FrameState {
    pub fn new(coords: Coordinates) -> Self {
        Self {
            valid: false,
            frame_id: 0,
            coords,
            num_stores: 0,
        }
    }
    
    pub fn reset(&mut self, coords: Coordinates) {
        self.valid = false;
        self.num_stores = 0;
        self.coords = coords;
    }

    pub fn set(&mut self, coords: Coordinates, valid: bool, frame_id: usize, num_stores: usize) {
        self.valid = valid;
        self.frame_id = frame_id;
        self.coords = coords;
        self.num_stores = num_stores;
    }
}

// ===============================================================================
// STORE OPERATION STATE
// ===============================================================================

#[derive(Debug)]
pub struct StoreState {
    pub read_in_data: Storage,
    pub data_idling_to_store: bool,
    pub input_element_counter: usize,
    pub prev_frames: FrameState,
    pub repeat_count: Option<usize>, // number of times that the token has been repeated
    pub repeat_value: ChannelMessage, // repeated token
    pub repeat_target: usize, 
}

impl StoreState {
    pub fn new(coords: Coordinates) -> Self {
        Self {
            read_in_data: Storage::default(),
            data_idling_to_store: false,
            input_element_counter: 0,
            prev_frames: FrameState::new(coords),
            repeat_count: None,
            repeat_value: ChannelMessage::End,
            repeat_target: 0,
        }
    }
}

// ===============================================================================
// PERMUTATION AND TRANSFORMATION CONFIG
// ===============================================================================

#[derive(Debug, Clone)]
pub struct TransformConfig {
    pub orig_dims: Vec<usize>,
    pub permute: Vec<usize>,
    pub transpose: bool,
    pub fifo: bool,
    pub fifo_load_token: Option<(Data, usize)>, // (data, token_value)
    pub fifo_repeat_index: usize, // for repeats with fifo
    pub repeatref_rank: usize, 
    pub repeat_config: PMURepeatConfig,
    pub highest_stoptoken: usize,
    pub total_elems: usize,
    pub reversed_dims: Vec<usize>,
    pub current_permute_index: usize,
    pub loc_in_frame: usize,
}

impl TransformConfig {
    pub fn new() -> Self {
        Self {
            orig_dims: Vec::new(),
            permute: Vec::new(),
            transpose: false,
            fifo: false,
            fifo_load_token: None,
            fifo_repeat_index: 0,
            repeatref_rank: 0,
            repeat_config: PMURepeatConfig::NoRepeat,
            highest_stoptoken: 0,
            total_elems: 0,
            reversed_dims: Vec::new(),
            current_permute_index: 0,
            loc_in_frame: 0,
        }
    }
}
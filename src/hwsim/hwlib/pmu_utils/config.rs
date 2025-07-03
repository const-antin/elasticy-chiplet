use std::sync::atomic::AtomicUsize;

pub struct HwConfig {
    pub num_input_ports: usize,
    pub num_output_ports: usize,
    pub num_token_input_ports: usize,
    pub num_token_output_ports: usize,
}

// PMU Sizing
pub const PMU_N: usize = 20;
pub const PMU_DATA_INPUT_PORTS: usize = 3;
pub const PMU_TOKEN_OUTPUT_PORTS: usize = 3;
pub const PMU_TOKEN_INPUT_PORTS: usize = 3;
pub const PMU_DATA_OUTPUT_PORTS: usize = 3;

// Contains memory configuration values

// Assumes everything is 32 bit (4 byte) addressable / each storage spot is in terms of 4 bytes 

// many of the test cases work only for specific values, 
// and are set up to pass if memory_size != 32 and FRAME_SIZE != 4

// REASONABLE VALUES FOR REALITY
// - pages could be 8192 bytes (2024 scalars)
// - this means they would hold 8 frames of 16x16 tiles with scalars of size 4 bytes
// - each frame needs 1 additional byte for stop tokens (limited to tensors of dimension 15)
// 


// Number of tiles each page can store
pub const FRAME_SIZE: usize = 8;
// Number of pages in each PMU
pub const FRAME_COUNT: usize = 128; 
// Total size of memory
pub const MEMORY_SIZE: usize = FRAME_SIZE * FRAME_COUNT; 

// BFS depth set arbitrarily to 5
// Should be tested with different values
pub const BFS_DEPTH: usize = 3;


// TODO: figure out relationships between all of these bandwidths and sizes
pub const TILE_N: usize = 16;
pub const TILE_SIZE: usize = TILE_N * TILE_N; // Number of scalars in a tile

// Bandwidth should generally be a multiple of FRAME_SIZE, but with a few extra wires for metadata at the front of the vector
// pub const PCU_TO_PMU_BW: usize = FRAME_SIZE; // Should be a multiple of FRAME_SIZE, not yet actually used but should be at some point
// pub const PMU_TO_PMU_BW: usize = FRAME_SIZE; // Technically not used, this is assumed to be FRAME_SIZE implicitly
// pub const PMU_TO_PCU_BW: usize = 1; // Should be a multiple of FRAME_SIZE

pub const PMU_TO_DRAM_BW: usize = TILE_SIZE * 4; // should be a multiple of FRAME_SIZE and TILE SIZE



pub const USE_RAMULATOR: bool = false;

pub static NUM_INPUTS: AtomicUsize = AtomicUsize::new(0);
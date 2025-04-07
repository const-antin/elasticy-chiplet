


// some math: 
// size required for each pmu to store all of its data: 
// assuming n x m grid (all other locations assume n x n)

// First, how much storage required to index into 1 frame
// log_2(n) + log_2(m) + log_2(#Frames per PMU) = log_2(n * m * #Frames per PMU)

// How much space is possibly needed by one stream: absolute max on chip:
// n * m * #Frames

// If one PMU could access all of on chip memory it could store up to this much metadata:
// n * m * #Frames * log_2(n * m * #Frames per PMU)

// this gets pretty large pretty quickly - will need either a limit on storage before
// spilling off chip, or size limits on the entire rda, etc. 







// Contains memory configuration values

// ASSUMES EVERYTHING IS 32 BIT (4 BYTE) ADDRESSABLE / EACH STORAGE SPOT IS IN TERMS OF
// 4 BYTES

// Communication times

// How long it takes to send data between adjacent PMUs (assuming enough bandwidth)
pub const NETWORK_LATENCY: usize = 4;
// How long it takes to load from a PMU
pub const FRAME_LOAD_LATENCY: usize = 32;


// BANDWIDTH
// TODO: doesn't do anything

// defined in 10^x bytes / s
// currently set at 1 TB of PMU to PCU per second
const BANDWIDTH_PMU_TO_PCU: usize = 12;
// currently set at 1 GB of PMU to PMU per second
const BANDWIDTH_PMU_TO_PMU: usize = 9;

// again defined as 10^x cycles / second
// currently set at 1 GH
pub const CLOCK_FREQUENCY: usize = 9;


// conversion to chunks (4 bytes) per cycle that can be moved
// In other words, # pieces of data that can be moved
const BYTES_PER_CHUNK: usize = 4;
const CHUNKS_PER_SECOND_M_TO_C: usize = BANDWIDTH_PMU_TO_PCU / BYTES_PER_CHUNK;
const CHUNKS_PER_SECOND_M_TO_M: usize = BANDWIDTH_PMU_TO_PMU / BYTES_PER_CHUNK;

pub const BYTES_PER_CYCLE_M_TO_C: usize = CHUNKS_PER_SECOND_M_TO_C / CLOCK_FREQUENCY;
pub const BYTES_PER_CYCLE_M_TO_M: usize = CHUNKS_PER_SECOND_M_TO_M / CLOCK_FREQUENCY;


// read and write ports on each pmu. 
// TODO: doesn't do anything
pub const PMU_READ_PORTS: usize = 1;
pub const PMU_WRITE_PORTS: usize = 1;



// PMU Sizing
// many of the test cases work only for specific values, 
// and are set up to pass if memory_size != 32 and FRAME_SIZE != 4

// // Total # of chunks each pmu can store (each chunk is a 4 bytes)
// pub const MEMORY_SIZE: usize = 32; 
// // Number of chunk each frame (page) can store
// pub const FRAME_SIZE: usize = 4;
// // Number of frames in each PMU
// pub const FRAME_COUNT: usize = MEMORY_SIZE / FRAME_SIZE; // 32 / 4 = 8 frames

// pub const BFS_DEPTH: usize = 6;

// Total # of chunks each pmu can store

// Number of chunk each frame (page) can store
pub const FRAME_SIZE: usize = 16;
// Number of frames in each PMU
pub const FRAME_COUNT: usize = 16; 

// Total size of memory
pub const MEMORY_SIZE: usize = FRAME_SIZE * FRAME_COUNT; 

pub const BFS_DEPTH: usize = 4;
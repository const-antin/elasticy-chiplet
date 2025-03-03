// Contains memory configuration values

// Communication times

// How long it takes to send data between adjacent PMUs (assuming enough bandwidth)
pub const NETWORK_LATENCY: usize = 4;
// How long it takes to load from a PMU
pub const FRAME_LOAD_LATENCY: usize = 32;



// PMU Sizing
// many of the test cases work only for specific values, 
// and are set up to pass if memory_size != 32 and FRAME_SIZE != 4

// Total # of values each pmu can store (each value is a 4 bytes)
pub const MEMORY_SIZE: usize = 32; 
// Number of values each frame (page) can store
pub const FRAME_SIZE: usize = 4;
// Number of frames in each PMU
pub const FRAME_COUNT: usize = MEMORY_SIZE / FRAME_SIZE; // 32 / 4 = 8 frames
// use std::{collections::{HashSet, VecDeque}, sync::atomic::AtomicUsize};

// use dam::{context::Context, dam_macros::context_macro};

// use crate::hwsim::hwlib::memory_sim;

use crate::hwsim::scalar::Scalar;

use super::pmu_utils::bitmap::Bitmap;

//use std::{collections::HashMap, sync::atomic::AtomicUsize};

// static PMU_ID_COUNTER: AtomicUsize = AtomicUsize::new(0);


// TODO: Frames sizes are arbitrary for testing for now
// TODO: maybe update? default assume that we can only store 4 byte chunks of memory
pub const MEMORY_SIZE: usize = 32; // Smaller for testing
pub const FRAME_SIZE: usize = 4; // Small for testing
pub const FRAME_COUNT: usize = MEMORY_SIZE / FRAME_SIZE; // 32 / 4 = 8 frames

// pub PPMUs: Vec<PPMU> = Vec::new();

// static PPMU_ID_COUNTER: AtomicUsize = AtomicUsize::new(0);

#[derive(Debug)]
pub struct Frame {
    pub id: usize, // Unique ID for the frame
    pub data: [Scalar; FRAME_SIZE], // Data stored in the frame
    pub bits_in_frame: usize, // if you're storing a stream one by one, how many of those bits in the frame are used - do we need to find another frame yet?
}

// #[context_macro]
pub struct PPMU {
    pub frame_bitmap: Bitmap, // bitmap of frames used in this PPMU
    pub frames: [Frame; FRAME_COUNT], // frames contained in this PPMU

    // in simulation, we will have a memory sim wrapper, just so we don't
    // deal with rust's borrowing rules
    pub neighbors: Vec<PPMU>, // neighbors of this PPMU - will need to change to channels
        // neighbors won't matter, this will be done in memory_sim
    
    pub x_id: usize, // x and y coordinates of the PPMU
    pub y_id: usize,
    // pub id: usize, // probably don't need this but it's a relic of old code
}


impl PPMU {
    pub fn new(x_id: usize, y_id: usize) -> Self {
        let frames: [Frame; FRAME_COUNT] = std::array::from_fn(|id| Frame {
            id,
            data: [Scalar::I32(0); FRAME_SIZE],
            bits_in_frame: 0,
        });
        Self {
            frame_bitmap: Bitmap::new(FRAME_COUNT),
            frames,
            neighbors: Vec::new(), // TODO: How does this get instantiated? Potentially pass it in
            // context_info: Default::default(),
            // id: PPMU_ID_COUNTER.fetch_add(1, std::sync::atomic::Ordering::SeqCst),
            x_id, 
            y_id,
        }
    }

    pub fn frame_still_has_space(&self, frame_id: usize) -> bool {
        return self.frames[frame_id].bits_in_frame < FRAME_SIZE 
    }

    // stores a piece of data into the first open spot in a frame given by frame_id
    pub fn store(&mut self, data: Scalar, frame_id: usize) {
        let target_frame = &mut self.frames[frame_id];
        target_frame.data[target_frame.bits_in_frame] = data;
        target_frame.bits_in_frame += 1;
        self.frame_bitmap.set(frame_id);
    }

}

// impl Context for PPMU {
//     // TODO: Not sure what needs to be here
//     fn init(&mut self) {

//     }

//     // TODO: Not sure what needs to be here
//     fn run(&mut self) {

//     }
// }
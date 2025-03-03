

/// TO DO
/// 
/// - think about stop tokens
/// 
/// - Write vpmu wrapper - should be the only interface available to a user
///     - maybe each pcu has a vpmu? How do they access a mut memory sim?
/// - simulate timing
///     - Does all the data need to be ready at the same time? Probably not
///     - Should a node only be able to send one frame at once? Probably 
///     - very rough timing currently, not very accurate
///     - build a config file, bandwidth between different locations is
///     - paramaterizable, should make all of my global variables part of 
///     - this config file 
/// - hook up with actual test cases and bufferize
///     - will need to add grid layout to pcus
///     - will need to write a more real vpmu
///     - will need to check cfg for #times each bufferize is read
///       so that we can deallocate data
///     - probably lots of other necessities
/// 
/// 
/// - need to think about how bfs works in non centralized manner
///     - probably want to just have every node return where they find space
///     - take the first one? Maybe not worth it
///     - wait for every response
///     - requester should send their (id, request_time), if a node receives a request multiple times from the same id it ignores them
/// - additionally, how do nodes retrieve data from other nodes
///     - how do they know where they are, how to request data from them?
///     - presumably do something related to (x, y) indices




// use core::time;
use std::collections::{HashMap, HashSet, VecDeque};

// use crate::hwsim::scalar::Scalar;

// use num::abs;

use super::ppmu::PPMU;
// use dam::simulation::ProgramBuilder;
// use dam::{context::Context, dam_macros::context_macro};
// use dam::channel::{ChannelElement, EnqueueError, Receiver, Sender};
// use dam::structures::TimeManager;
// use hop::primitives::elem; // ChannelID? 
use super::super::types::ScalarVec;
use super::pmu_utils::CONFIG::{NETWORK_LATENCY, FRAME_LOAD_LATENCY};


// Given an nxn grid of pcus / pmus
// we will need n * (n - 1) East-West links and n * (n - 1) North-South channels (actually lot more)
// we will need n * n PMUs
// will need to link them up in a grid

// this will be done with DAM - maybe not, channels are problematic with blocking
// might get around the rust type system problems - might not though
// also allows for simulation of channel latency - should i fake this just by counting number of connections traversed?

pub struct MemorySimulator {
    /// The vector owns all instantiated PPMUs.
    pub n: usize, // number of PPMUs in each row/column
    pub ppmus: HashMap<(usize, usize), PPMU>, // faster lookup
    pub neighbors: HashMap<(usize, usize), Vec<(usize, usize)>>, // Map PPMU IDs (x, y) to their neighbors (x, y)
}

impl MemorySimulator {
    /// Create a new simulator with no PPMUs.
     pub fn new(n: usize) -> Self {
        let mut ppmus = HashMap::new();
        let mut neighbors = HashMap::new();

        // Create PPMUs with assigned grid-based IDs
        // ppmus at i * n + j will have (j, i) as their grid-based ID
        for i in 0..n {
            for j in 0..n {
                ppmus.insert((j, i), PPMU::new(j, i));
            }
        }

        // Create neighbors
        for i in 0..n {
            for j in 0..n {
                // ew_channels.push((send_req, recv_req, send_data, recv_data));
                // ppmu_channels.push(((i, j), (i, j + 1))); // East-West mapping
                let mut neighbor_vec = Vec::new();
                if i > 0 {
                    neighbor_vec.push((j, i - 1));
                }
                if i < n - 1 {
                    neighbor_vec.push((j, i + 1));
                }
                if j > 0 {
                    neighbor_vec.push((j - 1, i));
                }
                if j < n - 1 {
                    neighbor_vec.push((j + 1, i));
                }
                neighbors.insert((j, i), neighbor_vec);
            }
        }

        MemorySimulator {
            ppmus,
            neighbors, 
            n,
        }
    }

    // takes in the id of the root, returns ((ppmu_x, ppmu_y), frame ID)
    fn bfs(&self, root_id: (usize, usize)) -> ((usize, usize), usize) {
        let mut visited: HashSet<(usize, usize)> = HashSet::new();
        let mut queue: VecDeque<(usize, usize)> = VecDeque::new();

        queue.push_back(root_id);
        visited.insert(root_id);
        
        while let Some(ppmu_id) = queue.pop_front() {
            let ppmu = self.ppmus.get(&ppmu_id).expect("PPMU ID should exist");
            if let Some(frame_id) = ppmu.frame_bitmap.find_free() {
                return (ppmu_id, frame_id);
            }
            for neighbor in self.neighbors.get(&ppmu_id).expect("Neighbors should exist") {
                if visited.insert(*neighbor) {
                    queue.push_back(*neighbor);
                }
            }
        }
        panic!("Storage failed: Out of memory");
    }

    // store takes in a vector of scalars, and returns a vector of ((ppmu_x, ppmu_y), frame ID) tuples
    // panics if out of memory
    // also returns the cycles take

    // does cycles_taken for a store even matter? Doesn't need to happen live
    pub fn store(&mut self, root_id: (usize, usize), data: ScalarVec) -> (Vec<((usize, usize), usize)>, i32) {
        let mut locations = Vec::new();
        // let mut cycles_taken = 0;
        let cycles_taken = 0;

        let (mut ppmu_id, mut frame_id) = self.bfs(root_id);
        locations.push((ppmu_id, frame_id));

        for elem in data.data {
            if !self.ppmus.get(&ppmu_id).unwrap().frame_still_has_space(frame_id) {
                (ppmu_id, frame_id) = self.bfs(root_id);
                locations.push((ppmu_id, frame_id));
            }
            self.ppmus.get_mut(&ppmu_id).unwrap().store(elem, frame_id);
        }

        return (locations, cycles_taken);
    }

    // load takes in a root_id and vector of ((ppmu_x, ppmu_y), frame ID) tuples and returns a ScalarVec
    // also returns the cycles taken
    pub fn load(&self, (root_x, root_y): (usize, usize), load_indices: Vec<((usize, usize), usize)>) -> (ScalarVec, usize) {
        let mut output_vec = Vec::new();
        // because we know exactly what frames we're grabbing we can compute the time
        // it takes to get to and from each frame rather than counting during the load
        let mut cycles_taken = 0;

        for (ppmu_id, frame_id) in load_indices {
            let ppmu = self.ppmus.get(&ppmu_id).expect("PPMU ID should exist");
            let frame = &ppmu.frames[frame_id];

            for i in 0..frame.bits_in_frame {
                output_vec.push(frame.data[i]);
            }

            // distance to stored data location
            cycles_taken += (num::abs(ppmu.x_id as i32 - root_x as i32) + num::abs(ppmu.y_id as i32 - root_y as i32)) as usize * NETWORK_LATENCY * 2;
            // time to actually load the frame
            cycles_taken += FRAME_LOAD_LATENCY;
        }

        let output = ScalarVec {
            data: output_vec,
        };
        
        return (output, cycles_taken);
    }

    // takes in a vector of ((ppmu_x, ppmu_y), frame_id) tuples to be deallocated
    // unclear if i should record cycles taken
    // this could definitely be done in the background
        // in theory could be problems with deallocate taking lots of time, and 
        // something requesting space that couldn't get it
    pub fn deallocate(&mut self, deallocate_indices: Vec<((usize, usize), usize)>) {
        for (ppmu_id, frame_id) in deallocate_indices {
            let ppmu = self.ppmus.get_mut(&ppmu_id).expect("PPMU ID should exist");
            ppmu.deallocate(frame_id);
        }
        return;
    }
}
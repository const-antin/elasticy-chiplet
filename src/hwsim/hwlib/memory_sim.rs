

/// TO DO
/// - deallocate data (pretend for now we know how many times it's read)
/// - simulate timing
/// - hook up with actual test cases and bufferize
///     - will need to add grid layout to pcus
///     - will need to write a more real vpmu
///     - will need to check cfg for #times each bufferize is read
///     - probably lots of other necessities




// use core::time;
use std::collections::{HashMap, HashSet, VecDeque};

// use crate::hwsim::scalar::Scalar;

use super::ppmu::PPMU;
// use dam::simulation::ProgramBuilder;
// use dam::{context::Context, dam_macros::context_macro};
// use dam::channel::{ChannelElement, EnqueueError, Receiver, Sender};
// use dam::structures::TimeManager;
// use hop::primitives::elem; // ChannelID? 
use super::super::types::ScalarVec;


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
    pub fn store(&mut self, root_id: (usize, usize), data: ScalarVec) -> Vec<((usize, usize), usize)> {
        let mut locations = Vec::new();

        let (mut ppmu_id, mut frame_id) = self.bfs(root_id);
        locations.push((ppmu_id, frame_id));

        for elem in data.data {
            if !self.ppmus.get(&ppmu_id).unwrap().frame_still_has_space(frame_id) {
                (ppmu_id, frame_id) = self.bfs(root_id);
                locations.push((ppmu_id, frame_id));
            }
            self.ppmus.get_mut(&ppmu_id).unwrap().store(elem, frame_id);
        }

        return locations;
    }

    // load takes in a vector of ((ppmu_x, ppmu_y), frame ID) tuples and returns a ScalarVec
    pub fn load(&self, load_indices: Vec<((usize, usize), usize)>) -> ScalarVec {
        let mut output_vec = Vec::new();

        for (ppmu_id, frame_id) in load_indices {
            let ppmu = self.ppmus.get(&ppmu_id).expect("PPMU ID should exist");
            let frame = &ppmu.frames[frame_id];

            for i in 0..frame.bits_in_frame {
                output_vec.push(frame.data[i]);
            }
        }

        let output = ScalarVec {
            data: output_vec,
        };
        return output;
    }

    // takes in a vector of ((ppmu_x, ppmu_y), frame_id) tuples to be deallocated
    pub fn deallocate(&mut self, deallocate_indices: Vec<((usize, usize), usize)>) {
        for (ppmu_id, frame_id) in deallocate_indices {
            let ppmu = self.ppmus.get_mut(&ppmu_id).expect("PPMU ID should exist");
            ppmu.deallocate(frame_id);
        }
        return;
    }
}
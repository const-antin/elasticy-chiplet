// TODO: Definitely have potential deadlock risk with request_free_space and bfs
// Also have deadlock risk from loading data from other ppmus

// TODO: Once this is all working i should inspect the state in the middle of my test cases
// Should be easy to tell if everything was stored, space properly deallocated, etc. 
// Would this be best done in a debugger?

// TODO: should be able to read any arbitrary Ref and appropriately count #reads
// This should also take into account the reads by different output ports

// TODO: make sure not to send data one at a time, should instead chunk, this is inefficient

// TODO: Check with Konstantin about when im incrementing the self.time values
// TODO: Somehow know when VPMUs are closing so i can deallocate everything, this
// sorta happens by nature of the entire struct being closed when the channels are closed, but
// someday they shouldn't all close when the vpmu finishes


use std::collections::{HashMap, HashSet};
use dam::{channel::{ChannelElement, Receiver, Sender}, context::Context, dam_macros::context_macro, types::DAMType};
use itertools::Itertools;
use super::pmu_utils::bitmap::Bitmap;
use super::pmu_utils::config::{FRAME_COUNT, FRAME_SIZE, BFS_DEPTH};
use crate::hwsim::{scalar::Scalar, types::ScalarVec};
use rand::Rng;

#[derive(Debug)]
pub struct Frame {
    pub id: usize, // Unique ID for the frame
    pub data: [Scalar; FRAME_SIZE], // Data stored in the frame
    pub bits_in_frame: usize, // if you're storing a stream one by one, how many of those bits in the frame are used - do we need to find another frame yet?
}

// TODO: Convention on ordering of neighbors?
// THIS IS HOW I WILL DO ORDERING OF NEIGHBORS:
// IF THE PMU IS ON THE BOARDER, THEN THAT INDEX WILL JUST GET SKIPPED

// send_free_space_request (to): <(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)>

// LINKED
// receive_free_space_request (from): <(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)>
// send_free_space_response (to): <(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)>

// receive_free_space_response (from): <(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)>
pub struct PPMURtData {
    pub frame_bitmap: Bitmap, // bitmap of frames used in this PPMU
    pub frames: [Frame; FRAME_COUNT], // frames contained in this PPMU

    pub send_data_to_pmu_to_store: Vec<Sender<ScalarVec>>,
    pub receive_data_from_pmu_to_store: Vec<Receiver<ScalarVec>>,

    pub send_data_to_pmu_to_load: Vec<Sender<ScalarVec>>,
    pub receive_data_from_pmu_to_load: Vec<Receiver<ScalarVec>>,

    pub send_data_request_to_pmu: Vec<Sender<ScalarVec>>,
    pub receive_data_request_from_pmu: Vec<Receiver<ScalarVec>>,
    // requesting free space channels
    pub receive_free_space_request: Vec<Receiver<ScalarVec>>,  // receive request for free space
    pub send_free_space_request: Vec<Sender<ScalarVec>>,  // send request for free space
    pub receive_free_space_response: Vec<Receiver<ScalarVec>>,  // receive location of free space
    pub send_free_space_response: Vec<Sender<ScalarVec>>, // send location of free space
    
    // storing what requests have already been seen
    // (request x, request y, time stamp)
    pub already_seen: HashSet<(usize, usize, usize)>, // TODO: cap size, throw error if it runs out

    // channels for deallocation
    pub send_deallocation_request: Vec<Sender<ScalarVec>>,
    pub receive_deallocation_request: Vec<Receiver<ScalarVec>>,

}

pub struct VPMURtConfig {
    pub stop_token: usize,
}

pub struct PPMUHwConfig {
    pub max_num_outputs: usize, // total number of channels out to pcus
    pub input_simd: usize, // TODO: MOVE TO CONFIG
    pub output_simd: usize, // TODO: MOVE TO CONFIG
}


pub struct PPMU {
    pub x_id: usize, // x and y coordinates of the PPMU
    pub y_id: usize,

    pub rt_data: PPMURtData, 
    pub hw_config: PPMUHwConfig,
}

pub struct VPMURtData {
    pub data: HashMap<usize, Vec<(usize, usize, usize)>>, // Ref(usize), Vec<(x, y, frame)>
    pub data_input_from_pcu: Receiver<ScalarVec>,
    pub token_output: Option<Sender<ScalarVec>>, 
    pub token_input: Vec<Receiver<ScalarVec>>, 
    pub data_output_to_pcu: Vec<Sender<ScalarVec>>,
    pub num_reads_before_deallocation: i32, // TODO: This is wrong, should work on a per-ref basis
    pub storage_locations: Vec<(usize, usize, usize)>, // live as they are being loaded in, not necessary but convenient
}

#[context_macro]
pub struct VPMU {
    pub n: usize, 
    pub m: usize,
    pub x: usize, 
    pub y: usize, 
    pub ppmu: PPMU, 
    pub rt_data: VPMURtData,
    pub rt_config: VPMURtConfig, 
    
}

impl VPMU {
    pub fn new(
        // ppmu initialization stuff
        hw_config: PPMUHwConfig, 

        send_data_to_pmu_to_store: Vec<Sender<ScalarVec>>,
        receive_data_from_pmu_to_store: Vec<Receiver<ScalarVec>>,

        send_data_to_pmu_to_load: Vec<Sender<ScalarVec>>,
        receive_data_from_pmu_to_load: Vec<Receiver<ScalarVec>>,

        send_data_request_to_pmu: Vec<Sender<ScalarVec>>,
        receive_data_request_from_pmu: Vec<Receiver<ScalarVec>>,

        receive_free_space_request: Vec<Receiver<ScalarVec>>,
        send_free_space_response: Vec<Sender<ScalarVec>>,
        send_free_space_request: Vec<Sender<ScalarVec>>,
        receive_free_space_response: Vec<Receiver<ScalarVec>>,

        receive_deallocation_request: Vec<Receiver<ScalarVec>>,
        send_deallocation_request: Vec<Sender<ScalarVec>>,
        
        x_id: usize, y_id: usize, n: usize, m: usize,
    
        // vpmu initialization stuff
        num_reads_before_deallocation: i32, 
        data_input_from_pcu: Receiver<ScalarVec>, 
        token_output: Sender<ScalarVec>, 
        token_input: Vec<Receiver<ScalarVec>>, 
        data_output_to_pcu: Vec<Sender<ScalarVec>>,
        rt_config: VPMURtConfig,
    
    
        ) -> VPMU {
        assert!(data_output_to_pcu.len() <= hw_config.max_num_outputs);

        let frames: [Frame; FRAME_COUNT] = std::array::from_fn(|id| Frame {
            id,
            data: [Scalar::I32(0); FRAME_SIZE],
            bits_in_frame: 0,
        });

        let vpmu_rt_data = VPMURtData {
            data: HashMap::new(),
            data_input_from_pcu,
            token_output: Some(token_output),
            token_input,
            data_output_to_pcu,
            num_reads_before_deallocation,
            storage_locations: Vec::new(),
        };

        let ppmu = PPMU {
            
            rt_data: PPMURtData {
                frame_bitmap: Bitmap::new(FRAME_COUNT),
                frames,

                send_data_to_pmu_to_load,
                receive_data_from_pmu_to_load,

                send_data_to_pmu_to_store,
                receive_data_from_pmu_to_store,

                send_data_request_to_pmu,
                receive_data_request_from_pmu,

                send_free_space_request,
                receive_free_space_request,

                send_free_space_response,
                receive_free_space_response,

                receive_deallocation_request, 
                send_deallocation_request,

                already_seen: HashSet::new(),
            },
            x_id, 
            y_id,
            hw_config,
        };

        let vpmu = VPMU {
            ppmu,
            context_info: Default::default(),
            x: x_id, 
            y: y_id,
            n, 
            m,
            rt_data: vpmu_rt_data,
            rt_config,
        };

        // attach senders and receivers of PPMU

        vpmu.ppmu.rt_data.receive_data_from_pmu_to_load.iter().for_each(|r| r.attach_receiver(&vpmu)); 
        vpmu.ppmu.rt_data.receive_data_request_from_pmu.iter().for_each(|r| r.attach_receiver(&vpmu));
        vpmu.ppmu.rt_data.send_data_to_pmu_to_load.iter().for_each(|s| s.attach_sender(&vpmu)); 
        vpmu.ppmu.rt_data.send_data_request_to_pmu.iter().for_each(|s| s.attach_sender(&vpmu));

        vpmu.ppmu.rt_data.receive_data_from_pmu_to_store.iter().for_each(|r| r.attach_receiver(&vpmu)); 
        vpmu.ppmu.rt_data.send_data_to_pmu_to_store.iter().for_each(|s| s.attach_sender(&vpmu)); 
        
        vpmu.ppmu.rt_data.receive_free_space_request.iter().for_each(|r| r.attach_receiver(&vpmu));
        vpmu.ppmu.rt_data.send_free_space_response.iter().for_each(|s| s.attach_sender(&vpmu));
        vpmu.ppmu.rt_data.send_free_space_request.iter().for_each(|r| r.attach_sender(&vpmu));
        vpmu.ppmu.rt_data.receive_free_space_response.iter().for_each(|s| s.attach_receiver(&vpmu));

        vpmu.ppmu.rt_data.receive_deallocation_request.iter().for_each(|r| r.attach_receiver(&vpmu)); 
        vpmu.ppmu.rt_data.send_deallocation_request.iter().for_each(|s| s.attach_sender(&vpmu));

        // attach senders and receivers of VPMU
        vpmu.rt_data.data_input_from_pcu.attach_receiver(&vpmu);
        vpmu.rt_data.token_output.as_ref().unwrap().attach_sender(&vpmu);
        vpmu.rt_data.token_input.iter().for_each(|r| r.attach_receiver(&vpmu));
        vpmu.rt_data.data_output_to_pcu.iter().for_each(|s| s.attach_sender(&vpmu));

        vpmu
    }

    // VPMU outputs appropriate tokens when stops of large enough rank are seen
    // it also stores the locations of data to it's own memory
    fn stop_encountered(&mut self, rank: usize) {
        if rank < self.rt_config.stop_token {return}

        // VPMU will know to output it's own tokens when it sees any stop token
        if rank > self.rt_config.stop_token {
            self.rt_data.token_output.as_ref().unwrap().enqueue(&self.time, 
                ChannelElement { 
                    time: self.time.tick() + 1,
                    data: (ScalarVec { data: vec![Scalar::StopToken(rank - self.rt_config.stop_token)]})
                }).unwrap();
        }

        // TODO: Probably a better / smarter way to do this than random, in theory this could be wrong
        let mut rng = rand::thread_rng(); 
        let storage_id: usize = rng.gen();
        // otherwise send out all the x, y, frame data we've accumulated
        self.rt_data.token_output.as_ref().unwrap().enqueue(&self.time, 
            ChannelElement { 
                time: self.time.tick() + 1,
                data: (ScalarVec { data: vec![Scalar::Ref(storage_id)]}) // this
            }).unwrap();
        self.rt_data.data.insert(storage_id, self.rt_data.storage_locations.clone()); 
        self.rt_data.storage_locations = Vec::new();
    }

    // non-blocking check of DAM channels for data
    fn data_available<T: DAMType>(&self, r: &Receiver<T>) -> Result<bool, ()> {
        match r.peek() {
            dam::channel::PeekResult::Something(channel_element) => return Ok(channel_element.time <= self.time.tick()),
            dam::channel::PeekResult::Nothing(_) => return Ok(false),
            dam::channel::PeekResult::Closed => Err(()),
        } 
    }

    fn get_x_y_z_from_request(&self, r: ScalarVec) -> (usize, usize, usize) {
        let d_in = r.data;
        let x = d_in[0];
        let y = d_in[1];
        let z = d_in[2];
        if let (Scalar::Ref(x), Scalar::Ref(y), Scalar::Ref(z)) = (x, y, z) {
            return (x, y, z);
        } else {
            panic!("Error with types passed in requesting space");
        }
    }

    fn get_x_y_from_request(&self, r: ScalarVec) -> (usize, usize) {
        let d_in = r.data;
        let x = d_in[0];
        let y = d_in[1];
        if let (Scalar::Ref(x), Scalar::Ref(y)) = (x, y) {
            return (x, y);
        } else {
            panic!("Error with types passed in requesting space");
        }
    }

    // TODO: This should be tested
    // or ideally not needed, what a terrible way to implement this
    fn find_next_index_when_targetting_x_y(&self, x_tar: usize, y_tar: usize) -> usize {
        let mut sub_factor = 0;
        if self.x == 0 {
            // missing index 0
            sub_factor += 1;
        }
        if self.x == self.n - 1 {
            // missing index 1
            sub_factor += 1;
        }

        if self.x > x_tar {
            return 0;
        }
        if self.x < x_tar && self.x == 0 {
            return 0;
        } else if self.x < x_tar && self.x > 0 {
            return 1;
        }

        // if x is already on target
        if self.y > y_tar {
            return 2 - sub_factor;
        }
        if self.y < y_tar && self.y == 0 { // index 2 doesn't exist
            return 2 - sub_factor;
        } else if self.y < y_tar && self.y > 0 { // index 2 exists
            return 3 - sub_factor;
        }

        return 0; // if I hit this the entire grid is 1x1 and i should never hit this
    }
}

impl Context for VPMU {
    fn init(&mut self) {
        // set the rt_data, might not be necessary
        // currently nothing needed here
    }

    fn run(&mut self) {
        // setup variables
        let mut prev_frame_valid = false;
        let mut prev_frame = 0;
        let mut prev_x = self.x;
        let mut prev_y = self.y;
        let mut prev_frame_num_stores = 0;

        let mut num_loops = 0;

        let mut breaker = false;

        loop {

            // INCOMING DATA BEING LOADED BUT IS NOT YET AT RIGHT DESTINATION
            for r in self.ppmu.rt_data.receive_data_from_pmu_to_load.iter() {
                if self.data_available(r).is_ok_and(|x| x) {
                    let d_in = r.dequeue(&self.time);
                    if !d_in.is_err() {
                        let d_in_data = d_in.unwrap().data;
                        let (x_in, y_in) = self.get_x_y_from_request(d_in_data.clone()); // target
                        if x_in == self.x && y_in == self.y {
                            panic!("Load should have been redirected to the blocking wait");
                        }
                        // this cannot be the appropriate ppmu
                        // determine index of where to pass it to in neighbors list
                        let index = self.find_next_index_when_targetting_x_y(x_in, y_in);
                        // send the data load on back
                        self.ppmu.rt_data.send_data_to_pmu_to_load[index].enqueue(&self.time, 
                            ChannelElement {
                                time: self.time.tick() + 1, 
                                data: d_in_data
                            }).unwrap();
                        self.time.incr_cycles(1);
                        continue;
                    }
                }
            }

            // INCOMING LOAD REQUEST
            for r in self.ppmu.rt_data.receive_data_request_from_pmu.iter() {
                if self.data_available(r).is_ok_and(|x| x) {
                    let d_in = r.dequeue(&self.time);
                    if !d_in.is_err() {
                        let d_in_data = d_in.unwrap().data;
                        let (x_in, y_in, f) = self.get_x_y_z_from_request(d_in_data.clone()); // target
                        // this is the appropriate ppmu
                        if x_in == self.x && y_in == self.y {
                            // load the data
                            let mut data_out = Vec::new();
                            data_out.extend((0..self.ppmu.rt_data.frames[f].bits_in_frame).map(|i| self.ppmu.rt_data.frames[f].data[i]));

                            // send data to pmu to load
                            let x_orig = d_in_data.data[3];
                            let y_orig = d_in_data.data[4];
                            
                            if let (Scalar::Ref(x_orig), Scalar::Ref(y_orig)) = (x_orig, y_orig) {
                                let index = self.find_next_index_when_targetting_x_y(x_orig, y_orig);
                                // send the data load on back
                                self.ppmu.rt_data.send_data_to_pmu_to_load[index].enqueue(&self.time, 
                                    ChannelElement {
                                        time: self.time.tick() + 1, 
                                        data: ScalarVec { data: data_out}
                                    }).unwrap();
                                self.time.incr_cycles(1);
                            }
                            
                            continue;
                        } else { // need to pass the load request onwards
                            // determine index of where to pass it to in neighbors list
                            let index = self.find_next_index_when_targetting_x_y(x_in, y_in);
                            // send the data load on back
                            self.ppmu.rt_data.send_data_request_to_pmu[index].enqueue(&self.time, 
                                ChannelElement {
                                    time: self.time.tick() + 1, 
                                    data: d_in_data
                                }).unwrap();
                            self.time.incr_cycles(1);
                            continue;
                        }
                    }
                }
            }

            // INCOMING STORE REQUEST
            for r in self.ppmu.rt_data.receive_data_from_pmu_to_store.iter() {
                if self.data_available(r).is_ok_and(|x| x) {
                    let d_in = r.dequeue(&self.time);
                    if !d_in.is_err() {
                        let d_in_data = d_in.unwrap().data;
                        let (x_in, y_in, f) = self.get_x_y_z_from_request(d_in_data.clone());
                        // this is the appropriate ppmu
                        if x_in == self.x && y_in == self.y {
                            self.ppmu.rt_data.frame_bitmap.set(f);
                            self.ppmu.rt_data.frames[f].data[self.ppmu.rt_data.frames[f].bits_in_frame] = d_in_data.data[3];
                            self.ppmu.rt_data.frames[f].bits_in_frame += 1;
                        } else { // need to pass the store request onwards
                            // determine index of where to pass it to in neighbors list
                            let index = self.find_next_index_when_targetting_x_y(x_in, y_in);
                            self.ppmu.rt_data.send_data_to_pmu_to_store[index].enqueue(&self.time, 
                                ChannelElement {
                                    time: self.time.tick() + 1, 
                                    data: d_in_data
                                }).unwrap();
                            self.time.incr_cycles(1);
                            continue;
                        }
                    }
                }
            }

            // INCOMING DEALLOCATE REQUEST
            for r in self.ppmu.rt_data.receive_deallocation_request.iter() {
                if self.data_available(r).is_ok_and(|x| x) {
                    let d_in = r.dequeue(&self.time);
                    if !d_in.is_err() {
                        let d_in_data = d_in.unwrap().data;
                        let (x_in, y_in, f) = self.get_x_y_z_from_request(d_in_data.clone());
                        // this is the appropriate ppmu
                        if x_in == self.x && y_in == self.y {
                            self.ppmu.rt_data.frame_bitmap.clear(f);
                            self.ppmu.rt_data.frames[f].data = [Scalar::I32(0); FRAME_SIZE];
                            self.ppmu.rt_data.frames[f].bits_in_frame = 0;
                        } else { // need to pass the deallocate request onwards
                            // determine index of where to pass it to in neighbors list
                            let index = self.find_next_index_when_targetting_x_y(x_in, y_in);
                            self.ppmu.rt_data.send_deallocation_request[index].enqueue(&self.time, 
                                ChannelElement {
                                    time: self.time.tick() + 1, 
                                    data: d_in_data
                                }).unwrap();
                            self.time.incr_cycles(1);
                            continue;
                        }
                    }
                }
            }


            // INCOMING REQUEST FOR SPACE
            for (i, r) in self.ppmu.rt_data.receive_free_space_request.iter().enumerate() {
                if self.data_available(r).is_ok_and(|x| x) {
                    let d_in = r.dequeue(&self.time);
                    if !d_in.is_err() {
                        let d_in = d_in.unwrap().data;
                        let (x_in, y_in, time) = self.get_x_y_z_from_request(d_in.clone());
                        let incoming_index = self.find_next_index_when_targetting_x_y(x_in, y_in);
                        let mut bfs_depth = 0;
                        if let Scalar::StopToken(depth) = d_in.data[3] {
                            bfs_depth = depth;
                        }

                        // Check if the request returned to some place it that the request had already been
                        if (x_in == self.x && y_in == self.y) || self.ppmu.rt_data.already_seen.contains(&(x_in, y_in, time)) {
                            self.ppmu.rt_data.send_free_space_response[i].enqueue(&self.time, 
                                ChannelElement {
                                    time: self.time.tick() + 1, 
                                    data: ScalarVec { data: vec![Scalar::Empty] }
                                }).unwrap();
                            self.time.incr_cycles(1);
                            continue;
                        }
                        self.ppmu.rt_data.already_seen.insert((x_in, y_in, time));
                        
                        // Check for free space
                        let prev_frame_wrapped = self.ppmu.rt_data.frame_bitmap.find_free();
                        if let Some(f) = prev_frame_wrapped {
                            // Free space in this PPMU
                            // mark free space as taken, don't yet load anything into it
                            self.ppmu.rt_data.frame_bitmap.set(prev_frame);

                            // return that there is free space
                            self.ppmu.rt_data.send_free_space_response[i].enqueue(&self.time, 
                                ChannelElement {
                                    time: self.time.tick() + 1, 
                                    data: ScalarVec { data: vec![Scalar::Ref(self.x), Scalar::Ref(self.y), Scalar::Ref(f)] }
                                }).unwrap();
                            self.time.incr_cycles(1);
                            continue;
                        } else {
                            // There is no free space in this PPMU
                            // If no free space and we are at our depth limit, just return no free space
                            if bfs_depth >= BFS_DEPTH {
                                self.ppmu.rt_data.send_free_space_response[i].enqueue(&self.time, 
                                    ChannelElement {
                                        time: self.time.tick() + 1, 
                                        data: ScalarVec { data: vec![Scalar::Empty] }
                                    }).unwrap();
                                self.time.incr_cycles(1);
                                continue;
                            }

                            // Send out other free space requests
                            for (i, r) in self.ppmu.rt_data.send_free_space_request.iter().enumerate() {
                                // this is to make sure we don't send back to sender, which would definitely cause a deadlock
                                if i == incoming_index {
                                    continue;
                                }
                                let d = vec![Scalar::Ref(x_in), Scalar::Ref(y_in), Scalar::Ref(time), Scalar::StopToken(bfs_depth + 1)];
                                
                                r.enqueue(&self.time, 
                                    ChannelElement {
                                        time: self.time.tick() + 1,
                                        data: ScalarVec { data: d.clone() }
                                }).unwrap();
                            }
                            self.time.incr_cycles(1);

                            let mut found_free_space = false;
                            let mut x_found = 0;
                            let mut y_found = 0;
                            let mut f_found = 0;
                            for (i, r) in self.ppmu.rt_data.receive_free_space_response.iter().enumerate() {
                                if i == incoming_index { // ensure we don't wait on the sender (who we didn't request space from)
                                    continue;
                                }
                                // TODO: probably bad that we have to wait on this dequeue because we need to deallocate
                                // Ideally we'd receive free space and return it immediately, the asynch handle the deallocates
                                let r1 = r.dequeue(&self.time).unwrap().data;
                                if let Scalar::Ref(_first_index) = r1.data[0] {
                                    if found_free_space {
                                        let (dealloc_x, dealloc_y, dealloc_prev_frame) = self.get_x_y_z_from_request(r1.clone());
                                        self.ppmu.rt_data.send_deallocation_request[i].enqueue(&self.time, 
                                            ChannelElement {
                                                time: self.time.tick() + 1, 
                                                data: ScalarVec {data: vec![Scalar::Ref(dealloc_x), Scalar::Ref(dealloc_y), Scalar::Ref(dealloc_prev_frame)]}
                                            }).unwrap();
                                        // self.time.incr_cycles(1);

                                        continue;
                                    }
                                    found_free_space = true;
                                    (x_found, y_found, f_found) = self.get_x_y_z_from_request(r1.clone());
                                }                                            
                            }
                            if found_free_space {
                                self.ppmu.rt_data.send_free_space_response[i].enqueue(&self.time, 
                                ChannelElement {
                                    time: self.time.tick() + 1, 
                                    data: ScalarVec { data: vec![Scalar::Ref(x_found), Scalar::Ref(y_found), Scalar::Ref(f_found)] }
                                }).unwrap();
                            // can send this found free space response and all the deallocates in one cycle
                            self.time.incr_cycles(1);
                            } else {
                                self.ppmu.rt_data.send_free_space_response[i].enqueue(&self.time, 
                                    ChannelElement {
                                        time: self.time.tick() + 1, 
                                        data: ScalarVec { data: vec![Scalar::Empty] }
                                    }).unwrap();
                                self.time.incr_cycles(1);
                                continue;
                            }

                        }
                    }
                }
            }


            // INCOMING DATA FROM PCU
            if self.data_available(&self.rt_data.data_input_from_pcu).is_ok_and(|x| x) {
                let d_in = self.rt_data.data_input_from_pcu.dequeue(&self.time);

                // do something with the data
                if !d_in.is_err() {
                    let d_in = d_in.unwrap().data;
                    
                    // go through each chunk of the input, and for each scalar in the chunk
                    for val in &d_in.data {
                        match val {
                            Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit(_) => {
                                if prev_frame_valid && prev_frame_num_stores < FRAME_SIZE {
                                    prev_frame_num_stores += 1;
                                    // storing into self
                                    if prev_x == self.x && prev_y == self.y {
                                        self.ppmu.rt_data.frames[prev_frame].data[self.ppmu.rt_data.frames[prev_frame].bits_in_frame] = val.clone();
                                        self.ppmu.rt_data.frames[prev_frame].bits_in_frame += 1;                                        
                                    } else { 
                                        // storing into some other ppmu
                                        // TODO: this is really slow because it goes one value at a time
                                        // this should be chunked
                                        let index = self.find_next_index_when_targetting_x_y(prev_x, prev_y);
                                        self.ppmu.rt_data.send_data_to_pmu_to_store[index].enqueue(&self.time, 
                                            ChannelElement {
                                                time: self.time.tick() + 1, 
                                                data: ScalarVec {data: vec![Scalar::Ref(prev_x), Scalar::Ref(prev_y), Scalar::Ref(prev_frame), val.clone()]}
                                            }).unwrap();
                                        self.time.incr_cycles(1);
                                    }
                                    
                                } else { // need to find a new frame to store into
                                    let prev_frame_wrapped = self.ppmu.rt_data.frame_bitmap.find_free();
                                    if let Some(f) = prev_frame_wrapped { // can store into self
                                        prev_frame = f;   
                                        prev_frame_valid = true;
                                        self.ppmu.rt_data.frames[prev_frame].data[self.ppmu.rt_data.frames[prev_frame].bits_in_frame] = val.clone();
                                        self.ppmu.rt_data.frames[prev_frame].bits_in_frame += 1;
                                        self.ppmu.rt_data.frame_bitmap.set(prev_frame);
                                        self.rt_data.storage_locations.push((prev_x, prev_y, prev_frame));   
                                        prev_frame_num_stores = 1;         
                                    } else {
                                        // send request for space to each neighbor
                                        self.ppmu.rt_data.already_seen.insert((self.x, self.y, self.time.tick().time() as usize));
                                        for r in self.ppmu.rt_data.send_free_space_request.iter() {
                                            let d = vec![Scalar::Ref(self.x), Scalar::Ref(self.y), Scalar::Ref(self.time.tick().time() as usize), Scalar::StopToken(0)];
                                            
                                            r.enqueue(&self.time, 
                                                ChannelElement {
                                                    time: self.time.tick() + 1,
                                                    data: ScalarVec { data: d.clone() }
                                            }).unwrap();
                                        }
                                        self.time.incr_cycles(1);
                                        
                                        // check for neighbors to return location
                                        // TODO: this is blocking, definitely a problem
                                        let mut found_free_space = false;
                                        for (i, r) in self.ppmu.rt_data.receive_free_space_response.iter().enumerate() {
                                            let r1 = r.dequeue(&self.time).unwrap().data;
                                            if let Scalar::Ref(_first_index) = r1.data[0] {
                                                if found_free_space {
                                                    // send dealloc request back
                                                    let (dealloc_x, dealloc_y, dealloc_prev_frame) = self.get_x_y_z_from_request(r1.clone());
                                                    self.ppmu.rt_data.send_deallocation_request[i].enqueue(&self.time, 
                                                        ChannelElement {
                                                            time: self.time.tick() + 1, 
                                                            data: ScalarVec {data: vec![Scalar::Ref(dealloc_x), Scalar::Ref(dealloc_y), Scalar::Ref(dealloc_prev_frame)]}
                                                        }).unwrap();
                                                    // self.time.incr_cycles(1);

                                                    continue;
                                                }
                                                found_free_space = true;
                                                (prev_x, prev_y, prev_frame) = self.get_x_y_z_from_request(r1.clone());
                                            }                                            
                                        }
                                        if !found_free_space {
                                            panic!("Out of on-chip storage (within depth limit)");
                                        }           

                                        // send store request to new location
                                        let index = self.find_next_index_when_targetting_x_y(prev_x, prev_y);
                                        self.ppmu.rt_data.send_data_to_pmu_to_store[index].enqueue(&self.time, 
                                            ChannelElement {
                                                time: self.time.tick() + 1, 
                                                data: ScalarVec {data: vec![Scalar::Ref(prev_x), Scalar::Ref(prev_y), Scalar::Ref(prev_frame), val.clone()]}
                                            }).unwrap();
                                        self.time.incr_cycles(1); // this accounts for finding space to store into and deallocated invalid space
                                        prev_frame_valid = true; 
                                        prev_frame_num_stores = 1;  
                                        self.rt_data.storage_locations.push((prev_x, prev_y, prev_frame)); 
                                    }
                                    
                                }
                            },
                            Scalar::StopToken(rank) => {
                                if *rank >= self.rt_config.stop_token {
                                    prev_frame_valid = false;
                                }
                                self.stop_encountered(*rank);
                            }, 
                            _ => todo!(), 
                        }
                    }
                }
                self.time.incr_cycles(1);
                continue;
            }

            // LOADS
            let mut request_received = false;
            for (i, r) in self.rt_data.token_input.iter().enumerate() {
                if self.data_available(r).is_ok_and(|x| x) {
                    self.rt_data.num_reads_before_deallocation -= 1;
                    let request = r.dequeue(&self.time).unwrap().data;
                    assert!(request.data.len() == 1); // one reference at a time
                    let request = request.data[0];
                    match request {
                        Scalar::Ref(idx) => {
                            let data_stored_at = self.rt_data.data.get(&idx).unwrap().clone(); 
                            let mut data_out = Vec::new();

                            for (tar_x, tar_y, frame) in data_stored_at.iter() {
                                // data is stored in this ppmu
                                if *tar_x == self.x && *tar_y == self.y {
                                    data_out.extend((0..self.ppmu.rt_data.frames[*frame].bits_in_frame).map(|i| self.ppmu.rt_data.frames[*frame].data[i]));
                                } else { // data needs to be retreived from elsewhere
                                    // send request to load the data
                                    let index = self.find_next_index_when_targetting_x_y(*tar_x, *tar_y);
                                    self.ppmu.rt_data.send_data_request_to_pmu[index].enqueue(&self.time, 
                                        ChannelElement {
                                            time: self.time.tick() + 1, 
                                            data: ScalarVec {data: vec![Scalar::Ref(*tar_x), Scalar::Ref(*tar_y), Scalar::Ref(*frame), Scalar::Ref(self.x), Scalar::Ref(self.y)]}
                                        }).unwrap();
                                    self.time.incr_cycles(1);
                                    
                                    // TODO: receiving load of the data can probably happen asynch somehow?
                                    // if I have deadlock problems early on this is worth implementing
                                    // will somehow need to know what load it's for, currently because
                                    // it's sequential that's never a problem
                                    loop {
                                        for r in self.ppmu.rt_data.receive_data_from_pmu_to_load.iter() {
                                            if self.data_available(r).is_ok_and(|x| x) {
                                                // assuming entire frame is sent at once
                                                let r1 = r.dequeue(&self.time).unwrap().data;
                                                data_out.extend(r1.data);
                                                breaker = true;
                                                break;   
                                            } 
                                        }
                                        if breaker {
                                            break;
                                        }
                                        self.time.incr_cycles(1);
                                    }
                                    breaker = false;
                                }
                            }

                            data_out.iter().chunks(self.ppmu.hw_config.output_simd).into_iter().enumerate().for_each(|(j, d)| {
                                self.rt_data.data_output_to_pcu[i].enqueue(&self.time, 
                                    ChannelElement {
                                        time: self.time.tick() + j as u64 + 1,
                                        data: ScalarVec { data: d.cloned().collect() }
                                    }).unwrap();
                            });
                            self.rt_data.data_output_to_pcu[i].enqueue(&self.time, 
                                ChannelElement {
                                    time: self.time.tick() + data_out.len() as u64 + 1,
                                    data: ScalarVec { data: vec![Scalar::StopToken(self.rt_config.stop_token); self.ppmu.hw_config.output_simd] }
                                }).unwrap();
                            self.time.incr_cycles(1);
                        }
                        _ => panic!("Invalid request type {:?}", request),
                    }
                    request_received = true;
                }
            }

            if request_received {continue;}

            // can't close a ppmu when the computation is done, that has to be on VPMU side
            // all of the logic below here in primitive_pmu is unnecessary

            // but i need to figure out how to return somehow otherwise this runs forever??
            // Major consideration someday

            // When did this ppmu return all output?
            if self.rt_data.num_reads_before_deallocation == 0 {
                // TODO: Deallocate all data from this vpmu
                println!("All tokens sent by pmu x: {}, y: {} at cycle: {}", self.x, self.y, self.time.tick().time());
                self.rt_data.num_reads_before_deallocation -= 1; // so we don't continue printing
            }

            // // Close Token Sender if Input is closed
            // if let dam::channel::PeekResult::Closed = self.rt_data.data_input_from_pcu.peek() {
            //     self.rt_data.token_output = None;
            // }

            // // // Return if everything is closed 
            // // // TODO: This is going to take some work
            // let all_closed = self.rt_data.token_input
            //     .iter()
            //     .chain(std::iter::once(&self.rt_data.data_input_from_pcu))
            //     .chain(self.ppmu.rt_data.receive_data_from_pmu_to_store.iter())
            //     .chain(self.ppmu.rt_data.receive_data_from_pmu_to_load.iter())
            //     .chain(self.ppmu.rt_data.receive_data_request_from_pmu.iter())
            //     .chain(self.ppmu.rt_data.receive_free_space_request.iter())
            //     .chain(self.ppmu.rt_data.receive_free_space_response.iter())
            //     .chain(self.ppmu.rt_data.receive_deallocation_request.iter())
            //     .all(
            //         |x| match x.peek() {
            //             dam::channel::PeekResult::Closed => true,
            //             _ => false,
            //         });

            // if all_closed {
            //     // TODO: Deallocate all data from pmus
            //     // no ppmu should actually close, but for now it's ok that they do
            //     return;
            // }
            
            self.time.incr_cycles(1);

            // gotta be a better way to do this
            // if self.time.tick().time() > 40 {
            //     return;
            // }

            num_loops += 1;
            if num_loops > 5000 {
                println!("Frames in use in pmu x: {}, y: {} are {:?}", self.x, self.y,
                    self.ppmu.rt_data.frame_bitmap.data.iter()
                        .map(|byte| format!("{:08b}", byte)) // Format each u8 as 8-bit binary
                        .collect::<Vec<String>>() // Collect into Vec<String>
                        .join(""));
                return;
            }
        }
    }
}


// Testing
#[cfg(test)]
mod tests {
    use dam::{simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions}, utility_contexts::{BroadcastContext, CheckerContext, GeneratorContext}};

    use super::*;

    #[test]
    fn test_3_pmus() {

        let mut pgb = ProgramBuilder::default();

        let (input_data_send, input_data_from_pcu) = pgb.unbounded();
        let (token_output, token_input) = pgb.unbounded();
        let (data_send_to_pcu, checker_input) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_to_load_to_pmu0, receive_data_to_load_from_pmu1) = pgb.unbounded();
        let (send_data_to_load_to_pmu1, receive_data_to_load_from_pmu0) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_to_load_to_pmu1_from_2, receive_data_to_load_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_to_load_to_pmu2_from_1, receive_data_to_load_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_to_store_to_pmu0, receive_data_to_store_from_pmu1) = pgb.unbounded();
        let (send_data_to_store_to_pmu1, receive_data_to_store_from_pmu0) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_to_store_to_pmu1_from_2, receive_data_to_store_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_to_store_to_pmu2_from_1, receive_data_to_store_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_request_to_pmu1, receive_data_request_from_pmu0) = pgb.unbounded();
        let (send_data_request_to_pmu0, receive_data_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_request_to_pmu1_from_2, receive_data_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_request_to_pmu2_from_1, receive_data_request_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_free_space_request_to_pmu1, receive_free_space_request_from_pmu0) = pgb.unbounded();
        let (send_free_space_request_to_pmu0, receive_free_space_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_free_space_request_to_pmu1_from_2, receive_free_space_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_free_space_request_to_pmu2_from_1, receive_free_space_request_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_free_space_response_to_pmu1, receive_free_space_response_from_pmu0) = pgb.unbounded();
        let (send_free_space_response_to_pmu0, receive_free_space_response_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_free_space_response_to_pmu1_from_2, receive_free_space_response_from_pmu2_at_1) = pgb.unbounded();
        let (send_free_space_response_to_pmu2_from_1, receive_free_space_response_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_deallocation_request_to_pmu1, receive_deallocation_request_from_pmu0) = pgb.unbounded();
        let (send_deallocation_request_to_pmu0, receive_deallocation_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_deallocation_request_to_pmu1_from_2, receive_deallocation_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_deallocation_request_to_pmu2_from_1, receive_deallocation_request_from_pmu1_at_2) = pgb.unbounded();

        let (input_data_send1, input_data_from_pcu1) = pgb.unbounded();
        let (token_output1, token_input1) = pgb.unbounded();
        let (data_send_to_pcu1, checker_input1) = pgb.unbounded();

        let (input_data_send2, input_data_from_pcu2) = pgb.unbounded();
        let (token_output2, token_input2) = pgb.unbounded();
        let (data_send_to_pcu2, checker_input2) = pgb.unbounded();

        let gen = GeneratorContext::new(
            || 
            {0..10}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            .chain({0..10}.map(|x| ScalarVec{ data: vec![Scalar::I32(x)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]})) 
            , input_data_send);

        let check = CheckerContext::new(
            || (0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            .chain((0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input);
        
        let hw_config = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 1,
        };

        let rt_config = VPMURtConfig { stop_token: 1 };

        let vmu00 = VPMU::new(
            // PPMU stuff
            hw_config,  
            vec![send_data_to_store_to_pmu1],
            vec![receive_data_to_store_from_pmu1],
            vec![send_data_to_load_to_pmu1],
            vec![receive_data_to_load_from_pmu1],
            vec![send_data_request_to_pmu1],
            vec![receive_data_request_from_pmu1],
            vec![receive_free_space_request_from_pmu1],
            vec![send_free_space_response_to_pmu1],
            vec![send_free_space_request_to_pmu1],
            vec![receive_free_space_response_from_pmu1],
            vec![receive_deallocation_request_from_pmu1],
            vec![send_deallocation_request_to_pmu1],
            0, 
            0,
            3,
            1,
            

            // VPMU stuff
            2,  // Not sure if this is necessary, i can check when all the token input
                                              // channels are closed that this should also be closed
            input_data_from_pcu,
            token_output, 
            vec![token_input],
            vec![data_send_to_pcu],
            rt_config,

        );

        let gen1 = GeneratorContext::new(
            || 
            {0..33}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , input_data_send1);

        let check1 = CheckerContext::new(
            || (0..33).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input1);

        
        let hw_config1 = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 1,
        };

        let rt_config1 = VPMURtConfig { stop_token: 1 };

        let vmu10 = VPMU::new(
            // PPMU stuff
            hw_config1,  
            vec![send_data_to_store_to_pmu0, send_data_to_store_to_pmu2_from_1],
            vec![receive_data_to_store_from_pmu0, receive_data_to_store_from_pmu2_at_1],
            vec![send_data_to_load_to_pmu0, send_data_to_load_to_pmu2_from_1],
            vec![receive_data_to_load_from_pmu0, receive_data_to_load_from_pmu2_at_1],
            vec![send_data_request_to_pmu0, send_data_request_to_pmu2_from_1],
            vec![receive_data_request_from_pmu0, receive_data_request_from_pmu2_at_1],
            vec![receive_free_space_request_from_pmu0, receive_free_space_request_from_pmu2_at_1],
            vec![send_free_space_response_to_pmu0, send_free_space_response_to_pmu2_from_1],
            vec![send_free_space_request_to_pmu0, send_free_space_request_to_pmu2_from_1],
            vec![receive_free_space_response_from_pmu0, receive_free_space_response_from_pmu2_at_1],
            vec![receive_deallocation_request_from_pmu0, receive_deallocation_request_from_pmu2_at_1],
            vec![send_deallocation_request_to_pmu0, send_deallocation_request_to_pmu2_from_1],
            1, 
            0,
            3, 
            1, 

            // VPMU stuff
            1,  // Not sure if this is necessary, i can check when all the token input
                                              // channels are closed that this should also be closed
            input_data_from_pcu1,
            token_output1, 
            vec![token_input1],
            vec![data_send_to_pcu1],
            rt_config1,

        );

        let gen2 = GeneratorContext::new(
            || 
            {0..10}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , input_data_send2);

        let check2 = CheckerContext::new(
            || (0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input2);

        
        let hw_config2 = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 1,
        };

        let rt_config2 = VPMURtConfig { stop_token: 1 };

        let vmu20 = VPMU::new(
            // PPMU stuff
            hw_config2,  
            vec![send_data_to_store_to_pmu1_from_2],
            vec![receive_data_to_store_from_pmu1_at_2],
            vec![send_data_to_load_to_pmu1_from_2],
            vec![receive_data_to_load_from_pmu1_at_2],
            vec![send_data_request_to_pmu1_from_2],
            vec![receive_data_request_from_pmu1_at_2],
            vec![receive_free_space_request_from_pmu1_at_2],
            vec![send_free_space_response_to_pmu1_from_2],
            vec![send_free_space_request_to_pmu1_from_2],
            vec![receive_free_space_response_from_pmu1_at_2],
            vec![receive_deallocation_request_from_pmu1_at_2],
            vec![send_deallocation_request_to_pmu1_from_2],
            2, 
            0,
            3, 
            1, 

            // VPMU stuff
            1,  // Not sure if this is necessary, i can check when all the token input
                                              // channels are closed that this should also be closed
            input_data_from_pcu2,
            token_output2, 
            vec![token_input2],
            vec![data_send_to_pcu2],
            rt_config2,

        );
        
        pgb.add_child(gen);
        pgb.add_child(check);
        pgb.add_child(vmu00);
        pgb.add_child(vmu10);
        pgb.add_child(vmu20);
        
        pgb.add_child(gen1);
        pgb.add_child(check1);

        pgb.add_child(gen2);
        pgb.add_child(check2);

        let _executed = pgb
        .initialize(InitializationOptionsBuilder::default().build().unwrap())
        .unwrap()
        .run(RunOptions::default());

        // println!("{}", executed.elapsed_cycles().unwrap());

    }

    #[test]
    fn test_pmu_no_neighbors_read_twice() {

        let mut pgb = ProgramBuilder::default();

        let (input_data_send, input_data_from_pcu) = pgb.unbounded();
        let (token_output, token_input) = pgb.unbounded();

        let (data_send_to_pcu, checker_input) = pgb.unbounded();
        let (data_send_to_pcu2, checker_input2) = pgb.unbounded();

        // 2 outputs
        let (broadcast1_snd, broadcast1_rcv) = pgb.unbounded();
        let (broadcast2_snd, broadcast2_rcv) = pgb.unbounded();
        let mut broadcast1 = BroadcastContext::new(token_input);
        broadcast1.add_target(broadcast1_snd);
        broadcast1.add_target(broadcast2_snd);
        pgb.add_child(broadcast1);

        let send_data_to_pmu_to_store = Vec::new();
        let receive_data_from_pmu_to_store = Vec::new();
        let send_data_to_pmu_to_load = Vec::new();
        let receive_data_from_pmu_to_load = Vec::new();
        let send_data_request_to_pmu = Vec::new();
        let receive_data_request_from_pmu = Vec::new();
        let receive_free_space_request = Vec::new();
        let send_free_space_request = Vec::new();
        let receive_free_space_response = Vec::new();
        let send_free_space_response = Vec::new();
        let receive_deallocation_request = Vec::new();
        let send_deallocation_request = Vec::new();

        let gen = GeneratorContext::new(
            || 
            {0..10}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            .chain({0..10}.map(|x| ScalarVec{ data: vec![Scalar::I32(x)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]})) 
            , input_data_send);

        let check = CheckerContext::new(
            || (0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            .chain((0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input);

        let check2 = CheckerContext::new(
            || (0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            .chain((0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input2);

        
        let hw_config = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 2,
        };

        let rt_config = VPMURtConfig { stop_token: 1 };

        let vmu00 = VPMU::new(
            // PPMU stuff
            hw_config,  
            send_data_to_pmu_to_store,
            receive_data_from_pmu_to_store,
            send_data_to_pmu_to_load,
            receive_data_from_pmu_to_load,
            send_data_request_to_pmu,
            receive_data_request_from_pmu,
            receive_free_space_request,
            send_free_space_response,
            send_free_space_request,
            receive_free_space_response,
            receive_deallocation_request,
            send_deallocation_request,
            0, 
            0,
            1, 
            1,

            // VPMU stuff
            4,  // Not sure if this is necessary, i can check when all the token input
                                              // channels are closed that this should also be closed
            input_data_from_pcu,
            token_output, 
            vec![broadcast1_rcv, broadcast2_rcv],
            vec![data_send_to_pcu, data_send_to_pcu2],
            rt_config,

        );
        
        pgb.add_child(gen);
        pgb.add_child(check);
        pgb.add_child(check2);
        pgb.add_child(vmu00);

        let _executed = pgb
        .initialize(InitializationOptionsBuilder::default().build().unwrap())
        .unwrap()
        .run(RunOptions::default());

        // println!("{}", executed.elapsed_cycles().unwrap());

    }

    #[test]
    fn test_3_pmus_middle_stores_1_extra() {

        let mut pgb = ProgramBuilder::default();

        let (input_data_send, input_data_from_pcu) = pgb.unbounded();
        let (token_output, token_input) = pgb.unbounded();
        let (data_send_to_pcu, checker_input) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_to_load_to_pmu0, receive_data_to_load_from_pmu1) = pgb.unbounded();
        let (send_data_to_load_to_pmu1, receive_data_to_load_from_pmu0) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_to_load_to_pmu1_from_2, receive_data_to_load_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_to_load_to_pmu2_from_1, receive_data_to_load_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_to_store_to_pmu0, receive_data_to_store_from_pmu1) = pgb.unbounded();
        let (send_data_to_store_to_pmu1, receive_data_to_store_from_pmu0) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_to_store_to_pmu1_from_2, receive_data_to_store_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_to_store_to_pmu2_from_1, receive_data_to_store_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_request_to_pmu1, receive_data_request_from_pmu0) = pgb.unbounded();
        let (send_data_request_to_pmu0, receive_data_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_request_to_pmu1_from_2, receive_data_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_request_to_pmu2_from_1, receive_data_request_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_free_space_request_to_pmu1, receive_free_space_request_from_pmu0) = pgb.unbounded();
        let (send_free_space_request_to_pmu0, receive_free_space_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_free_space_request_to_pmu1_from_2, receive_free_space_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_free_space_request_to_pmu2_from_1, receive_free_space_request_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_free_space_response_to_pmu1, receive_free_space_response_from_pmu0) = pgb.unbounded();
        let (send_free_space_response_to_pmu0, receive_free_space_response_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_free_space_response_to_pmu1_from_2, receive_free_space_response_from_pmu2_at_1) = pgb.unbounded();
        let (send_free_space_response_to_pmu2_from_1, receive_free_space_response_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_deallocation_request_to_pmu1, receive_deallocation_request_from_pmu0) = pgb.unbounded();
        let (send_deallocation_request_to_pmu0, receive_deallocation_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_deallocation_request_to_pmu1_from_2, receive_deallocation_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_deallocation_request_to_pmu2_from_1, receive_deallocation_request_from_pmu1_at_2) = pgb.unbounded();

        let (input_data_send1, input_data_from_pcu1) = pgb.unbounded();
        let (token_output1, token_input1) = pgb.unbounded();
        let (data_send_to_pcu1, checker_input1) = pgb.unbounded();

        let (input_data_send2, input_data_from_pcu2) = pgb.unbounded();
        let (token_output2, token_input2) = pgb.unbounded();
        let (data_send_to_pcu2, checker_input2) = pgb.unbounded();

        let gen = GeneratorContext::new(
            || 
            {0..1}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , input_data_send);

        let check = CheckerContext::new(
            || (0..1).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input);
        
        let hw_config = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 1,
        };

        let rt_config = VPMURtConfig { stop_token: 1 };

        let vmu00 = VPMU::new(
            // PPMU stuff
            hw_config,  
            vec![send_data_to_store_to_pmu1],
            vec![receive_data_to_store_from_pmu1],
            vec![send_data_to_load_to_pmu1],
            vec![receive_data_to_load_from_pmu1],
            vec![send_data_request_to_pmu1],
            vec![receive_data_request_from_pmu1],
            vec![receive_free_space_request_from_pmu1],
            vec![send_free_space_response_to_pmu1],
            vec![send_free_space_request_to_pmu1],
            vec![receive_free_space_response_from_pmu1],
            vec![receive_deallocation_request_from_pmu1],
            vec![send_deallocation_request_to_pmu1],
            0, 
            0,
            3,
            1,
            

            // VPMU stuff
            1,  // Not sure if this is necessary, i can check when all the token input
                                              // channels are closed that this should also be closed
            input_data_from_pcu,
            token_output, 
            vec![token_input],
            vec![data_send_to_pcu],
            rt_config,

        );

        let gen1 = GeneratorContext::new(
            || 
            {0..33}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , input_data_send1);

        let check1 = CheckerContext::new(
            || (0..33).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input1);

        
        let hw_config1 = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 1,
        };

        let rt_config1 = VPMURtConfig { stop_token: 1 };

        let vmu10 = VPMU::new(
            // PPMU stuff
            hw_config1,  
            vec![send_data_to_store_to_pmu0, send_data_to_store_to_pmu2_from_1],
            vec![receive_data_to_store_from_pmu0, receive_data_to_store_from_pmu2_at_1],
            vec![send_data_to_load_to_pmu0, send_data_to_load_to_pmu2_from_1],
            vec![receive_data_to_load_from_pmu0, receive_data_to_load_from_pmu2_at_1],
            vec![send_data_request_to_pmu0, send_data_request_to_pmu2_from_1],
            vec![receive_data_request_from_pmu0, receive_data_request_from_pmu2_at_1],
            vec![receive_free_space_request_from_pmu0, receive_free_space_request_from_pmu2_at_1],
            vec![send_free_space_response_to_pmu0, send_free_space_response_to_pmu2_from_1],
            vec![send_free_space_request_to_pmu0, send_free_space_request_to_pmu2_from_1],
            vec![receive_free_space_response_from_pmu0, receive_free_space_response_from_pmu2_at_1],
            vec![receive_deallocation_request_from_pmu0, receive_deallocation_request_from_pmu2_at_1],
            vec![send_deallocation_request_to_pmu0, send_deallocation_request_to_pmu2_from_1],
            1, 
            0,
            3, 
            1, 

            // VPMU stuff
            1,  // Not sure if this is necessary, i can check when all the token input
                                              // channels are closed that this should also be closed
            input_data_from_pcu1,
            token_output1, 
            vec![token_input1],
            vec![data_send_to_pcu1],
            rt_config1,

        );

        let gen2 = GeneratorContext::new(
            || 
            {0..1}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , input_data_send2);

        let check2 = CheckerContext::new(
            || (0..1).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input2);

        
        let hw_config2 = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 1,
        };

        let rt_config2 = VPMURtConfig { stop_token: 1 };

        let vmu20 = VPMU::new(
            // PPMU stuff
            hw_config2,  
            vec![send_data_to_store_to_pmu1_from_2],
            vec![receive_data_to_store_from_pmu1_at_2],
            vec![send_data_to_load_to_pmu1_from_2],
            vec![receive_data_to_load_from_pmu1_at_2],
            vec![send_data_request_to_pmu1_from_2],
            vec![receive_data_request_from_pmu1_at_2],
            vec![receive_free_space_request_from_pmu1_at_2],
            vec![send_free_space_response_to_pmu1_from_2],
            vec![send_free_space_request_to_pmu1_from_2],
            vec![receive_free_space_response_from_pmu1_at_2],
            vec![receive_deallocation_request_from_pmu1_at_2],
            vec![send_deallocation_request_to_pmu1_from_2],
            2, 
            0,
            3, 
            1, 

            // VPMU stuff
            1,  // Not sure if this is necessary, i can check when all the token input
                                              // channels are closed that this should also be closed
            input_data_from_pcu2,
            token_output2, 
            vec![token_input2],
            vec![data_send_to_pcu2],
            rt_config2,

        );
        
        pgb.add_child(gen);
        pgb.add_child(check);
        pgb.add_child(vmu00);
        pgb.add_child(vmu10);
        pgb.add_child(vmu20);
        
        pgb.add_child(gen1);
        pgb.add_child(check1);

        pgb.add_child(gen2);
        pgb.add_child(check2);

        let _executed = pgb
        .initialize(InitializationOptionsBuilder::default().build().unwrap())
        .unwrap()
        .run(RunOptions::default());

        // println!("{}", executed.elapsed_cycles().unwrap());

    }

    #[test]
    // 94 extra should run out of memory because of frames
    // 88 is max 32 + 28 + 28
    fn test_3_pmus_middle_stores_56_extra() {

        let mut pgb = ProgramBuilder::default();

        let (input_data_send, input_data_from_pcu) = pgb.unbounded();
        let (token_output, token_input) = pgb.unbounded();
        let (data_send_to_pcu, checker_input) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_to_load_to_pmu0, receive_data_to_load_from_pmu1) = pgb.unbounded();
        let (send_data_to_load_to_pmu1, receive_data_to_load_from_pmu0) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_to_load_to_pmu1_from_2, receive_data_to_load_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_to_load_to_pmu2_from_1, receive_data_to_load_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_to_store_to_pmu0, receive_data_to_store_from_pmu1) = pgb.unbounded();
        let (send_data_to_store_to_pmu1, receive_data_to_store_from_pmu0) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_to_store_to_pmu1_from_2, receive_data_to_store_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_to_store_to_pmu2_from_1, receive_data_to_store_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_request_to_pmu1, receive_data_request_from_pmu0) = pgb.unbounded();
        let (send_data_request_to_pmu0, receive_data_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_request_to_pmu1_from_2, receive_data_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_request_to_pmu2_from_1, receive_data_request_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_free_space_request_to_pmu1, receive_free_space_request_from_pmu0) = pgb.unbounded();
        let (send_free_space_request_to_pmu0, receive_free_space_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_free_space_request_to_pmu1_from_2, receive_free_space_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_free_space_request_to_pmu2_from_1, receive_free_space_request_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_free_space_response_to_pmu1, receive_free_space_response_from_pmu0) = pgb.unbounded();
        let (send_free_space_response_to_pmu0, receive_free_space_response_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_free_space_response_to_pmu1_from_2, receive_free_space_response_from_pmu2_at_1) = pgb.unbounded();
        let (send_free_space_response_to_pmu2_from_1, receive_free_space_response_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_deallocation_request_to_pmu1, receive_deallocation_request_from_pmu0) = pgb.unbounded();
        let (send_deallocation_request_to_pmu0, receive_deallocation_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_deallocation_request_to_pmu1_from_2, receive_deallocation_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_deallocation_request_to_pmu2_from_1, receive_deallocation_request_from_pmu1_at_2) = pgb.unbounded();

        let (input_data_send1, input_data_from_pcu1) = pgb.unbounded();
        let (token_output1, token_input1) = pgb.unbounded();
        let (data_send_to_pcu1, checker_input1) = pgb.unbounded();

        let (input_data_send2, input_data_from_pcu2) = pgb.unbounded();
        let (token_output2, token_input2) = pgb.unbounded();
        let (data_send_to_pcu2, checker_input2) = pgb.unbounded();

        let gen = GeneratorContext::new(
            || 
            {0..1}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , input_data_send);

        let check = CheckerContext::new(
            || (0..1).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input);
        
        let hw_config = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 1,
        };

        let rt_config = VPMURtConfig { stop_token: 1 };

        let vmu00 = VPMU::new(
            // PPMU stuff
            hw_config,  
            vec![send_data_to_store_to_pmu1],
            vec![receive_data_to_store_from_pmu1],
            vec![send_data_to_load_to_pmu1],
            vec![receive_data_to_load_from_pmu1],
            vec![send_data_request_to_pmu1],
            vec![receive_data_request_from_pmu1],
            vec![receive_free_space_request_from_pmu1],
            vec![send_free_space_response_to_pmu1],
            vec![send_free_space_request_to_pmu1],
            vec![receive_free_space_response_from_pmu1],
            vec![receive_deallocation_request_from_pmu1],
            vec![send_deallocation_request_to_pmu1],
            0, 
            0,
            3,
            1,
            

            // VPMU stuff
            1,  // Not sure if this is necessary, i can check when all the token input
                                              // channels are closed that this should also be closed
            input_data_from_pcu,
            token_output, 
            vec![token_input],
            vec![data_send_to_pcu],
            rt_config,

        );

        let gen1 = GeneratorContext::new(
            || 
            {0..88}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , input_data_send1);

        let check1 = CheckerContext::new(
            || (0..88).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input1);

        
        let hw_config1 = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 1,
        };

        let rt_config1 = VPMURtConfig { stop_token: 1 };

        let vmu10 = VPMU::new(
            // PPMU stuff
            hw_config1,  
            vec![send_data_to_store_to_pmu0, send_data_to_store_to_pmu2_from_1],
            vec![receive_data_to_store_from_pmu0, receive_data_to_store_from_pmu2_at_1],
            vec![send_data_to_load_to_pmu0, send_data_to_load_to_pmu2_from_1],
            vec![receive_data_to_load_from_pmu0, receive_data_to_load_from_pmu2_at_1],
            vec![send_data_request_to_pmu0, send_data_request_to_pmu2_from_1],
            vec![receive_data_request_from_pmu0, receive_data_request_from_pmu2_at_1],
            vec![receive_free_space_request_from_pmu0, receive_free_space_request_from_pmu2_at_1],
            vec![send_free_space_response_to_pmu0, send_free_space_response_to_pmu2_from_1],
            vec![send_free_space_request_to_pmu0, send_free_space_request_to_pmu2_from_1],
            vec![receive_free_space_response_from_pmu0, receive_free_space_response_from_pmu2_at_1],
            vec![receive_deallocation_request_from_pmu0, receive_deallocation_request_from_pmu2_at_1],
            vec![send_deallocation_request_to_pmu0, send_deallocation_request_to_pmu2_from_1],
            1, 
            0,
            3, 
            1, 

            // VPMU stuff
            1,  // Not sure if this is necessary, i can check when all the token input
                                              // channels are closed that this should also be closed
            input_data_from_pcu1,
            token_output1, 
            vec![token_input1],
            vec![data_send_to_pcu1],
            rt_config1,

        );

        let gen2 = GeneratorContext::new(
            || 
            {0..1}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , input_data_send2);

        let check2 = CheckerContext::new(
            || (0..1).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input2);

        
        let hw_config2 = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 1,
        };

        let rt_config2 = VPMURtConfig { stop_token: 1 };

        let vmu20 = VPMU::new(
            // PPMU stuff
            hw_config2,  
            vec![send_data_to_store_to_pmu1_from_2],
            vec![receive_data_to_store_from_pmu1_at_2],
            vec![send_data_to_load_to_pmu1_from_2],
            vec![receive_data_to_load_from_pmu1_at_2],
            vec![send_data_request_to_pmu1_from_2],
            vec![receive_data_request_from_pmu1_at_2],
            vec![receive_free_space_request_from_pmu1_at_2],
            vec![send_free_space_response_to_pmu1_from_2],
            vec![send_free_space_request_to_pmu1_from_2],
            vec![receive_free_space_response_from_pmu1_at_2],
            vec![receive_deallocation_request_from_pmu1_at_2],
            vec![send_deallocation_request_to_pmu1_from_2],
            2, 
            0,
            3, 
            1, 

            // VPMU stuff
            1,  // Not sure if this is necessary, i can check when all the token input
                                              // channels are closed that this should also be closed
            input_data_from_pcu2,
            token_output2, 
            vec![token_input2],
            vec![data_send_to_pcu2],
            rt_config2,

        );
        
        pgb.add_child(gen);
        pgb.add_child(check);
        pgb.add_child(vmu00);
        pgb.add_child(vmu10);
        pgb.add_child(vmu20);
        
        pgb.add_child(gen1);
        pgb.add_child(check1);

        pgb.add_child(gen2);
        pgb.add_child(check2);

        let _executed = pgb
        .initialize(InitializationOptionsBuilder::default().build().unwrap())
        .unwrap()
        .run(RunOptions::default());

        // println!("{}", executed.elapsed_cycles().unwrap());

    }

    #[test]
    fn test_3_pmus_deadlock() {

        let mut pgb = ProgramBuilder::default();

        let (input_data_send, input_data_from_pcu) = pgb.unbounded();
        let (token_output, token_input) = pgb.unbounded();
        let (data_send_to_pcu, checker_input) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_to_load_to_pmu0, receive_data_to_load_from_pmu1) = pgb.unbounded();
        let (send_data_to_load_to_pmu1, receive_data_to_load_from_pmu0) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_to_load_to_pmu1_from_2, receive_data_to_load_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_to_load_to_pmu2_from_1, receive_data_to_load_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_to_store_to_pmu0, receive_data_to_store_from_pmu1) = pgb.unbounded();
        let (send_data_to_store_to_pmu1, receive_data_to_store_from_pmu0) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_to_store_to_pmu1_from_2, receive_data_to_store_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_to_store_to_pmu2_from_1, receive_data_to_store_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_request_to_pmu1, receive_data_request_from_pmu0) = pgb.unbounded();
        let (send_data_request_to_pmu0, receive_data_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_request_to_pmu1_from_2, receive_data_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_request_to_pmu2_from_1, receive_data_request_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_free_space_request_to_pmu1, receive_free_space_request_from_pmu0) = pgb.unbounded();
        let (send_free_space_request_to_pmu0, receive_free_space_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_free_space_request_to_pmu1_from_2, receive_free_space_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_free_space_request_to_pmu2_from_1, receive_free_space_request_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_free_space_response_to_pmu1, receive_free_space_response_from_pmu0) = pgb.unbounded();
        let (send_free_space_response_to_pmu0, receive_free_space_response_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_free_space_response_to_pmu1_from_2, receive_free_space_response_from_pmu2_at_1) = pgb.unbounded();
        let (send_free_space_response_to_pmu2_from_1, receive_free_space_response_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_deallocation_request_to_pmu1, receive_deallocation_request_from_pmu0) = pgb.unbounded();
        let (send_deallocation_request_to_pmu0, receive_deallocation_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_deallocation_request_to_pmu1_from_2, receive_deallocation_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_deallocation_request_to_pmu2_from_1, receive_deallocation_request_from_pmu1_at_2) = pgb.unbounded();

        let (input_data_send1, input_data_from_pcu1) = pgb.unbounded();
        let (token_output1, token_input1) = pgb.unbounded();
        let (data_send_to_pcu1, checker_input1) = pgb.unbounded();

        let (input_data_send2, input_data_from_pcu2) = pgb.unbounded();
        let (token_output2, token_input2) = pgb.unbounded();
        let (data_send_to_pcu2, checker_input2) = pgb.unbounded();

        let gen = GeneratorContext::new(
            || 
            {0..45}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , input_data_send);

        let check = CheckerContext::new(
            || (0..45).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input);
        
        let hw_config = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 1,
        };

        let rt_config = VPMURtConfig { stop_token: 1 };

        let vmu00 = VPMU::new(
            // PPMU stuff
            hw_config,  
            vec![send_data_to_store_to_pmu1],
            vec![receive_data_to_store_from_pmu1],
            vec![send_data_to_load_to_pmu1],
            vec![receive_data_to_load_from_pmu1],
            vec![send_data_request_to_pmu1],
            vec![receive_data_request_from_pmu1],
            vec![receive_free_space_request_from_pmu1],
            vec![send_free_space_response_to_pmu1],
            vec![send_free_space_request_to_pmu1],
            vec![receive_free_space_response_from_pmu1],
            vec![receive_deallocation_request_from_pmu1],
            vec![send_deallocation_request_to_pmu1],
            0, 
            0,
            3,
            1,
            

            // VPMU stuff
            1,  // Not sure if this is necessary, i can check when all the token input
                                              // channels are closed that this should also be closed
            input_data_from_pcu,
            token_output, 
            vec![token_input],
            vec![data_send_to_pcu],
            rt_config,

        );

        let gen1 = GeneratorContext::new(
            || 
            {0..45}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , input_data_send1);

        let check1 = CheckerContext::new(
            || (0..45).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input1);

        
        let hw_config1 = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 1,
        };

        let rt_config1 = VPMURtConfig { stop_token: 1 };

        let vmu10 = VPMU::new(
            // PPMU stuff
            hw_config1,  
            vec![send_data_to_store_to_pmu0, send_data_to_store_to_pmu2_from_1],
            vec![receive_data_to_store_from_pmu0, receive_data_to_store_from_pmu2_at_1],
            vec![send_data_to_load_to_pmu0, send_data_to_load_to_pmu2_from_1],
            vec![receive_data_to_load_from_pmu0, receive_data_to_load_from_pmu2_at_1],
            vec![send_data_request_to_pmu0, send_data_request_to_pmu2_from_1],
            vec![receive_data_request_from_pmu0, receive_data_request_from_pmu2_at_1],
            vec![receive_free_space_request_from_pmu0, receive_free_space_request_from_pmu2_at_1],
            vec![send_free_space_response_to_pmu0, send_free_space_response_to_pmu2_from_1],
            vec![send_free_space_request_to_pmu0, send_free_space_request_to_pmu2_from_1],
            vec![receive_free_space_response_from_pmu0, receive_free_space_response_from_pmu2_at_1],
            vec![receive_deallocation_request_from_pmu0, receive_deallocation_request_from_pmu2_at_1],
            vec![send_deallocation_request_to_pmu0, send_deallocation_request_to_pmu2_from_1],
            1, 
            0,
            3, 
            1, 

            // VPMU stuff
            1,  // Not sure if this is necessary, i can check when all the token input
                                              // channels are closed that this should also be closed
            input_data_from_pcu1,
            token_output1, 
            vec![token_input1],
            vec![data_send_to_pcu1],
            rt_config1,

        );

        let gen2 = GeneratorContext::new(
            || 
            {0..6}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , input_data_send2);

        let check2 = CheckerContext::new(
            || (0..6).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input2);

        
        let hw_config2 = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 1,
        };

        let rt_config2 = VPMURtConfig { stop_token: 1 };

        let vmu20 = VPMU::new(
            // PPMU stuff
            hw_config2,  
            vec![send_data_to_store_to_pmu1_from_2],
            vec![receive_data_to_store_from_pmu1_at_2],
            vec![send_data_to_load_to_pmu1_from_2],
            vec![receive_data_to_load_from_pmu1_at_2],
            vec![send_data_request_to_pmu1_from_2],
            vec![receive_data_request_from_pmu1_at_2],
            vec![receive_free_space_request_from_pmu1_at_2],
            vec![send_free_space_response_to_pmu1_from_2],
            vec![send_free_space_request_to_pmu1_from_2],
            vec![receive_free_space_response_from_pmu1_at_2],
            vec![receive_deallocation_request_from_pmu1_at_2],
            vec![send_deallocation_request_to_pmu1_from_2],
            2, 
            0,
            3, 
            1, 

            // VPMU stuff
            1,  // Not sure if this is necessary, i can check when all the token input
                                              // channels are closed that this should also be closed
            input_data_from_pcu2,
            token_output2, 
            vec![token_input2],
            vec![data_send_to_pcu2],
            rt_config2,

        );
        
        pgb.add_child(gen);
        pgb.add_child(check);
        pgb.add_child(vmu00);
        pgb.add_child(vmu10);
        pgb.add_child(vmu20);
        
        pgb.add_child(gen1);
        pgb.add_child(check1);

        pgb.add_child(gen2);
        pgb.add_child(check2);

        let _executed = pgb
        .initialize(InitializationOptionsBuilder::default().build().unwrap())
        .unwrap()
        .run(RunOptions::default());

        // println!("{}", executed.elapsed_cycles().unwrap());

    }
}
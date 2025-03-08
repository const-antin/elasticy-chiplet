/// TODO:
/// 1) Virtual PMU abstraction - not actually a separate class with channels but an owner of the ppmu?
///    This can't be right, how do I then assign neighbors?
///    I think this is still right to do



use dam::{channel::{ChannelElement, Receiver, Sender}, context::Context, dam_macros::context_macro, types::DAMType};
use itertools::Itertools;
use super::pmu_utils::bitmap::Bitmap;
use super::pmu_utils::CONFIG::{FRAME_COUNT, FRAME_SIZE};
use crate::hwsim::{scalar::Scalar, types::ScalarVec};

#[derive(Debug)]
pub struct Frame {
    pub id: usize, // Unique ID for the frame
    pub data: [Scalar; FRAME_SIZE], // Data stored in the frame
    pub bits_in_frame: usize, // if you're storing a stream one by one, how many of those bits in the frame are used - do we need to find another frame yet?
}

// TODO: Convention on ordering of neighbors?
pub struct PPMURtData {
    pub frame_bitmap: Bitmap, // bitmap of frames used in this PPMU
    pub frames: [Frame; FRAME_COUNT], // frames contained in this PPMU

    pub input_data_from_pcu: Receiver<ScalarVec>,
    pub input_data_from_pmu: Vec<Receiver<ScalarVec>>,
    pub data_request_from_pcu: Vec<Receiver<ScalarVec>>,
    pub data_request_from_pmu: Vec<Receiver<ScalarVec>>,
    pub data_send_to_pcu: Vec<Sender<ScalarVec>>,
    pub data_send_to_pmu: Vec<Sender<ScalarVec>>,

    // requesting free space channels
    pub receive_free_space_request: Vec<Receiver<ScalarVec>>,  // receive request for free space
    pub send_free_space_request: Vec<Sender<ScalarVec>>,  // send request for free space
    pub receive_free_space_response: Vec<Receiver<ScalarVec>>,  // receive location of free space
    pub send_free_space_response: Vec<Sender<ScalarVec>>, // send location of free space
    
    // storing what requests have already been seen
    // (request x, request y, time stamp)
    pub already_seen: Vec<(usize, usize, usize)>, // TODO: cap size, throw error if it runs out

    pub storage_location_output: Option<Sender<ScalarVec>>,

    // channels for deallocation
    pub send_deallocation_request: Vec<Sender<ScalarVec>>,
    pub receive_deallocation_request: Vec<Receiver<ScalarVec>>,

    pub queued_to_send_locations: Vec<Scalar>,
}

pub struct PPMURtConfig {
    pub stop_token: usize,
}

pub struct PPMUHwConfig {
    pub max_num_outputs: usize, // total number of channels out to pcus
    pub input_simd: usize, // TODO: MOVE TO CONFIG
    pub output_simd: usize, // TODO: MOVE TO CONFIG
}

#[context_macro]
pub struct PPMU {
    pub x_id: usize, // x and y coordinates of the PPMU
    pub y_id: usize,

    pub rt_data: PPMURtData, 
    pub rt_config: PPMURtConfig, 
    pub hw_config: PPMUHwConfig,
}

pub struct VPMU {
    pub ppmu: PPMU, 
    
}

impl PPMU {
    pub fn new(hw_config: PPMUHwConfig, 
        rt_config: PPMURtConfig,
        input_data_from_pcu: Receiver<ScalarVec>, 
        input_data_from_pmu: Vec<Receiver<ScalarVec>>, 
        storage_location_output: Sender<ScalarVec>, 

        data_request_from_pcu: Vec<Receiver<ScalarVec>>,
        data_request_from_pmu: Vec<Receiver<ScalarVec>>,

        data_send_to_pcu: Vec<Sender<ScalarVec>>, 
        data_send_to_pmu: Vec<Sender<ScalarVec>>, 

        receive_free_space_request: Vec<Receiver<ScalarVec>>,
        send_free_space_response: Vec<Sender<ScalarVec>>,
        send_free_space_request: Vec<Sender<ScalarVec>>,
        receive_free_space_response: Vec<Receiver<ScalarVec>>,

        receive_deallocation_request: Vec<Receiver<ScalarVec>>,
        send_deallocation_request: Vec<Sender<ScalarVec>>,
        
        x_id: usize, y_id: usize) -> PPMU {
        assert!(data_send_to_pcu.len() <= hw_config.max_num_outputs);

        let frames: [Frame; FRAME_COUNT] = std::array::from_fn(|id| Frame {
            id,
            data: [Scalar::I32(0); FRAME_SIZE],
            bits_in_frame: 0,
        });

        let ppmu = PPMU {
            
            rt_data: PPMURtData {
                frame_bitmap: Bitmap::new(FRAME_COUNT),
                frames,

                input_data_from_pcu,
                input_data_from_pmu,
                storage_location_output: Some(storage_location_output),
                data_request_from_pcu,
                data_request_from_pmu,
                data_send_to_pcu,
                data_send_to_pmu,
                receive_free_space_request,
                send_free_space_response,
                receive_deallocation_request, 
                send_deallocation_request,
                send_free_space_request,
                receive_free_space_response,
                already_seen: Vec::new(),
                queued_to_send_locations: Vec::new(),
            },
            x_id, 
            y_id,
            hw_config,
            rt_config,
            context_info: Default::default(),
        };

        ppmu.rt_data.input_data_from_pcu.attach_receiver(&ppmu);
        ppmu.rt_data.input_data_from_pmu.iter().for_each(|r| r.attach_receiver(&ppmu));
        ppmu.rt_data.storage_location_output.as_ref().unwrap().attach_sender(&ppmu);

        ppmu.rt_data.data_request_from_pcu.iter().for_each(|r| r.attach_receiver(&ppmu));
        ppmu.rt_data.data_request_from_pmu.iter().for_each(|r| r.attach_receiver(&ppmu));

        ppmu.rt_data.data_send_to_pcu.iter().for_each(|s| s.attach_sender(&ppmu));
        ppmu.rt_data.data_send_to_pmu.iter().for_each(|s| s.attach_sender(&ppmu));
        
        ppmu.rt_data.receive_free_space_request.iter().for_each(|r| r.attach_receiver(&ppmu));
        ppmu.rt_data.send_free_space_response.iter().for_each(|s| s.attach_sender(&ppmu));
        ppmu.rt_data.send_free_space_request.iter().for_each(|r| r.attach_sender(&ppmu));
        ppmu.rt_data.receive_free_space_response.iter().for_each(|s| s.attach_receiver(&ppmu));

        ppmu.rt_data.receive_deallocation_request.iter().for_each(|r| r.attach_receiver(&ppmu));
        ppmu.rt_data.send_deallocation_request.iter().for_each(|s| s.attach_sender(&ppmu));

        ppmu
    }

    // Offloaded token computation to the vpmu, this is just sending the vpmu the list of locations, as well as any of the
    // stop tokens that normally would have been cared about in a bufferize of rank n
    fn stop_encountered(&mut self, rank: usize) {
        if rank < self.rt_config.stop_token {return}

        // VPMU will know to output it's own tokens when it sees any stop token
        if rank > self.rt_config.stop_token {
            self.rt_data.storage_location_output.as_ref().unwrap().enqueue(&self.time, 
                ChannelElement { 
                    time: self.time.tick() + 1,
                    data: (ScalarVec { data: vec![Scalar::StopToken(rank)]})
                }).unwrap();
        }
        // otherwise send out all the x, y, frame data we've accumulated
        self.rt_data.queued_to_send_locations.push(Scalar::StopToken(rank));
        self.rt_data.storage_location_output.as_ref().unwrap().enqueue(&self.time, 
            ChannelElement { 
                time: self.time.tick() + 1,
                data: (ScalarVec { data: self.rt_data.queued_to_send_locations.clone()})
            }).unwrap();
        self.rt_data.queued_to_send_locations = Vec::new();
    }

    // non-blocking check of DAM channels for data
    fn data_available<T: DAMType>(&self, r: &Receiver<T>) -> Result<bool, ()> {
        match r.peek() {
            dam::channel::PeekResult::Something(channel_element) => return Ok(channel_element.time <= self.time.tick()),
            dam::channel::PeekResult::Nothing(_) => return Ok(false),
            dam::channel::PeekResult::Closed => Err(()),
        } 
    }
}

impl Context for PPMU {
    fn init(&mut self) {
        // set the rt_data, might not be necessary
        // currently nothing needed here
    }

    fn run(&mut self) {
        // setup variables
        let mut prev_frame_valid = false;
        let mut prev_frame = 0;
        let mut x = 0;
        let mut y = 0;

        let mut num_loops = 0;

        loop {
            // If there is data incoming from a pcu
            if self.data_available(&self.rt_data.input_data_from_pcu).is_ok_and(|x| x) {
                let d_in = self.rt_data.input_data_from_pcu.dequeue(&self.time);

                // do something with the data
                if !d_in.is_err() {
                    let d_in = d_in.unwrap().data;

                    // TODO: these will get updated through bfs, but probably below
                    
                    // go through each chunk of the input, and for each scalar in the chunk
                   
                    for val in &d_in.data {
                        match val {
                            Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit(_) => {
                                // TODO: Find storage using bfs
                                // FOR NOW, just going to store into first available Frame, not look for others
                                if prev_frame_valid && self.rt_data.frames[prev_frame].bits_in_frame < FRAME_SIZE {
                                    self.rt_data.frames[prev_frame].data[self.rt_data.frames[prev_frame].bits_in_frame] = val.clone();
                                    self.rt_data.frames[prev_frame].bits_in_frame += 1;
                                } else {
                                    let prev_frame_wrapped = self.rt_data.frame_bitmap.find_free();
                                    if let Some(f) = prev_frame_wrapped {
                                        prev_frame = f;
                                        prev_frame_valid = true;
                                        self.rt_data.frames[f].data[self.rt_data.frames[f].bits_in_frame] = val.clone();
                                        self.rt_data.frames[f].bits_in_frame += 1;
                                        self.rt_data.frame_bitmap.set(f);
                                        self.rt_data.queued_to_send_locations.push(Scalar::Ref(x));
                                        self.rt_data.queued_to_send_locations.push(Scalar::Ref(y));
                                        self.rt_data.queued_to_send_locations.push(Scalar::Ref(f));
                                    }
                                }
                            },
                            Scalar::StopToken(rank) => {
                                if *rank >= self.rt_config.stop_token {
                                    prev_frame_valid = false;
                                }
                                self.stop_encountered(*rank);
                            }, 
                            _ => todo!(), // TODO: What other cases are there?
                        }
                    }
                }
                self.time.incr_cycles(1);
                continue;
            }

            // LOADS
            let mut request_received = false;
            self.rt_data.data_request_from_pcu.iter().enumerate().for_each(|(i, r)| {
                if self.data_available(r).is_ok_and(|x| x) {
                    let request = r.dequeue(&self.time).unwrap().data;
                    let request = request.data;
                    let mut locations = Vec::new();
                    let mut stop_token_found_rank = 0;
                    for &v in request.iter() {
                        match v {
                            Scalar::Ref(idx) => {
                                locations.push(idx);
                            }
                            Scalar::StopToken(usize) => {
                                stop_token_found_rank = usize;
                                break;
                            }
                            _ => panic!("Invalid request type {:?}", request),
                        }
                    }

                    let mut data_out = Vec::new();

                    for chunk in locations.chunks(3) {
                        let (x, y, frame) = (chunk[0], chunk[1], chunk[2]);
                        // TODO: actually get data here
                        data_out.extend((0..self.rt_data.frames[frame].bits_in_frame).map(|i| self.rt_data.frames[frame].data[i]));
                    }
                    

                    data_out.iter().chunks(self.hw_config.output_simd).into_iter().enumerate().for_each(|(j, d)| {
                        self.rt_data.data_send_to_pcu[i].enqueue(&self.time, 
                            ChannelElement {
                                time: self.time.tick() + j as u64 + 1,
                                data: ScalarVec { data: d.cloned().collect() }
                            }).unwrap();
                    });

                    // send the stop token at the very end of the series of data
                    self.rt_data.data_send_to_pcu[i].enqueue(&self.time, 
                        ChannelElement {
                            time: self.time.tick() + 1,
                            data: ScalarVec { data: vec![Scalar::StopToken(stop_token_found_rank); self.hw_config.output_simd] }
                        }).unwrap();
                    self.time.incr_cycles(1);
                    request_received = true;
                }
            });

            if request_received {continue;}

            // can't close a ppmu when the computation is done, that has to be on VPMU side
            // all of the logic below here in primitive_pmu is unnecessary

            // but i need to figure out how to return somehow otherwise this runs forever??
            // Major consideration someday

            // Close Token Sender if Input is closed
            let mut input_closed = false;
            if let dam::channel::PeekResult::Closed = self.rt_data.input_data_from_pcu.peek() {
                self.rt_data.storage_location_output = None;
                input_closed = true;
            }

            // Return if everything is closed 
            let all_closed = self.rt_data.data_request_from_pcu
                .iter().chain(&self.rt_data.input_data_from_pmu)
                .chain(std::iter::once(&self.rt_data.input_data_from_pcu))
                .all(
                    |x| match x.peek() {
                        dam::channel::PeekResult::Closed => true,
                        _ => false,
                    });

            if all_closed {
                return;
            }
            
            self.time.incr_cycles(1);

            num_loops += 1;
            if num_loops > 1000 {
                println!("Manual stop just in case, if I hit this there's a problem");
                return;
            }
        }
    }
}


// Testing
#[cfg(test)]
mod tests {
    use dam::{simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions}, utility_contexts::{CheckerContext, GeneratorContext}};

    use super::*;

    #[test]
    fn test_primitive_pmu_no_neighbors() {

        let mut pgb = ProgramBuilder::default();

        let (input_data_send, input_data_from_pcu) = pgb.unbounded();
        let (storage_location_output, data_request_from_pcu) = pgb.unbounded();
        let (data_send_to_pcu, checker_input) = pgb.unbounded();

        let input_data_from_pmu = Vec::new();
        let data_request_from_pmu = Vec::new();
        let data_send_to_pmu = Vec::new();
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

        
        let hw_config = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 1,
        };

        let rt_config = PPMURtConfig { stop_token: 1 };

        let pmu00 = PPMU::new(
            hw_config, 
            rt_config, 
            input_data_from_pcu,
            input_data_from_pmu,
            storage_location_output, 
            vec![data_request_from_pcu],
            data_request_from_pmu,
            vec![data_send_to_pcu],
            data_send_to_pmu,
            receive_free_space_request,
            send_free_space_response,
            send_free_space_request,
            receive_free_space_response,
            receive_deallocation_request,
            send_deallocation_request,
            0, 
            0,
        );
        
        pgb.add_child(gen);
        pgb.add_child(check);
        pgb.add_child(pmu00);

        let executed = pgb
        .initialize(InitializationOptionsBuilder::default().build().unwrap())
        .unwrap()
        .run(RunOptions::default());

        println!("{}", executed.elapsed_cycles().unwrap());

    }
}
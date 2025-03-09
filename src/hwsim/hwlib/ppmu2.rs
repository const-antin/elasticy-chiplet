use std::collections::HashMap;
use dam::{channel::{ChannelElement, Receiver, Sender}, context::Context, dam_macros::context_macro, types::DAMType};
use itertools::Itertools;
use super::pmu_utils::bitmap::Bitmap;
use super::pmu_utils::config::{FRAME_COUNT, FRAME_SIZE};
use crate::hwsim::{scalar::Scalar, types::ScalarVec};
use rand::Rng;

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

    pub send_data_to_pmu: Vec<Sender<ScalarVec>>,
    pub receive_data_from_pmu: Vec<Receiver<ScalarVec>>,

    pub send_data_request_to_pmu: Vec<Sender<ScalarVec>>,
    pub receive_data_request_from_pmu: Vec<Receiver<ScalarVec>>,

    // requesting free space channels
    pub receive_free_space_request: Vec<Receiver<ScalarVec>>,  // receive request for free space
    pub send_free_space_request: Vec<Sender<ScalarVec>>,  // send request for free space
    pub receive_free_space_response: Vec<Receiver<ScalarVec>>,  // receive location of free space
    pub send_free_space_response: Vec<Sender<ScalarVec>>, // send location of free space
    
    // storing what requests have already been seen
    // (request x, request y, time stamp)
    pub already_seen: Vec<(usize, usize, usize)>, // TODO: cap size, throw error if it runs out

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
    pub num_reads_before_deallocation: usize,
    pub storage_locations: Vec<(usize, usize, usize)>, // live as they are being loaded in
}

#[context_macro]
pub struct VPMU {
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

        send_data_to_pmu: Vec<Sender<ScalarVec>>,
        receive_data_from_pmu: Vec<Receiver<ScalarVec>>,

        send_data_request_to_pmu: Vec<Sender<ScalarVec>>,
        receive_data_request_from_pmu: Vec<Receiver<ScalarVec>>,

        receive_free_space_request: Vec<Receiver<ScalarVec>>,
        send_free_space_response: Vec<Sender<ScalarVec>>,
        send_free_space_request: Vec<Sender<ScalarVec>>,
        receive_free_space_response: Vec<Receiver<ScalarVec>>,

        receive_deallocation_request: Vec<Receiver<ScalarVec>>,
        send_deallocation_request: Vec<Sender<ScalarVec>>,
        
        x_id: usize, y_id: usize, 
    
        // vpmu initialization stuff
        num_reads_before_deallocation: usize, 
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

                send_data_to_pmu,
                receive_data_from_pmu,

                send_data_request_to_pmu,
                receive_data_request_from_pmu,

                send_free_space_request,
                receive_free_space_request,

                send_free_space_response,
                receive_free_space_response,

                receive_deallocation_request, 
                send_deallocation_request,

                already_seen: Vec::new(),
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
            rt_data: vpmu_rt_data,
            rt_config,
        };

        // attach senders and receivers of PPMU

        vpmu.ppmu.rt_data.receive_data_from_pmu.iter().for_each(|r| r.attach_receiver(&vpmu));
        vpmu.ppmu.rt_data.receive_data_request_from_pmu.iter().for_each(|r| r.attach_receiver(&vpmu));
        vpmu.ppmu.rt_data.send_data_to_pmu.iter().for_each(|s| s.attach_sender(&vpmu));
        vpmu.ppmu.rt_data.send_data_request_to_pmu.iter().for_each(|s| s.attach_sender(&vpmu));
        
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
        let mut x = 0;
        let mut y = 0;

        let mut num_loops = 0;

        loop {
            // If there is data incoming from a pcu
            if self.data_available(&self.rt_data.data_input_from_pcu).is_ok_and(|x| x) {
                let d_in = self.rt_data.data_input_from_pcu.dequeue(&self.time);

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
                                if prev_frame_valid && self.ppmu.rt_data.frames[prev_frame].bits_in_frame < FRAME_SIZE {
                                    self.ppmu.rt_data.frames[prev_frame].data[self.ppmu.rt_data.frames[prev_frame].bits_in_frame] = val.clone();
                                    self.ppmu.rt_data.frames[prev_frame].bits_in_frame += 1;
                                } else {
                                    let prev_frame_wrapped = self.ppmu.rt_data.frame_bitmap.find_free();
                                    if let Some(f) = prev_frame_wrapped {
                                        prev_frame = f;
                                        prev_frame_valid = true;
                                        self.ppmu.rt_data.frames[f].data[self.ppmu.rt_data.frames[f].bits_in_frame] = val.clone();
                                        self.ppmu.rt_data.frames[f].bits_in_frame += 1;
                                        self.ppmu.rt_data.frame_bitmap.set(f);

                                        self.rt_data.storage_locations.push((x, y, f));
                                    } else {
                                        panic!("Out of on-chip storage");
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
            self.rt_data.token_input.iter().enumerate().for_each(|(i, r)| {
                if self.data_available(r).is_ok_and(|x| x) {
                    let request = r.dequeue(&self.time).unwrap().data;
                    assert!(request.data.len() == 1);
                    let request = request.data[0];
                    match request {
                        Scalar::Ref(idx) => {
                            let data_stored_at = self.rt_data.data.get(&idx).unwrap().clone(); 
                            let mut data_out = Vec::new();

                            for (x, y, frame) in data_stored_at.iter() {
                                // TODO: actually get data through search
                                data_out.extend((0..self.ppmu.rt_data.frames[*frame].bits_in_frame).map(|i| self.ppmu.rt_data.frames[*frame].data[i]));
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
            });

            if request_received {continue;}

            // can't close a ppmu when the computation is done, that has to be on VPMU side
            // all of the logic below here in primitive_pmu is unnecessary

            // but i need to figure out how to return somehow otherwise this runs forever??
            // Major consideration someday

            // Close Token Sender if Input is closed
            if let dam::channel::PeekResult::Closed = self.rt_data.data_input_from_pcu.peek() {
                self.rt_data.token_output = None;
            }

            // Return if everything is closed 
            let all_closed = self.rt_data.token_input
                .iter()
                .chain(std::iter::once(&self.rt_data.data_input_from_pcu))
                .all(
                    |x| match x.peek() {
                        dam::channel::PeekResult::Closed => true,
                        _ => false,
                    });

            if all_closed {
                // TODO: Deallocate all data from pmus
                // no ppmu should actually close, but for now it's ok that they do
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
    use dam::{simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions}, utility_contexts::{BroadcastContext, CheckerContext, GeneratorContext}};

    use super::*;

     #[test]
    fn test_2_pmus() {

        let mut pgb = ProgramBuilder::default();

        let (input_data_send, input_data_from_pcu) = pgb.unbounded();
        let (token_output, token_input) = pgb.unbounded();
        let (data_send_to_pcu, checker_input) = pgb.unbounded();

        let (send_data_to_pmu0, receive_data_from_pmu1) = pgb.unbounded();
        let (send_data_to_pmu1, receive_data_from_pmu0) = pgb.unbounded();

        let (send_data_request_to_pmu1, receive_data_request_from_pmu0) = pgb.unbounded();
        let (send_data_request_to_pmu0, receive_data_request_from_pmu1) = pgb.unbounded();

        let (send_free_space_request_to_pmu1, receive_free_space_request_from_pmu0) = pgb.unbounded();
        let (send_free_space_request_to_pmu0, receive_free_space_request_from_pmu1) = pgb.unbounded();

        let (send_free_space_response_to_pmu1, receive_free_space_response_from_pmu0) = pgb.unbounded();
        let (send_free_space_response_to_pmu0, receive_free_space_response_from_pmu1) = pgb.unbounded();

        let (send_deallocation_request_to_pmu1, receive_deallocation_request_from_pmu0) = pgb.unbounded();
        let (send_deallocation_request_to_pmu0, receive_deallocation_request_from_pmu1) = pgb.unbounded();

        let (input_data_send1, input_data_from_pcu1) = pgb.unbounded();
        let (token_output1, token_input1) = pgb.unbounded();
        let (data_send_to_pcu1, checker_input1) = pgb.unbounded();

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
            vec![send_data_to_pmu1],
            vec![receive_data_from_pmu1],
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
            {0..10}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            .chain({0..10}.map(|x| ScalarVec{ data: vec![Scalar::I32(x)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]})) 
            , input_data_send1);

        let check1 = CheckerContext::new(
            || (0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            .chain((0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input1);

        
        let hw_config1 = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 1,
        };

        let rt_config1 = VPMURtConfig { stop_token: 1 };

        let vmu01 = VPMU::new(
            // PPMU stuff
            hw_config1,  
            vec![send_data_to_pmu0],
            vec![receive_data_from_pmu0],
            vec![send_data_request_to_pmu0],
            vec![receive_data_request_from_pmu0],
            vec![receive_free_space_request_from_pmu0],
            vec![send_free_space_response_to_pmu0],
            vec![send_free_space_request_to_pmu0],
            vec![receive_free_space_response_from_pmu0],
            vec![receive_deallocation_request_from_pmu0],
            vec![send_deallocation_request_to_pmu0],
            1, 
            0,

            // VPMU stuff
            1,  // Not sure if this is necessary, i can check when all the token input
                                              // channels are closed that this should also be closed
            input_data_from_pcu1,
            token_output1, 
            vec![token_input1],
            vec![data_send_to_pcu1],
            rt_config1,

        );
        
        pgb.add_child(gen);
        pgb.add_child(check);
        pgb.add_child(vmu00);
        pgb.add_child(vmu01);
        
        pgb.add_child(gen1);
        pgb.add_child(check1);

        let executed = pgb
        .initialize(InitializationOptionsBuilder::default().build().unwrap())
        .unwrap()
        .run(RunOptions::default());

        println!("{}", executed.elapsed_cycles().unwrap());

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

        let send_data_to_pmu = Vec::new();
        let receive_data_from_pmu = Vec::new();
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
            send_data_to_pmu,
            receive_data_from_pmu,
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

            // VPMU stuff
            2,  // Not sure if this is necessary, i can check when all the token input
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

        let executed = pgb
        .initialize(InitializationOptionsBuilder::default().build().unwrap())
        .unwrap()
        .run(RunOptions::default());

        println!("{}", executed.elapsed_cycles().unwrap());

    }
}
// /** A _very_ primitive version of a virtual PMU. It has unlimited storage, and few capabilities
//  * The compiler flow currently uses this version. 
//  * A virtual PMU is a nice abstraction for the dataflow to use, 
//  * We need compiler passes to instantiate virtual PMUs (VPMU) on a physcial PMU (PPMU)
//  * 
//  * From the streaming dataflow model, other nodes don't need to know that they are using VPMUs instead of PPMUS


//  * The block schematic of a VPMU looks like this:
//  *                                                  ┌───-──┐ 
//  *   (SIMD configurable, 1 input)   DATA INPUT    --│      │-- TOKEN OUTPUT (SIMD = 1, 1 Output)            
//  *                                                  │ VPMU │                                           
//  *   (SIMD configurable, N outputs) TOKEN REQUEST --│      │-- DATA  OUTPUT (SIMD configurable, N Outputs)
//  *                                                  └───-──┘
//  * 
//  * Data is streamed in using the data input. Once a stop token of parameterized rank N is encountered,
//  * the VPMU will output a token on the token output channel. This serves as a reference to the start of the segment.
//  * This token can be sent into the VPMU using the token request input, which makes the PMU output the segment of data
//  * through the data output channel. The VPMU will output a stop token of rank N + 1 after the segment is sent.
//  * 
//  * The PMU supports multiple token input and data output channels. When a segment is requested at token[i], the
//  * corresponding data is output at data[i].
//  * 
//  * Limitation: Currently, the VPMU does not support SIMD for the token output or token request.
// */


// use std::{collections::HashMap, sync::atomic::AtomicUsize};

// use dam::{channel::{ChannelElement, Receiver, Sender}, context::Context, dam_macros::context_macro, types::DAMType};
// use itertools::Itertools;

// use crate::hwsim::{scalar::Scalar, types::ScalarVec};

// use super::pcu;

// use std::sync::LazyLock;
// use dashmap::DashMap;

// pub struct PrimitivePMUHwConfig {
//     pub input_simd: usize,
//     pub output_simd: usize,
//     pub num_outputs: usize,
// }

// pub struct PrimitivePMURtConfig {
//     pub stop_token: usize
// }

// pub struct PrimitivePMURtData {
//     pub input_data: Receiver<ScalarVec>,
//     pub token_output: Option<Sender<ScalarVec>>,
//     pub data_request: Vec<Receiver<ScalarVec>>,
//     pub data_send: Vec<Sender<ScalarVec>>,
// }

// static VPMU_ID_COUNTER: AtomicUsize = AtomicUsize::new(0);
// pub(crate) static VPMU_START_END_MAP: LazyLock<DashMap<usize, (u64, u64)>> = LazyLock::new(|| DashMap::new());

// #[context_macro]
// pub struct VPMU {
//     pub hw_config: PrimitivePMUHwConfig,
//     pub rt_config: PrimitivePMURtConfig,
//     pub rt_data: PrimitivePMURtData,
//     pub pmu_id: usize,
//     pub pointers: Vec<(usize, usize)>, // Vec<(memory unit id, frame id)>
// }

// impl VPMU {
//     pub fn new(
//         hw_config: PrimitivePMUHwConfig, 
//         rt_config: PrimitivePMURtConfig,
//         input_data: Receiver<ScalarVec>,
//         token_output: Sender<ScalarVec>,
//         data_request: Vec<Receiver<ScalarVec>>,
//         data_send: Vec<Sender<ScalarVec>>) -> VPMU {

//         let vpmu = VPMU {
//             rt_data: PrimitivePMURtData {
//                 input_data,
//                 token_output: Some(token_output),
//                 data_request,
//                 data_send,
//             },
//             hw_config,
//             rt_config,
//             context_info: Default::default(),
//             pmu_id: VPMU_ID_COUNTER.fetch_add(1, std::sync::atomic::Ordering::SeqCst),
//             pointers: Vec::new(),
//         };

//         vpmu.rt_data.input_data.attach_receiver(&vpmu);
//         vpmu.rt_data.token_output.as_ref().unwrap().attach_sender(&vpmu);
//         vpmu.rt_data.data_request.iter().for_each(|r| r.attach_receiver(&vpmu));
//         vpmu.rt_data.data_send.iter().for_each(|s| s.attach_sender(&vpmu));

//         vpmu
//     }

//     fn stop_encountered(&mut self, rank: usize) {
//         if rank < self.rt_config.stop_token {return}
//         if rank > self.rt_config.stop_token {
//             self.rt_data.token_output.as_ref().unwrap().enqueue(&self.time, 
//                 ChannelElement { 
//                     time: self.time.tick() + 1,
//                     data: (ScalarVec { data: vec![Scalar::StopToken(rank - self.rt_config.stop_token)]})
//                 }).unwrap();
//         }
//         // TODO: this actually returns data? Maybe? 
//         self.rt_data.token_output.as_ref().unwrap().enqueue(&self.time, 
//             ChannelElement { 
//                 time: self.time.tick() + 1,
//                 data: (ScalarVec { data: vec![Scalar::Ref(self.rt_data.last_segment_start)]})
//             }).unwrap();
//     }

//     fn data_available<T: DAMType>(&self, r: &Receiver<T>) -> Result<bool, ()> {
//         match r.peek() {
//             dam::channel::PeekResult::Something(channel_element) => return Ok(channel_element.time <= self.time.tick()),
//             dam::channel::PeekResult::Nothing(_) => return Ok(false),
//             dam::channel::PeekResult::Closed => Err(()),
//         } 
//     }
// }

// impl Context for VPMU {

//     // Really not sure init is the right place to consider the "start" of a pmu
//     // But it's the only place I can think of right now
//     fn init(&mut self) {
        
//     }

//     fn run(&mut self) {
//         let mut warned = false;
//         let mut d_in_reads = 0;
//         let mut request_reads = HashMap::new();
//         for r in self.rt_data.data_request.iter() {
//             request_reads.insert(r.id(), 0);
//         }

//         loop {
//             // TODO: when data is available, instead of storing it in VPMU, 
//             // should send it on ahead to the appropriate PMU
//             // will require a bfs of neighboring PMUs to find free frames

//             // TODO: question - how do i ensure i fill an entire frame at a time? 
//             // I can't simply check for free frames every piece of data
//             // This would result in me only inserting one piece of data per frame

//             if self.data_available(&self.rt_data.input_data).is_ok_and(|x| x) {
//                 if d_in_reads == 0 {
//                     VPMU_START_END_MAP.insert(self.pmu_id, (self.time.tick().time(), 0));
//                 }
//                 let d_in = self.rt_data.input_data.dequeue(&self.time);
//                 d_in_reads += 1;
                
//                 if !d_in.is_err() {
//                     let d_in = d_in.unwrap().data;
//                     d_in.data.iter().for_each(|x| {
//                         match x {
//                             Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit(_) => {
//                                 // TODO: fix this to actually store somewhere
//                                 self.rt_data.storage.push(x.clone());
                    
//                             },
//                             // TODO: what should i store when i hit this? 
//                             // Stop encountered might handle it - look into this
//                             Scalar::StopToken(rank) => self.stop_encountered(*rank),
//                             _ => todo!(),
//                         }
//                     });
//                 }
//                 self.time.incr_cycles(1);
//                 continue;
//             }

//             // TODO: when data request is received
//             // instead of accessing data in vpmu
//             // should request it of the ppmu
//             let mut request_received = false;
//             self.rt_data.data_request.iter().enumerate().for_each(|(i, r)| {
//                 if self.data_available(r).is_ok_and(|x| x) {
//                     let request = r.dequeue(&self.time).unwrap().data;
//                     assert!(request.data.len() == 1);
//                     let request = request.data[0];

//                     *request_reads.get_mut(&r.id()).unwrap() += 1;
//                     match request {
//                         Scalar::Ref(idx) => {
//                             // TODO: actually retrieve data by traversing the pointers list and getting data
//                             // TODO: check if this was the last read, if it was we should mark the storage as deallocated
//                             // This might actually come at the all closed function, im not sure
//                             let data: Vec<_> = self.rt_data.storage[idx..*self.rt_data.end_of_segment.get(&idx).unwrap()].iter().map(|x| x.clone()).collect();
//                             data.iter().chunks(self.hw_config.output_simd).into_iter().enumerate().for_each(|(j, d)| {
//                                 self.rt_data.data_send[i].enqueue(&self.time, 
//                                     ChannelElement {
//                                         time: self.time.tick() + j as u64 + 1,
//                                         data: ScalarVec { data: d.cloned().collect() }
//                                     }).unwrap();
//                             });
//                             self.rt_data.data_send[i].enqueue(&self.time, 
//                                 ChannelElement {
//                                     time: self.time.tick() + data.len() as u64 + 1,
//                                     data: ScalarVec { data: vec![Scalar::StopToken(self.rt_config.stop_token); self.hw_config.output_simd] }
//                                 }).unwrap();
//                             self.time.incr_cycles(1);

//                         }
//                         Scalar::StopToken(usize) => {
//                             self.rt_data.data_send[i].enqueue(&self.time, 
//                                 ChannelElement {
//                                     time: self.time.tick() + 1,
//                                     data: ScalarVec { data: vec![Scalar::StopToken(usize + self.rt_config.stop_token); self.hw_config.output_simd] }
//                                 }).unwrap();
//                             self.time.incr_cycles(1);
//                         },
//                         _ => panic!("Invalid request type {:?}", request),
//                     };
//                     request_received = true;
//                 }
//             });
//             if request_received {continue;}

//             // Close Token Sender if Input is closed
//             let mut input_closed = false;
//             if let dam::channel::PeekResult::Closed = self.rt_data.input_data.peek() {
//                 self.rt_data.token_output = None;
//                 input_closed = true;
                
//             }

//             // Return if everything is closed 
//             let all_closed = input_closed & self.rt_data.data_request
//                 .iter()
//                 .chain(std::iter::once(&self.rt_data.input_data))
//                 .all(
//                     |x| match x.peek() {
//                         dam::channel::PeekResult::Closed => true,
//                         _ => false,
//                     });

//             // TODO: when requests are all closed, deallocate the data and the vpmu
//             if all_closed {
//                 VPMU_START_END_MAP.entry(self.pmu_id)
//                                      .and_modify(|entry| entry.1 = self.time.tick().time())
//                                      .or_insert((0, self.time.tick().time())); 
//                 pcu::CHANNEL_MAP.lock().unwrap().insert(self.rt_data.input_data.id(), d_in_reads);
//                 for (id, reads) in request_reads.iter() {
//                     pcu::CHANNEL_MAP.lock().unwrap().insert(*id, *reads);
//                     // print!("At all_closed, {id}, {reads}\n");
//                 }
//                 return;
//             }
//             self.time.incr_cycles(1);
//         }
//     }
// }



// // TODO: Update this test case to actually test if vpmu is doing what i hope it is
// #[cfg(test)]
// mod tests {
//     use dam::{simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions}, utility_contexts::{CheckerContext, GeneratorContext}};

//     use super::*;

//     #[test]
//     fn test_primitive_vpmu() {
//         let mut pgb = ProgramBuilder::default();

//         let (input_data_send, pmu_input_data) = pgb.unbounded();
//         let (token_output, token_input) = pgb.unbounded();
//         let (data_output, checker_input) = pgb.unbounded();

//         let gen = GeneratorContext::new(
//             || 
//             {0..10}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
//             .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
//             .chain({0..10}.map(|x| ScalarVec{ data: vec![Scalar::I32(x)]}))
//             .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]})) 
//             , input_data_send);

//         let check = CheckerContext::new(
//             || (0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
//             .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
//             .chain((0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x)]}))
//             .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
//             , checker_input);

//         let hw_config = PrimitivePMUHwConfig {
//             input_simd: 1,
//             output_simd: 1,
//             num_outputs: 1,
//         };

//         let rt_config = PrimitivePMURtConfig { stop_token: 1 };

//         let pmu = VPMU::new(
//             hw_config, 
//             rt_config, 
//             pmu_input_data, 
//             token_output, 
//             vec![token_input], 
//             vec![data_output]);

//         pgb.add_child(gen);
//         pgb.add_child(check);
//         pgb.add_child(pmu);

//         let executed = pgb
//         .initialize(InitializationOptionsBuilder::default().build().unwrap())
//         .unwrap()
//         .run(RunOptions::default());

//         executed.elapsed_cycles().unwrap();
//     }
// }
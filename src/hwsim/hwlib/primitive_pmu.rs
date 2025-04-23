/** A _very_ primitive version of a PCU. It has unlimited storage, and few capabilities
 * The compiler flow currently uses this version. 


 * The block schematic of a PMU looks like this:
 *                                                  ┌─────┐ 
 *   (SIMD configurable, 1 input)   DATA INPUT    --│     │-- TOKEN OUTPUT (SIMD = 1, 1 Output)            
 *                                                  │ PMU │                                           
 *   (SIMD configurable, N outputs) TOKEN REQUEST --│     │-- DATA  OUTPUT (SIMD configurable, N Outputs)
 *                                                  └─────┘
 * 
 * Data is streamed in using the data input. Once a stop token of parameterized rank N is encountered,
 * the PMU will output a token on the token output channel. This serves as a reference to the start of the segment.
 * This token can be sent into the PMU using the token request input, which makes the PMU output the segment of data
 * through the data output channel. The PMU will output a stop token of rank N + 1 after the segment is sent.
 * 
 * The PMU supports multiple token input and data output channels. When a segment is requested at token[i], the
 * corresponding data is output at data[i].
 * 
 * Limitation: Currently, the PMU does not support SIMD for the token output or token request.
*/

use std::{collections::HashMap, sync::atomic::AtomicUsize};
use dam::{channel::{ChannelElement, Receiver, Sender}, context::Context, dam_macros::context_macro, types::DAMType};
use itertools::Itertools;
use crate::hwsim::{scalar::Scalar, types::ScalarVec};

use super::pcu;

pub struct PrimitivePMUHwConfig {
    pub storage_num_values: usize,
    pub input_simd: Vec<usize>,
    pub output_simd: Vec<usize>,
    pub num_inputs: usize,
    pub num_outputs: usize,
}

pub struct PrimitivePMURtConfig {
    pub stop_tokens: Vec<usize>
}

pub struct PrimitivePMURtData {
    storage: Vec<Vec<Scalar>>,
    current_storage_idx: Vec<usize>,
    end_of_segment: HashMap<(usize, usize), usize>,
    last_segment_start: Vec<usize>,
    pub input_data: Vec<Receiver<ScalarVec>>,
    pub token_outputs: Vec<Option<Sender<ScalarVec>>>,
    pub data_request: Vec<Receiver<ScalarVec>>,
    pub data_send: Vec<Sender<ScalarVec>>,
}

static PMU_ID_COUNTER: AtomicUsize = AtomicUsize::new(0);

#[context_macro]
pub struct PrimitivePMU {
    pub hw_config: PrimitivePMUHwConfig,
    pub rt_config: PrimitivePMURtConfig,
    pub rt_data: PrimitivePMURtData,
    pub pmu_id: usize,
}

impl PrimitivePMU {
    pub fn new(
        hw_config: PrimitivePMUHwConfig, 
        rt_config: PrimitivePMURtConfig,
        input_data: Vec<Receiver<ScalarVec>>,
        token_outputs: Vec<Sender<ScalarVec>>,
        data_request: Vec<Receiver<ScalarVec>>,
        data_send: Vec<Sender<ScalarVec>>) -> PrimitivePMU {
        assert!(data_send.len() <= hw_config.num_outputs);

        if rt_config.stop_tokens.len() != 1 {
            panic!("Only one stop token is supported right now.");
        }

        let pmu = PrimitivePMU {
            rt_data: PrimitivePMURtData {
                storage: vec![vec![Scalar::I32(0); hw_config.storage_num_values]; hw_config.num_inputs],
                current_storage_idx: vec![hw_config.num_inputs; 0],
                end_of_segment: HashMap::new(),
                input_data,
                token_outputs: token_outputs.into_iter().map(|x| Some(x)).collect::<Vec<_>>(),
                data_request,
                data_send,
                last_segment_start: vec![hw_config.num_inputs; 0usize],
            },
            hw_config,
            rt_config,
            pmu_id: PMU_ID_COUNTER.fetch_add(1, std::sync::atomic::Ordering::SeqCst),
            context_info: Default::default(),
        };

        pmu.rt_data.input_data.iter().for_each(|input| input.attach_receiver(&pmu));
        pmu.rt_data.token_outputs.iter().for_each(|output| output.as_ref().unwrap().attach_sender(&pmu));
        pmu.rt_data.data_request.iter().for_each(|r| r.attach_receiver(&pmu));
        pmu.rt_data.data_send.iter().for_each(|s| s.attach_sender(&pmu));

        pmu
    }

    fn stop_encountered(&mut self, rank: usize, input_id: usize) {
        if rank < self.rt_config.stop_tokens[0] {return}
        if rank > self.rt_config.stop_tokens[0] {
            self.rt_data.token_outputs[input_id].as_ref().unwrap().enqueue(&self.time, 
                ChannelElement { 
                    time: self.time.tick() + 1,
                    data: (ScalarVec { data: vec![Scalar::StopToken(rank - self.rt_config.stop_tokens[0])]})
                }).unwrap();
        }
        self.rt_data.token_outputs[input_id].as_ref().unwrap().enqueue(&self.time, 
            ChannelElement { 
                time: self.time.tick() + 1,
                data: (ScalarVec { data: vec![Scalar::Ref(self.rt_data.last_segment_start[input_id])]})
            }).unwrap();
        self.rt_data.end_of_segment.insert((input_id, self.rt_data.last_segment_start[input_id]), self.rt_data.current_storage_idx[input_id]);
        self.rt_data.last_segment_start[input_id] = self.rt_data.current_storage_idx[input_id];
    }

    fn data_available<T: DAMType>(&self, r: &Receiver<T>) -> Result<bool, ()> {
        match r.peek() {
            dam::channel::PeekResult::Something(channel_element) => return Ok(channel_element.time <= self.time.tick()),
            dam::channel::PeekResult::Nothing(_) => return Ok(false),
            dam::channel::PeekResult::Closed => Err(()),
        } 
    }

    fn get_all_data<T: DAMType>(&self, rs: &Vec<Receiver<T>>) -> Vec<Result<bool, ()>> {
        rs.iter().map(|x| self.data_available(x)).collect()
    }
}

impl Context for PrimitivePMU {

    // Really not sure init is the right place to consider the "start" of a pmu
    // But it's the only place I can think of right now
    fn init(&mut self) {
        self.rt_data.storage = vec![vec![Scalar::I32(0); self.hw_config.storage_num_values]; self.hw_config.num_inputs];
        self.rt_data.current_storage_idx = vec![0, self.hw_config.num_inputs];
        self.rt_data.end_of_segment = HashMap::new();
        // print!("PMU Init Executed");
    }

    fn run(&mut self) {
        let mut _warned = false;
        let mut d_in_reads = (0..self.rt_data.input_data.len()).into_iter().map(|_| 0).collect::<Vec<_>>();
        let mut request_reads = HashMap::new();
        for r in self.rt_data.data_request.iter() {
            request_reads.insert(r.id(), 0);
        }

        loop {
            let available_data = self.get_all_data(&self.rt_data.data_request);
            let mut any_avail = false;

            available_data.iter().enumerate().for_each(|(idx, x)| {
                if x.is_ok_and(|x| x) {
                    any_avail = true;
                    let d_in = self.rt_data.input_data[idx].dequeue(&self.time);
                    d_in_reads[idx] += 1;
                    
                    if !d_in.is_err() {
                        let d_in = d_in.unwrap().data;
                        d_in.data.iter().for_each(|x| {
                            match x {
                                Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit(_) => {
                                    /*
                                    if self.rt_data.storage[idx].len() <= self.rt_data.current_storage_idx {
                                        if !warned {println!("Storage overflowed. Continuing with simulation, but hardware is sized incorrectly.");}
                                        warned = true;
                                        
                                    }
                                     */
                                    self.rt_data.storage[idx].push(x.clone());
                                    self.rt_data.storage[idx][self.rt_data.current_storage_idx[idx]] = x.clone();
                                    self.rt_data.current_storage_idx[idx] += 1;
                                },
                                Scalar::StopToken(rank) => self.stop_encountered(*rank, idx),
                                _ => todo!(),
                            }
                        });
                    }
                }
            });

            if any_avail {
                self.time.incr_cycles(1);
                continue;
            }

            let mut request_received = false;
            for (i, r) in self.rt_data.data_request.iter().enumerate() {
                if self.data_available(r).is_ok_and(|x| x) {
                    self.hw_config.num_outputs -= 1;
                    let request = r.dequeue(&self.time).unwrap().data;
                    assert!(request.data.len() == 1);
                    let request = request.data[0];

                    *request_reads.get_mut(&r.id()).unwrap() += 1;
                    match request {
                        Scalar::Ref(idx) => {
                            let data: Vec<_> = self.rt_data.storage[i][idx..*self.rt_data.end_of_segment.get(&(i, idx)).unwrap()].iter().map(|x| x.clone()).collect();
                            data.iter().chunks(self.hw_config.output_simd[i]).into_iter().enumerate().for_each(|(j, d)| {
                                self.rt_data.data_send[i].enqueue(&self.time, 
                                    ChannelElement {
                                        time: self.time.tick() + j as u64 + 1,
                                        data: ScalarVec { data: d.cloned().collect() }
                                    }).unwrap();
                            });
                            self.rt_data.data_send[i].enqueue(&self.time, 
                                ChannelElement {
                                    time: self.time.tick() + data.len() as u64 + 1,
                                    data: ScalarVec { data: vec![Scalar::StopToken(self.rt_config.stop_tokens[0]); self.hw_config.output_simd[i]] }
                                }).unwrap();
                            self.time.incr_cycles(1);

                        }
                        Scalar::StopToken(usize) => {
                            self.rt_data.data_send[i].enqueue(&self.time, 
                                ChannelElement {
                                    time: self.time.tick() + 1,
                                    data: ScalarVec { data: vec![Scalar::StopToken(usize + self.rt_config.stop_tokens[0]); self.hw_config.output_simd[i]] }
                                }).unwrap();
                            self.time.incr_cycles(1);
                        },
                        _ => panic!("Invalid request type {:?}", request),
                    };
                    request_received = true;
                }
            }
            if request_received {continue;}

            if self.hw_config.num_outputs == 0 {
                println!("Cycles: {}", self.time.tick().time());
                self.hw_config.num_outputs += 100000;
            }

            // Close Token Sender if Input is closed
            available_data.iter().enumerate().filter(|(_, x)| x.is_err()).for_each(|(idx, _)| {
                self.rt_data.token_outputs[idx] = None;
            });

            let inputs_closed = available_data.iter().all(|x| x.is_err());
            // Return if everything is closed 
            let all_closed = inputs_closed & self.rt_data.data_request
                .iter()
                .chain(self.rt_data.input_data.iter())
                .all(
                    |x| match x.peek() {
                        dam::channel::PeekResult::Closed => true,
                        _ => false,
                    });

            if all_closed {
                self.rt_data.input_data.iter().enumerate().for_each(|(idx, x)| {pcu::CHANNEL_MAP.lock().unwrap().insert(x.id(), d_in_reads[idx]);});
                for (id, reads) in request_reads.iter() {
                    pcu::CHANNEL_MAP.lock().unwrap().insert(*id, *reads);
                    // print!("At all_closed, {id}, {reads}\n");
                }
                return;
            }
            self.time.incr_cycles(1);
        }
    }
}

#[cfg(test)]
mod tests {
    use dam::{simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions}, utility_contexts::{CheckerContext, GeneratorContext}};

    use super::*;

    #[test]
    fn test_primitive_pmu() {
        let mut pgb = ProgramBuilder::default();

        let (input_data_send, pmu_input_data) = pgb.unbounded();
        let (token_output, token_input) = pgb.unbounded();
        let (data_output, checker_input) = pgb.unbounded();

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

        let hw_config = PrimitivePMUHwConfig {
            storage_num_values: 20,
            input_simd: vec![1],
            output_simd: vec![1],
            num_inputs: 1,
            num_outputs: 1,
        };

        let rt_config = PrimitivePMURtConfig { stop_tokens: vec![1] };

        let pmu = PrimitivePMU::new(
            hw_config, 
            rt_config, 
            vec![pmu_input_data], 
            vec![token_output], 
            vec![token_input], 
            vec![data_output]);

        pgb.add_child(gen);
        pgb.add_child(check);
        pgb.add_child(pmu);

        let executed = pgb
        .initialize(InitializationOptionsBuilder::default().build().unwrap())
        .unwrap()
        .run(RunOptions::default());

        println!("{}", executed.elapsed_cycles().unwrap());
    }

    #[test]
    fn test_3_pmus_middle_stores_1_extra() {

        let mut pgb = ProgramBuilder::default();

        let (input_data_send, input_data_from_pcu) = pgb.unbounded();
        let (token_output, token_input) = pgb.unbounded();
        let (data_send_to_pcu, checker_input) = pgb.unbounded();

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
        
        let hw_config = PrimitivePMUHwConfig {
            storage_num_values: 100,
            input_simd: vec![1],
            output_simd: vec![1],
            num_outputs: 1,
            num_inputs: 1,
        };
        let hw_config1 = PrimitivePMUHwConfig {
            storage_num_values: 100,
            input_simd: vec![1],
            output_simd: vec![1],
            num_outputs: 1,
            num_inputs: 1,
        };
        let hw_config2 = PrimitivePMUHwConfig {
            storage_num_values: 100,
            input_simd: vec![1],
            output_simd: vec![1],
            num_outputs: 1,
            num_inputs: 1,
        };

        let rt_config = PrimitivePMURtConfig { stop_tokens: vec![1] };
        let rt_config1 = PrimitivePMURtConfig { stop_tokens: vec![1] };
        let rt_config2 = PrimitivePMURtConfig { stop_tokens: vec![1] };

        let pmu00 = PrimitivePMU::new(
            hw_config, 
            rt_config, 
            vec![input_data_from_pcu], 
            vec![token_output], 
            vec![token_input], 
            vec![data_send_to_pcu]);

        let gen1 = GeneratorContext::new(
            || 
            {0..88}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , input_data_send1);

        let check1 = CheckerContext::new(
            || (0..88).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input1);

        let pmu10 = PrimitivePMU::new(
            hw_config1, 
            rt_config1, 
            vec![input_data_from_pcu1], 
            vec![token_output1], 
            vec![token_input1], 
            vec![data_send_to_pcu1]);

        let gen2 = GeneratorContext::new(
            || 
            {0..1}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , input_data_send2);

        let check2 = CheckerContext::new(
            || (0..1).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input2);

        let pmu20 = PrimitivePMU::new(
            hw_config2, 
            rt_config2, 
            vec![input_data_from_pcu2],
            vec![token_output2],
            vec![token_input2], 
            vec![data_send_to_pcu2]);
        
        pgb.add_child(gen);
        pgb.add_child(check);
        pgb.add_child(pmu00);
        pgb.add_child(pmu10);
        pgb.add_child(pmu20);
        
        pgb.add_child(gen1);
        pgb.add_child(check1);

        pgb.add_child(gen2);
        pgb.add_child(check2);

        let executed = pgb
        .initialize(InitializationOptionsBuilder::default().build().unwrap())
        .unwrap()
        .run(RunOptions::default());

        println!("{}", executed.elapsed_cycles().unwrap());

    }
}
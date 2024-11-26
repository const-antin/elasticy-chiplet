// A _very_ primitive version of a PCU.
// It has unlimited storage. 

use std::{collections::HashMap, hash::Hash, sync::atomic::AtomicUsize};

use dam::{channel::{ChannelElement, Receiver, Sender}, context::Context, dam_macros::context_macro, types::DAMType};
use itertools::Itertools;

use super::{scalar::Scalar, types::ScalarVec};

pub struct PrimitivePMUHwConfig {
    pub storage_num_values: usize,
    pub input_simd: usize,
    pub output_simd: usize,
    pub num_outputs: usize,
}

pub struct PrimitivePMURtConfig {
    pub stop_token: usize
}

pub struct PrimitivePMURtData {
    storage: Vec<Scalar>,
    current_storage_idx: usize,
    end_of_segment: HashMap<usize, usize>,
    last_segment_start: usize,
    pub input_data: Receiver<ScalarVec>,
    pub token_output: Option<Sender<ScalarVec>>,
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
        input_data: Receiver<ScalarVec>,
        token_output: Sender<ScalarVec>,
        data_request: Vec<Receiver<ScalarVec>>,
        data_send: Vec<Sender<ScalarVec>>) -> PrimitivePMU {

        let pmu = PrimitivePMU {
            rt_data: PrimitivePMURtData {
                storage: vec![Scalar::I32(0); hw_config.storage_num_values],
                current_storage_idx: 0,
                end_of_segment: HashMap::new(),
                input_data,
                token_output: Some(token_output),
                data_request,
                data_send,
                last_segment_start: 0usize,
            },
            hw_config,
            rt_config,
            context_info: Default::default(),
            pmu_id: PMU_ID_COUNTER.fetch_add(1, std::sync::atomic::Ordering::SeqCst),
        };

        pmu.rt_data.input_data.attach_receiver(&pmu);
        pmu.rt_data.token_output.as_ref().unwrap().attach_sender(&pmu);
        pmu.rt_data.data_request.iter().for_each(|r| r.attach_receiver(&pmu));
        pmu.rt_data.data_send.iter().for_each(|s| s.attach_sender(&pmu));

        pmu
    }

    fn stop_encountered(&mut self, rank: usize) {
        if rank < self.rt_config.stop_token {return}
        if rank > self.rt_config.stop_token {
            self.rt_data.token_output.as_ref().unwrap().enqueue(&self.time, 
                ChannelElement { 
                    time: self.time.tick() + 1,
                    data: (ScalarVec { data: vec![Scalar::StopToken(rank - self.rt_config.stop_token)]})
                }).unwrap();
        }
        self.rt_data.token_output.as_ref().unwrap().enqueue(&self.time, 
            ChannelElement { 
                time: self.time.tick() + 1,
                data: (ScalarVec { data: vec![Scalar::Ref(self.rt_data.last_segment_start)]})
            }).unwrap();
        self.rt_data.end_of_segment.insert(self.rt_data.last_segment_start, self.rt_data.current_storage_idx);
        self.rt_data.last_segment_start = self.rt_data.current_storage_idx;
    }

    fn data_available<T: DAMType>(&self, r: &Receiver<T>) -> Result<bool, ()> {
        match r.peek() {
            dam::channel::PeekResult::Something(channel_element) => return Ok(channel_element.time <= self.time.tick()),
            dam::channel::PeekResult::Nothing(_) => return Ok(false),
            dam::channel::PeekResult::Closed => Err(()),
        } 
    }
}

impl Context for PrimitivePMU {
    fn init(&mut self) {
        self.rt_data.storage = vec![Scalar::I32(0); self.hw_config.storage_num_values];
        self.rt_data.current_storage_idx = 0;
        self.rt_data.end_of_segment = HashMap::new();
    }

    fn run(&mut self) {
        let mut warned = false;
        let mut d_in_reads = 0;
        let mut request_reads = HashMap::new();
        for r in self.rt_data.data_request.iter() {
            request_reads.insert(r.id(), 0);
        }

        loop {
            if self.data_available(&self.rt_data.input_data).is_ok_and(|x| x) {
                let d_in = self.rt_data.input_data.dequeue(&self.time);
                d_in_reads += 1;
                
                if !d_in.is_err() {
                    let d_in = d_in.unwrap().data;
                    d_in.data.iter().for_each(|x| {
                        match x {
                            Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit(_) => {
                                if self.rt_data.storage.len() <= self.rt_data.current_storage_idx {
                                    if !warned {println!("Storage overflowed. Continuing with simulation, but hardware is sized incorrectly.");}
                                    warned = true;
                                    self.rt_data.storage.push(x.clone());
                                }
                                self.rt_data.storage[self.rt_data.current_storage_idx] = x.clone();
                                self.rt_data.current_storage_idx += 1;
                            },
                            Scalar::StopToken(rank) => self.stop_encountered(*rank),
                            _ => todo!(),
                        }
                    });
                }
                self.time.incr_cycles(1);
                continue;
            }

            let mut request_received = false;
            self.rt_data.data_request.iter().enumerate().for_each(|(i, r)| {
                if self.data_available(r).is_ok_and(|x| x) {
                    let request = r.dequeue(&self.time).unwrap().data;
                    assert!(request.data.len() == 1);
                    let request = request.data[0];

                    *request_reads.get_mut(&r.id()).unwrap() += 1;
                    match request {
                        Scalar::Ref(idx) => {
                            let data: Vec<_> = self.rt_data.storage[idx..*self.rt_data.end_of_segment.get(&idx).unwrap()].iter().map(|x| x.clone()).collect();
                            data.iter().chunks(self.hw_config.output_simd).into_iter().enumerate().for_each(|(j, d)| {
                                self.rt_data.data_send[i].enqueue(&self.time, 
                                    ChannelElement {
                                        time: self.time.tick() + j as u64 + 1,
                                        data: ScalarVec { data: d.cloned().collect() }
                                    }).unwrap();
                            });
                            self.rt_data.data_send[i].enqueue(&self.time, 
                                ChannelElement {
                                    time: self.time.tick() + data.len() as u64 + 1,
                                    data: ScalarVec { data: vec![Scalar::StopToken(self.rt_config.stop_token); self.hw_config.output_simd] }
                                }).unwrap();
                            self.time.incr_cycles(1);
                        }
                        Scalar::StopToken(usize) => {
                            self.rt_data.data_send[i].enqueue(&self.time, 
                                ChannelElement {
                                    time: self.time.tick() + 1,
                                    data: ScalarVec { data: vec![Scalar::StopToken(usize + self.rt_config.stop_token); self.hw_config.output_simd] }
                                }).unwrap();
                            self.time.incr_cycles(1);
                        },
                        _ => panic!("Invalid request type {:?}", request),
                    };
                    request_received = true;
                }
            });
            if request_received {continue;}

            // Close Token Sender if Input is closed
            let mut input_closed = false;
            if let dam::channel::PeekResult::Closed = self.rt_data.input_data.peek() {
                self.rt_data.token_output = None;
                input_closed = true;
            }

            // Return if everything is closed 
            let all_closed = input_closed & self.rt_data.data_request
                .iter()
                .chain(std::iter::once(&self.rt_data.input_data))
                .all(
                    |x| match x.peek() {
                        dam::channel::PeekResult::Closed => true,
                        _ => false,
                    });

            if all_closed {
                crate::hwsim::pcu::CHANNEL_MAP.lock().unwrap().insert(self.rt_data.input_data.id(), d_in_reads);
                for (id, reads) in request_reads.iter() {
                    crate::hwsim::pcu::CHANNEL_MAP.lock().unwrap().insert(*id, *reads);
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
            input_simd: 1,
            output_simd: 1,
            num_outputs: 1,
        };

        let rt_config = PrimitivePMURtConfig { stop_token: 1 };

        let pmu = PrimitivePMU::new(
            hw_config, 
            rt_config, 
            pmu_input_data, 
            token_output, 
            vec![token_input], 
            vec![data_output]);

        pgb.add_child(gen);
        pgb.add_child(check);
        pgb.add_child(pmu);

        let executed = pgb
        .initialize(InitializationOptionsBuilder::default().build().unwrap())
        .unwrap()
        .run(RunOptions::default());

        executed.dump_failures();
        assert!(executed.passed());
    }
}
use std::collections::HashSet;

use dam::{channel::{ChannelElement, Receiver, Sender}, context::Context, dam_macros::context_macro, structures::Time, types::DAMType};

use crate::hwsim::{alu::{ALUHwConfig, ALURtConfig}, pipeline_stage::PipelineStage, scalar::Scalar};

#[derive(Clone, Debug)]
pub struct HwConfig {
    pub alu_configs: Vec<ALUHwConfig>, // alu_configs[row]
    pub num_simd_lanes: usize,
    pub num_register_sets: usize,
    // pub num_scalar_inputs: usize,
    // pub num_scalar_outputs: usize,
    pub num_vector_input_ports: usize,
    pub num_vector_outputs: usize,
}

#[derive(Clone, Debug)]
pub struct PCUAccumConfig {
    pub init: Scalar,
    pub rank: usize
}

#[derive(Clone, Debug)]
pub struct RtConfig {
    pub alu_configs: Vec<ALURtConfig>, // alu_configs[row][column]
    pub dequeue_from_inputs: HashSet<usize>, // The PCU only dequeues from input [register] when dequeue_from_inputs[register] == 1
    pub enqueue_to_outputs: HashSet<usize>, // The PCU only enqueues the result from self.data[simd_height][register] to output [register] when enqueue_to_outputs[register] == 1
    
    
    // hold_until_stop is used for accumulation behavior. 
    // If hold_until_stop is None, the PCU will pass the output immediately.
    // If hold_until_stop is Some(i), the PCU will not pass the output until a stop token of rank i is received. 
    // If a stop token of rank(y) with y > i is received, the PCU will output stop token of rank(y-i).
    // If a stop token of rank(y) with y < i is received, the PCU will just swallow it and not output anything. 
    pub hold_until_stop: Option<PCUAccumConfig> 
}

pub struct PCURuntimeData {
    pipeline_stages: Vec<PipelineStage>,
    input: Vec<Receiver<PCUData>>,
    output: Vec<Sender<PCUData>>
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct PCUData {
    pub data: Vec<Scalar>
}

impl DAMType for PCUData {
    fn dam_size(&self) -> usize {
        std::mem::size_of_val(&self.data)
    }
}

#[context_macro]
pub struct PCU {
    pub hw_config: HwConfig,
    pub rt_config: RtConfig,
    rt_data: PCURuntimeData
}

impl PCU {
    pub fn new(hw_cfg: HwConfig, rt_cfg: RtConfig, input: Vec<Receiver<PCUData>>, output: Vec<Sender<PCUData>>) -> PCU {
        PCU::verify_alu_ops(&hw_cfg.alu_configs, &rt_cfg.alu_configs);

        let rt_data = PCURuntimeData {
            pipeline_stages: rt_cfg.alu_configs.iter().map(
                |cfg| {PipelineStage::new(cfg.clone(), hw_cfg.num_simd_lanes, hw_cfg.num_register_sets)}).collect(),
            input: input,
            output: output
            
        };

        let pcu = PCU {
            hw_config: hw_cfg,
            rt_config: rt_cfg,
            rt_data: rt_data,
            context_info: Default::default()
        };
        pcu.rt_data.input .iter().for_each(|i| i.attach_receiver(&pcu));
        pcu.rt_data.output.iter().for_each(|i| i.attach_sender(&pcu));

        pcu
    }

    fn verify_alu_ops(hw_alus: &Vec<ALUHwConfig>, rt_alus: &Vec<ALURtConfig>) -> () {
        assert_eq!(hw_alus.len(), rt_alus.len());
        for (hw_el, sw_el) in hw_alus.iter().zip(rt_alus.iter()) {
            assert!(hw_el.supported_ops.contains(&sw_el.op));
        }
    }

    fn iterate(&mut self, input: &Vec<Vec<Scalar>>, time: Time) -> Time {
        // Run a pipeline iteration.
        let (data_out, t_fin) = self.rt_data.pipeline_stages.iter_mut().fold((input, time),
        |(data, time), stage| {
            let r = stage.iterate(data, time);
            r
        });

        if self.rt_config.hold_until_stop.is_some() {
            return t_fin;
        }

        // Enqueue the outputs.
        let data_out = data_out.clone();
        self.rt_data.output
            .iter()
            .zip(data_out.iter())
            .enumerate()
            .filter(|(i, data)| {self.rt_config.enqueue_to_outputs.contains(i)})
            .for_each(|(_, (output, data))| {
                output.enqueue(&self.time, ChannelElement::new(t_fin, PCUData { data: data.clone() })).unwrap()});
        t_fin
    }

    fn fill_pipeline_with_default_value(&mut self) {
        let r = &self.rt_config.hold_until_stop.as_ref().unwrap();

        self
        .rt_data.pipeline_stages.iter_mut()
        .for_each(|stage| {
            stage.data.iter_mut().for_each(|data| {
                data.fill(r.init);
            })});
    }

    /*
    fn iter_bubble(&mut self, time: Time) -> Time {
        let bubble = vec![Scalar::I32(0); self.hw_config.alu_configs[0].len()];
        self.iter(&bubble, time)
    }
     */

    /*
    fn fill_with_bubbles_until_now(&mut self, mut last_iter_time: Time) -> () {
        let input_time = self.time.tick();
        while last_iter_time < input_time {
            // self.iter_bubble(last_iter_time.clone());
            last_iter_time += 1;
        }
    }
     */
}

impl Context for PCU {
    fn init(&mut self) {
        if self.rt_config.hold_until_stop.is_some() {
            self.fill_pipeline_with_default_value();
        }
    }

    fn run(&mut self) {
        loop {
            // Fill an input vector with all zeros except for the selected inputs.
            let mut input = 
                vec![
                    vec![Scalar::I32(0); self.hw_config.num_simd_lanes]; 
                self.hw_config.num_vector_input_ports];

            let mut stop_token: Option<usize> = None;
            for input_sel in self.rt_config.dequeue_from_inputs.iter() {
                let next = self.rt_data.input[*input_sel].dequeue(&self.time);
                match next {
                    Ok(data) => {
                        if let Scalar::StopToken(i) = data.data.data[0] {
                            stop_token = Some(i);
                        }

                        for simd_idx in 0..data.data.data.len() {
                            input[*input_sel][simd_idx] = data.data.data[simd_idx].clone();
                        }
                    }
                    Err(_) => {
                        return; // We currently close the pipeline when the instream is closed.
                    }
                }
            }

            let pipeline_delay = self.rt_data.pipeline_stages.iter().fold(0, |acc, stage| {acc + stage.get_delay()});

            let enqueue_output_without_invoking_pipeline = || {
                self.rt_data.output
                .iter()
                .zip(self.rt_data.pipeline_stages.last().unwrap().data.iter())
                .enumerate()
                .filter(|(i, data)| {self.rt_config.enqueue_to_outputs.contains(i)})
                .for_each(|(_, (output, data))| {
                    output.enqueue(&self.time, ChannelElement::new(self.time.tick() + pipeline_delay, PCUData { data: data.clone() })).unwrap()});
            };

            let enqueue_input_stop_token = |reduce_by: usize| {
                self.rt_config.enqueue_to_outputs.iter().for_each(|i| {
                    self.rt_data.output[*i].enqueue(
                        &self.time, 
                        ChannelElement::new(self.time.tick() + pipeline_delay, PCUData{data: vec![Scalar::StopToken(*i - reduce_by); self.hw_config.num_simd_lanes]}))
                        .unwrap();
                });
            };

            let enqueue_input_stop_token_level = |level: usize| {
                self.rt_config.enqueue_to_outputs.iter().for_each(|i| {
                    self.rt_data.output[*i].enqueue(
                        &self.time, 
                        ChannelElement::new(self.time.tick() + pipeline_delay, PCUData{data: vec![Scalar::StopToken(level); self.hw_config.num_simd_lanes]}))
                        .unwrap();
                });
            };

            if let Some(i) = stop_token {
                if let Some(r) = &self.rt_config.hold_until_stop {
                    if i == r.rank {
                        enqueue_output_without_invoking_pipeline();
                        self.fill_pipeline_with_default_value();
                    }
                    else if i >= r.rank {
                        enqueue_output_without_invoking_pipeline();
                        // TODO: below code enqueues a stop token and a data in a cycle.
                        self.time.incr_cycles(1);
                        enqueue_input_stop_token_level(i-r.rank);
                        self.fill_pipeline_with_default_value();
                    }
                } else {
                    // If we are not accumulating, we just pass the stop token as its original level.
                    enqueue_input_stop_token_level(i);
                }
                continue;
            } else {
                self.iterate(&input, self.time.tick());
            }
            self.time.incr_cycles(1);
        }
    }
}

#[cfg(test)]
mod tests {
    use std::collections::HashSet;

    use dam::{simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions}, utility_contexts::{*,CheckerContext, GeneratorContext}};

    use crate::hwsim::{alu::{ALUHwConfig, ALUInput, ALUOp, ALURtConfig}, pcu::{PCUData, PCUAccumConfig}, scalar::Scalar};

    use super::{HwConfig, RtConfig, PCU};

    #[test]
    fn simple_pcu_test() {
        let mut parent = ProgramBuilder::default();
        const CHAN_SIZE: usize = 3;
        
        let hw_config = HwConfig {
            alu_configs: vec![ALUHwConfig {
                supported_ops: HashSet::from([ALUOp::ADD_I32, ALUOp::MUL_I32])
            };1],
            num_simd_lanes: 1,
            num_vector_input_ports: 2,
            num_register_sets: 4,
            num_vector_outputs: 1,
        };

        let rt_config = RtConfig {
            alu_configs: vec![
                ALURtConfig{op:ALUOp::ADD_I32,
                            in_a:ALUInput::PREV(0),
                            in_b:ALUInput::PREV(1),
                            target: 0}
                ;1],
            dequeue_from_inputs: vec![0, 1].into_iter().collect(),
            enqueue_to_outputs: vec![0].into_iter().collect(),
            hold_until_stop: None,
        };

        let (snd0, i0) = parent.bounded(CHAN_SIZE);
        let (snd1, i1) = parent.bounded(CHAN_SIZE);
        let (o0, rcv) = parent.bounded(CHAN_SIZE);

        let pcu = PCU::new(hw_config, rt_config, vec![i0, i1], vec![o0]);

        let snd0_gen = (0..10).map(|x| {
            PCUData{data: vec![Scalar::I32(x)]}
        }).chain(std::iter::once(PCUData{data: vec![Scalar::StopToken(0)]}));

        let snd1_gen = (0..10).map(|x| {
            PCUData{data: vec![Scalar::I32(2*x)]}
        }).chain(std::iter::once(PCUData{data: vec![Scalar::StopToken(0)]}));

        let rcv_gen = (0..10).map(|x| {
            PCUData{data: vec![
                Scalar::I32(3*x)
            ]}
        }).chain(std::iter::once(PCUData{data: vec![Scalar::StopToken(0)]}));

        let gen0 = GeneratorContext::new(|| {snd0_gen}, snd0);
        let gen1 = GeneratorContext::new(|| {snd1_gen}, snd1);
        let rcv = CheckerContext::new(|| {rcv_gen}, rcv);

        parent.add_child(gen0);
        parent.add_child(gen1);
        parent.add_child(rcv);
        parent.add_child(pcu);
        let executed = parent
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());

        const NUM_ELEMENTS: u64 = 10;
        assert_eq!(executed.elapsed_cycles().unwrap(), NUM_ELEMENTS + 1 /* Stop token */ + ALUOp::ADD_I32.delay() as u64);
        assert!(executed.passed());
    }

    #[test]
    fn pcu_acc_test() {
        let mut parent = ProgramBuilder::default();
        const CHAN_SIZE: usize = 3;
        
        let hw_config = HwConfig {
            alu_configs: vec![ALUHwConfig {
                supported_ops: HashSet::from([ALUOp::ADD_I32])
            };1],
            num_simd_lanes: 1,
            num_vector_input_ports: 1,
            num_register_sets: 1,
            num_vector_outputs: 1,
        };

        let rt_config = RtConfig {
            alu_configs: vec![
                ALURtConfig{op:ALUOp::ADD_I32,
                            in_a:ALUInput::PREV(0),
                            in_b:ALUInput::NEXT(0),
                            target: 0}
                ;1],
            dequeue_from_inputs: vec![0].into_iter().collect(),
            enqueue_to_outputs: vec![0].into_iter().collect(),
            hold_until_stop: Some(super::PCUAccumConfig{init: Scalar::I32(0), rank: 0}),
        };

        let (snd0, i0) = parent.bounded(CHAN_SIZE);
        let (o0, rcv) = parent.bounded(CHAN_SIZE);

        let pcu = PCU::new(hw_config, rt_config, vec![i0], vec![o0]);

        let snd0_gen = (0..10).map(|x| {
            PCUData{data: vec![Scalar::I32(x)]}
        })
        .chain(std::iter::once(PCUData{data: vec![Scalar::StopToken(0)]})
        .chain(std::iter::once(PCUData{data: vec![Scalar::StopToken(1)]})));

        let rcv_gen = (45..46).map(|x| {
            PCUData{data: vec![
                Scalar::I32(x)
            ]}
        }).chain(std::iter::once(PCUData{data: vec![Scalar::StopToken(0)]}));

        let gen0 = GeneratorContext::new(|| {snd0_gen}, snd0);
        let rcv = CheckerContext::new(|| {rcv_gen}, rcv);

        parent.add_child(gen0);
        parent.add_child(rcv);
        parent.add_child(pcu);
        let executed = parent
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());

        const NUM_ELEMENTS: u64 = 10;
        println!("{:?}", executed.dump_failures());
        assert!(executed.passed());
        assert_eq!(executed.elapsed_cycles().unwrap(), NUM_ELEMENTS + 2 /* Delay from Stop Tokens */+ ALUOp::ADD_I32.delay() as u64);
    }

    #[test]
    fn pcu_dot_product_test() {
        let mut parent = ProgramBuilder::default();
        const CHAN_SIZE: usize = 3;

        let hw_config = HwConfig {
            alu_configs: vec![ALUHwConfig {
                supported_ops: HashSet::from([ALUOp::MUL_I32])
            },ALUHwConfig {
                supported_ops: HashSet::from([ALUOp::ADD_I32])
            }],
            num_simd_lanes: 1,
            num_vector_input_ports: 2,
            num_register_sets: 4,
            num_vector_outputs: 1,
        };

        let rt_config = RtConfig {
            alu_configs: vec![
                ALURtConfig {
                    op: ALUOp::MUL_I32,
                    in_a: ALUInput::PREV(0),
                    in_b: ALUInput::PREV(1),
                    target: 0
                },
                ALURtConfig {
                    op: ALUOp::ADD_I32,
                    in_a: ALUInput::PREV(0),
                    in_b: ALUInput::NEXT(0),
                    target: 0
                }
            ],
            dequeue_from_inputs: vec![0, 1].into_iter().collect(),
            enqueue_to_outputs: vec![0].into_iter().collect(),
            hold_until_stop: Some(PCUAccumConfig { init: Scalar::I32(0), rank: 1 }),
        };

        let (snd0, i0) = parent.bounded(CHAN_SIZE);
        let (snd1, i1) = parent.bounded(CHAN_SIZE);
        let (o0, rcv) = parent.bounded(CHAN_SIZE);

        let pcu = PCU::new(hw_config, rt_config, vec![i0, i1], vec![o0]);

        let snd0_gen = (1..4).map(|x| {
            PCUData { data: vec![Scalar::I32(x)] }
        }).chain(std::iter::once(PCUData { data: vec![Scalar::StopToken(1)] }))
        .chain((1..4).map(|x| {
            PCUData { data: vec![Scalar::I32(x)] }
        })).chain(std::iter::once(PCUData { data: vec![Scalar::StopToken(1)] }));

        let snd1_gen = (4..7).into_iter().map(|x| {
            PCUData { data: vec![Scalar::I32(x)] }
        }).chain(std::iter::once(PCUData { data: vec![Scalar::StopToken(1)] }))
        .chain((4..7).into_iter().map(|x| {
            PCUData { data: vec![Scalar::I32(x)] }
        })).chain(std::iter::once(PCUData { data: vec![Scalar::StopToken(1)] }));


        

        let gen0 = GeneratorContext::new(|| {snd0_gen}, snd0);
        let gen1 = GeneratorContext::new(|| {snd1_gen}, snd1);

        parent.add_child(gen0);
        parent.add_child(gen1);
        parent.add_child(pcu);
        parent.add_child(PrinterContext::new(rcv));
        // let rcv_gen = (32..33).into_iter().map(|x| {
        //     PCUData { data: vec![Scalar::I32(x)] }
        // }).chain(std::iter::once(PCUData { data: vec![Scalar::StopToken(1)] }))
        // .chain((32..33).into_iter().map(|x| {
        //     PCUData { data: vec![Scalar::I32(x)] }
        // })).chain(std::iter::once(PCUData { data: vec![Scalar::StopToken(1)] }));
        // let rcv = CheckerContext::new(|| {rcv_gen}, rcv);
        // parent.add_child(rcv);

        let executed = parent
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());

        println!("{:?}", executed.dump_failures());
        assert!(executed.passed());
        let NUM_ELEMENTS = 6;
        // assert_eq!(executed.elapsed_cycles().unwrap(), NUM_ELEMENTS + 2 /* Delay from Stop Tokens */+ ALUOp::ADD_I32.delay() as u64 + ALUOp::MUL_I32.delay() as u64);
    }
    

}
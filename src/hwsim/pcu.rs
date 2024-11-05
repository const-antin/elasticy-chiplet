use std::{collections::HashSet, vec};

use dam::{channel::{ChannelElement, Receiver, Sender}, context::Context, dam_macros::context_macro, structures::Time, types::DAMType};

use crate::hwsim::{alu::{ALUHwConfig, ALURtConfig}, pipeline_stage::PipelineStage, scalar::Scalar};

use super::types::ScalarVec;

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
    pub repeat_configs: Vec<Option<usize>>, // Selects ports from which the PCU will dequeue the repeat values.
    pub dequeue_from_inputs: HashSet<usize>, // The PCU only dequeues from input [register] when dequeue_from_inputs[register] == 1
    pub enqueue_to_outputs: HashSet<usize>, // The PCU only enqueues the result from self.data[simd_height][register] to output [register] when enqueue_to_outputs[register] == 1
    
    
    // hold_until_stop is used for accumulation behavior. 
    // If hold_until_stop is None, the PCU will pass the output immediately.
    // If hold_until_stop is Some(i), the PCU will not pass the output until a stop token of rank i is received. 
    // If a stop token of rank(y) with y > i is received, the PCU will output stop token of rank(y-i).
    // If a stop token of rank(y) with y < i is received, the PCU will just swallow it and not output anything. 
    pub hold_until_stop: Vec<Option<PCUAccumConfig>>
}

pub(crate) type PCUData = ScalarVec;

pub struct PCURuntimeData {
    pipeline_stages: Vec<PipelineStage>,
    input: Vec<Receiver<PCUData>>,
    output: Vec<Sender<PCUData>>
}

#[context_macro]
pub struct PCU {
    pub hw_config: HwConfig,
    pub rt_config: RtConfig,
    rt_data: PCURuntimeData
}

impl PCU {
    pub fn new(hw_cfg: HwConfig, rt_cfg: RtConfig, input: Vec<Receiver<PCUData>>, output: Vec<Sender<PCUData>>) -> PCU {
        PCU::verify_config(&hw_cfg, &rt_cfg);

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

    fn verify_config(hw_cfg: &HwConfig, rt_cfg: &RtConfig) -> () {

        // Verify ALU ops 
        let hw_alus = &hw_cfg.alu_configs;
        let rt_alus = &rt_cfg.alu_configs;
        assert_eq!(hw_alus.len(), rt_alus.len());
        for (hw_el, sw_el) in hw_alus.iter().zip(rt_alus.iter()) {
            assert!(hw_el.supported_ops.contains(&sw_el.op));
        }

        // Verify input/output ports
        assert!(*rt_cfg.dequeue_from_inputs.iter().max().unwrap() < hw_cfg.num_vector_input_ports);
        assert!(*rt_cfg.enqueue_to_outputs.iter().max().unwrap() < hw_cfg.num_vector_outputs);

        // Verify hold and repeat configs
        assert_eq!(hw_alus.len(), rt_cfg.repeat_configs.len());
        assert_eq!(hw_alus.len(), rt_cfg.hold_until_stop.len());

        if rt_cfg.repeat_configs.iter().any(|x| x.is_some()) {
            assert_eq!(hw_cfg.num_simd_lanes, 1, "Repeat configs are only supported for SIMD lanes == 1");
        }
    }

    // Returns the elapsed cycles for the given input
    fn iterate(&mut self, input: &Vec<Vec<Scalar>>, time: Time) -> usize {
        self.iterate_stage(input, input, time, 0)
    }

    fn get_repeat_count(&self, stage: usize, pcu_input: &Vec<Vec<Scalar>>) -> usize {
        if self.rt_config.repeat_configs[stage].is_none() {
            return 1;
        }
        match pcu_input[self.rt_config.repeat_configs[stage].unwrap()][0] {
            Scalar::I32(x) => x as usize,
            Scalar::StopToken(_) => 1,
            _ => panic!("Unexpected value.")
        }
    }

    fn call_next_stage_with_repeat(&mut self, stage_input: &Vec<Vec<Scalar>>, pcu_input: &Vec<Vec<Scalar>>, time: Time, stage: usize) -> usize {
        let repeat_count = self.get_repeat_count(stage, pcu_input);
        let mut cycles = 1;
        for i in 0..repeat_count {
            cycles = self.iterate_stage(stage_input, pcu_input, time + i as u64, stage+1);
        }
        cycles *= repeat_count;

        if self.rt_config.repeat_configs[stage].is_some() && !stage_input[0][0].is_stop() {
            let data = vec![vec![Scalar::StopToken(1)]; self.hw_config.num_simd_lanes];
            self.iterate_stage(&data, pcu_input, time + repeat_count as u64, stage+1);
            cycles += 1;
        }
        cycles
    }
    
    fn iterate_stage(&mut self, stage_input: &Vec<Vec<Scalar>>, pcu_input: &Vec<Vec<Scalar>>, time: Time, stage: usize) -> usize {
        if stage >= self.rt_data.pipeline_stages.len() {
            let data_out = stage_input;
            self.rt_data.output
                .iter()
                .zip(data_out.iter())
                .enumerate()
                .filter(|(i, _)| {self.rt_config.enqueue_to_outputs.contains(i)})
                .for_each(|(_, (output, data))| {
                    output.enqueue(&self.time, ChannelElement::new(time, PCUData { data: data.clone() })).unwrap()});

            return 1;
        }

        let mut cycles = 1;

        let st = PCU::get_stop_token(&stage_input);

        if let Some(st_config) = self.rt_config.hold_until_stop[stage].clone() {
            // If this stage is used for accumulation, special handling for the stop tokens is required.
            
            if st.is_none() { // Pipeline swallows this token here
                self.rt_data.pipeline_stages[stage].iterate(&stage_input, time);
                return 1;
            }

            if st_config.rank == st.unwrap() { // Output the result of the accumulator, re-init the data in this stage.
                let input = self.rt_data.pipeline_stages[stage].data.clone();
                let rc = self.call_next_stage_with_repeat(&input, pcu_input, time + self.rt_data.pipeline_stages[stage].get_delay(), stage);
                self.rt_data.pipeline_stages[stage].data.iter_mut().for_each(|data| {
                    data.fill(st_config.init.clone());
                });
                return rc;
            }

            if st.unwrap() > st_config.rank { // Pass the reduced version of this stop token.
                let input = vec![vec![Scalar::StopToken(st.unwrap() - st_config.rank)]; self.hw_config.num_simd_lanes];
                return self.call_next_stage_with_repeat(&input, pcu_input, time + self.rt_data.pipeline_stages[stage].get_delay(), stage);
            }

            if st.unwrap() < st_config.rank { // Do nothing.
                return 1;
            }
        }

        if st.is_some() {
            // We're not in accumulation mode, so just pass the stop token through 
            // Increase stop token by one if we're using repeat. 
            let repeat_incr = if self.rt_config.repeat_configs[stage].is_some() {1} else {0};
            let stage_input = &vec![vec![Scalar::StopToken(st.unwrap() + repeat_incr)]; self.hw_config.num_simd_lanes];

            return self.call_next_stage_with_repeat(stage_input, pcu_input, time + self.rt_data.pipeline_stages[stage].get_delay(), stage);
        }

        let (data, t_fin) = self.rt_data.pipeline_stages[stage].iterate(&stage_input, time);
        let data = data.clone();
        return self.call_next_stage_with_repeat(&data, pcu_input, t_fin, stage);
    }

    fn get_stop_token(data: &Vec<Vec<Scalar>>) -> Option<usize> {
        for i in 0..data.len() {
            for j in 0..data[i].len() {
                match data[i][j] {
                    Scalar::StopToken(r) => return Some(r),
                    _ => continue
                }
            }
        }
        None
    }
}

impl Context for PCU {
    fn init(&mut self) {
        for i in 0..self.rt_data.pipeline_stages.len() {
            self.rt_data.pipeline_stages[i].data.iter_mut().for_each(|data| {
                if self.rt_config.hold_until_stop[i].is_some() {
                    data.fill(self.rt_config.hold_until_stop[i].as_ref().unwrap().init.clone());
                }
            });
        }
    }

    fn run(&mut self) {
        loop {
            // Fill an input vector with all zeros except for the selected inputs.
            let mut input = 
                vec![
                    vec![Scalar::I32(0); self.hw_config.num_simd_lanes]; 
                self.hw_config.num_vector_input_ports];
            
            for input_sel in self.rt_config.dequeue_from_inputs.iter() {
                let next = self.rt_data.input[*input_sel].dequeue(&self.time);
                
                match next {
                    Ok(data) => {
                        for simd_idx in 0..data.data.data.len() {
                            input[*input_sel][simd_idx] = data.data.data[simd_idx].clone();
                        }
                    }
                    Err(_) => {
                        return; // We currently close the pipeline when the instream is closed.
                    }
                }
            }

            let cycles = self.iterate(&input, self.time.tick());
            self.time.incr_cycles(cycles as u64);
        }
    }
}

#[cfg(test)]
mod tests {
    use std::collections::HashSet;

    use dam::{simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions}, utility_contexts::{CheckerContext, GeneratorContext, PrinterContext}};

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
            num_register_sets: 2,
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
            hold_until_stop: vec![None],
            repeat_configs: vec![None],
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
        executed.dump_failures();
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
            hold_until_stop: vec![Some(super::PCUAccumConfig{init: Scalar::I32(0), rank: 1})],
            repeat_configs: vec![None],
        };

        let (snd0, i0) = parent.bounded(CHAN_SIZE);
        let (o0, rcv) = parent.bounded(CHAN_SIZE);

        let pcu = PCU::new(hw_config, rt_config, vec![i0], vec![o0]);

        let snd0_gen = (0..10).map(|x| {
            PCUData{data: vec![Scalar::I32(x)]}
        })
        .chain(std::iter::once(PCUData{data: vec![Scalar::StopToken(1)]})
        .chain(std::iter::once(PCUData{data: vec![Scalar::StopToken(2)]})));

        let rcv_gen = (45..46).map(|x| {
            PCUData{data: vec![
                Scalar::I32(x)
            ]}
        }).chain(std::iter::once(PCUData{data: vec![Scalar::StopToken(1)]}));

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
            alu_configs: vec![
                ALUHwConfig {supported_ops: HashSet::from([ALUOp::MUL_I32])}, 
                ALUHwConfig {supported_ops: HashSet::from([ALUOp::ADD_I32])}],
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
            hold_until_stop: vec![None, Some(PCUAccumConfig { init: Scalar::I32(0), rank: 1 })],
            repeat_configs: vec![None, None],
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


        let rcv_gen = (32..33).into_iter().map(|x| {
            PCUData { data: vec![Scalar::I32(x)] }
        })
        .chain((32..33).into_iter().map(|x| {
            PCUData { data: vec![Scalar::I32(x)] }
        }));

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
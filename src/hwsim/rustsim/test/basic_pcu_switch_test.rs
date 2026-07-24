
#[cfg(test)]
mod tests {
    use std::collections::HashSet;

    use dam::{simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions}, utility_contexts::{CheckerContext, GeneratorContext}};
    use crate::hwsim::{hwlib::{pcu::{new_pcu, HwConfig, RtConfig}, stage::{ALUInput, ALUOp, StageHwConfig, StageHwOp, StageRtConfig, StageRtOp}, switch}, scalar::Scalar, types::{ChannelMessage, Data}};

    #[test]
    fn switch_and_pcu_test() {
        let mut parent = ProgramBuilder::default();

        const CHAN_SIZE: usize = 8;
        const NUM_ELEMENTS: i32 = 10;
        const SWITCH_DELAY: usize = 4;

        let (in_send_0, in_0) = parent.bounded(CHAN_SIZE);
        let (in_send_1, in_1) = parent.bounded(CHAN_SIZE);
        let (in_send_2, in_2) = parent.bounded(CHAN_SIZE);
        let (in_send_3, in_3) = parent.bounded(CHAN_SIZE);

        let gen0 = GeneratorContext::new(
            || {0..NUM_ELEMENTS}.map(|x| 
                ChannelMessage::Data(Data::from_scalar(Scalar::I32(x)), 0)
            ), in_send_0);
        let gen1 = GeneratorContext::new(
            || {0..NUM_ELEMENTS}.map(|x| 
                ChannelMessage::Data(Data::from_scalar(Scalar::I32(x+10)), 0)
        ), in_send_1);
        let gen2 = GeneratorContext::new(
            || {0..NUM_ELEMENTS}.map(|x| 
                ChannelMessage::Data(Data::from_scalar(Scalar::I32(x+20)), 0)
        ), in_send_2);
        let gen3 = GeneratorContext::new(
            || {0..NUM_ELEMENTS}.map(|x| 
                ChannelMessage::Data(Data::from_scalar(Scalar::I32(x+30)), 0)
        ), in_send_3);
    
        let (pcu_3_out, checker_in) = parent.bounded(CHAN_SIZE);

        // Out := a*b + c*d
        let checker = CheckerContext::new(|| 
            {(0..NUM_ELEMENTS).map(|i|
                ChannelMessage::Data(Data::from_scalar(Scalar::I32((i)*(10+i) + (20+i)*(30+i))), 0))
            }, checker_in);

        parent.add_child(gen0); parent.add_child(gen1); parent.add_child(gen2); parent.add_child(gen3);
        parent.add_child(checker);

        let pcu_hw_config = HwConfig {
            stage_configs: vec![
                StageHwConfig {supported_ops: HashSet::from([StageHwOp::MAP(ALUOp::MUL_I32)])}, 
                StageHwConfig {supported_ops: HashSet::from([StageHwOp::ACCUMULATE(ALUOp::ADD_I32)])}],
            tile_size: 1,
            num_vector_input_ports: 2,
            num_register_sets: 2,
            num_vector_outputs: 1,
        };

        let pcu_rt_config_1 = RtConfig {
            stage_configs: vec![
                StageRtConfig {
                    op: StageRtOp::MAP {
                        op: ALUOp::MUL_I32,
                        inputs: vec![ALUInput::PREV(0), ALUInput::PREV(1)],
                        output: 0,
                    }
                }
            ],
            dequeue_from_inputs: vec![0, 1].into_iter().collect(),
            enqueue_to_outputs: vec![0].into_iter().collect()
        };

        let pcu_rt_config_2 = pcu_rt_config_1.clone();

        let pcu_rt_config_3 = RtConfig {
            stage_configs: vec![
                StageRtConfig {
                    op: StageRtOp::MAP {
                        op: ALUOp::ADD_I32,
                        inputs: vec![ALUInput::PREV(0), ALUInput::PREV(1)],
                        output: 0,
                    }
                }
            ],
            dequeue_from_inputs: vec![0, 1].into_iter().collect(),
            enqueue_to_outputs: vec![0].into_iter().collect()
        };


        let (pcu_1_out, switch_in_0) = parent.bounded(CHAN_SIZE);
        let (pcu_2_out, switch_in_1) = parent.bounded(CHAN_SIZE);
        let (switch_out_0, pcu_3_in_0) = parent.bounded(CHAN_SIZE);
        let (switch_out_1, pcu_3_in_1) = parent.bounded(CHAN_SIZE);

        new_pcu(&mut parent, vec![in_0, in_1], vec![pcu_1_out], pcu_hw_config.clone(), pcu_rt_config_1, 0);
        new_pcu(&mut parent, vec![in_2, in_3], vec![pcu_2_out], pcu_hw_config.clone(), pcu_rt_config_2, 1);
        new_pcu(&mut parent, vec![pcu_3_in_0, pcu_3_in_1], vec![pcu_3_out], pcu_hw_config.clone(), pcu_rt_config_3, 2);

        fn switch_delay(_: usize, _: usize) -> usize { SWITCH_DELAY }

        let switch_hw_config = switch::HwConfig {
            simd: 1,
            datatype_width: Scalar::I32(0).width(),
            num_inputs: 2,
            num_outputs: 2,
            mode: switch::SwitchMode::SingleEnqueueSingleDequeue,
            delay: switch_delay,
        };

        let switch_rt_config = switch::RtConfig {
            routing_table: [(0, vec![0]), (1, vec![1])].into_iter().collect()
        };

        let switch = switch::Switch::new(
            switch_hw_config,
            switch_rt_config,
            vec![switch_in_0, switch_in_1],
            vec![switch_out_0, switch_out_1]
        );

        let executed = parent
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());

        assert_eq!(
            executed.elapsed_cycles().unwrap(), 
            NUM_ELEMENTS as u64 * 2
                + ALUOp::ADD_I32.delay() as u64
                + ALUOp::MUL_I32.delay() as u64
                + SWITCH_DELAY as u64);
    }
}
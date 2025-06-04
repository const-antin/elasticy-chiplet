#[cfg(test)]
mod test {
    use std::collections::HashSet;

    use dam::{simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions}, utility_contexts::{GeneratorContext, PrinterContext}};

    use crate::{hwsim::{hwlib::{instruction_table::{self, InstructionContext, InstructionIdx, InstructionTable}, pcu, reconfig_interconnect::{self, ReconfigurableInterconnect}, reconfig_pcu::build_reconfig_pcu, stage::{ALUInput, ALUOp, StageHwConfig, StageHwOp, StageRtConfig, StageRtOp}}, scalar::Scalar, types::ChannelMessage}};

    macro_rules! build_channels {
        ($pgm:ident, $dim:expr) => {
            {
                let mut senders = Vec::new();
                let mut receivers = Vec::new();
        
                for _ in 0..$dim {
                    let (send, recv) = $pgm.unbounded();
                    senders.push(send);
                    receivers.push(recv);
                }
                (senders, receivers)
            }
        }
    }

    macro_rules! build_channels_2D {
        ($pgm:ident, $outer_dim:expr, $inner_dim:expr) => {
            {
                let mut senders = Vec::new();
                let mut receivers = Vec::new();
        
                for _ in 0..$outer_dim {
                    senders.push(Vec::new());
                    receivers.push(Vec::new());

                    for _ in 0..$inner_dim {
                        let (send, recv) = $pgm.unbounded();
                        senders.last_mut().unwrap().push(send);
                        receivers.last_mut().unwrap().push(recv);
                    }
                }
                (senders, receivers)
            }
        }
    }

    fn generate_reconfig_fabric(
        pgm: &mut ProgramBuilder,
        no_pcus: usize,
        _no_pcu_stages: usize,
        external_inputs: Vec<dam::channel::Receiver<ChannelMessage>>,
        external_outputs: Vec<dam::channel::Sender<ChannelMessage>>,
        instructions: InstructionTable,
    ) {
        let hw_config = pcu::HwConfig {
            stage_configs: vec![StageHwConfig { 
                supported_ops: HashSet::from([
                    StageHwOp::MAP(ALUOp::ADD_I32),
                    StageHwOp::MAP(ALUOp::MUL_I32),
                ])}], // I'll just leave this empty for now, since it's never checked.
            tile_size: 1,
            num_register_sets: 3,
            num_vector_input_ports: 3,
            num_vector_outputs: 3
        };

        let (pcu_din_senders, mut pcu_din_receivers) = build_channels_2D!(pgm, no_pcus, hw_config.num_vector_input_ports);
        let (mut pcu_dout_senders, pcu_dout_receivers) = build_channels_2D!(pgm, no_pcus, hw_config.num_vector_outputs);
        let (mut pcu_config_request_senders, pcu_config_request_receivers) = build_channels!(pgm, no_pcus);
        let (pcu_config_response_senders, mut pcu_config_response_receivers) = build_channels!(pgm, no_pcus);
        let (mut deallocate_senders, deallocate_receivers) = build_channels!(pgm, no_pcus);

        (0..no_pcus)
            .for_each(|_| {
                build_reconfig_pcu(
                    pgm, 
                    &hw_config, 
                    pcu_din_receivers.remove(0),
                    pcu_dout_senders.remove(0),
                    pcu_config_request_senders.remove(0),
                    pcu_config_response_receivers.remove(0),
                    deallocate_senders.remove(0)
                )
        });

        let (address_request_snd, address_request_rcv) = pgm.unbounded();
        let (address_response_snd, address_response_rcv) = pgm.unbounded();

        let num_external_inputs = external_inputs.len();
        let num_external_outputs = external_outputs.len();

        let interconnect_inputs = std::iter::once(external_inputs)
            .chain(pcu_dout_receivers.into_iter())
            .collect::<Vec<_>>();

        let interconnect_outputs = std::iter::once(external_outputs)
            .chain(pcu_din_senders.into_iter())
            .collect::<Vec<_>>();

        let (simulation_done_snd, simulation_done_rcv) = pgm.unbounded();
        let (inputs_closed_snd, inputs_closed_rcv) = pgm.unbounded();

        let interconnect = ReconfigurableInterconnect::new(
            reconfig_interconnect::HwConfig {
                n_inputs: no_pcus * hw_config.num_vector_input_ports + num_external_inputs,
                n_outputs: no_pcus * hw_config.num_vector_outputs + num_external_outputs,
            },
            interconnect_inputs,
            interconnect_outputs,
            address_request_snd,
            address_response_rcv,
            inputs_closed_snd,
            simulation_done_rcv
        );
        pgm.add_child(interconnect);

        let configurator = InstructionContext::new(
            instructions,
            pcu_config_request_receivers,
            pcu_config_response_senders,
            vec![],
            vec![],
            vec![address_request_rcv],
            vec![address_response_snd],
            deallocate_receivers,
            vec![],
            inputs_closed_rcv,
            simulation_done_snd,
            no_pcus,
            0
        );
        pgm.add_child(configurator);
    }

    #[test]
    fn reconfig_system_test() {
        let mut pgm = ProgramBuilder::default();

        let (input_a_snd, input_a_rcv) = pgm.unbounded();
        let (input_b_snd, input_b_rcv) = pgm.unbounded();
        let (input_c_snd, input_c_rcv) = pgm.unbounded();
        let (input_d_snd, input_d_rcv) = pgm.unbounded();

        let (output_snd, output_rcv) = pgm.unbounded();

        let total_pcus = 3;

        let add_rt_cfg = pcu::RtConfig {
            stage_configs: vec![
                StageRtConfig (
                    StageRtOp::MAP{op: ALUOp::ADD_I32, inputs: vec![ALUInput::PREV(0), ALUInput::PREV(1)], output: 0}
                )
            ],
            dequeue_from_inputs: HashSet::from([0, 1]),
            enqueue_to_outputs: HashSet::from([0]),
            debug_id: 0,
        };

        let mul_rt_cfg = pcu::RtConfig {
            stage_configs: vec![
                StageRtConfig (
                    StageRtOp::MAP{op: ALUOp::MUL_I32, inputs: vec![ALUInput::PREV(0), ALUInput::PREV(1)], output: 0}
                )
            ],
            dequeue_from_inputs: HashSet::from([0, 1]),
            enqueue_to_outputs: HashSet::from([0]),
            debug_id: 1,
        };

        let mut instruction_table = InstructionTable::new(total_pcus, 0);

        let add_idx_1: InstructionIdx = instruction_table.add_pcu_instruction(add_rt_cfg.clone());
        let add_idx_2: InstructionIdx = instruction_table.add_pcu_instruction(add_rt_cfg.clone());
        let mul_idx: InstructionIdx = instruction_table.add_pcu_instruction(mul_rt_cfg);

        instruction_table.add_instruction_output(add_idx_1, 0, (mul_idx, 0)); // We don't really need this here, so I just include a stupid value
        instruction_table.add_instruction_output(add_idx_2, 0, (mul_idx, 1)); // same here.

        instruction_table.add_instruction_output(mul_idx, 0, (instruction_table::OUTPUT_INSTRUCTION, 0)); // same here.

        generate_reconfig_fabric(&mut pgm, total_pcus, 1, vec![input_a_rcv, input_b_rcv, input_c_rcv, input_d_rcv], vec![output_snd], instruction_table);

        pgm.add_child(GeneratorContext::new(
            || [
                ChannelMessage::Instruction((add_idx_1, 0.into())),
                ChannelMessage::from_scalar(Scalar::I32(0), 0),
                ChannelMessage::from_scalar(Scalar::I32(1), 1),
                ChannelMessage::End
            ].into_iter(), input_a_snd
        ));

        pgm.add_child(GeneratorContext::new(
            || [
                ChannelMessage::Instruction((add_idx_1, 1.into())),
                ChannelMessage::from_scalar(Scalar::I32(3), 0),
                ChannelMessage::from_scalar(Scalar::I32(4), 1),
                ChannelMessage::End
            ].into_iter(), input_b_snd
        ));

        pgm.add_child(GeneratorContext::new(
            || [
                ChannelMessage::Instruction((add_idx_2, 0.into())),
                ChannelMessage::from_scalar(Scalar::I32(5), 0),
                ChannelMessage::from_scalar(Scalar::I32(6), 1),
                ChannelMessage::End
            ].into_iter(), input_c_snd
        ));

        pgm.add_child(GeneratorContext::new(
            || [
                ChannelMessage::Instruction((add_idx_2, 1.into())),
                ChannelMessage::from_scalar(Scalar::I32(7), 0),
                ChannelMessage::from_scalar(Scalar::I32(8), 1),
                ChannelMessage::End
            ].into_iter(), input_d_snd
        ));

        /*
        pgm.add_child(CheckerContext::new(
            || [
                ScalarVec { data: vec![Scalar::I32(12)] },
                ScalarVec { data: vec![Scalar::I32(14)] },
                ScalarVec { data: vec![Scalar::StopToken(1)] },
                ScalarVec { data: vec![Scalar::End] },
            ].into_iter(), output_rcv
        ));
        */

        pgm.add_child(PrinterContext::new(output_rcv));

        let executed = pgm
        .initialize(InitializationOptionsBuilder::default().build().unwrap()).unwrap()
        .run(RunOptions::default());
        print!("Failures: "); executed.dump_failures();

        executed.elapsed_cycles().unwrap();
    }

    #[test]
    fn single_reconfig_test() {
        let mut pgm = ProgramBuilder::default();

        let (input_a_snd, input_a_rcv) = pgm.unbounded();
        let (input_b_snd, input_b_rcv) = pgm.unbounded();
        let (output_snd, output_rcv) = pgm.unbounded();

        let total_pcus = 1;

        let add_rt_cfg = pcu::RtConfig {
            stage_configs: vec![
                StageRtConfig (
                    StageRtOp::MAP{op: ALUOp::ADD_I32, inputs: vec![ALUInput::PREV(0), ALUInput::PREV(1)], output: 0}
                )
            ],
            dequeue_from_inputs: HashSet::from([0, 1]),
            enqueue_to_outputs: HashSet::from([0]),
            debug_id: 2,
        };

        let mut instruction_table = InstructionTable::new(total_pcus, 0);

        let add_idx_1: InstructionIdx = instruction_table.add_pcu_instruction(add_rt_cfg.clone());
        instruction_table.add_instruction_output(add_idx_1, 0, (instruction_table::OUTPUT_INSTRUCTION, 0)); // same here.

        generate_reconfig_fabric(&mut pgm, total_pcus, 1, vec![input_a_rcv, input_b_rcv], vec![output_snd], instruction_table);

        pgm.add_child(GeneratorContext::new(
            || [
                ChannelMessage::Instruction((add_idx_1, 0.into())),
                ChannelMessage::from_scalar(Scalar::I32(0), 0),
                ChannelMessage::from_scalar(Scalar::I32(1), 1),
                ChannelMessage::End
            ].into_iter(), input_a_snd
        ));

        pgm.add_child(GeneratorContext::new(
            || [
                ChannelMessage::Instruction((add_idx_1, 1.into())),
                ChannelMessage::from_scalar(Scalar::I32(3), 0),
                ChannelMessage::from_scalar(Scalar::I32(4), 1),
                ChannelMessage::End
            ].into_iter(), input_b_snd
        ));
        
        /*
        pgm.add_child(CheckerContext::new(
            || [
                ScalarVec { data: vec![Scalar::I32(12)] },
                ScalarVec { data: vec![Scalar::I32(14)] },
                ScalarVec { data: vec![Scalar::StopToken(0)] },
                ScalarVec { data: vec![Scalar::End] },
            ].into_iter(), output_rcv
        ));
        */

        pgm.add_child(PrinterContext::new(output_rcv));

        let executed = pgm
        .initialize(InitializationOptionsBuilder::default().build().unwrap()).unwrap()
        .run(RunOptions::default());
        print!("Failures: "); executed.dump_failures();

        executed.elapsed_cycles().unwrap();
    }
}
use dam::{channel::{Receiver, Sender}, simulation::ProgramBuilder};

use crate::hwsim::{hwlib::{instruction_table::{InstructionContext, InstructionIdx, InstructionTable, PCUAndTargetConfig}, pcu, pmu_utils, reconfig_interconnect::{self, ReconfigurableInterconnect}, reconfig_pcu}, types::ChannelMessage};

pub fn construct_reconfigurable_fabric(
    pgm: &mut ProgramBuilder,
    num_external_inputs: usize,
    num_external_outputs: usize,
    instructions: InstructionTable,
    num_pcus: usize,
    pcu_config: pcu::HwConfig,
    num_pmus: usize,
    pmu_config: pmu_utils::config::HwConfig,
) -> (Vec<Receiver<ChannelMessage>>, Vec<Sender<ChannelMessage>>) {

    let mut data_to_unit_snd: Vec<Vec<Sender<ChannelMessage>>> = Vec::new();
    let mut data_to_unit_rcv: Vec<Vec<Receiver<ChannelMessage>>> = Vec::new();

    let mut data_from_unit_snd: Vec<Vec<Sender<ChannelMessage>>> = Vec::new();
    let mut data_from_unit_rcv: Vec<Vec<Receiver<ChannelMessage>>> = Vec::new();

    let mut config_request_snd: Vec<Sender<InstructionIdx>> = Vec::new();
    let mut config_request_rcv: Vec<Receiver<InstructionIdx>> = Vec::new();

    let mut config_response_snd: Vec<Sender<PCUAndTargetConfig>> = Vec::new();
    let mut config_response_rcv: Vec<Receiver<PCUAndTargetConfig>> = Vec::new();

    let mut done_snd: Vec<Sender<()>> = Vec::new();
    let mut done_rcv: Vec<Receiver<()>> = Vec::new();

    data_from_unit_snd.push(Vec::new());
    data_from_unit_rcv.push(Vec::new());
    (0..num_external_inputs).for_each(|_| {
        let (data_snd, data_rcv) = pgm.unbounded();
        data_from_unit_snd.last_mut().unwrap().push(data_snd);
        data_from_unit_rcv.last_mut().unwrap().push(data_rcv);
    });

    data_to_unit_snd.push(Vec::new());
    data_to_unit_rcv.push(Vec::new());
    (0..num_external_outputs).for_each(|_| {
        let (data_snd, data_rcv) = pgm.unbounded();
        data_to_unit_snd.last_mut().unwrap().push(data_snd);
        data_to_unit_rcv.last_mut().unwrap().push(data_rcv);
    });

    (0..num_pcus).for_each(|_| {
        data_from_unit_snd.push(Vec::with_capacity(pcu_config.num_vector_input_ports));
        data_from_unit_rcv.push(Vec::with_capacity(pcu_config.num_vector_input_ports));
        (0..pcu_config.num_vector_input_ports).for_each(|_| {
            let (data_snd, data_rcv) = pgm.unbounded();
            data_from_unit_snd.last_mut().unwrap().push(data_snd);
            data_from_unit_rcv.last_mut().unwrap().push(data_rcv);
        });

        data_to_unit_snd.push(Vec::with_capacity(pcu_config.num_vector_outputs));
        data_to_unit_rcv.push(Vec::with_capacity(pcu_config.num_vector_outputs));
        (0..pcu_config.num_vector_outputs).for_each(|_| {
            let (data_snd, data_rcv) = pgm.unbounded();
            data_to_unit_snd.last_mut().unwrap().push(data_snd);
            data_to_unit_rcv.last_mut().unwrap().push(data_rcv);
        });

        let (config_req_snd, config_req_rcv) = pgm.unbounded();
        config_request_snd.push(config_req_snd);
        config_request_rcv.push(config_req_rcv);

        let (config_resp_snd, config_resp_rcv) = pgm.unbounded();
        config_response_snd.push(config_resp_snd);
        config_response_rcv.push(config_resp_rcv);

        let (done_snd_, done_rcv_) = pgm.unbounded();
        done_snd.push(done_snd_);
        done_rcv.push(done_rcv_);

        reconfig_pcu::build_reconfig_pcu(
            pgm,
            &pcu_config,
            data_to_unit_rcv.remove(1), // Skip zero'th index which is for external outputs
            data_from_unit_snd.remove(1), // Skip zero'th index which is for external inputs
            config_request_snd.remove(0),
            config_response_rcv.remove(0),
            done_snd.remove(0)
        );
    });

    (0..num_pmus).for_each(|_| {
        (0..pmu_config.num_input_ports).for_each(|_| {
            let (data_snd, data_rcv) = pgm.unbounded();
            data_from_unit_snd.push(vec![data_snd]);
            data_from_unit_rcv.push(vec![data_rcv]);
        });

        (0..pmu_config.num_output_ports).for_each(|_| {
            let (data_snd, data_rcv) = pgm.unbounded();
            data_to_unit_snd.push(vec![data_snd]);
            data_to_unit_rcv.push(vec![data_rcv]);
        });

        let (config_req_snd, config_req_rcv) = pgm.unbounded();
        config_request_snd.push(config_req_snd);
        config_request_rcv.push(config_req_rcv);
        let (config_resp_snd, config_resp_rcv) = pgm.unbounded();
        config_response_snd.push(config_resp_snd);
        config_response_rcv.push(config_resp_rcv);
        let (done_snd_, done_rcv_) = pgm.unbounded();
        done_snd.push(done_snd_);
        done_rcv.push(done_rcv_);

        // TODO: Build the reconfigurable PMU.
    });

    let (address_request_snd, address_request_rcv) = pgm.unbounded();
    let (address_response_snd, address_response_rcv) = pgm.unbounded();

    let (inputs_finished_snd, inputs_finished_rcv) = pgm.unbounded();
    let (all_done_snd, all_done_rcv) = pgm.unbounded();

    pgm.add_child(InstructionContext::new(
        instructions,
        config_request_rcv,
        config_response_snd,
        vec![],
        vec![],
        vec![address_request_rcv],
        vec![address_response_snd],
        done_rcv,
        vec![],
        inputs_finished_rcv,
        all_done_snd
    ));

    let ic_hw_config = reconfig_interconnect::HwConfig {
        n_inputs: num_pcus + num_pmus,
        n_outputs: num_pcus + num_pmus,
    };

    pgm.add_child(ReconfigurableInterconnect::new(
        ic_hw_config,
        data_from_unit_rcv,
        data_to_unit_snd,
        address_request_snd,
        address_response_rcv,
        inputs_finished_snd,
        all_done_rcv,
    ));

    (data_to_unit_rcv.remove(0), data_from_unit_snd.remove(0)) // These are the external inputs and outputs
}
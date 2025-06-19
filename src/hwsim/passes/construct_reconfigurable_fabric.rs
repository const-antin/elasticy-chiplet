use dam::{channel::{Receiver, Sender}, simulation::ProgramBuilder, structures::Identifiable};

use crate::hwsim::{hwlib::{allocate_vpmus::create_vpmu_grid, instruction_table::{InstructionContext, InstructionIdx, InstructionTable, PCUAndTargetConfig}, pcu, pmu, reconfig_interconnect::{self, ReconfigurableInterconnect}, reconfig_pcu}, types::ChannelMessage};

macro_rules! dbg_channel {
    ($cs:expr) => {
        {
            let (c1, c2) = $cs;
            println!(
                "Debug: channel id = {} at {}:{}",
                c2.id(),
                file!(),
                line!()
            );
            (c1, c2)
        }
    };
}

pub fn construct_reconfigurable_fabric(
    pgm: &mut ProgramBuilder,
    num_external_inputs: usize,
    num_external_outputs: usize,
    instructions: InstructionTable,
    num_pcus: usize,
    pcu_config: pcu::HwConfig,
    num_pmus: usize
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
    let mut pcu_done_rcv: Vec<Receiver<()>> = Vec::new();

    data_from_unit_snd.push(Vec::new());
    data_from_unit_rcv.push(Vec::new());
    (0..num_external_inputs).for_each(|_| {
        let (data_snd, data_rcv) = dbg_channel![pgm.unbounded()];
        data_from_unit_snd.last_mut().unwrap().push(data_snd);
        data_from_unit_rcv.last_mut().unwrap().push(data_rcv);
    });

    data_to_unit_snd.push(Vec::new());
    data_to_unit_rcv.push(Vec::new());

    println!("num_external_outputs: {}", num_external_outputs);

    (0..num_external_outputs).for_each(|_| {
        let (data_snd, data_rcv) = dbg_channel![pgm.unbounded()];
        data_to_unit_snd.last_mut().unwrap().push(data_snd);
        data_to_unit_rcv.last_mut().unwrap().push(data_rcv);
    });

    (0..num_pcus).for_each(|_| {
        data_from_unit_snd.push(Vec::with_capacity(pcu_config.num_vector_input_ports));
        data_from_unit_rcv.push(Vec::with_capacity(pcu_config.num_vector_input_ports));
        (0..pcu_config.num_vector_outputs).for_each(|_| {
            let (data_snd, data_rcv) = dbg_channel![pgm.unbounded()];
            data_from_unit_snd.last_mut().unwrap().push(data_snd);
            data_from_unit_rcv.last_mut().unwrap().push(data_rcv);
        });

        data_to_unit_snd.push(Vec::with_capacity(pcu_config.num_vector_outputs));
        data_to_unit_rcv.push(Vec::with_capacity(pcu_config.num_vector_outputs));
        (0..pcu_config.num_vector_input_ports).for_each(|_| {
            let (data_snd, data_rcv) = dbg_channel![pgm.unbounded()];
            data_to_unit_snd.last_mut().unwrap().push(data_snd);
            data_to_unit_rcv.last_mut().unwrap().push(data_rcv);
        });

        let (config_req_snd, config_req_rcv) = dbg_channel![pgm.unbounded()];
        config_request_snd.push(config_req_snd);
        config_request_rcv.push(config_req_rcv);

        let (config_resp_snd, config_resp_rcv) = dbg_channel![pgm.unbounded()];
        config_response_snd.push(config_resp_snd);
        config_response_rcv.push(config_resp_rcv);

        let (done_snd_, done_rcv_) = dbg_channel![pgm.unbounded()];
        done_snd.push(done_snd_);
        pcu_done_rcv.push(done_rcv_);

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

    assert!(data_from_unit_snd.len() == 1);
    assert!(data_to_unit_rcv.len() == 1);

    let pmus = create_vpmu_grid((num_pmus as f64).sqrt().ceil() as usize, pgm);
    let mut pmus = pmus.into_iter().flatten().flatten().collect::<Vec<_>>();

    let mut pmu_config_req_rcvs = Vec::new();
    let mut pmu_config_resp_snds = Vec::new();
    let mut pmu_done_rcv = Vec::new();
    
    (0..pmus.len()).for_each(|_| {
        let (data_in_snd, data_in_rcv) = dbg_channel![pgm.unbounded()];
        let (data_out_snd, data_out_rcv) = dbg_channel![pgm.unbounded()];

        let (pmu_tok_in_snd, pmu_tok_in_rcv) = dbg_channel![pgm.unbounded()];
        let (pmu_tok_out_snd, pmu_tok_out_rcv) = dbg_channel![pgm.unbounded()];
        let (pmu_token_tail_snd, pmu_token_tail_rcv) = dbg_channel![pgm.unbounded()];

        data_from_unit_snd.push(vec![data_in_snd]);
        data_from_unit_rcv.push(vec![data_in_rcv, pmu_token_tail_rcv]);
        data_to_unit_snd.push(vec![data_out_snd, pmu_tok_in_snd]);
        data_to_unit_rcv.push(vec![data_out_rcv]);

        let (config_req_snd, config_req_rcv) = dbg_channel![pgm.unbounded()];
        pmu_config_req_rcvs.push(config_req_rcv);
        let (config_resp_snd, config_resp_rcv) = dbg_channel![pgm.unbounded()];
        pmu_config_resp_snds.push(config_resp_snd);

        let (pmu_head_snd, pmu_body_din_rcv) = dbg_channel![pgm.unbounded()];
        let (tail_config_snd, tail_config_rcv) = dbg_channel![pgm.unbounded()];
        let (body_config_snd, body_config_rcv) = dbg_channel![pgm.unbounded()];
        let (pmu_tok_cfg_snd, pmu_tok_cfg_rcv) = dbg_channel![pgm.unbounded()];
        let (pmu_body_dout_snd, pmu_body_dout_rcv) = dbg_channel![pgm.unbounded()];

        let (done_snd_, done_rcv_) = dbg_channel![pgm.unbounded()];
        pmu_done_rcv.push(done_rcv_);
    
        pgm.add_child(
            
            {
                let head = pmu::PmuHead::new(
                    data_to_unit_rcv.remove(1).remove(0), // Skip zero'th index which is for external outputs
                    pmu_head_snd, 
                    config_req_snd,
                    config_resp_rcv,
                    tail_config_snd,
                    pmu_tok_cfg_snd,
                    body_config_snd,
                );
                println!("head id {:?}", head.id());
                head
            }
        );

        // TODO: We assume just one data and token input and output for each PMU here.
        pmu_body_din_rcv.attach_receiver(&pmus[0]);
        pmus[0].v_channels.data_input_from_pcu = vec![pmu_body_din_rcv];
        pmu_body_dout_snd.attach_sender(&pmus[0]);
        pmus[0].v_channels.data_output_to_pcu = vec![pmu_body_dout_snd];
        pmu_tok_in_rcv.attach_receiver(&pmus[0]);
        pmus[0].v_channels.token_input = vec![pmu_tok_in_rcv];
        pmu_tok_out_snd.attach_sender(&pmus[0]);
        pmus[0].v_channels.token_output = vec![Some(pmu_tok_out_snd)];
        body_config_rcv.attach_receiver(&pmus[0]);
        pmus[0].v_channels.receive_config = Some(body_config_rcv);
        pgm.add_child(pmus.remove(0));

        pgm.add_child(pmu::DataOutputUnit::new(
            pmu_body_dout_rcv,
            data_from_unit_snd.remove(1).remove(0), // Skip zero'th index which is for external inputs
            tail_config_rcv,
            done_snd_,
        ));

        pgm.add_child(pmu::TokenOutputUnit::new(
            pmu_tok_out_rcv,
            pmu_token_tail_snd,
            pmu_tok_cfg_rcv
        ));
    });

    let (address_request_snd, address_request_rcv) = dbg_channel![pgm.unbounded()];
    let (address_response_snd, address_response_rcv) = dbg_channel![pgm.unbounded()];

    let (inputs_finished_snd, inputs_finished_rcv) = dbg_channel![pgm.unbounded()];
    let (all_done_snd, all_done_rcv) = dbg_channel![pgm.unbounded()];

    pgm.add_child(InstructionContext::new(
        instructions,
        config_request_rcv,
        config_response_snd,
        pmu_config_req_rcvs,
        pmu_config_resp_snds,
        vec![address_request_rcv],
        vec![address_response_snd],
        pcu_done_rcv,
        pmu_done_rcv,
        inputs_finished_rcv,
        all_done_snd,
        num_pcus,
        num_pmus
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
    let external_outputs = data_to_unit_rcv.remove(0);
    let external_inputs = data_from_unit_snd.remove(0);

    // Debug assertions to ensure all vectors are empty as expected
    debug_assert!(data_to_unit_rcv.is_empty(), "data_to_unit_rcv is not empty: len={}", data_to_unit_rcv.len());
    debug_assert!(data_from_unit_snd.is_empty(), "data_from_unit_snd is not empty: len={}", data_from_unit_snd.len());
    debug_assert!(config_request_snd.is_empty(), "config_request_snd is not empty: len={}", config_request_snd.len());
    debug_assert!(config_response_rcv.is_empty(), "config_response_rcv is not empty: len={}", config_response_rcv.len());
    debug_assert!(done_snd.is_empty(), "done_snd is not empty: len={}", done_snd.len());

    (external_outputs, external_inputs) // These are the external inputs and outputs
}
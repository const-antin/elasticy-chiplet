// Testing
// Note that running all tests at once doesn't pass because the atomic PMU_REFERENCE_COUNT doesn't reset between tests
#[cfg(test)]
mod tests {
    use crate::hwsim::hwlib::pmu_utils::config::MEMORY_SIZE;
    use crate::hwsim::hwlib::pmu_utils::custom_checker::CustomCheckerContext;
    use crate::hwsim::hwlib::ppmu::{VPMU, PPMUHwConfig, VPMURtConfig};
    use crate::hwsim::scalar::Scalar;
    use crate::hwsim::types::ScalarVec;
    use dam::{simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions}, utility_contexts::{BroadcastContext, GeneratorContext}};

    #[test]
    fn test_3_pmus() {

        let mut pgb = ProgramBuilder::default();

        let (input_data_send, input_data_from_pcu) = pgb.unbounded();
        let (token_output, broadcast_rcv) = pgb.unbounded();

        let (input_data_sendx, input_data_from_pcux) = pgb.unbounded();
        let (token_outputx, token_inputx) = pgb.unbounded();

        let (broadcast_snd, token_input) = pgb.unbounded();
        // let (checker_token_snd, checker_token_rcv) = pgb.unbounded();

        let (data_send_to_pcu, checker_input) = pgb.unbounded();
        let (data_send_to_pcux, checker_inputx) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_to_load_to_pmu0, receive_data_to_load_from_pmu1) = pgb.unbounded();
        let (send_data_to_load_to_pmu1, receive_data_to_load_from_pmu0) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_to_load_to_pmu1_from_2, receive_data_to_load_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_to_load_to_pmu2_from_1, receive_data_to_load_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_to_store_to_pmu0, receive_data_to_store_from_pmu1) = pgb.unbounded();
        let (send_data_to_store_to_pmu1, receive_data_to_store_from_pmu0) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_to_store_to_pmu1_from_2, receive_data_to_store_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_to_store_to_pmu2_from_1, receive_data_to_store_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_request_to_pmu1, receive_data_request_from_pmu0) = pgb.unbounded();
        let (send_data_request_to_pmu0, receive_data_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_request_to_pmu1_from_2, receive_data_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_request_to_pmu2_from_1, receive_data_request_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_free_space_request_to_pmu1, receive_free_space_request_from_pmu0) = pgb.unbounded();
        let (send_free_space_request_to_pmu0, receive_free_space_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_free_space_request_to_pmu1_from_2, receive_free_space_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_free_space_request_to_pmu2_from_1, receive_free_space_request_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_free_space_response_to_pmu1, receive_free_space_response_from_pmu0) = pgb.unbounded();
        let (send_free_space_response_to_pmu0, receive_free_space_response_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_free_space_response_to_pmu1_from_2, receive_free_space_response_from_pmu2_at_1) = pgb.unbounded();
        let (send_free_space_response_to_pmu2_from_1, receive_free_space_response_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_deallocation_request_to_pmu1, receive_deallocation_request_from_pmu0) = pgb.unbounded();
        let (send_deallocation_request_to_pmu0, receive_deallocation_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_deallocation_request_to_pmu1_from_2, receive_deallocation_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_deallocation_request_to_pmu2_from_1, receive_deallocation_request_from_pmu1_at_2) = pgb.unbounded();

        let (input_data_send1, input_data_from_pcu1) = pgb.unbounded();
        let (token_output1, token_input1) = pgb.unbounded();
        let (data_send_to_pcu1, checker_input1) = pgb.unbounded();

        let (input_data_send2, input_data_from_pcu2) = pgb.unbounded();
        let (token_output2, token_input2) = pgb.unbounded();
        let (data_send_to_pcu2, checker_input2) = pgb.unbounded();

        let gen = GeneratorContext::new(
            || 
            {0..10}.map(|x| ScalarVec { data: vec![Scalar::I32(x * 10)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(2)]})) 
            .chain({0..10}.map(|x| ScalarVec{ data: vec![Scalar::I32(x * 10)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]})) 
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(2)]})) 
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(3)]})) 
            , input_data_send);

        let genx = GeneratorContext::new(
            || 
            {0..17}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(2)]})) 
            .chain({0..17}.map(|x| ScalarVec{ data: vec![Scalar::I32(x)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]})) 
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(2)]})) 
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(3)]})) 
            , input_data_sendx);

        let mut broadcast = BroadcastContext::new(broadcast_rcv);
        broadcast.add_target(broadcast_snd);
        // broadcast.add_target(checker_token_snd);

        // let check_token = CustomCheckerContext::new(
        //     || (0..0).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
        //     .chain(std::iter::once(ScalarVec{ data: vec![Scalar::Ref(0)]})) 
        //     .chain(std::iter::once(ScalarVec{ data: vec![Scalar::Ref(1)]}))
        //     .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]})) 
        //     , checker_token_rcv);

        let check = CustomCheckerContext::new(
            || (0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x * 10)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(2)]})) 
            .chain((0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x * 10)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]})) 
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(2)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(3)]})) 
            , checker_input);

        let checkx = CustomCheckerContext::new(
            || (0..17).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(2)]})) 
            .chain((0..17).map(|x| ScalarVec { data: vec![Scalar::I32(x)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]})) 
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(2)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(3)]})) 
            , checker_inputx);
        
        // if stoptoken < buff rank -> don't do anything, continue to bufferize
        // if stoptoken = buff rank -> emit reference (can also store or not)
        // if stoptoken > buff rank -> send stop token - buff rank as token

        let hw_config = PPMUHwConfig {
            repeat_count: 1, 
        };

        let rt_config = VPMURtConfig { stop_token: 2 };

        let vmu00 = VPMU::new(
            // PPMU stuff
            hw_config,  
            vec![send_data_to_store_to_pmu1],
            vec![receive_data_to_store_from_pmu1],
            vec![send_data_to_load_to_pmu1],
            vec![receive_data_to_load_from_pmu1],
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
            3,
            1,
            

            // VPMU stuff
            vec![input_data_from_pcu, input_data_from_pcux],
            vec![token_output, token_outputx], 
            vec![token_input, token_inputx],
            vec![data_send_to_pcu, data_send_to_pcux],
            rt_config,

        );

        let gen1 = GeneratorContext::new(
            || 
            {0..0}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            , input_data_send1);

        let check1 = CustomCheckerContext::new(
            || (0..0).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            , checker_input1);

        
        let hw_config1 = PPMUHwConfig {
            repeat_count: 1, 
        };

        let rt_config1 = VPMURtConfig { stop_token: 1 };

        let vmu10 = VPMU::new(
            // PPMU stuff
            hw_config1,  
            vec![send_data_to_store_to_pmu0, send_data_to_store_to_pmu2_from_1],
            vec![receive_data_to_store_from_pmu0, receive_data_to_store_from_pmu2_at_1],
            vec![send_data_to_load_to_pmu0, send_data_to_load_to_pmu2_from_1],
            vec![receive_data_to_load_from_pmu0, receive_data_to_load_from_pmu2_at_1],
            vec![send_data_request_to_pmu0, send_data_request_to_pmu2_from_1],
            vec![receive_data_request_from_pmu0, receive_data_request_from_pmu2_at_1],
            vec![receive_free_space_request_from_pmu0, receive_free_space_request_from_pmu2_at_1],
            vec![send_free_space_response_to_pmu0, send_free_space_response_to_pmu2_from_1],
            vec![send_free_space_request_to_pmu0, send_free_space_request_to_pmu2_from_1],
            vec![receive_free_space_response_from_pmu0, receive_free_space_response_from_pmu2_at_1],
            vec![receive_deallocation_request_from_pmu0, receive_deallocation_request_from_pmu2_at_1],
            vec![send_deallocation_request_to_pmu0, send_deallocation_request_to_pmu2_from_1],
            1, 
            0,
            3, 
            1, 

            // VPMU stuff
            vec![input_data_from_pcu1],
            vec![token_output1],  
            vec![token_input1],
            vec![data_send_to_pcu1],
            rt_config1,

        );

        let gen2 = GeneratorContext::new(
            || 
            {0..0}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            , input_data_send2);

        let check2 = CustomCheckerContext::new(
            || (0..0).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            , checker_input2);

        
        let hw_config2 = PPMUHwConfig {
            repeat_count: 1, 
        };

        let rt_config2 = VPMURtConfig { stop_token: 1 };

        let vmu20 = VPMU::new(
            // PPMU stuff
            hw_config2,  
            vec![send_data_to_store_to_pmu1_from_2],
            vec![receive_data_to_store_from_pmu1_at_2],
            vec![send_data_to_load_to_pmu1_from_2],
            vec![receive_data_to_load_from_pmu1_at_2],
            vec![send_data_request_to_pmu1_from_2],
            vec![receive_data_request_from_pmu1_at_2],
            vec![receive_free_space_request_from_pmu1_at_2],
            vec![send_free_space_response_to_pmu1_from_2],
            vec![send_free_space_request_to_pmu1_from_2],
            vec![receive_free_space_response_from_pmu1_at_2],
            vec![receive_deallocation_request_from_pmu1_at_2],
            vec![send_deallocation_request_to_pmu1_from_2],
            2, 
            0,
            3, 
            1, 

            // VPMU stuff
            vec![input_data_from_pcu2],
            vec![token_output2], 
            vec![token_input2],
            vec![data_send_to_pcu2],
            rt_config2,

        );
        
        pgb.add_child(gen);
        pgb.add_child(genx);
        pgb.add_child(broadcast);
        // pgb.add_child(check_token);
        pgb.add_child(check);
        pgb.add_child(checkx);
        pgb.add_child(vmu00);
        pgb.add_child(vmu10);
        pgb.add_child(vmu20);
        
        pgb.add_child(gen1);
        pgb.add_child(check1);

        pgb.add_child(gen2);
        pgb.add_child(check2);

        let _executed = pgb
        .initialize(InitializationOptionsBuilder::default().build().unwrap())
        .unwrap()
        .run(RunOptions::default());

        // println!("{}", executed.elapsed_cycles().unwrap());

    }

    #[test]
    fn test_pmu_no_neighbors_read_twice() {

        let mut pgb = ProgramBuilder::default();

        let (input_data_send, input_data_from_pcu) = pgb.unbounded(); // input_data_send and token_input are not in the PMU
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

        let send_data_to_pmu_to_store = Vec::new();
        let receive_data_from_pmu_to_store = Vec::new();
        let send_data_to_pmu_to_load = Vec::new();
        let receive_data_from_pmu_to_load = Vec::new();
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

        let check = CustomCheckerContext::new(
            || (0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            .chain((0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input);

        let check2 = CustomCheckerContext::new(
            || (0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            .chain((0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input2);


        
        let hw_config = PPMUHwConfig {
            repeat_count: 1, 
        };

        let rt_config = VPMURtConfig { stop_token: 1 };

        let vmu00 = VPMU::new(
            // PPMU stuff
            hw_config,  
            send_data_to_pmu_to_store,
            receive_data_from_pmu_to_store,
            send_data_to_pmu_to_load,
            receive_data_from_pmu_to_load,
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
            1, 
            1,

            // VPMU stuff
            vec![input_data_from_pcu],
            vec![token_output], 
            vec![broadcast1_rcv, broadcast2_rcv],
            vec![data_send_to_pcu, data_send_to_pcu2],
            rt_config,

        );
        
        pgb.add_child(gen);
        pgb.add_child(check);
        pgb.add_child(check2);
        pgb.add_child(vmu00);

        let _executed = pgb
        .initialize(InitializationOptionsBuilder::default().build().unwrap())
        .unwrap()
        .run(RunOptions::default());

        // println!("{}", executed.elapsed_cycles().unwrap());

    }

    #[test]
    fn test_3_pmus_middle_stores_1_extra() {

        let mut pgb = ProgramBuilder::default();

        let (input_data_send, input_data_from_pcu) = pgb.unbounded();
        let (token_output, token_input) = pgb.unbounded();
        let (data_send_to_pcu, checker_input) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_to_load_to_pmu0, receive_data_to_load_from_pmu1) = pgb.unbounded();
        let (send_data_to_load_to_pmu1, receive_data_to_load_from_pmu0) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_to_load_to_pmu1_from_2, receive_data_to_load_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_to_load_to_pmu2_from_1, receive_data_to_load_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_to_store_to_pmu0, receive_data_to_store_from_pmu1) = pgb.unbounded();
        let (send_data_to_store_to_pmu1, receive_data_to_store_from_pmu0) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_to_store_to_pmu1_from_2, receive_data_to_store_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_to_store_to_pmu2_from_1, receive_data_to_store_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_request_to_pmu1, receive_data_request_from_pmu0) = pgb.unbounded();
        let (send_data_request_to_pmu0, receive_data_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_request_to_pmu1_from_2, receive_data_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_request_to_pmu2_from_1, receive_data_request_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_free_space_request_to_pmu1, receive_free_space_request_from_pmu0) = pgb.unbounded();
        let (send_free_space_request_to_pmu0, receive_free_space_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_free_space_request_to_pmu1_from_2, receive_free_space_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_free_space_request_to_pmu2_from_1, receive_free_space_request_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_free_space_response_to_pmu1, receive_free_space_response_from_pmu0) = pgb.unbounded();
        let (send_free_space_response_to_pmu0, receive_free_space_response_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_free_space_response_to_pmu1_from_2, receive_free_space_response_from_pmu2_at_1) = pgb.unbounded();
        let (send_free_space_response_to_pmu2_from_1, receive_free_space_response_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_deallocation_request_to_pmu1, receive_deallocation_request_from_pmu0) = pgb.unbounded();
        let (send_deallocation_request_to_pmu0, receive_deallocation_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_deallocation_request_to_pmu1_from_2, receive_deallocation_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_deallocation_request_to_pmu2_from_1, receive_deallocation_request_from_pmu1_at_2) = pgb.unbounded();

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

        let check = CustomCheckerContext::new(
            || (0..1).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input);
        
        let hw_config = PPMUHwConfig {
            repeat_count: 1, 
        };

        let rt_config = VPMURtConfig { stop_token: 1 };

        let vmu00 = VPMU::new(
            // PPMU stuff
            hw_config,  
            vec![send_data_to_store_to_pmu1],
            vec![receive_data_to_store_from_pmu1],
            vec![send_data_to_load_to_pmu1],
            vec![receive_data_to_load_from_pmu1],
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
            3,
            1,
            

            // VPMU stuff
            vec![input_data_from_pcu],
            vec![token_output], 
            vec![token_input],
            vec![data_send_to_pcu],
            rt_config,

        );

        let gen1 = GeneratorContext::new(
            || 
            {0..33}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , input_data_send1);

        let check1 = CustomCheckerContext::new(
            || (0..33).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input1);

        
        let hw_config1 = PPMUHwConfig {
            repeat_count: 1, 
        };

        let rt_config1 = VPMURtConfig { stop_token: 1 };

        let vmu10 = VPMU::new(
            // PPMU stuff
            hw_config1,  
            vec![send_data_to_store_to_pmu0, send_data_to_store_to_pmu2_from_1],
            vec![receive_data_to_store_from_pmu0, receive_data_to_store_from_pmu2_at_1],
            vec![send_data_to_load_to_pmu0, send_data_to_load_to_pmu2_from_1],
            vec![receive_data_to_load_from_pmu0, receive_data_to_load_from_pmu2_at_1],
            vec![send_data_request_to_pmu0, send_data_request_to_pmu2_from_1],
            vec![receive_data_request_from_pmu0, receive_data_request_from_pmu2_at_1],
            vec![receive_free_space_request_from_pmu0, receive_free_space_request_from_pmu2_at_1],
            vec![send_free_space_response_to_pmu0, send_free_space_response_to_pmu2_from_1],
            vec![send_free_space_request_to_pmu0, send_free_space_request_to_pmu2_from_1],
            vec![receive_free_space_response_from_pmu0, receive_free_space_response_from_pmu2_at_1],
            vec![receive_deallocation_request_from_pmu0, receive_deallocation_request_from_pmu2_at_1],
            vec![send_deallocation_request_to_pmu0, send_deallocation_request_to_pmu2_from_1],
            1, 
            0,
            3, 
            1, 

            // VPMU stuff
            vec![input_data_from_pcu1],
            vec![token_output1], 
            vec![token_input1],
            vec![data_send_to_pcu1],
            rt_config1,

        );

        let gen2 = GeneratorContext::new(
            || 
            {0..1}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , input_data_send2);

        let check2 = CustomCheckerContext::new(
            || (0..1).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input2);

        
        let hw_config2 = PPMUHwConfig {
            repeat_count: 1, 
        };

        let rt_config2 = VPMURtConfig { stop_token: 1 };

        let vmu20 = VPMU::new(
            // PPMU stuff
            hw_config2,  
            vec![send_data_to_store_to_pmu1_from_2],
            vec![receive_data_to_store_from_pmu1_at_2],
            vec![send_data_to_load_to_pmu1_from_2],
            vec![receive_data_to_load_from_pmu1_at_2],
            vec![send_data_request_to_pmu1_from_2],
            vec![receive_data_request_from_pmu1_at_2],
            vec![receive_free_space_request_from_pmu1_at_2],
            vec![send_free_space_response_to_pmu1_from_2],
            vec![send_free_space_request_to_pmu1_from_2],
            vec![receive_free_space_response_from_pmu1_at_2],
            vec![receive_deallocation_request_from_pmu1_at_2],
            vec![send_deallocation_request_to_pmu1_from_2],
            2, 
            0,
            3, 
            1, 

            // VPMU stuff
            vec![input_data_from_pcu2],
            vec![token_output2],  
            vec![token_input2],
            vec![data_send_to_pcu2],
            rt_config2,

        );
        
        pgb.add_child(gen);
        pgb.add_child(check);
        pgb.add_child(vmu00);
        pgb.add_child(vmu10);
        pgb.add_child(vmu20);
        
        pgb.add_child(gen1);
        pgb.add_child(check1);

        pgb.add_child(gen2);
        pgb.add_child(check2);

        let _executed = pgb
        .initialize(InitializationOptionsBuilder::default().build().unwrap())
        .unwrap()
        .run(RunOptions::default());

        // println!("{}", executed.elapsed_cycles().unwrap());

    }

    #[test]
    // 94 extra should run out of memory because of frames
    // 88 is max 32 + 28 + 28
    fn test_3_pmus_middle_stores_56_extra() {

        let mut pgb = ProgramBuilder::default();

        let (input_data_send, input_data_from_pcu) = pgb.unbounded();
        let (token_output, token_input) = pgb.unbounded();
        let (data_send_to_pcu, checker_input) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_to_load_to_pmu0, receive_data_to_load_from_pmu1) = pgb.unbounded();
        let (send_data_to_load_to_pmu1, receive_data_to_load_from_pmu0) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_to_load_to_pmu1_from_2, receive_data_to_load_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_to_load_to_pmu2_from_1, receive_data_to_load_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_to_store_to_pmu0, receive_data_to_store_from_pmu1) = pgb.unbounded();
        let (send_data_to_store_to_pmu1, receive_data_to_store_from_pmu0) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_to_store_to_pmu1_from_2, receive_data_to_store_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_to_store_to_pmu2_from_1, receive_data_to_store_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_request_to_pmu1, receive_data_request_from_pmu0) = pgb.unbounded();
        let (send_data_request_to_pmu0, receive_data_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_request_to_pmu1_from_2, receive_data_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_request_to_pmu2_from_1, receive_data_request_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_free_space_request_to_pmu1, receive_free_space_request_from_pmu0) = pgb.unbounded();
        let (send_free_space_request_to_pmu0, receive_free_space_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_free_space_request_to_pmu1_from_2, receive_free_space_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_free_space_request_to_pmu2_from_1, receive_free_space_request_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_free_space_response_to_pmu1, receive_free_space_response_from_pmu0) = pgb.unbounded();
        let (send_free_space_response_to_pmu0, receive_free_space_response_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_free_space_response_to_pmu1_from_2, receive_free_space_response_from_pmu2_at_1) = pgb.unbounded();
        let (send_free_space_response_to_pmu2_from_1, receive_free_space_response_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_deallocation_request_to_pmu1, receive_deallocation_request_from_pmu0) = pgb.unbounded();
        let (send_deallocation_request_to_pmu0, receive_deallocation_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_deallocation_request_to_pmu1_from_2, receive_deallocation_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_deallocation_request_to_pmu2_from_1, receive_deallocation_request_from_pmu1_at_2) = pgb.unbounded();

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

        let check = CustomCheckerContext::new(
            || (0..1).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input);
        
        let hw_config = PPMUHwConfig {
            repeat_count: 1, 
        };

        let rt_config = VPMURtConfig { stop_token: 1 };

        let vmu00 = VPMU::new(
            // PPMU stuff
            hw_config,  
            vec![send_data_to_store_to_pmu1],
            vec![receive_data_to_store_from_pmu1],
            vec![send_data_to_load_to_pmu1],
            vec![receive_data_to_load_from_pmu1],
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
            3,
            1,
            

            // VPMU stuff
            vec![input_data_from_pcu],
            vec![token_output], 
            vec![token_input],
            vec![data_send_to_pcu],
            rt_config,

        );

        let gen1 = GeneratorContext::new(
            || 
            {0..44}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , input_data_send1);

        let check1 = CustomCheckerContext::new(
            || (0..44).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input1);

        
        let hw_config1 = PPMUHwConfig {
            repeat_count: 1, 
        };

        let rt_config1 = VPMURtConfig { stop_token: 1 };

        let vmu10 = VPMU::new(
            // PPMU stuff
            hw_config1,  
            vec![send_data_to_store_to_pmu0, send_data_to_store_to_pmu2_from_1],
            vec![receive_data_to_store_from_pmu0, receive_data_to_store_from_pmu2_at_1],
            vec![send_data_to_load_to_pmu0, send_data_to_load_to_pmu2_from_1],
            vec![receive_data_to_load_from_pmu0, receive_data_to_load_from_pmu2_at_1],
            vec![send_data_request_to_pmu0, send_data_request_to_pmu2_from_1],
            vec![receive_data_request_from_pmu0, receive_data_request_from_pmu2_at_1],
            vec![receive_free_space_request_from_pmu0, receive_free_space_request_from_pmu2_at_1],
            vec![send_free_space_response_to_pmu0, send_free_space_response_to_pmu2_from_1],
            vec![send_free_space_request_to_pmu0, send_free_space_request_to_pmu2_from_1],
            vec![receive_free_space_response_from_pmu0, receive_free_space_response_from_pmu2_at_1],
            vec![receive_deallocation_request_from_pmu0, receive_deallocation_request_from_pmu2_at_1],
            vec![send_deallocation_request_to_pmu0, send_deallocation_request_to_pmu2_from_1],
            1, 
            0,
            3, 
            1, 

            // VPMU stuff
            vec![input_data_from_pcu1],
            vec![token_output1], 
            vec![token_input1],
            vec![data_send_to_pcu1],
            rt_config1,

        );

        let gen2 = GeneratorContext::new(
            || 
            {0..1}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , input_data_send2);

        let check2 = CustomCheckerContext::new(
            || (0..1).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input2);

        
        let hw_config2 = PPMUHwConfig {
            repeat_count: 1, 
        };

        let rt_config2 = VPMURtConfig { stop_token: 1 };

        let vmu20 = VPMU::new(
            // PPMU stuff
            hw_config2,  
            vec![send_data_to_store_to_pmu1_from_2],
            vec![receive_data_to_store_from_pmu1_at_2],
            vec![send_data_to_load_to_pmu1_from_2],
            vec![receive_data_to_load_from_pmu1_at_2],
            vec![send_data_request_to_pmu1_from_2],
            vec![receive_data_request_from_pmu1_at_2],
            vec![receive_free_space_request_from_pmu1_at_2],
            vec![send_free_space_response_to_pmu1_from_2],
            vec![send_free_space_request_to_pmu1_from_2],
            vec![receive_free_space_response_from_pmu1_at_2],
            vec![receive_deallocation_request_from_pmu1_at_2],
            vec![send_deallocation_request_to_pmu1_from_2],
            2, 
            0,
            3, 
            1, 

            // VPMU stuff
            vec![input_data_from_pcu2],
            vec![token_output2], 
            vec![token_input2],
            vec![data_send_to_pcu2],
            rt_config2,

        );
        
        pgb.add_child(gen);
        pgb.add_child(check);
        pgb.add_child(vmu00);
        pgb.add_child(vmu10);
        pgb.add_child(vmu20);
        
        pgb.add_child(gen1);
        pgb.add_child(check1);

        pgb.add_child(gen2);
        pgb.add_child(check2);

        let _executed = pgb
        .initialize(InitializationOptionsBuilder::default().build().unwrap())
        .unwrap()
        .run(RunOptions::default());

        // println!("{}", executed.elapsed_cycles().unwrap());

    }

    #[test]
    fn test_3_pmus_deadlock() {

        let mut pgb = ProgramBuilder::default();

        let (input_data_send, input_data_from_pcu) = pgb.unbounded();
        let (token_output, token_input) = pgb.unbounded();
        let (data_send_to_pcu, checker_input) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_to_load_to_pmu0, receive_data_to_load_from_pmu1) = pgb.unbounded();
        let (send_data_to_load_to_pmu1, receive_data_to_load_from_pmu0) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_to_load_to_pmu1_from_2, receive_data_to_load_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_to_load_to_pmu2_from_1, receive_data_to_load_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_to_store_to_pmu0, receive_data_to_store_from_pmu1) = pgb.unbounded();
        let (send_data_to_store_to_pmu1, receive_data_to_store_from_pmu0) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_to_store_to_pmu1_from_2, receive_data_to_store_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_to_store_to_pmu2_from_1, receive_data_to_store_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_request_to_pmu1, receive_data_request_from_pmu0) = pgb.unbounded();
        let (send_data_request_to_pmu0, receive_data_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_request_to_pmu1_from_2, receive_data_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_request_to_pmu2_from_1, receive_data_request_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_free_space_request_to_pmu1, receive_free_space_request_from_pmu0) = pgb.unbounded();
        let (send_free_space_request_to_pmu0, receive_free_space_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_free_space_request_to_pmu1_from_2, receive_free_space_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_free_space_request_to_pmu2_from_1, receive_free_space_request_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_free_space_response_to_pmu1, receive_free_space_response_from_pmu0) = pgb.unbounded();
        let (send_free_space_response_to_pmu0, receive_free_space_response_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_free_space_response_to_pmu1_from_2, receive_free_space_response_from_pmu2_at_1) = pgb.unbounded();
        let (send_free_space_response_to_pmu2_from_1, receive_free_space_response_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_deallocation_request_to_pmu1, receive_deallocation_request_from_pmu0) = pgb.unbounded();
        let (send_deallocation_request_to_pmu0, receive_deallocation_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_deallocation_request_to_pmu1_from_2, receive_deallocation_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_deallocation_request_to_pmu2_from_1, receive_deallocation_request_from_pmu1_at_2) = pgb.unbounded();

        let (input_data_send1, input_data_from_pcu1) = pgb.unbounded();
        let (token_output1, token_input1) = pgb.unbounded();
        let (data_send_to_pcu1, checker_input1) = pgb.unbounded();

        let (input_data_send2, input_data_from_pcu2) = pgb.unbounded();
        let (token_output2, token_input2) = pgb.unbounded();
        let (data_send_to_pcu2, checker_input2) = pgb.unbounded();

        let gen = GeneratorContext::new(
            || 
            {0..45}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , input_data_send);

        let check = CustomCheckerContext::new(
            || (0..45).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input);
        
        let hw_config = PPMUHwConfig {
            repeat_count: 1, 
        };

        let rt_config = VPMURtConfig { stop_token: 1 };

        let vmu00 = VPMU::new(
            // PPMU stuff
            hw_config,  
            vec![send_data_to_store_to_pmu1],
            vec![receive_data_to_store_from_pmu1],
            vec![send_data_to_load_to_pmu1],
            vec![receive_data_to_load_from_pmu1],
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
            3,
            1,
            

            // VPMU stuff
            vec![input_data_from_pcu],
            vec![token_output], 
            vec![token_input],
            vec![data_send_to_pcu],
            rt_config,

        );

        let gen1 = GeneratorContext::new(
            || 
            {0..45}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , input_data_send1);

        let check1 = CustomCheckerContext::new(
            || (0..45).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input1);

        
        let hw_config1 = PPMUHwConfig {
            repeat_count: 1, 
        };

        let rt_config1 = VPMURtConfig { stop_token: 1 };

        let vmu10 = VPMU::new(
            // PPMU stuff
            hw_config1,  
            vec![send_data_to_store_to_pmu0, send_data_to_store_to_pmu2_from_1],
            vec![receive_data_to_store_from_pmu0, receive_data_to_store_from_pmu2_at_1],
            vec![send_data_to_load_to_pmu0, send_data_to_load_to_pmu2_from_1],
            vec![receive_data_to_load_from_pmu0, receive_data_to_load_from_pmu2_at_1],
            vec![send_data_request_to_pmu0, send_data_request_to_pmu2_from_1],
            vec![receive_data_request_from_pmu0, receive_data_request_from_pmu2_at_1],
            vec![receive_free_space_request_from_pmu0, receive_free_space_request_from_pmu2_at_1],
            vec![send_free_space_response_to_pmu0, send_free_space_response_to_pmu2_from_1],
            vec![send_free_space_request_to_pmu0, send_free_space_request_to_pmu2_from_1],
            vec![receive_free_space_response_from_pmu0, receive_free_space_response_from_pmu2_at_1],
            vec![receive_deallocation_request_from_pmu0, receive_deallocation_request_from_pmu2_at_1],
            vec![send_deallocation_request_to_pmu0, send_deallocation_request_to_pmu2_from_1],
            1, 
            0,
            3, 
            1, 

            // VPMU stuff
            vec![input_data_from_pcu1],
            vec![token_output1],  
            vec![token_input1],
            vec![data_send_to_pcu1],
            rt_config1,

        );

        let gen2 = GeneratorContext::new(
            || 
            {0..0}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            , input_data_send2);

        let check2 = CustomCheckerContext::new(
            || (0..0).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            , checker_input2);

        
        let hw_config2 = PPMUHwConfig {
            repeat_count: 1, 
        };

        let rt_config2 = VPMURtConfig { stop_token: 1 };

        let vmu20 = VPMU::new(
            // PPMU stuff
            hw_config2,  
            vec![send_data_to_store_to_pmu1_from_2],
            vec![receive_data_to_store_from_pmu1_at_2],
            vec![send_data_to_load_to_pmu1_from_2],
            vec![receive_data_to_load_from_pmu1_at_2],
            vec![send_data_request_to_pmu1_from_2],
            vec![receive_data_request_from_pmu1_at_2],
            vec![receive_free_space_request_from_pmu1_at_2],
            vec![send_free_space_response_to_pmu1_from_2],
            vec![send_free_space_request_to_pmu1_from_2],
            vec![receive_free_space_response_from_pmu1_at_2],
            vec![receive_deallocation_request_from_pmu1_at_2],
            vec![send_deallocation_request_to_pmu1_from_2],
            2, 
            0,
            3, 
            1, 

            // VPMU stuff
            vec![input_data_from_pcu2],
            vec![token_output2], 
            vec![token_input2],
            vec![data_send_to_pcu2],
            rt_config2,

        );
        
        pgb.add_child(gen);
        pgb.add_child(check);
        pgb.add_child(vmu00);
        pgb.add_child(vmu10);
        pgb.add_child(vmu20);
        
        pgb.add_child(gen1);
        pgb.add_child(check1);

        pgb.add_child(gen2);
        pgb.add_child(check2);

        let _executed = pgb
        .initialize(InitializationOptionsBuilder::default().build().unwrap())
        .unwrap()
        .run(RunOptions::default());

        // println!("{}", executed.elapsed_cycles().unwrap());

    }


    // Using allocate_vpmus

    #[test]
    fn test_4x4_unused_pmus() {

        use crate::hwsim::hwlib::allocate_vpmus::create_vpmu_grid;
        let mut pgb = ProgramBuilder::default();
        
        // Create a 3x3 grid of VPMUs using your grid creation function
        let mut vpmu_grid = create_vpmu_grid(4, &mut pgb);
        
        // Create vectors to hold our generators and checkers so they live for the duration of the test
        let mut idx = 0;
        
        // First collect all the components we need
        for row in 0..4 {
            let row_components = std::mem::take(&mut vpmu_grid[row]);
            for elem in row_components {
                if let Some(mut vpmu) = elem {

                    let (input_data_send, input_data_from_pcu) = pgb.unbounded();
                    let (token_output, token_input) = pgb.unbounded();
                    let (data_send_to_pcu, checker_input) = pgb.unbounded();

                    let mut input_send = vec![input_data_send];
                    let mut data_recvs = vec![checker_input];
                    let token_recv = vec![Some(token_output)];
                    let data_req_senders = vec![token_input];

                    vpmu.rt_data.data_input_from_pcu = vec![input_data_from_pcu];
                    vpmu.rt_data.data_output_to_pcu = vec![data_send_to_pcu];
                    vpmu.rt_data.token_input = data_req_senders;
                    vpmu.rt_data.token_output = token_recv;

                    vpmu.rt_data.data_input_from_pcu.iter().for_each(|receiver| receiver.attach_receiver(&vpmu));
                    vpmu.rt_data.data_output_to_pcu.iter().for_each(|sender| sender.attach_sender(&vpmu));
                    vpmu.rt_data.token_input.iter().for_each(|receiver| receiver.attach_receiver(&vpmu));
                    vpmu.rt_data.token_output.iter().filter_map(|sender| sender.as_ref()).
                        for_each(|sender| sender.attach_sender(&vpmu));

                    vpmu.total_num_read_channels = 16;
                    
                    // Create generator that sends data to this VPMU
                    while input_send.len() > 0 {
                        let gen = GeneratorContext::new(
                            move || {
                                (0..0).map(move |x| ScalarVec { data: vec![Scalar::I32((x + idx * 10) as i32)] })
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::End]}))
                            },
                            input_send.remove(0)
                        );
                        pgb.add_child(gen);
                    }
                    
                    // Create checker that verifies output from this VPMU
                    while data_recvs.len() > 0 {
                        let check = CustomCheckerContext::new(
                            move || {
                                (0..0).map(move |x| ScalarVec { data: vec![Scalar::I32((x + idx * 10) as i32)] })
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::End]}))
                            },
                            data_recvs.remove(0)
                        );
                        pgb.add_child(check);
                    }
                    
                    // Store components
                    pgb.add_child(vpmu);

                    idx += 1;
                }
            }
        }
        
        // Run the simulation
        let _executed = pgb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());
    }

    #[test]
    fn test_4x4_no_spill_over() {
        use crate::hwsim::hwlib::allocate_vpmus::create_vpmu_grid;
        let mut pgb = ProgramBuilder::default();
        
        // Create a 3x3 grid of VPMUs using your grid creation function
        let mut vpmu_grid = create_vpmu_grid(4, &mut pgb);
        
        // Create vectors to hold our generators and checkers so they live for the duration of the test
        let mut idx = 0;
        
        // First collect all the components we need
        for row in 0..4 {
            let row_components = std::mem::take(&mut vpmu_grid[row]);
            for elem in row_components {
                if let Some(mut vpmu) = elem {

                    let (input_data_send, input_data_from_pcu) = pgb.unbounded();
                    let (token_output, token_input) = pgb.unbounded();
                    let (data_send_to_pcu, checker_input) = pgb.unbounded();

                    let mut input_send = vec![input_data_send];
                    let mut data_recvs = vec![checker_input];
                    let token_recv = vec![Some(token_output)];
                    let data_req_senders = vec![token_input];

                    vpmu.rt_data.data_input_from_pcu = vec![input_data_from_pcu];
                    vpmu.rt_data.data_output_to_pcu = vec![data_send_to_pcu];
                    vpmu.rt_data.token_input = data_req_senders;
                    vpmu.rt_data.token_output = token_recv;

                    vpmu.rt_data.data_input_from_pcu.iter().for_each(|receiver| receiver.attach_receiver(&vpmu));
                    vpmu.rt_data.data_output_to_pcu.iter().for_each(|sender| sender.attach_sender(&vpmu));
                    vpmu.rt_data.token_input.iter().for_each(|receiver| receiver.attach_receiver(&vpmu));
                    vpmu.rt_data.token_output.iter().filter_map(|sender| sender.as_ref()).
                        for_each(|sender| sender.attach_sender(&vpmu));

                    // Create generator that sends data to this VPMU
                    while input_send.len() > 0 {
                        let gen = GeneratorContext::new(
                            move || {
                                (0..15).map(move |x| ScalarVec { data: vec![Scalar::I32((x + idx * 10) as i32)] })
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                            },
                            input_send.remove(0)
                        );
                        pgb.add_child(gen);
                    }
                    
                    // Create checker that verifies output from this VPMU
                    while data_recvs.len() > 0 {
                        let check = CustomCheckerContext::new(
                            move || {
                                (0..15).map(move |x| ScalarVec { data: vec![Scalar::I32((x + idx * 10) as i32)] })
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                            },
                            data_recvs.remove(0)
                        );
                        pgb.add_child(check);
                    }

                    pgb.add_child(vpmu);

                    idx += 1;
                }
            }
        }
        
        // Run the simulation
        let _executed = pgb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());
    }

    // // Using allocate_vpmus

    #[test]
    fn test_4x4_spill_over() {
        use crate::hwsim::hwlib::allocate_vpmus::create_vpmu_grid;

        let mut pgb = ProgramBuilder::default();
        
        // Create a 4x4 grid of VPMUs using your grid creation function
        let mut vpmu_grid = create_vpmu_grid(4, &mut pgb);
        
        let mut idx = 0;
        
        // First collect all the components we need
        for row in 0..4 {
            let row_components = std::mem::take(&mut vpmu_grid[row]);
            for elem in row_components {
                if let Some(mut vpmu) = elem {

                    let (input_data_send, input_data_from_pcu) = pgb.unbounded();
                    let (token_output, token_input) = pgb.unbounded();
                    let (data_send_to_pcu, checker_input) = pgb.unbounded();

                    let mut input_send = vec![input_data_send];
                    let mut data_recvs = vec![checker_input];
                    let token_recv = vec![Some(token_output)];
                    let data_req_senders = vec![token_input];

                    vpmu.rt_data.data_input_from_pcu = vec![input_data_from_pcu];
                    vpmu.rt_data.data_output_to_pcu = vec![data_send_to_pcu];
                    vpmu.rt_data.token_input = data_req_senders;
                    vpmu.rt_data.token_output = token_recv;

                    vpmu.rt_data.data_input_from_pcu.iter().for_each(|receiver| receiver.attach_receiver(&vpmu));
                    vpmu.rt_data.data_output_to_pcu.iter().for_each(|sender| sender.attach_sender(&vpmu));
                    vpmu.rt_data.token_input.iter().for_each(|receiver| receiver.attach_receiver(&vpmu));
                    vpmu.rt_data.token_output.iter().filter_map(|sender| sender.as_ref()).
                        for_each(|sender| sender.attach_sender(&vpmu));
                
                    // Create generator that sends data to this VPMU
                    let mut num_stores = 7 ; // 2 * 15 left
                    if idx == 6 || idx == 9 || idx == 15 {
                        num_stores = 4 * 8 - 1;
                    }

                    // Create generator that sends data to this VPMU
                    while input_send.len() > 0 {
                        let gen = GeneratorContext::new(
                            move || {
                                (0..num_stores).map(move |x| ScalarVec { data: vec![Scalar::I32((x + idx * 10) as i32)] })
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                            },
                            input_send.remove(0)
                        );
                        pgb.add_child(gen);
                    }
                    
                    // Create checker that verifies output from this VPMU
                    while data_recvs.len() > 0 {
                        let check = CustomCheckerContext::new(
                            move || {
                                (0..num_stores).map(move |x| ScalarVec { data: vec![Scalar::I32((x + idx * 10) as i32)] })
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                            },
                            data_recvs.remove(0)
                        );
                        pgb.add_child(check);
                    }

                    pgb.add_child(vpmu);

                    idx += 1;
                }
            }
        }
        
        // Run the simulation
        let _executed = pgb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());
    }

    #[test]
    fn test_4x4_spill_over_and_repeat_reads() {
        use crate::hwsim::hwlib::allocate_vpmus::create_vpmu_grid;

        let mut pgb = ProgramBuilder::default();
        
        // Create a 4x4 grid of VPMUs using your grid creation function
        let mut vpmu_grid = create_vpmu_grid(4, &mut pgb);
        
        let mut idx = 0;
        
        // First collect all the components we need
        for row in 0..4 {
            let row_components = std::mem::take(&mut vpmu_grid[row]);
            for elem in row_components {
                if let Some(mut vpmu) = elem {

                    let (input_data_send, input_data_from_pcu) = pgb.unbounded();
                    let (token_output, token_input) = pgb.unbounded();
                    let (data_send_to_pcu, checker_input) = pgb.unbounded();

                    let mut input_send = vec![input_data_send];
                    let mut data_recvs = vec![checker_input];
                    let token_recv = vec![Some(token_output)];
                    let data_req_senders = vec![token_input];

                    vpmu.rt_data.data_input_from_pcu = vec![input_data_from_pcu];
                    vpmu.rt_data.data_output_to_pcu = vec![data_send_to_pcu];
                    vpmu.rt_data.token_input = data_req_senders;
                    vpmu.rt_data.token_output = token_recv;

                    vpmu.rt_data.data_input_from_pcu.iter().for_each(|receiver| receiver.attach_receiver(&vpmu));
                    vpmu.rt_data.data_output_to_pcu.iter().for_each(|sender| sender.attach_sender(&vpmu));
                    vpmu.rt_data.token_input.iter().for_each(|receiver| receiver.attach_receiver(&vpmu));
                    vpmu.rt_data.token_output.iter().filter_map(|sender| sender.as_ref()).
                        for_each(|sender| sender.attach_sender(&vpmu));
                
                    // Create generator that sends data to this VPMU
                    let mut num_stores = 7 ; // 2 * 15 left
                    if idx == 6 || idx == 9 || idx == 15 {
                        num_stores = 4 * 8 - 1;
                        vpmu.ppmu.hw_config.repeat_count = 2;
                    }

                    // Create generator that sends data to this VPMU
                    while input_send.len() > 0 {
                        let gen = GeneratorContext::new(
                            move || {
                                (0..num_stores).map(move |x| ScalarVec { data: vec![Scalar::I32((x + idx * 10) as i32)] })
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                            },
                            input_send.remove(0)
                        );
                        pgb.add_child(gen);
                    }
                    
                    // Create checker that verifies output from this VPMU
                    while data_recvs.len() > 0 {
                        if idx == 6 || idx == 9 || idx == 15 {
                            let check = CustomCheckerContext::new(
                                move || {
                                    (0..num_stores).map(move |x| ScalarVec { data: vec![Scalar::I32((x + idx * 10) as i32)] })
                                    .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                                    .chain((0..num_stores).map(move |x| ScalarVec { data: vec![Scalar::I32((x + idx * 10) as i32)] }))
                                    .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                                },
                                data_recvs.remove(0)
                            );
                            pgb.add_child(check);
                        } else {
                            let check = CustomCheckerContext::new(
                                move || {
                                    (0..num_stores).map(move |x| ScalarVec { data: vec![Scalar::I32((x + idx * 10) as i32)] })
                                    .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                                },
                                data_recvs.remove(0)
                            );
                            pgb.add_child(check);
                        }
                    }

                    pgb.add_child(vpmu);

                    idx += 1;
                }
            }
        }
        
        // Run the simulation
        let _executed = pgb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());
    }

    #[test]
    fn permute_4x4_simple() {
        use crate::hwsim::hwlib::allocate_vpmus::create_vpmu_grid;

        let mut pgb = ProgramBuilder::default();
        
        // Create a 4x4 grid of VPMUs using your grid creation function
        let mut vpmu_grid = create_vpmu_grid(4, &mut pgb);
        
        let mut idx = 0;
        
        // First collect all the components we need
        for row in 0..4 {
            let row_components = std::mem::take(&mut vpmu_grid[row]);
            for elem in row_components {
                if let Some(mut vpmu) = elem {

                    let (input_data_send, input_data_from_pcu) = pgb.unbounded();
                    let (token_output, token_input) = pgb.unbounded();
                    let (data_send_to_pcu, checker_input) = pgb.unbounded();

                    let mut input_send = vec![input_data_send];
                    let mut data_recvs = vec![checker_input];
                    let token_recv = vec![Some(token_output)];
                    let data_req_senders = vec![token_input];

                    vpmu.rt_data.data_input_from_pcu = vec![input_data_from_pcu];
                    vpmu.rt_data.data_output_to_pcu = vec![data_send_to_pcu];
                    vpmu.rt_data.token_input = data_req_senders;
                    vpmu.rt_data.token_output = token_recv;

                    vpmu.rt_data.data_input_from_pcu.iter().for_each(|receiver| receiver.attach_receiver(&vpmu));
                    vpmu.rt_data.data_output_to_pcu.iter().for_each(|sender| sender.attach_sender(&vpmu));
                    vpmu.rt_data.token_input.iter().for_each(|receiver| receiver.attach_receiver(&vpmu));
                    vpmu.rt_data.token_output.iter().filter_map(|sender| sender.as_ref()).
                        for_each(|sender| sender.attach_sender(&vpmu));

                    vpmu.rt_config.stop_token = 3;
                    if idx == 7 {                        
                        vpmu.permute = vec![2, 0, 1];
                    }
                    // Create generator that sends data to this VPMU
                    while input_send.len() > 0 {
                        let gen = GeneratorContext::new(
                            move || {
                                (1..4).map(move |x| ScalarVec { data: vec![Scalar::I32((x) as i32)] })
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                                .chain((4..7).map(move |x| ScalarVec { data: vec![Scalar::I32((x) as i32)] }))
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(2)]}))
                                .chain((7..10).map(move |x| ScalarVec { data: vec![Scalar::I32((x) as i32)] }))
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                                .chain((10..13).map(move |x| ScalarVec { data: vec![Scalar::I32((x) as i32)] }))
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(2)]}))
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(3)]}))
                            },
                            input_send.remove(0)
                        );
                        pgb.add_child(gen);
                    }
                    
                    // Create checker that verifies output from this VPMU
                    while data_recvs.len() > 0 {
                        if idx == 7 {
                            let check = CustomCheckerContext::new(
                                move || {
                                    (0..1).map(|_| ScalarVec { data: vec![Scalar::I32(1), Scalar::I32(4), Scalar::StopToken(1), Scalar::I32(7), Scalar::I32(10), Scalar::StopToken(1), Scalar::StopToken(2),
                                        Scalar::I32(2), Scalar::I32(5), Scalar::StopToken(1), Scalar::I32(8), Scalar::I32(11), Scalar::StopToken(1), Scalar::StopToken(2), 
                                        Scalar::I32(3), Scalar::I32(6), Scalar::StopToken(1), Scalar::I32(9), Scalar::I32(12), Scalar::StopToken(1), Scalar::StopToken(2), Scalar::StopToken(3)] } )
                                },
                                data_recvs.remove(0)
                            );
                            pgb.add_child(check);
                        } else {
                            let check = CustomCheckerContext::new(
                                move || {
                                (1..4).map(move |x| ScalarVec { data: vec![Scalar::I32((x) as i32)] })
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                                .chain((4..7).map(move |x| ScalarVec { data: vec![Scalar::I32((x) as i32)] }))
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(2)]}))
                                .chain((7..10).map(move |x| ScalarVec { data: vec![Scalar::I32((x) as i32)] }))
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                                .chain((10..13).map(move |x| ScalarVec { data: vec![Scalar::I32((x) as i32)] }))
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(2)]}))
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(3)]}))
                                },
                                data_recvs.remove(0)
                            );
                            pgb.add_child(check);
                        }
                    }

                    pgb.add_child(vpmu);

                    idx += 1;
                }
            }
        }
        
        // Run the simulation
        let _executed = pgb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());
    }

    #[test]
    fn permute_4x4_transpose() {
        use crate::hwsim::hwlib::allocate_vpmus::create_vpmu_grid;

        let mut pgb = ProgramBuilder::default();
        
        // Create a 4x4 grid of VPMUs using your grid creation function
        let mut vpmu_grid = create_vpmu_grid(4, &mut pgb);
        
        let mut idx = 0;
        
        // First collect all the components we need
        for row in 0..4 {
            let row_components = std::mem::take(&mut vpmu_grid[row]);
            for elem in row_components {
                if let Some(mut vpmu) = elem {

                    let (input_data_send, input_data_from_pcu) = pgb.unbounded();
                    let (token_output, token_input) = pgb.unbounded();
                    let (data_send_to_pcu, checker_input) = pgb.unbounded();

                    let mut input_send = vec![input_data_send];
                    let mut data_recvs = vec![checker_input];
                    let token_recv = vec![Some(token_output)];
                    let data_req_senders = vec![token_input];

                    vpmu.rt_data.data_input_from_pcu = vec![input_data_from_pcu];
                    vpmu.rt_data.data_output_to_pcu = vec![data_send_to_pcu];
                    vpmu.rt_data.token_input = data_req_senders;
                    vpmu.rt_data.token_output = token_recv;

                    vpmu.rt_data.data_input_from_pcu.iter().for_each(|receiver| receiver.attach_receiver(&vpmu));
                    vpmu.rt_data.data_output_to_pcu.iter().for_each(|sender| sender.attach_sender(&vpmu));
                    vpmu.rt_data.token_input.iter().for_each(|receiver| receiver.attach_receiver(&vpmu));
                    vpmu.rt_data.token_output.iter().filter_map(|sender| sender.as_ref()).
                        for_each(|sender| sender.attach_sender(&vpmu));

                    vpmu.rt_config.stop_token = 2;
                    if idx == 7 {                        
                        vpmu.permute = vec![1, 0];
                    }
                    // Create generator that sends data to this VPMU
                    while input_send.len() > 0 {
                        let gen = GeneratorContext::new(
                            move || {
                                (1..4).map(move |x| ScalarVec { data: vec![Scalar::I32((x) as i32)] })
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                                .chain((4..7).map(move |x| ScalarVec { data: vec![Scalar::I32((x) as i32)] }))
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(2)]}))                                
                            },
                            input_send.remove(0)
                        );
                        pgb.add_child(gen);
                    }
                    
                    // Create checker that verifies output from this VPMU
                    while data_recvs.len() > 0 {
                        if idx == 7 {
                            let check = CustomCheckerContext::new(
                                move || {
                                    (0..1).map(|_| ScalarVec { data: vec![Scalar::I32(1), Scalar::I32(4), Scalar::StopToken(1), Scalar::I32(2), Scalar::I32(5), Scalar::StopToken(1), Scalar::I32(3), Scalar::I32(6), Scalar::StopToken(1), Scalar::StopToken(2)] } )
                                },
                                data_recvs.remove(0)
                            );
                            pgb.add_child(check);
                        } else {
                            let check = CustomCheckerContext::new(
                                move || {
                                (1..4).map(move |x| ScalarVec { data: vec![Scalar::I32((x) as i32)] })
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                                .chain((4..7).map(move |x| ScalarVec { data: vec![Scalar::I32((x) as i32)] }))
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(2)]}))
                                },
                                data_recvs.remove(0)
                            );
                            pgb.add_child(check);
                        }
                    }

                    pgb.add_child(vpmu);

                    idx += 1;
                }
            }
        }
        
        // Run the simulation
        let _executed = pgb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());
    }

    #[test]
    fn permute_4x4_large() {
        use crate::hwsim::hwlib::allocate_vpmus::create_vpmu_grid;

        let mut pgb = ProgramBuilder::default();
        
        // Create a 4x4 grid of VPMUs using your grid creation function
        let mut vpmu_grid = create_vpmu_grid(4, &mut pgb);
        
        let mut idx = 0;
        
        // First collect all the components we need
        for row in 0..4 {
            let row_components = std::mem::take(&mut vpmu_grid[row]);
            for elem in row_components {
                if let Some(mut vpmu) = elem {
                    let (input_data_send, input_data_from_pcu) = pgb.unbounded();
                    let (token_output, token_input) = pgb.unbounded();
                    let (data_send_to_pcu, checker_input) = pgb.unbounded();

                    let mut input_send = vec![input_data_send];
                    let mut data_recvs = vec![checker_input];
                    let token_recv = vec![Some(token_output)];
                    let data_req_senders = vec![token_input];

                    vpmu.rt_data.data_input_from_pcu = vec![input_data_from_pcu];
                    vpmu.rt_data.data_output_to_pcu = vec![data_send_to_pcu];
                    vpmu.rt_data.token_input = data_req_senders;
                    vpmu.rt_data.token_output = token_recv;

                    vpmu.rt_data.data_input_from_pcu.iter().for_each(|receiver| receiver.attach_receiver(&vpmu));
                    vpmu.rt_data.data_output_to_pcu.iter().for_each(|sender| sender.attach_sender(&vpmu));
                    vpmu.rt_data.token_input.iter().for_each(|receiver| receiver.attach_receiver(&vpmu));
                    vpmu.rt_data.token_output.iter().filter_map(|sender| sender.as_ref()).
                        for_each(|sender| sender.attach_sender(&vpmu));

                    vpmu.rt_config.stop_token = 3;
                    if idx == 7 {                        
                        vpmu.permute = vec![2, 0, 1];
                    }
                    // Create generator that sends data to this VPMU
                    while input_send.len() > 0 {
                        if idx == 7 {
                            let gen = GeneratorContext::new(
                                move || {
                                    (0..10).map(move |x| ScalarVec { data: vec![Scalar::I32((x) as i32)] })
                                    .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                                    .chain((10..20).map(move |x| ScalarVec { data: vec![Scalar::I32((x) as i32)] }))
                                    .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                                    .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(2)]}))
                                    .chain((20..30).map(move |x| ScalarVec { data: vec![Scalar::I32((x) as i32)] }))
                                    .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                                    .chain((30..40).map(move |x| ScalarVec { data: vec![Scalar::I32((x) as i32)] }))
                                    .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                                    .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(2)]}))
                                    .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(3)]}))
                                },
                                input_send.remove(0)
                            );
                            pgb.add_child(gen);
                        } else {
                            let gen = GeneratorContext::new(
                                move || {
                                    (0..0).map(move |x| ScalarVec { data: vec![Scalar::I32((x + idx * 10) as i32)] })
                                },
                                input_send.remove(0)
                            );
                            pgb.add_child(gen);
                        }
                        
                    }
                    
                    // Create checker that verifies output from this VPMU
                    while data_recvs.len() > 0 {
                        if idx == 7 {
                            let check = CustomCheckerContext::new(
                                move || {
                                    (0..1).map(|_| ScalarVec {
                                        data: vec![
                                            Scalar::I32(0),  Scalar::I32(10), Scalar::StopToken(1),
                                            Scalar::I32(20), Scalar::I32(30), Scalar::StopToken(1),
                                            Scalar::StopToken(2),
                                            Scalar::I32(1),  Scalar::I32(11), Scalar::StopToken(1),
                                            Scalar::I32(21), Scalar::I32(31), Scalar::StopToken(1),
                                            Scalar::StopToken(2),
                                            Scalar::I32(2),  Scalar::I32(12), Scalar::StopToken(1),
                                            Scalar::I32(22), Scalar::I32(32), Scalar::StopToken(1),
                                            Scalar::StopToken(2),
                                            Scalar::I32(3),  Scalar::I32(13), Scalar::StopToken(1),
                                            Scalar::I32(23), Scalar::I32(33), Scalar::StopToken(1),
                                            Scalar::StopToken(2),
                                            Scalar::I32(4),  Scalar::I32(14), Scalar::StopToken(1),
                                            Scalar::I32(24), Scalar::I32(34), Scalar::StopToken(1),
                                            Scalar::StopToken(2),
                                            Scalar::I32(5),  Scalar::I32(15), Scalar::StopToken(1),
                                            Scalar::I32(25), Scalar::I32(35), Scalar::StopToken(1),
                                            Scalar::StopToken(2),
                                            Scalar::I32(6),  Scalar::I32(16), Scalar::StopToken(1),
                                            Scalar::I32(26), Scalar::I32(36), Scalar::StopToken(1),
                                            Scalar::StopToken(2),
                                            Scalar::I32(7),  Scalar::I32(17), Scalar::StopToken(1),
                                            Scalar::I32(27), Scalar::I32(37), Scalar::StopToken(1),
                                            Scalar::StopToken(2),
                                            Scalar::I32(8),  Scalar::I32(18), Scalar::StopToken(1),
                                            Scalar::I32(28), Scalar::I32(38), Scalar::StopToken(1),
                                            Scalar::StopToken(2),
                                            Scalar::I32(9),  Scalar::I32(19), Scalar::StopToken(1),
                                            Scalar::I32(29), Scalar::I32(39), Scalar::StopToken(1),
                                            Scalar::StopToken(2),
                                            Scalar::StopToken(3),
                                        ]
                                    })
                                },
                                data_recvs.remove(0)
                            );
                            pgb.add_child(check);
                        } else {
                            let check = CustomCheckerContext::new(
                                move || {
                                    (0..0).map(move |x| ScalarVec { data: vec![Scalar::I32((x + idx * 10) as i32)] })
                                },
                                data_recvs.remove(0)
                            );
                            pgb.add_child(check);
                        }
                    }

                    pgb.add_child(vpmu);

                    idx += 1;
                }
            }
        }
        
        // Run the simulation
        let _executed = pgb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());
    }

    #[test]
    fn permute_4x4_weird_shape() {
        use crate::hwsim::hwlib::allocate_vpmus::create_vpmu_grid;

        let mut pgb = ProgramBuilder::default();
        
        // Create a 4x4 grid of VPMUs using your grid creation function
        let mut vpmu_grid = create_vpmu_grid(4, &mut pgb);
        
        let mut idx = 0;
        
        // First collect all the components we need
        for row in 0..4 {
            let row_components = std::mem::take(&mut vpmu_grid[row]);
            for elem in row_components {
                if let Some(mut vpmu) = elem {

                    let (input_data_send, input_data_from_pcu) = pgb.unbounded();
                    let (token_output, token_input) = pgb.unbounded();
                    let (data_send_to_pcu, checker_input) = pgb.unbounded();

                    let mut input_send = vec![input_data_send];
                    let mut data_recvs = vec![checker_input];
                    let token_recv = vec![Some(token_output)];
                    let data_req_senders = vec![token_input];

                    vpmu.rt_data.data_input_from_pcu = vec![input_data_from_pcu];
                    vpmu.rt_data.data_output_to_pcu = vec![data_send_to_pcu];
                    vpmu.rt_data.token_input = data_req_senders;
                    vpmu.rt_data.token_output = token_recv;

                    vpmu.rt_data.data_input_from_pcu.iter().for_each(|receiver| receiver.attach_receiver(&vpmu));
                    vpmu.rt_data.data_output_to_pcu.iter().for_each(|sender| sender.attach_sender(&vpmu));
                    vpmu.rt_data.token_input.iter().for_each(|receiver| receiver.attach_receiver(&vpmu));
                    vpmu.rt_data.token_output.iter().filter_map(|sender| sender.as_ref()).
                        for_each(|sender| sender.attach_sender(&vpmu));

                    vpmu.total_num_read_channels = 32;

                    if idx == 7 {                        
                        vpmu.permute = vec![2, 3, 1, 0]; // permute [A, B, C, D] → [C, D, B, A]
                    }
                    vpmu.rt_config.stop_token = 4;

                    while input_send.len() > 0 {
                        let gen = GeneratorContext::new(
                            move || {
                                (0..32)
                                    .map(|x| ScalarVec { data: vec![Scalar::I32(100 + x)] }) // fun data
                                    .enumerate()
                                    .flat_map(|(i, val)| {
                                        let mut v = vec![val];

                                        // original shape: [2, 2, 4, 2] (A, B, C, D)
                                        // permuted shape: [4, 2, 2, 2] (C, D, B, A)
                                        let a = i % 2;
                                        let b = (i / 2) % 2;
                                        let d = (i / 4) % 4;
                                        let c = (i / 16) % 2;

                                        // stop tokens: innermost → outermost
                                        if a == 1 { v.push(ScalarVec { data: vec![Scalar::StopToken(1)] }); }
                                        if b == 1 && a == 1 { v.push(ScalarVec { data: vec![Scalar::StopToken(2)] }); }
                                        if d == 3 && b == 1 && a == 1 { v.push(ScalarVec { data: vec![Scalar::StopToken(3)] }); }
                                        if c == 1 && d == 3 && b == 1 && a == 1 {
                                            v.push(ScalarVec { data: vec![Scalar::StopToken(4)] });
                                        }

                                        v.push(ScalarVec { data: vec![Scalar::End] });

                                        v.into_iter()
                                    })
                            },
                            input_send.remove(0),
                        );
                        pgb.add_child(gen);
                    }
                    
                    // Create checker that verifies output from this VPMU
                    while data_recvs.len() > 0 {
                        if idx == 7 {
                            let check = CustomCheckerContext::new(
                            move || {
                                (0..1).map(|_| ScalarVec {
                                    data: vec![
                                        Scalar::I32(100),
                                        Scalar::I32(116),
                                        Scalar::StopToken(1),
                                        Scalar::I32(104),
                                        Scalar::I32(120),
                                        Scalar::StopToken(1),
                                        Scalar::I32(108),
                                        Scalar::I32(124),
                                        Scalar::StopToken(1),
                                        Scalar::I32(112),
                                        Scalar::I32(128),
                                        Scalar::StopToken(1),
                                        Scalar::StopToken(2),
                                        Scalar::I32(101),
                                        Scalar::I32(117),
                                        Scalar::StopToken(1),
                                        Scalar::I32(105),
                                        Scalar::I32(121),
                                        Scalar::StopToken(1),
                                        Scalar::I32(109),
                                        Scalar::I32(125),
                                        Scalar::StopToken(1),
                                        Scalar::I32(113),
                                        Scalar::I32(129),
                                        Scalar::StopToken(1),
                                        Scalar::StopToken(2),
                                        Scalar::StopToken(3),                                        
                                        Scalar::I32(102),
                                        Scalar::I32(118),
                                        Scalar::StopToken(1),
                                        Scalar::I32(106),
                                        Scalar::I32(122),
                                        Scalar::StopToken(1),
                                        Scalar::I32(110),
                                        Scalar::I32(126),
                                        Scalar::StopToken(1),
                                        Scalar::I32(114),
                                        Scalar::I32(130),
                                        Scalar::StopToken(1),
                                        Scalar::StopToken(2),
                                        Scalar::I32(103),
                                        Scalar::I32(119),
                                        Scalar::StopToken(1),
                                        Scalar::I32(107),
                                        Scalar::I32(123),
                                        Scalar::StopToken(1),
                                        Scalar::I32(111),
                                        Scalar::I32(127),
                                        Scalar::StopToken(1),
                                        Scalar::I32(115),
                                        Scalar::I32(131),
                                        Scalar::StopToken(1),
                                        Scalar::StopToken(2),
                                        Scalar::StopToken(3),
                                        Scalar::StopToken(4),
                                        Scalar::End,
                                    ]
                                })
                            },
                                data_recvs.remove(0)
                            );
                            pgb.add_child(check);
                        } else {
                            let check = CustomCheckerContext::new(
                                move || {
                                    (0..32)
                                        .map(|x| ScalarVec { data: vec![Scalar::I32(100 + x)] }) // fun data
                                        .enumerate()
                                        .flat_map(|(i, val)| {
                                            let mut v = vec![val];

                                            // original shape: [2, 2, 2, 4] (A, B, C, D)
                                            // permuted shape: [2, 4, 2, 2] (C, D, B, A)
                                            let a = i % 2;
                                            let b = (i / 2) % 2;
                                            let d = (i / 4) % 4;
                                            let c = (i / 16) % 2;

                                            // stop tokens: innermost → outermost
                                            if a == 1 { v.push(ScalarVec { data: vec![Scalar::StopToken(1)] }); }
                                            if b == 1 && a == 1 { v.push(ScalarVec { data: vec![Scalar::StopToken(2)] }); }
                                            if d == 3 && b == 1 && a == 1 { v.push(ScalarVec { data: vec![Scalar::StopToken(3)] }); }
                                            if c == 1 && d == 3 && b == 1 && a == 1 {
                                                v.push(ScalarVec { data: vec![Scalar::StopToken(4)] });
                                            }

                                            v.push(ScalarVec { data: vec![Scalar::End] });

                                            v.into_iter()
                                        })
                                },
                                data_recvs.remove(0)
                            );
                            pgb.add_child(check);
                        }
                    }

                    pgb.add_child(vpmu);

                    idx += 1;
                }
            }
        }
        
        // Run the simulation
        let _executed = pgb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());
    }


    #[test]
    fn test_4x4_off_chip() {
        use crate::hwsim::hwlib::allocate_vpmus::create_vpmu_grid;

        let mut pgb = ProgramBuilder::default();
        
        // Create a 4x4 grid of VPMUs using your grid creation function
        let mut vpmu_grid = create_vpmu_grid(4, &mut pgb);
        
        let mut idx = 0;
        
        // First collect all the components we need
        for row in 0..4 {
            let row_components = std::mem::take(&mut vpmu_grid[row]);
            for elem in row_components {
                if let Some(mut vpmu) = elem {

                    let (input_data_send, input_data_from_pcu) = pgb.unbounded();
                    let (token_output, token_input) = pgb.unbounded();
                    let (data_send_to_pcu, checker_input) = pgb.unbounded();

                    let mut input_send = vec![input_data_send];
                    let mut data_recvs = vec![checker_input];
                    let token_recv = vec![Some(token_output)];
                    let data_req_senders = vec![token_input];

                    vpmu.rt_data.data_input_from_pcu = vec![input_data_from_pcu];
                    vpmu.rt_data.data_output_to_pcu = vec![data_send_to_pcu];
                    vpmu.rt_data.token_input = data_req_senders;
                    vpmu.rt_data.token_output = token_recv;

                    vpmu.rt_data.data_input_from_pcu.iter().for_each(|receiver| receiver.attach_receiver(&vpmu));
                    vpmu.rt_data.data_output_to_pcu.iter().for_each(|sender| sender.attach_sender(&vpmu));
                    vpmu.rt_data.token_input.iter().for_each(|receiver| receiver.attach_receiver(&vpmu));
                    vpmu.rt_data.token_output.iter().filter_map(|sender| sender.as_ref()).
                        for_each(|sender| sender.attach_sender(&vpmu));

                    vpmu.total_num_read_channels = 16;
                
                    // Create generator that sends data to this VPMU
                    let mut num_stores = 0;

                    if idx == 7 || idx == 9 {
                        num_stores = MEMORY_SIZE * 30;
                    }

                    // Create generator that sends data to this VPMU
                    while input_send.len() > 0 {
                        let gen = GeneratorContext::new(
                            move || {
                                (0..num_stores).map(move |x| ScalarVec { data: vec![Scalar::I32((x + idx * 10) as i32)] })
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::End]}))
                            },
                            input_send.remove(0)
                        );
                        pgb.add_child(gen);
                    }
                    
                    // Create checker that verifies output from this VPMU
                    while data_recvs.len() > 0 {
                        let check = CustomCheckerContext::new(
                            move || {
                                (0..num_stores).map(move |x| ScalarVec { data: vec![Scalar::I32((x + idx * 10) as i32)] })
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::End]}))
                            },
                            data_recvs.remove(0)
                        );
                        pgb.add_child(check);
                    }

                    pgb.add_child(vpmu);

                    idx += 1;
                }
            }
        }
        
        // Run the simulation
        let _executed = pgb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());
    }
}
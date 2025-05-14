// Testing
// Note that running all tests at once doesn't pass because the atomic PMU_REFERENCE_COUNT doesn't reset between tests
#[cfg(test)]
mod tests {
    use std::sync::Arc;
    use crate::hwsim::scalar::Scalar;
    use crate::hwsim::types::ScalarVec;
    use crate::hwsim::hwlib::pmu_testing::pmu_testing_funcs::{create_generator, create_checker}; 
    use crate::hwsim::hwlib::ppmu::{VPMU, PPMUHwConfig, VPMURtConfig};
    use dam::simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions};
    use dam::utility_contexts::BroadcastContext;
    use ramulator_wrapper::RamulatorWrapper;

    fn build_channels(pgb: &mut ProgramBuilder) -> (Vec<()>, Arc<RamulatorWrapper>) {
        let ramulator = RamulatorWrapper::new("external/ramulator2_wrapper/configs/hbm2.yaml");
        let ramulator_arc = Arc::new(ramulator);
        (Vec::new(), ramulator_arc)
    }

    fn build_3pmu_test<F: FnOnce(&mut ProgramBuilder, Arc<RamulatorWrapper>)>(test_logic: F) {
        let mut pgb = ProgramBuilder::default();
        let (_, ramulator_arc) = build_channels(&mut pgb);
        test_logic(&mut pgb, ramulator_arc);

        let _executed = pgb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());
    }

    #[test]
    fn test_3_pmus() {
        build_3pmu_test(|pgb, ram| {
            // Generators
            let (gen_tx_a, gen_rx_a) = pgb.unbounded();
            let gen_a = create_generator(|| {
                (0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x * 10)] })
                    .chain(std::iter::once(ScalarVec { data: vec![Scalar::StopToken(1)] }))
                    .chain(std::iter::once(ScalarVec { data: vec![Scalar::StopToken(2)] }))
                    .chain((0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x * 10)] }))
                    .chain(std::iter::once(ScalarVec { data: vec![Scalar::StopToken(1)] }))
                    .chain(std::iter::once(ScalarVec { data: vec![Scalar::StopToken(2)] }))
                    .chain(std::iter::once(ScalarVec { data: vec![Scalar::StopToken(3)] }))
                    .chain(std::iter::once(ScalarVec { data: vec![Scalar::End] }))
            }, gen_tx_a);

            let (gen_tx_b, gen_rx_b) = pgb.unbounded();
            let gen_b = create_generator(|| {
                (0..17).map(|x| ScalarVec { data: vec![Scalar::I32(x)] })
                    .chain(std::iter::once(ScalarVec { data: vec![Scalar::StopToken(1)] }))
                    .chain(std::iter::once(ScalarVec { data: vec![Scalar::StopToken(2)] }))
                    .chain((0..17).map(|x| ScalarVec { data: vec![Scalar::I32(x)] }))
                    .chain(std::iter::once(ScalarVec { data: vec![Scalar::StopToken(1)] }))
                    .chain(std::iter::once(ScalarVec { data: vec![Scalar::StopToken(2)] }))
                    .chain(std::iter::once(ScalarVec { data: vec![Scalar::StopToken(3)] }))
                    .chain(std::iter::once(ScalarVec { data: vec![Scalar::End] }))
            }, gen_tx_b);

            // Checkers
            let (chk_tx_a, chk_rx_a) = pgb.unbounded();
            let chk_a = create_checker(|| {
                (0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x * 10)] })
                    .chain(std::iter::once(ScalarVec { data: vec![Scalar::StopToken(1)] }))
                    .chain(std::iter::once(ScalarVec { data: vec![Scalar::StopToken(2)] }))
                    .chain((0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x * 10)] }))
                    .chain(std::iter::once(ScalarVec { data: vec![Scalar::StopToken(1)] }))
                    .chain(std::iter::once(ScalarVec { data: vec![Scalar::StopToken(2)] }))
                    .chain(std::iter::once(ScalarVec { data: vec![Scalar::StopToken(3)] }))
                    .chain(std::iter::once(ScalarVec { data: vec![Scalar::End] }))
            }, chk_rx_a);

            let (chk_tx_b, chk_rx_b) = pgb.unbounded();
            let chk_b = create_checker(|| {
                (0..17).map(|x| ScalarVec { data: vec![Scalar::I32(x)] })
                    .chain(std::iter::once(ScalarVec { data: vec![Scalar::StopToken(1)] }))
                    .chain(std::iter::once(ScalarVec { data: vec![Scalar::StopToken(2)] }))
                    .chain((0..17).map(|x| ScalarVec { data: vec![Scalar::I32(x)] }))
                    .chain(std::iter::once(ScalarVec { data: vec![Scalar::StopToken(1)] }))
                    .chain(std::iter::once(ScalarVec { data: vec![Scalar::StopToken(2)] }))
                    .chain(std::iter::once(ScalarVec { data: vec![Scalar::StopToken(3)] }))
                    .chain(std::iter::once(ScalarVec { data: vec![Scalar::End] }))
            }, chk_rx_b);

            // Token routing
            let (tok_out_a, tok_in_a) = pgb.unbounded();
            let (tok_out_b, tok_in_b) = pgb.unbounded();
            let (broadcast_snd, broadcast_rcv) = pgb.unbounded();
            let mut broadcast = BroadcastContext::new(tok_in_a);
            broadcast.add_target(broadcast_snd);

            // PMU 0
            let vmu0 = VPMU::new(
                PPMUHwConfig { repeat_count: 1 },
                vec![], vec![], vec![], vec![],
                vec![], vec![], vec![], vec![],
                vec![], vec![], vec![], vec![],
                0, 0, 3, 1,
                vec![gen_rx_a, gen_rx_b],
                vec![tok_out_a, tok_out_b],
                vec![broadcast_rcv, tok_in_b],
                vec![chk_tx_a, chk_tx_b],
                VPMURtConfig { stop_token: 2 },
                ram.clone(),
            );

            // PMU 1 (middle)
            let vmu1 = VPMU::new(
                PPMUHwConfig { repeat_count: 1 },
                vec![], vec![], vec![], vec![],
                vec![], vec![], vec![], vec![],
                vec![], vec![], vec![], vec![],
                1, 0, 3, 1,
                vec![], vec![], vec![], vec![],
                VPMURtConfig { stop_token: 1 },
                ram.clone(),
            );

            // PMU 2 (dummy end)
            let vmu2 = VPMU::new(
                PPMUHwConfig { repeat_count: 1 },
                vec![], vec![], vec![], vec![],
                vec![], vec![], vec![], vec![],
                vec![], vec![], vec![], vec![],
                2, 0, 3, 1,
                vec![], vec![], vec![], vec![],
                VPMURtConfig { stop_token: 1 },
                ram.clone(),
            );

            pgb.add_child(gen_a);
            pgb.add_child(gen_b);
            pgb.add_child(chk_a);
            pgb.add_child(chk_b);
            pgb.add_child(broadcast);
            pgb.add_child(vmu0);
            pgb.add_child(vmu1);
            pgb.add_child(vmu2);
        });
    }
} 

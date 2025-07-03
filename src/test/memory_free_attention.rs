#[cfg(test)]
mod test {
    use core::f32;

    use dam::{channel::ChannelID, simulation::ProgramBuilder, utility_contexts::PrinterContext};

    use crate::{generator_with_instruction, hwsim::{passes::run_all_passes, scalar::Scalar, types::{ChannelMessage, Data, Tile}}, run_sim, test::testbench_utils::utils::TestbenchConstructor};

    pub fn memory_free_attention_bounded(
        in_q: ChannelID,
        in_k: ChannelID,
        in_v: ChannelID,
        tile_size: usize,
        builder: &mut TestbenchConstructor,
    ) -> ChannelID  {
        let mut in_q = builder.broadcast(in_q, 2);
        let (in_q_1, in_q_2) = (in_q.remove(0), in_q.remove(0));
        let k_buf = builder.bufferize(in_k, 1);
        let k_buf_rpt = builder.repeat_ref(k_buf, in_q_1, 1);
        let k_rpt = builder.streamify(k_buf_rpt);    
        let mut k_rpt = builder.broadcast(k_rpt, 2);
        let q_rpt = builder.repeat_ref(in_q_2, k_rpt.remove(0), 1);
        let kq: ChannelID = builder.mul(q_rpt, k_rpt.remove(0));
        let mut kq = builder.broadcast(kq, 2);
        let kq_rolling_max = builder.scan_max(kq.remove(0), 1);
        let mut kq_rolling_max = builder.broadcast(kq_rolling_max, 3);
        let old_kq_rolling_max = builder.delay(kq_rolling_max.remove(0), Tile::new(vec![vec![Scalar::FP32(f32::NEG_INFINITY); tile_size]; tile_size]));
        let diff1 = builder.sub(old_kq_rolling_max, kq_rolling_max.remove(0));
        let diff2 = builder.sub(kq.remove(0), kq_rolling_max.remove(0));
        let diff1_exp = builder.map_exp(diff1);
        let diff2_exp = builder.map_exp(diff2);
        let mut diff1_exp = builder.broadcast(diff1_exp, 2);
        let mut diff2_exp = builder.broadcast(diff2_exp, 2);
        let accum1_rcv = builder.accum_scale_add(diff1_exp.remove(0), diff2_exp.remove(0), Scalar::FP32(0.0)); // |(x, y), acc| acc * x + y, || ValType::default(), 1,
        let diff1_exp_buf = builder.bufferize(diff1_exp.remove(0), 1);
        // let diff2_exp_buf = builder.bufferize(diff2_exp.remove(0), 1);
        let mut diff1_exp_buf = builder.broadcast(diff1_exp_buf, 2);
        let v_buf = builder.bufferize(in_v, 1);
        let v_buf_rpt = builder.repeat_ref(v_buf, diff1_exp_buf.remove(0), 1);
        let v_rpt = builder.streamify(v_buf_rpt);
        let xv = builder.mul(v_rpt, diff2_exp.remove(0));
        let diff1_exp_2_rpt = builder.streamify(diff1_exp_buf.remove(0));
        let scale_add = builder.accum_scale_add(diff1_exp_2_rpt /* s */, xv /*xv*/, Scalar::FP32(0.0)); // |acc, s, xv| -> acc * s + xv
        let out = builder.div(scale_add, accum1_rcv); // Map(f: x, y -> x/y)

        out
    }

    #[test]
    fn memory_free_attention_test() {
        let in_q = ChannelID::new();
        let in_k = ChannelID::new();
        let in_v = ChannelID::new();

        let tile_size = 2;

        let mut builder = TestbenchConstructor::new();

        let out = memory_free_attention_bounded(in_q, in_k, in_v, tile_size, &mut builder);

        let iter_q = std::iter::once(ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::FP32(1.0); 2]; 2])), 1));
        let iter_k = std::iter::once(ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::FP32(2.0); 2]; 2])), 1));
        let iter_v = std::iter::once(ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::FP32(3.0); 2]; 2])), 1));

        let pgm = ProgramBuilder::default();
        let (mut pgm, mut input_appendices, mut input_channels, mut output_channels) = run_all_passes(
            builder.nodes,
            pgm,
            tile_size,
            1,
            Some(".")
        );

        let appendix_q = input_appendices.remove(&in_q).unwrap();
        let appendix_k = input_appendices.remove(&in_k).unwrap();
        let appendix_v = input_appendices.remove(&in_v).unwrap();

        generator_with_instruction!(pgm, appendix_q, iter_q, input_channels);
        generator_with_instruction!(pgm, appendix_k, iter_k, input_channels);
        generator_with_instruction!(pgm, appendix_v, iter_v, input_channels);

        pgm.add_child(PrinterContext::new(
            output_channels.remove(&out).unwrap(),
        ));

        run_sim!(pgm);

        println!("Memory Free Attention Test completed successfully.");
    }
}
#[cfg(test)]
mod tests {
    use dam::{simulation::ProgramBuilder, utility_contexts::{ConsumerContext, PrinterContext}};

    use crate::{hwsim::{graph::nodes, passes::run_all_passes, scalar::Scalar, types::{ChannelMessage, Data}}, run_sim, test::testbench_utils::utils::TestbenchConstructor};

    
    #[test]
    fn test_outputs_not_flipped() {
        let mut builder = TestbenchConstructor::new();

        let in_arr = ndarray::Array::from_shape_fn((2, 2), |(_, _)| 0 as f32).into_dyn();
        let input = builder.new_input_from_tensor_fp32(in_arr);

        let (enum_idx, data) = builder.enumerate(input, 3);
        println!("enum outputs: {:?}", builder.nodes[1].as_any().downcast_ref::<nodes::Enumerate>().unwrap().outputs);



        let other_arr = ndarray::Array::from_shape_fn((2, 2), |(_, _)| 1 as f32).into_dyn();
        let other = builder.new_input_from_tensor_fp32(other_arr);

        let add = builder.add(data, other);

        let pgm = ProgramBuilder::default();
        let (mut pgm, _input_appendices, _input_channels, mut output_channels) = run_all_passes(builder.nodes, pgm, 1, 1, Some("."));

        println!("output length: {}", output_channels.len());

        let drain = ConsumerContext::new(output_channels.remove(&add).unwrap());
        pgm.add_child(drain);

        let _ref_idx = [
            ChannelMessage::Data(Data::Scalar(Scalar::I32(0)), 0),
            ChannelMessage::Data(Data::Scalar(Scalar::I32(2)), 0),
            ChannelMessage::Data(Data::Scalar(Scalar::I32(1)), 0),
            ChannelMessage::Data(Data::Scalar(Scalar::I32(3)), 2),
        ];

        // let checker = CheckerContext::new(|| ref_idx.into_iter(), output_channels.remove(&enum_idx).unwrap());
        let printer = PrinterContext::new(output_channels.remove(&enum_idx).unwrap());
        pgm.add_child(printer);

        run_sim!(pgm);
    }
}
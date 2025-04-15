// #[cfg(test)]
// mod tests {
//     use std::collections::HashMap;

//     use dam::{channel::ChannelID, simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions}, utility_contexts::{GeneratorContext, PrinterContext}};
//     use hop::primitives::elem::Elem;
//     use crate::hwsim::{passes::{eliminate_streamify::EliminateStreamify, eliminate_zip::EliminateZips, hop_lower::Lowered}, scalar::Scalar, types::ScalarVec};
//     use crate::hwsim::graph::{function::{Function, Operation, Value, ValueType}, nodes::Node, program_graph::ProgramGraph};
    
//     struct BufferizeProgramIO {
//         pub repeat_input: ChannelID,
//         pub data_input: ChannelID,
//         pub data_output: ChannelID,
//     }

//     fn build_bufferize_program() -> (Vec<Box<dyn Node>>, BufferizeProgramIO) {
//         /* Build hop Program */
//         let mut ctx = ProgramBuilder::default();
//         let mut pgm = ProgramGraph::new();

//         // A = [[0..10]]
//         // B = Bufferize(A, 0) -> [&ref Buffer(0..10)]
//         // C = RepeatN(B, 2) -> [&ref Buffer(0..10), &ref Buffer(0..10)]
//         // D = streamify(C) -> [[0..10], [0..10]]
//         // E = accumulate(D) -> [45, 45]

//         let (gen_a, in_b) = ctx.unbounded();
//         let (gen_rpt, in_rpt) = ctx.unbounded();
//         let (out_b, in_c) = ctx.unbounded();
//         let (out_c, in_d) = ctx.unbounded();
//         let (out_d, in_e) = ctx.unbounded();
//         let (out_e, _) = ctx.unbounded();

//         let io = BufferizeProgramIO {
//             repeat_input: gen_rpt.id().clone(),
//             data_input: gen_a.id().clone(),
//             data_output: out_e.id().clone(),
//         };

//         ctx.add_child(GeneratorContext::new( || {
//                 (0..10)
//                     .map(|x| Elem::Val(Value::Int(x)))
//                     .chain(std::iter::once(Elem::Stop(1usize)))
//             },
//             gen_a,
//         ));

//         ctx.add_child(GeneratorContext::new( || {
//             (2..3)
//                 .map(|x| Elem::Val(Value::Int(x)))
//                 .chain(std::iter::once(Elem::Stop(1usize)))
//         },
//         gen_rpt,
//         ));

//         let add = Function::<2, 1> {
//             operations: vec![
//                 (Operation::Add(Box::new(Operation::Variable(0, ValueType::Int)), Box::new(Operation::Variable(1, ValueType::Int))), 0),
//             ]
//         };

//         let init = Function::<0, 1> {
//             operations: vec![
//                 (Operation::Constant(Value::Int(0)), 0),
//             ]
//         };

//         let _buffer_node = pgm.add_bufferize_node(in_b, out_b, 1usize);
//         let _repeat_node = pgm.add_repeat_node(in_c, in_rpt, out_c);
//         let _streamify_node = pgm.add_streamify_node(in_d, out_d);
//         let _accumulate_node = pgm.add_accum_node::<usize>(in_e, out_e, add, init, 1usize);

//         /* Start compilation process */
//         (pgm.nodes, io)
//     }

//     #[test]
//     fn lower_with_bufferize_test() {
//         let (nodes, io) = build_bufferize_program();

//         let nodes = EliminateZips::run(nodes);
//         let nodes = EliminateStreamify::run(nodes);

//         /* Simulate lowered program */
//         let mut ctx = ProgramBuilder::default();

//         let (lowered, mut senders, mut receivers, _) = Lowered::new(&nodes, &mut ctx, &HashMap::new());

//         assert_eq!(senders.len(), 2);
//         assert_eq!(receivers.len(), 1);

//         let sender_num = senders.remove(&io.data_input).unwrap();
//         let sender_rpt = senders.remove(&io.repeat_input).unwrap();
//         let receiver = receivers.remove(&io.data_output).unwrap();

//         let gen = GeneratorContext::new(
//             || {
//                 (0..10).map(|x| ScalarVec {
//                     data: vec![Scalar::I32(x)],
//                 }).chain(std::iter::once(ScalarVec {
//                     data: vec![Scalar::StopToken(1)],
//                 }).chain(std::iter::once(ScalarVec {
//                     data: vec![Scalar::StopToken(2)],
//                 })))
//             },
//             sender_num,
//         );
//         ctx.add_child(gen);

//         let gen_rpt = GeneratorContext::new(
//             || {
//                 (3..4).map(|x| ScalarVec {
//                     data: vec![Scalar::I32(x)],
//                 }).chain(std::iter::once(ScalarVec {
//                     data: vec![Scalar::StopToken(1)],
//                 }).chain(std::iter::once(ScalarVec {
//                     data: vec![Scalar::StopToken(2)],
//                 }))
//             )
//             },
//             sender_rpt,
//         );
//         ctx.add_child(gen_rpt);

//         /*
//         let checker = CheckerContext::new(||{
//             [45, 45, 45].iter().map(|x| ScalarVec {
//                 data: vec![Scalar::I32(*x)],
//             }).chain(std::iter::once(ScalarVec {
//                 data: vec![Scalar::StopToken(1)],
//             }).chain(std::iter::once(ScalarVec {
//                 data: vec![Scalar::StopToken(2)],
//             }))
//         )
//         }, receiver); */

//         let checker = PrinterContext::new(receiver);
//         ctx.add_child(checker);

//         for pcu in lowered.pcus {
//             ctx.add_child(pcu);
//         }

//         for pmu in lowered.pmus {
//             ctx.add_child(pmu);
//         }

//         let executed = ctx
//             .initialize(InitializationOptionsBuilder::default().build().unwrap())
//             .unwrap()
//             .run(RunOptions::default());
//         executed.elapsed_cycles();

//     }
// }
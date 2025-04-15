// #[cfg(test)]
// mod tests {
//     use std::collections::HashMap;

//     use dam::{simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions}, utility_contexts::{CheckerContext, GeneratorContext}};
//     use hop::primitives::elem::Elem;
//     use crate::hwsim::{passes::{eliminate_zip::EliminateZips, hop_lower::Lowered}, scalar::Scalar, types::ScalarVec};
//     use crate::hwsim::graph::{function::{Function, Operation, Value, ValueType}, nodes::Node, program_graph::ProgramGraph};

//     #[test]
//     fn hop_lower_test() {
//         let mut pgm = ProgramBuilder::default();
//         let nodes = gen_macc_program();

//         let (lowered, mut senders, mut receivers, _) = Lowered::new(&nodes, &mut pgm, &HashMap::new());

//         let sender_ids = senders.iter().map(|(k, _)| k.clone()).collect::<Vec<_>>();
//         let receiver_ids = receivers.iter().map(|(k, _)| k.clone()).collect::<Vec<_>>();

//         for i in 0..2 {
//             let gen = GeneratorContext::new(
//                 || {
//                     (0..10).map(|x| ScalarVec {
//                         data: vec![Scalar::FP32(x as f32)],
//                     }).chain(std::iter::once(ScalarVec {
//                         data: vec![Scalar::StopToken(1)],
//                     })).collect::<Vec<_>>().into_iter()
//                 },
//                 senders.remove(&sender_ids[i]).unwrap(),
//             );
//             pgm.add_child(gen);
//         }
        
//         let cc = CheckerContext::new(
//             || {
//                 std::iter::once(ScalarVec {
//                     data: vec![Scalar::FP32(285f32)],
//                 }).collect::<Vec<_>>().into_iter()
//             },
//             receivers.remove(&receiver_ids[0]).unwrap(),
//         );
//         pgm.add_child(cc);

//         for pcu in lowered.pcus {
//             pgm.add_child(pcu);
//         }

//         let executed = pgm
//         .initialize(InitializationOptionsBuilder::default().build().unwrap())
//         .unwrap()
//         .run(RunOptions::default());
//         executed.elapsed_cycles();
//     }

//     pub fn gen_macc_program() -> Vec<Box<dyn Node>> {
//         println!("Gen basic step called.");
//         // Build a program graph with a zip node and an enumerate node.
        
//         let mut ctx = ProgramBuilder::default();
//         let mut pgm = ProgramGraph::new();

//         // A = 0..10 
//         // B = 0..10
//         // C = zip(A, B)
//         // D = map(A, B; a+b)
//         // F = acc

//         let (gen_a, in_c_1) = ctx.unbounded();
//         let (gen_b, in_c_2) = ctx.unbounded();
//         let (out_c, in_d) = ctx.unbounded();
//         let (out_d, in_e) = ctx.unbounded();
//         let (out_e, _) = ctx.unbounded();

//         ctx.add_child(GeneratorContext::new( || {
//                 (0..100024i32)
//                     .map(|x| Elem::Val(Value::Int(x)))
//                     .chain(std::iter::once(Elem::Stop(1)))
//             },
//             gen_a,
//         ));

//         ctx.add_child(GeneratorContext::new( || {
//             (0..100024i32)
//                 .map(|x| Elem::Val(Value::Int(x)))
//                 .chain(std::iter::once(Elem::Stop(1)))
//             },
//             gen_b,
//         ));

//         let add = Function::<2, 1> {
//             operations: vec![
//                 (Operation::Mul(Box::new(Operation::Variable(0, ValueType::Float)), Box::new(Operation::Variable(1, ValueType::Float))), 0),
//             ]
//         };

//         let _zip_node = pgm.add_zip_node::<usize>(in_c_1, in_c_2, out_c);
//         let _map_node = pgm.add_map_node(in_d, out_d, add.clone());

//         let _acc = pgm.add_accum_node(in_e, out_e, Function::<2, 1> {
//             operations: vec![
//                 (Operation::Add(Box::new(Operation::Variable(0, ValueType::Float)), Box::new(Operation::Variable(1, ValueType::Float))), 0),
//             ]
//         }, Function::<0, 1> {
//             operations: vec![
//                 (Operation::Constant(crate::hwsim::graph::function::Value::Int(0)), 0),
//             ]
//         }, 1usize);

//         let nodes = pgm.nodes;
//         let nodes = EliminateZips::run(nodes);

//         // Only these nodes should be left.
//         let map = nodes[0].as_any().downcast_ref::<crate::hwsim::graph::nodes::Map>().unwrap();
//         let acc = nodes[1].as_any().downcast_ref::<crate::hwsim::graph::nodes::Accum>().unwrap();
        
//         // Outputs should be connected to each other.
//         assert!(map.get_outputs() == acc.get_inputs());

//         nodes
//     }
// }
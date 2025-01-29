// #[cfg(test)]
// mod tests {
//     use std::collections::HashMap;

//     use dam::{simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions}, utility_contexts::{CheckerContext, GeneratorContext}};
//     use hop::primitives::elem::Elem;
//     use crate::hwsim::{dot::graph_dot, passes::{eliminate_zip::EliminateZips, hop_lower::Lowered}, scalar::Scalar, types::ScalarVec};
//     use crate::hwsim::graph::function::{Function, Operation, Value, ValueType};
//     use crate::hwsim::graph::{nodes::Node, program_graph::ProgramGraph};

//     #[test]
//     fn simple_compiler_flow_test() {
//         let mut pgm = ProgramBuilder::default();
//         let nodes = gen_basic_step_program();

//         let (lowered, mut senders, mut receivers, _) = Lowered::new(&nodes, &mut pgm, &HashMap::new());

//         let sender_ids = senders.iter().map(|(k, _)| k.clone()).collect::<Vec<_>>();
//         let receiver_ids = receivers.iter().map(|(k, _)| k.clone()).collect::<Vec<_>>();

//         for i in 0..2 {
//             let gen = GeneratorContext::new(
//                 || {
//                     (0..10).map(|x| ScalarVec {
//                         data: vec![Scalar::I32(x)],
//                     })
//                 },
//                 senders.remove(&sender_ids[i]).unwrap(),
//             );
//             pgm.add_child(gen);
//         }

//         let cc = CheckerContext::new(
//             || {
//                 (0..10).map(|x| ScalarVec {
//                     data: vec![Scalar::I32(3*x)],
//                 })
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

//     pub fn gen_basic_step_program() -> Vec<Box<dyn Node>> {
//         // Build a program graph with a zip node and an enumerate node.
        
//         let mut ctx = ProgramBuilder::default();
//         let mut pgm = ProgramGraph::new();

//         // A = 0..10 
//         // B = 0..10
//         // C = zip(A, B)
//         // D = map(A, B; a+b)
//         // E = enumerate(D)        
//         // F = map(A, B; a+b)

//         let (gen_a, in_c_1) = ctx.unbounded();
//         let (gen_b, in_c_2) = ctx.unbounded();
//         let (out_c, in_d) = ctx.unbounded();
//         let (out_d, in_f) = ctx.unbounded();
//         let (out_f, in_e) = ctx.unbounded();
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
//                 (Operation::Add(Box::new(Operation::Variable(0, ValueType::Int)), Box::new(Operation::Variable(1, ValueType::Int))), 0),
//             ]
//         };

//         let _zip_node = pgm.add_zip_node::<usize>(in_c_1, in_c_2, out_c);
//         let _map_node = pgm.add_map_node(in_d, out_d, add.clone());
//         let _enumerate_node = pgm.add_enumerate_node(in_f, out_f, 0);
//         let _map_node_2 = pgm.add_map_node(in_e, out_e, add);

//         let nodes = pgm.nodes;

//         // Plot the graph.
//         graph_dot::DotGenerator::write_dot_graph(&nodes, None, "evaluation_results/basic_flow.dot", false);

//         let nodes = EliminateZips::run(nodes);

//         // Only these nodes should be left.
//         let map1 = nodes[0].as_any().downcast_ref::<crate::hwsim::graph::nodes::Map>().unwrap();
//         let enumerate = nodes[1].as_any().downcast_ref::<crate::hwsim::graph::nodes::Enumerate>().unwrap();
//         let map2 = nodes[2].as_any().downcast_ref::<crate::hwsim::graph::nodes::Map>().unwrap();
        
//         // Outputs should be connected to each other.
//         assert!(map1.get_outputs() == enumerate.get_inputs());
//         assert!(enumerate.get_outputs() == map2.get_inputs());

//         nodes
//     }

//     #[test]
//     fn test_eliminate_zips() {
//         gen_basic_step_program();
//     }

// }
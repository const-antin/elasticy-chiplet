// #[cfg(test)]
// mod tests {
//     use dam::{channel::{ChannelID, Receiver, Sender}, simulation::ProgramBuilder, utility_contexts::{ApproxCheckerContext, GeneratorContext}};
//     use hop::primitives::{elem::Elem, tensor::Buffer};
//     use crate::compiler::graph::function::{self, Function, Operation, Value, ValueType};
//     use crate::compiler::graph::{nodes::{EdgeID, Node}, program_graph::ProgramGraph};

//     use crate::compiler::{analyses::{self, hardware_metrics::{get_max_io_bandwidth, get_max_flops_per_cycle}, roofline_gen::write_roofline, fold_nodes::node_usage_graph}, dot::{graph_dot, hw_dot}, optimizers::k_means::get_values_in_larger_cluster, passes::{eliminate_promote_flatmap::EliminatePromoteFlatMap, eliminate_streamify::EliminateStreamify, eliminate_zip::EliminateZips, hop_lower, rewrite_flatmap::RewriteFlatmap, throughput_ilses::ThroughputIsles}, scalar::Scalar, types::ScalarVec};
//     use core::{f32, f64};
//     use ndarray::{ArcArray, ArrayBase, Dim, Ix3, OwnedArcRepr};
//     use std::{collections::HashMap, sync::atomic::Ordering, time::Instant};

// // TODO: Is this correct??
// macro_rules! range_macro {
//     // The macro takes the index, the input stream, and an optional step size
//     ($stop:expr, $range_snd:expr, $valtype:ty, $stoptype:ty, $step:expr) => {{
//         GeneratorContext::new(
//             move || {
//                 let n = $stop
//                     .try_into()
//                     .unwrap_or_else(|_| panic!("failed to convert"));

//                 let iter = (0..n)
//                     .step_by($step)
//                     .map(|x| {
//                         Elem::Val(<$valtype>::try_from(x).unwrap_or_else(|_| {
//                             panic!("Failed to convert to required output type")
//                         }))
//                     })
//                     .chain(std::iter::once(Elem::Stop(
//                         <$stoptype>::try_from(1)
//                             .unwrap_or_else(|_| panic!("Failed to convert stop token")),
//                     )));

//                 iter.collect::<Vec<_>>().into_iter()
//             },
//             $range_snd,
//         )
//     }};

//     // Overload for when step size is not provided, defaulting to 1
//     ($stop:expr, $range_snd:expr, $valtype:ty, $stoptype:ty) => {
//         range_macro!($stop, $range_snd, $valtype, $stoptype, 1)
//     };
// }

//     #[derive(Debug)]
//     struct RopeProgramIO {
//         q_rcv_id: ChannelID,
//         k_rcv_id: ChannelID,
//         out_q_snd_id: ChannelID,
//         out_k_snd_id: ChannelID,
//         // TODO usize things??
//     }

//     fn build_rope_program(
//         head_dim: usize,
//         seq_len: usize,
//         num_heads: usize,
//         num_heads_kv: usize,
//         theta: f64,
//     ) -> (Vec<Box<dyn Node>>, RopeProgramIO) {
//         let mut ctx: ProgramBuilder<'_> = ProgramBuilder::default();
//         let mut graph: ProgramGraph = ProgramGraph::new();

//         // TODO, something up here with values??
//         let (q_rcv_snd, q_rcv_in_stream): (Sender<Elem<Value, usize>>, Receiver<Elem<Value, usize>>) = ctx.unbounded();
//         let (k_rcv_snd, k_rcv_in_stream): (Sender<Elem<Value, usize>>, Receiver<Elem<Value, usize>>) = ctx.unbounded();

//         let (copy_q_snd, copy_q_rcv) = ctx.unbounded();
//         let (shape_ref1_q_snd, shape_ref1_q_rcv) = ctx.unbounded();
//         let (shape_ref2_q_snd, shape_ref2_q_rcv) = ctx.unbounded();
//         graph.add_broadcast_node(q_rcv_in_stream, vec![shape_ref1_q_snd, shape_ref2_q_snd, copy_q_snd]);

//         let (scan_q_snd, scan_q_rcv) = ctx.unbounded();
//         // let fold = Function::new(|_, y: IndexN<1>| IndexN::new([Some((y[0].unwrap() + 1) % 2)]));
//         // let init_accum = Function::new(|| IndexN::new([Some(1)]));
//         // ctx.add_child(scan::Scan::new(
//         //     shape_ref1_q_rcv,
//         //     scan_q_snd,
//         //     |_, y: IndexN<1>| IndexN::new([Some((y[0].unwrap() + 1) % 2)]),
//         //     || IndexN::new([Some(1)]),
//         //     1,
//         // ));
//         graph.add_scan_node(
//             shape_ref1_q_rcv, 
//             scan_q_snd, 
//             Function::<2, 1> {
//                 operations: vec![
//                     (
//                         Operation::Modulo(
//                             Box::new(Operation::Add(
//                                 Box::new(Operation::Variable(1, ValueType::Int)),
//                                 Box::new(Operation::Constant(Value::Int(1))),
//                             )),
//                             Box::new(Operation::Constant(Value::Int(2))),
//                         ),
//                         0,
//                     ),
//                 ],
//             }, 
//             Function::<0, 1> {
//                 operations: vec![
//                     (
//                         Operation::Constant(Value::Int(1)),
//                         0,
//                     ),
//                 ],
//             },
//             1);

//         let (scan1_q_snd, scan1_q_rcv) = ctx.unbounded();
//         let (scan2_q_snd, scan2_q_rcv) = ctx.unbounded();
//         graph.add_broadcast_node(scan_q_rcv, vec![scan1_q_snd, scan2_q_snd]);

//         let (one_q_snd, one_q_rcv) = ctx.unbounded();
//         let (zero_q_snd, zero_q_rcv) = ctx.unbounded();
//         graph.add_flat_partition_node(shape_ref2_q_rcv, scan1_q_rcv, vec![zero_q_snd, one_q_snd], 0_usize);

//         let (minus_q_snd, minus_q_rcv) = ctx.unbounded();
//         // |x| -x
//         graph.add_map_node2(
//             one_q_rcv, 
//             minus_q_snd, 
//             Function::<1, 1> {
//                 operations: vec![
//                     (Operation::Negate(Box::new(Operation::Variable(0, ValueType::Float))), 0),
//                 ],
//             });


//         let (edited_q_snd, edited_q_rcv) = ctx.unbounded();
//         graph.add_reassemble_node(vec![minus_q_rcv, zero_q_rcv], scan2_q_rcv, edited_q_snd, 0_usize);

//         let (final_q_snd, final_q_rcv) = ctx.unbounded();
//         graph.add_flatten_node(edited_q_rcv, final_q_snd, vec![1_usize]);

//         let (copy_k_snd, copy_k_rcv) = ctx.unbounded();
//         let (shape_ref_k1_snd, shape_ref_k1_rcv) = ctx.unbounded();
//         let (shape_ref_k2_snd, shape_ref_k2_rcv) = ctx.unbounded();
//         graph.add_broadcast_node(k_rcv_in_stream, vec![shape_ref_k1_snd, shape_ref_k2_snd, copy_k_snd]);

//         let (scan_k_snd, scan_k_rcv) = ctx.unbounded();
//         graph.add_scan_node(
//             shape_ref_k1_rcv, 
//             scan_k_snd, 
//             Function::<2, 1> {
//                 operations: vec![
//                     (
//                         Operation::Modulo(
//                             Box::new(Operation::Add(
//                                 Box::new(Operation::Variable(0, ValueType::Int)),
//                                 Box::new(Operation::Constant(Value::Int(1))),
//                             )),
//                             Box::new(Operation::Constant(Value::Int(2))),
//                         ),
//                         0,
//                     ),
//                 ],
//             },
//             Function::<0, 1> {
//                 operations: vec![
//                     (
//                         Operation::Constant(Value::Int(1)),
//                         0,
//                     ),
//                 ],
//             }, 
//             1);  // 0 1 0 1 0 1 ...

//         let (scan1_k_snd, scan1_k_rcv) = ctx.unbounded();
//         let (scan2_k_snd, scan2_k_rcv) = ctx.unbounded();
//         graph.add_broadcast_node(scan_k_rcv, vec![scan1_k_snd, scan2_k_snd]);

//         let (one_k_snd, one_k_rcv) = ctx.unbounded();
//         let (zero_k_snd, zero_k_rcv) = ctx.unbounded();
//         graph.add_flat_partition_node(shape_ref_k2_rcv, scan1_k_rcv, vec![zero_k_snd, one_k_snd], 0_usize);

//         let (minus_k_snd, minus_k_rcv) = ctx.unbounded();
//         graph.add_map_node2(one_k_rcv, minus_k_snd, 
//             Function::<1, 1> {
//                 operations: vec![
//                     (Operation::Negate(Box::new(Operation::Variable(0, ValueType::Float))), 0),
//                 ],
//             });
        
//         let (edited_k_snd, edited_k_rcv) = ctx.unbounded();
//         graph.add_reassemble_node(
//             vec![minus_k_rcv, zero_k_rcv],
//             scan2_k_rcv,
//             edited_k_snd,
//             0_usize);

//         let (final_k_snd, final_k_rcv) = ctx.unbounded();
//         graph.add_flatten_node(edited_k_rcv, final_k_snd, vec![1_usize]);

//         // operations on theta and angles
//         let (range_snd, range_rcv) = ctx.unbounded(); // range from 0 to dim step by 2
//         // TODO: how do i add range macro to graph?
//         ctx.add_child(range_macro!(head_dim, range_snd, Value, usize, 2));
//         // graph.add_range_macro(range_macro!(head_dim, range_snd, Value, usize, 2));

//         let (range_snd_zip, range_rcv_zip) = ctx.unbounded(); // range from 0 to dim step by 2
//         // graph.add_zip_node(in_stream1, in_stream2, out_stream);

//         let (freqs_snd, freqs_rcv) = ctx.unbounded();
//         graph.add_map_node2(range_rcv, 
//             freqs_snd, 
//             Function::<1, 1> {
//                 operations: vec![
//                     (Operation::Div(
//                         Box::new(Operation::Variable(0, ValueType::Float)),
//                         Box::new(Operation::Pow(
//                             Box::new(Operation::Constant(Value::Float(theta as f32))),
//                             Box::new(Operation::Div(
//                                 Box::new(Operation::Variable(0, ValueType::Float)),
//                                 Box::new(Operation::Constant(Value::Float(head_dim as f32))),
//                             )),
//                         )),
//                     ), 0),
//                 ],
//             }
//         );

//         let (time_snd, time_rcv) = ctx.unbounded(); // range from 0 to seq_len
//         ctx.add_child(range_macro!(seq_len, time_snd, Value, usize, 2));
//         // graph.add_range_macro(range_macro!(seq_len, time_snd, Value, usize));

//         // Outer Product (output = seq_len x head_dim / 2)
//         let (angle_snd, angle_rcv) = ctx.unbounded();

//         // Horrible coding style but I think ill just copy paste in the code for vector_outer_product
//         // ctx = vector_outer_product(ctx, time_rcv, freqs_rcv, angle_snd);

//         let (bufferize_rhs_snd, bufferize_rhs_rcv) = ctx.unbounded();
//         graph.add_bufferize_node(freqs_rcv, bufferize_rhs_snd, 1);

//         let (lhs_as_ref_snd, lhs_as_ref_rcv) = ctx.unbounded();
//         let (lhs_as_data_snd, lhs_as_data_rcv) = ctx.unbounded();
//         graph.add_broadcast_node(time_rcv, vec![lhs_as_ref_snd, lhs_as_data_snd]);

//         // Repeat & Streamify rhs
//         let (repeated_rhs_snd, repeated_rhs_rcv) = ctx.unbounded();
//         graph.add_repeat_ref_node(bufferize_rhs_rcv, lhs_as_ref_rcv, repeated_rhs_snd);

//         let (rhs_to_broadcast_snd, rhs_to_broadcast_rcv) = ctx.unbounded();

//         graph.add_streamify_node(repeated_rhs_rcv, rhs_to_broadcast_snd);

//         let (rhs_as_ref_snd, rhs_as_ref_rcv) = ctx.unbounded();
//         let (rhs_as_data_snd, rhs_as_data_rcv) = ctx.unbounded();

//         graph.add_broadcast_node(rhs_to_broadcast_rcv, vec![rhs_as_ref_snd, rhs_as_data_snd]);

//         let (lhs_compute_snd, lhs_compute_rcv) = ctx.unbounded();
//         graph.add_repeat_ref_node(lhs_as_data_rcv, rhs_as_ref_rcv, lhs_compute_snd);

//         // ====== Zip ======
//         let (zip_snd, zip_rcv) = ctx.unbounded();
//         graph.add_zip_node(lhs_compute_rcv, rhs_as_data_rcv, zip_snd);

//         // ====== Map ======
//         graph.add_map_node::<Receiver<Elem<(Value, Value), usize>>, Sender<Elem<Value, usize>>, usize>(zip_rcv, angle_snd, 
//             Function::<2, 1> {
//             operations: vec![
//                 (Operation::Mul(Box::new(Operation::Variable(0, ValueType::Float)), Box::new(Operation::Variable(1, ValueType::Float))), 0),
//             ]
//         });

//         let (angle1_snd, angle1_rcv) = ctx.unbounded();
//         let (angle2_snd, angle2_rcv) = ctx.unbounded();
//         graph.add_broadcast_node(angle_rcv, vec![angle1_snd, angle2_snd]);

//         let (cos_snd, cos_rcv) = ctx.unbounded();
//         graph.add_map_node2(angle1_rcv, cos_snd, 
//             Function::<1, 1> {
//                 operations: vec![
//                     (Operation::Cos(Box::new(Operation::Variable(0, ValueType::Float))), 0),
//                 ],
//             });

//         let (sin_snd, sin_rcv) = ctx.unbounded();
//         graph.add_map_node2(angle2_rcv, sin_snd, 
//             Function::<1, 1> {
//                 operations: vec![
//                     (Operation::Sin(Box::new(Operation::Variable(0, ValueType::Float))), 0),
//                 ],
//             });

//         // repeat columns of cos and sin by 2

//         let (rep_cos_snd, rep_cos_rcv) = ctx.unbounded();
//         //TODO: add_repeat_static_node doesn't exist
//         graph.add_repeat_static_node::<function::Value, usize, Value>(cos_rcv, 2, rep_cos_snd);

//         let (rep_sin_snd, rep_sin_rcv) = ctx.unbounded();
//         graph.add_repeat_static_node::<function::Value, usize, Value>(sin_rcv, 2, rep_sin_snd);

//         // flatten repeat output to get original dims (seq_len x head_dim)

//         let (flat_cos_snd, flat_cos_rcv) = ctx.unbounded();
//         graph.add_flatten_node(rep_cos_rcv, flat_cos_snd, vec![1_usize]);

//         let (flat_sin_snd, flat_sin_rcv) = ctx.unbounded();
//         graph.add_flatten_node(rep_sin_rcv, flat_sin_snd, vec![1_usize]);

//         // go from 1 2 S(1) 3 4 S(2) (T = 2, head_dim = 2, we want h = 2) to 1 2 S(1) 1 2 S(2) 3 4 S(1) 3 4 S(3)

//         // COS - bufferize, broadcast and repeat by number of heads for q and k respectively
//         let (buff_cos_snd, buff_cos_rcv) = ctx.unbounded();
//         graph.add_bufferize_node(flat_cos_rcv, buff_cos_snd, 1);

//         let (buff_cos_q_snd, buff_cos_q_rcv) = ctx.unbounded();
//         let (buff_cos_k_snd, buff_cos_k_rcv) = ctx.unbounded();
//         graph.add_broadcast_node(buff_cos_rcv, vec![buff_cos_q_snd, buff_cos_k_snd]);

//         let (fixdim_cos_q_snd, fixdim_cos_q_rcv) = ctx.unbounded();
//         graph.add_repeat_static_node::<hop::primitives::tensor::Buffer<function::Value>, usize, Value>(buff_cos_q_rcv, num_heads, fixdim_cos_q_snd);

//         let (fixdim_cos_k_snd, fixdim_cos_k_rcv) = ctx.unbounded();
//         graph.add_repeat_static_node::<hop::primitives::tensor::Buffer<function::Value>, usize, Value>(buff_cos_k_rcv, num_heads_kv, fixdim_cos_k_snd);

//         // SIN - bufferize, broadcast and repeat by number of heads for q and k respectively
//         let (buff_sin_snd, buff_sin_rcv) = ctx.unbounded();
//         graph.add_bufferize_node(flat_sin_rcv, buff_sin_snd, 1);

//         let (buff_sin_q_snd, buff_sin_q_rcv) = ctx.unbounded();
//         let (buff_sin_k_snd, buff_sin_k_rcv) = ctx.unbounded();
//         graph.add_broadcast_node(buff_sin_rcv, vec![buff_sin_q_snd, buff_sin_k_snd]);

//         let (fixdim_sin_q_snd, fixdim_sin_q_rcv) = ctx.unbounded();
//         graph.add_repeat_static_node::<hop::primitives::tensor::Buffer<function::Value>, usize, Value>(buff_sin_q_rcv, num_heads, fixdim_sin_q_snd);

//         let (fixdim_sin_k_snd, fixdim_sin_k_rcv) = ctx.unbounded();
//         graph.add_repeat_static_node::<hop::primitives::tensor::Buffer<function::Value>, usize, Value>(buff_sin_k_rcv, num_heads_kv, fixdim_sin_k_snd);

//         // streamify all four cos and sin streams

//         // ====== Flatmap Cos Q ======
//         let (flatmap_cos_q_snd, flatmap_cos_q_rcv) = ctx.unbounded();
//         // let (to_fnblock1_snd, to_fnblock1_rcv) = ctx.unbounded();
//         // let (to_promote1_snd, to_promote1_rcv) = ctx.unbounded();
//         // let (to_footer1_snd, to_footer1_rcv) = ctx.unbounded();

//         graph.add_streamify_node(fixdim_cos_q_rcv, flatmap_cos_q_snd);
//         // graph.add_flat_map_node(
//         //     fixdim_cos_q_rcv, 
//         //     to_fnblock1_snd, 
//         //     to_footer1_rcv, 
//         //     flatmap_cos_q_snd, 
//         //     3.try_into()
//         //         .unwrap_or_else(|_| panic!("Error converting usize back into StopType!"))
//         // );

//         // //TODO: add_fn_block doesn't exist
//         // //flatmap followed by fn_block with streamify followed by promote is all just streamify
//         // graph.add_fn_block(to_fnblock1_rcv, to_promote1_snd, |x| (functions::streamify::streamify(x)), 1.try_into().unwrap_or_else(|_| panic!("Error converting usize back into StopType!")));

//         // graph.add_promote_node(to_promote1_rcv, to_footer1_snd, 2.try_into()
//         //         .unwrap_or_else(|_| panic!("Error converting usize back into StopType!")));

//         // ====== Flatmap Cos K ======
//         let (flatmap_cos_k_snd, flatmap_cos_k_rcv) = ctx.unbounded();
//         // let (to_fnblock2_snd, to_fnblock2_rcv) = ctx.unbounded();
//         // let (to_promote2_snd, to_promote2_rcv) = ctx.unbounded();
//         // let (to_footer2_snd, to_footer2_rcv) = ctx.unbounded();

//         graph.add_streamify_node(fixdim_cos_k_rcv, flatmap_cos_k_snd);

//         // graph.add_flat_map_node(
//         //     fixdim_cos_k_rcv, 
//         //     to_fnblock2_snd, 
//         //     to_footer2_rcv, 
//         //     flatmap_cos_k_snd, 
//         //     3.try_into()
//         //         .unwrap_or_else(|_| panic!("Error converting usize back into StopType!"))
//         // );

//         // graph.add_fn_block(to_fnblock2_rcv, to_promote2_snd, |x| (functions::streamify::streamify(x)), 1.try_into().unwrap_or_else(|_| panic!("Error converting usize back into StopType!")));

//         // graph.add_promote_node(to_promote2_rcv, to_footer2_snd, 2.try_into()
//         //         .unwrap_or_else(|_| panic!("Error converting usize back into StopType!")));

//         // ====== Flatmap Sin Q ======
//         let (flatmap_sin_q_snd, flatmap_sin_q_rcv) = ctx.unbounded();
//         // let (to_fnblock3_snd, to_fnblock3_rcv) = ctx.unbounded();
//         // let (to_promote3_snd, to_promote3_rcv) = ctx.unbounded();
//         // let (to_footer3_snd, to_footer3_rcv) = ctx.unbounded();

//         graph.add_streamify_node(fixdim_sin_q_rcv, flatmap_sin_q_snd);
//         // graph.add_flat_map_node(
//         //     fixdim_sin_q_rcv, 
//         //     to_fnblock3_snd, 
//         //     to_footer3_rcv, 
//         //     flatmap_sin_q_snd, 
//         //     3.try_into()
//         //         .unwrap_or_else(|_| panic!("Error converting usize back into StopType!"))
//         // );

//         // graph.add_fn_block(to_fnblock3_rcv, to_promote3_snd, |x| (functions::streamify::streamify(x)), 1.try_into().unwrap_or_else(|_| panic!("Error converting usize back into StopType!")));

//         // graph.add_promote_node(to_promote3_rcv, to_footer3_snd, 2.try_into()
//         //         .unwrap_or_else(|_| panic!("Error converting usize back into StopType!")));

//         // ====== Flatmap Sin K ======
//         let (flatmap_sin_k_snd, flatmap_sin_k_rcv) = ctx.unbounded();
//         // let (to_fnblock4_snd, to_fnblock4_rcv) = ctx.unbounded();
//         // let (to_promote4_snd, to_promote4_rcv) = ctx.unbounded();
//         // let (to_footer4_snd, to_footer4_rcv) = ctx.unbounded();

//         graph.add_streamify_node(fixdim_sin_k_rcv, flatmap_sin_k_snd);

//         // graph.add_flat_map_node(
//         //     fixdim_sin_k_rcv, 
//         //     to_fnblock4_snd, 
//         //     to_footer4_rcv, 
//         //     flatmap_sin_k_snd, 
//         //     3.try_into()
//         //         .unwrap_or_else(|_| panic!("Error converting usize back into StopType!"))
//         // );

//         // graph.add_fn_block(to_fnblock4_rcv, to_promote4_snd, |x| (functions::streamify::streamify(x)), 1.try_into().unwrap_or_else(|_| panic!("Error converting usize back into StopType!")));

//         // graph.add_promote_node(to_promote4_rcv, to_footer4_snd, 2.try_into()
//         //         .unwrap_or_else(|_| panic!("Error converting usize back into StopType!")));

//         // zip, zip, zip, map or zip, map, zip, map, zip, map

//         let (zip_q1_snd, zip_q1_rcv) = ctx.unbounded();
//         graph.add_zip_node(flatmap_cos_q_rcv, copy_q_rcv, zip_q1_snd);

//         let (zip_q2_snd, zip_q2_rcv) = ctx.unbounded();
//         graph.add_zip_node(flatmap_sin_q_rcv, final_q_rcv, zip_q2_snd);

//         let (out_q1_snd, out_q1_rcv) = ctx.unbounded();
//         graph.add_map_node(
//             zip_q1_rcv,
//             out_q1_snd,
//             Function::<2, 1> {
//                 operations: vec![
//                     (Operation::Mul(
//                             Box::new(Operation::Variable(0, ValueType::Float)),
//                             Box::new(Operation::Variable(1, ValueType::Float)),
//                         ), 0),
//                 ],
//             },
//         );

//         let (out_q2_snd, out_q2_rcv) = ctx.unbounded();
//         graph.add_map_node(
//             zip_q2_rcv,
//             out_q2_snd,
//             Function::<2, 1> {
//                 operations: vec![
//                     (Operation::Mul(
//                             Box::new(Operation::Variable(0, ValueType::Float)),
//                             Box::new(Operation::Variable(1, ValueType::Float)),
//                         ), 0),
//                 ],
//             },
//         );

//         let (zip_q3_snd, zip_q3_rcv) = ctx.unbounded();
//         graph.add_zip_node(out_q1_rcv, out_q2_rcv, zip_q3_snd);

//         let (out_q_snd, out_q) = ctx.unbounded();   
//         graph.add_map_node(
//             zip_q3_rcv,
//             out_q_snd,
//             Function::<2, 1> {
//                 operations: vec![
//                     (Operation::Add(
//                             Box::new(Operation::Variable(0, ValueType::Float)),
//                             Box::new(Operation::Variable(1, ValueType::Float)),
//                         ), 0),
//                 ],
//             },
//         );

//         // second zip map zip map zip map pair

//         let (zip_k1_snd, zip_k1_rcv) = ctx.unbounded();
//         graph.add_zip_node(flatmap_cos_k_rcv, copy_k_rcv, zip_k1_snd);

//         let (zip_k2_snd, zip_k2_rcv) = ctx.unbounded();
//         graph.add_zip_node(flatmap_sin_k_rcv, final_k_rcv, zip_k2_snd);

//         let (out_k1_snd, out_k1_rcv) = ctx.unbounded();
//         graph.add_map_node(
//             zip_k1_rcv,
//             out_k1_snd,
//             Function::<2, 1> {
//                 operations: vec![
//                     (Operation::Mul(
//                             Box::new(Operation::Variable(0, ValueType::Float)),
//                             Box::new(Operation::Variable(1, ValueType::Float)),
//                         ), 0),
//                 ],
//             },
//         );

//         let (out_k2_snd, out_k2_rcv) = ctx.unbounded();
//         graph.add_map_node(
//             zip_k2_rcv,
//             out_k2_snd,
//             Function::<2, 1> {
//                 operations: vec![
//                     (Operation::Mul(
//                             Box::new(Operation::Variable(0, ValueType::Float)),
//                             Box::new(Operation::Variable(1, ValueType::Float)),
//                         ), 0),
//                 ],
//             },
//         );

//         let (zip_k3_snd, zip_k3_rcv) = ctx.unbounded();
//         graph.add_zip_node(out_k1_rcv, out_k2_rcv, zip_k3_snd);

//         let (out_k_snd, out_k) = ctx.unbounded();
//         graph.add_map_node(
//             zip_k3_rcv,
//             out_k_snd,
//             Function::<2, 1> {
//                 operations: vec![
//                     (Operation::Add(
//                             Box::new(Operation::Variable(0, ValueType::Float)),
//                             Box::new(Operation::Variable(1, ValueType::Float)),
//                         ), 0),
//                 ],
//             },
//         );

//          let io = RopeProgramIO {
//             q_rcv_id: q_rcv_snd.id(),
//             k_rcv_id: k_rcv_snd.id(),
//             out_q_snd_id: out_q.id(),
//             out_k_snd_id: out_k.id(),
//         };

//         (graph.nodes, io)
        
//     }

//     fn run_compiler_passes() -> (Vec<Box<dyn Node>>, RopeProgramIO) {
//         let (mut nodes, io) = build_rope_program(4, 2, 4, 2, 100000.0,);

//         graph_dot::DotGenerator::write_dot_graph(&nodes, None, "evaluation_results/rope/rope_pass_0.dot", false);

//         let passes = [EliminateZips::run, EliminateStreamify::run, RewriteFlatmap::run, EliminatePromoteFlatMap::run];
//         for (i, pass) in passes.into_iter().enumerate() {
//             nodes = pass(nodes);
//             graph_dot::DotGenerator::write_dot_graph(&nodes, None, &format!("evaluation_results/rope/rope_pass_{}.dot", i+1), false);
//         }
//         let isles = ThroughputIsles::run(&nodes);
//         let edge_annotations = isles.iter().map(|(k, v)| (*k, format!("Group {}", *v))).collect::<HashMap<_, _>>();
//         graph_dot::DotGenerator::write_dot_graph(&nodes, Some(&edge_annotations), "evaluation_results/rope/rope_pass_groups.dot", false);
//         dbg!(&isles);
//         (nodes, io)
//     }

//     fn evaluation_iteration(
//         nodes: &Vec<Box<dyn Node>>, 
//         io: &RopeProgramIO, 
//         simd_map: &mut HashMap<EdgeID, usize>, 
//         max_area: f64,
//         iteration_index: usize
//     ) -> Result<Vec<ChannelID>, ()> {
//         let mut pgm: ProgramBuilder<'_> = ProgramBuilder::default();

//         // Build hardware 
//         let (nodes, senders, receivers, edge_to_channel_map): (_, HashMap<EdgeID, _>, HashMap<EdgeID, _>, _) = hop_lower::Lowered::new(&nodes, &mut pgm, &simd_map);

//         // Analyse Area
//         let area = nodes.pcus.iter().map(|pcu| analyses::area_estimator::estimate_pcu_area(&pcu)).sum::<f64>() + 
//                    nodes.pmus.iter().map(|pmu| analyses::area_estimator::estimate_pmu_area(&pmu)).sum::<f64>();
//         if area > max_area {
//             return Err(());
//         }

//         // Generate dot graph
//         let mut dot_gen = hw_dot::DotGenerator::new(false);
//         dot_gen.add_hardware(&nodes.pcus, &nodes.pmus);
//         dot_gen.add_channel_widths(&simd_map.iter().map(|(k, v)| (edge_to_channel_map.get(k).unwrap().clone(), *v)).collect());

//         // Static performance analysis
//         let max_flops_per_cycle = get_max_flops_per_cycle(&nodes.pcus);
//         let max_bandwidth = get_max_io_bandwidth(&nodes.pcus, &nodes.pmus);

//         // Simulation setup
//         nodes.pcus.into_iter().for_each(|n| pgm.add_child(n));
//         nodes.pmus.into_iter().for_each(|n| pgm.add_child(n));

//         let (q, k, v, gold) = rope_testbench();
//         let total_size_io = q.len() + k.len() + v.len() + gold.len();

//         build_tb(q, k, v, gold, senders, io, receivers, &mut pgm);

//         let initialized = pgm.initialize(Default::default()).unwrap();

//         // Run simulation
//         let start = Instant::now();
//         let summary = initialized.run(Default::default());
//         let duration = start.elapsed();

//         // Analysis of simulation result
//         let active_cycles = crate::compiler::hwlib::pcu::CHANNEL_MAP.lock().unwrap().clone();
//         let rel_activity: HashMap<ChannelID, f64> = active_cycles.into_iter().map(|(k, v)| (k, v as f64 / summary.elapsed_cycles().unwrap() as f64)).collect();
//         dot_gen.add_link_utilization(&rel_activity);

//         // Get FLOP intensity 
//         let flops = crate::compiler::hwlib::pcu::PCU_FP_OP_COUNTER.load(Ordering::SeqCst);
//         let flops_per_cycle = flops as f64 / summary.elapsed_cycles().unwrap() as f64;
//         let flops_per_byte: f64 = flops as f64 / total_size_io as f64 * 4.0;

//         // Get META-Ops: 
//         let meta_ops = crate::compiler::hwlib::pcu::PCU_META_OP_COUNTER.load(Ordering::SeqCst);

//         write_roofline(max_flops_per_cycle as f64, max_bandwidth as f64, flops_per_cycle, flops_per_byte, "naive_attention", format!("evaluation_results/naive_attention_roofline_{}.svg", iteration_index).as_str());

//         // Find the cheapest ways to improve the performance
//         let rel_activity_per_channel = rel_activity.iter().map(|(k, v)| (*v, k.clone())).collect::<Vec<_>>();
//         let channel_to_edge_map = edge_to_channel_map.iter().map(|(k, v)| (v.clone(), k.clone())).collect::<HashMap<_, _>>();
//         let rel_activity_per_edge: Vec<(f64, ChannelID)> = rel_activity_per_channel.iter().map(|(k, v)| (*k, channel_to_edge_map.get(v).unwrap().clone())).collect();
        
//         let rel_activity_per_width: Vec<(f64, ChannelID)> = rel_activity_per_edge.iter().map(|(k, v)| {
//             let width = simd_map.get(v).unwrap_or(&1);
//             (*k / *width as f64, v.clone())
//         }).collect();

//         let mut bottleneck_edges: Vec<ChannelID> = get_values_in_larger_cluster(&rel_activity_per_width).iter().map(|v| (**v).clone()).collect();
        
//         bottleneck_edges.sort();
//         println!("Bottleneck edges: {:?}", bottleneck_edges);

//         dot_gen.add_table("Evaluation".to_string(), 
//             vec![
//                 ("Max. FLOPS per cycle".to_string(), format!("{:.2}", max_flops_per_cycle)),
//                 ("Act. FLOPS per cycle".to_string(), format!("{:.2}", flops_per_cycle)),
//                 ("Tot. FLOP".to_string(), format!("{:.2}", flops)),
//                 ("Tot. IO FLOP".to_string(), format!("{:.2}", total_size_io)),
//                 ("FLOPS per IO byte".to_string(), format!("{:.2}", flops_per_byte)),
//                 ("Max. IO per cycle".to_string(), format!("{}", max_bandwidth)),
//                 ("Tot. MOPS".to_string(), format!("{}", meta_ops)),
//                 ("MOPS per FLOP".to_string(), format!("{:.2}", meta_ops as f64 / flops as f64)),
//                 ("Max. channel utilization".to_string(), format!("{:.2}", rel_activity.values().cloned().fold(f64::MIN, f64::max))),
//                 ("Min. channel utilization".to_string(), format!("{:.2}", rel_activity.values().cloned().fold(f64::MAX, f64::min))),
//                 ("Resources".to_string(), format!("{:.2}", area)),
//                 ("Tot. cycles".to_string(), format!("{:.2}", summary.elapsed_cycles().unwrap())),
//                 ("Cycles per second".to_string(), format!("{:.2}", summary.elapsed_cycles().unwrap() as f64 / duration.as_secs_f64())),
//             ]);
//         dot_gen.write_dot_graph(format!("evaluation_results/rope_hardware_annotated_{}.dot", iteration_index).as_str());

//         // have to map over all instances of the pcu's start and end times, then graph them
//         let start_end_pcu = crate::compiler::hwlib::pcu::PCU_START_END_MAP.iter().map(|entry| (*entry.key(), *entry.value())).collect();
//         node_usage_graph(start_end_pcu, "evaluation_results/rope/node_start_and_end_times.png");
        
//         let start_end_pmu : HashMap<usize, (u64, u64)>= crate::compiler::hwlib::primitive_pmu::PMU_START_END_MAP.iter().map(|entry| (*entry.key(), *entry.value())).collect();
//         println!("Number of elements in start_end_pmu: {}", start_end_pmu.len());
//         node_usage_graph(start_end_pmu, "evaluation_results/rope/pmu_node_start_and_end_times.txt");

//         // Error out if the simulation failed
//         Ok(bottleneck_edges)
//     }

//     fn rope_testbench<'a>() -> (
//         ArcArray<f64, Ix3>,
//         ArcArray<f64, Ix3>,
//         ArcArray<f64, Ix3>,
//         ArcArray<f64, Ix3>
//     )
//     {
//         type ValType = f64;
//         type StopType = u8;
//         type IndexType = i32;

//         let q: ArcArray<ValType, Ix3> = ArcArray::from_shape_vec(
//             (2, 4, 4),
//             vec![
//                 1., 2., 3., 4., 5., 6., 7., 8., 9., 10., 11., 12., 13., 14., 15., 16., 1., 2., 3.,
//                 4., 5., 6., 7., 8., 9., 10., 11., 12., 13., 14., 15., 16.,
//             ],
//         )
//         .unwrap();
//         let k: ArcArray<ValType, Ix3> = ArcArray::from_shape_vec(
//             (2, 2, 4),
//             vec![
//                 1., 2., 3., 4., 5., 6., 7., 8., 9., 10., 11., 12., 13., 14., 15., 16.,
//             ],
//         )
//         .unwrap();

//         let gold_q: ArcArray<ValType, Ix3> = ArcArray::from_shape_vec(
//             (2, 4, 4),
//             vec![
//                 1.0000, 2.0000, 3.0000, 4.0000, 5.0000, 6.0000, 7.0000, 8.0000, 9.0000, 10.0000,
//                 11.0000, 12.0000, 13.0000, 14.0000, 15.0000, 16.0000, -1.1426, 1.9221, 2.9873,
//                 4.0095, -2.3473, 7.4492, 6.9747, 8.0221, -3.5520, 12.9763, 10.9620, 12.0347,
//                 -4.7567, 18.5034, 14.9493, 16.0474,
//             ],
//         )
//         .unwrap();
//         let gold_k: ArcArray<ValType, Ix3> = ArcArray::from_shape_vec(
//             (2, 2, 4),
//             vec![
//                 1.0000, 2.0000, 3.0000, 4.0000, 5.0000, 6.0000, 7.0000, 8.0000, -3.5520, 12.9763,
//                 10.9620, 12.0347, -4.7567, 18.5034, 14.9493, 16.0474,
//             ],
//         )
//         .unwrap();

//         (q, k, gold_q, gold_k)

//     } 

//     fn build_tb(
//         q: ArrayBase<OwnedArcRepr<f64>, Dim<[usize; 3]>>,
//         k: ArrayBase<OwnedArcRepr<f64>, Dim<[usize; 3]>>,
//         gold_q: ArrayBase<OwnedArcRepr<f64>, Dim<[usize; 3]>>,
//         gold_k: ArrayBase<OwnedArcRepr<f64>, Dim<[usize; 3]>>,
//         mut senders: HashMap<ChannelID, Sender<ScalarVec>>, 
//         io: &RopeProgramIO, 
//         mut receivers: HashMap<ChannelID, Receiver<ScalarVec>>, 
//         pgm: &mut ProgramBuilder<'_>
//     ) {
//         type ValType = f64;
//         type StopType = u8;
//         type IndexType = i32;

//         // let (in_q_snd, in_q_rcv) = pgm.unbounded();
//         // let (in_k_snd, in_k_rcv) = pgm.unbounded();

//         let tb_gen1 = || {
//             Buffer::new(q.into_dyn())
//                     .to_elem_iter::<StopType>()
//                     .collect::<Vec<_>>()
//                     .into_iter()
//         };

//         let tb_gen2 = || {
//             Buffer::new(k.into_dyn())
//                     .to_elem_iter::<StopType>()
//                     .collect::<Vec<_>>()
//                     .into_iter()
//         };

//         let tb_check1 = || {
//             Buffer::new(gold_q.into_dyn())
//                 .to_elem_iter::<usize>()
//                 .collect::<Vec<_>>()
//                 .into_iter()
//         };

//         let tb_check2 = || {
//             Buffer::new(gold_k.into_dyn())
//                 .to_elem_iter::<usize>()
//                 .collect::<Vec<_>>()
//                 .into_iter()
//         };

//         let tb_gen1 = tb_gen1().map(|x| 
//             match x {
//                 Elem::Val(x) => ScalarVec { data: vec![Scalar::FP32(x as f32)]},
//                 Elem::Stop(x) => ScalarVec { data: vec![Scalar::StopToken(x as usize)]},
//             });
    
//         let tb_gen2 = tb_gen2().map(|x| 
//             match x {
//                 Elem::Val(x) => ScalarVec {data: vec![Scalar::FP32(x as f32)] },
//                 Elem::Stop(x) => ScalarVec {data: vec![Scalar::StopToken(x as usize)] },
//             });

//         let tb_check1 = tb_check1().map(|x| 
//             match x {
//                 Elem::Val(x) => ScalarVec {data: vec![Scalar::FP32(x as f32)] },
//                 Elem::Stop(x) => ScalarVec {data: vec![Scalar::StopToken(x as usize)] },
//             });

//         let tb_check2 = tb_check2().map(|x| 
//             match x {
//                 Elem::Val(x) => ScalarVec {data: vec![Scalar::FP32(x as f32)] },
//                 Elem::Stop(x) => ScalarVec {data: vec![Scalar::StopToken(x as usize)] },
//             });

//         let generator_1 = GeneratorContext::new(|| tb_gen1.into_iter(), senders.remove(&io.q_rcv_id).unwrap());
//         let generator_2 = GeneratorContext::new(|| tb_gen2.into_iter(), senders.remove(&io.k_rcv_id).unwrap());

//         let checker1 = ApproxCheckerContext::new(|| tb_check1.into_iter(), receivers.remove(&io.out_q_snd_id).unwrap(), |x, y| {
//             let x = x.data[0];
//             let y = y.data[0];
    
//             match (x, y) {
//                 (Scalar::FP32(x), Scalar::FP32(y)) => (x-y).abs() < 0.0001,
//                 (Scalar::StopToken(x), Scalar::StopToken(y)) => x == y,
//                 _ => panic!("Unexpected: {:?} {:?}", x, y)
//             }
//         });

//         let checker2 = ApproxCheckerContext::new(|| tb_check2.into_iter(), receivers.remove(&io.out_k_snd_id).unwrap(), |x, y| {
//             let x = x.data[0];
//             let y = y.data[0];
    
//             match (x, y) {
//                 (Scalar::FP32(x), Scalar::FP32(y)) => (x-y).abs() < 0.0001,
//                 (Scalar::StopToken(x), Scalar::StopToken(y)) => x == y,
//                 _ => panic!("Unexpected: {:?} {:?}", x, y)
//             }
//         });

//         pgm.add_child(generator_1);
//         pgm.add_child(generator_2);
//         pgm.add_child(checker1);
//         pgm.add_child(checker2);

//         // let (out_q_snd, out_q_rcv) = pgm.unbounded();
//         // let (out_k_snd, out_k_rcv) = pgm.unbounded();
//         // pgm = rope::rope::<ValType, StopType, IndexType>(
//         //     ctx, in_q_rcv, in_k_rcv, out_q_snd, out_k_snd, 4, 2, 4, 2, 100000.0,
//         // );

//         // // Checker Func 1
//         // let checker1 = ApproxCheckerContext::new(
//         //     || {
//         //         Buffer::new(gold_q.into_dyn())
//         //             .to_elem_iter::<StopType>()
//         //             .collect::<Vec<_>>()
//         //             .into_iter()
//         //     },
//         //     out_q_rcv,
//         //     checker,
//         // );

//         // // Checker Func 2
//         // let checker2 = ApproxCheckerContext::new(
//         //     || {
//         //         Buffer::new(gold_k.into_dyn())
//         //             .to_elem_iter::<StopType>()
//         //             .collect::<Vec<_>>()
//         //             .into_iter()
//         //     },
//         //     out_k_rcv,
//         //     checker,
//         // );

//     }
    
//     #[test]
//     fn lower_and_optimize_attention() {
//         let (nodes, io) = run_compiler_passes();
//         let mut simd_map = HashMap::new();
//         let max_area = 50000.0;

//         // const MAX_ITERATIONS: usize = 20;
//         const MAX_ITERATIONS: usize = 1;

//         for i in 0..MAX_ITERATIONS {
//             let result = evaluation_iteration(&nodes, &io, &mut simd_map, max_area, i);
           
//             let bottlenecks = match result {
//                 Ok(b) => b,
//                 Err(_) => break,
//             };
            
//             bottlenecks.iter().for_each(|b| {
//                 simd_map.insert(b.clone(), simd_map.get(b).unwrap_or(&1) * 2);
//             });
//         }
//     }
// }
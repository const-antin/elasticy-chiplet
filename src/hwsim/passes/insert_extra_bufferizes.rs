use dam::channel::ChannelID;

use crate::hwsim::graph::nodes::{Bufferize, Flatten, Node, next_id};

pub struct InsertExtraBufferizesPass {
}

// The pass currently assumes it runs before packing. You might want to move it to running afterwards. 
// For that, move it in `parse_and_compile` at the bottom of this file.

impl InsertExtraBufferizesPass {
    pub fn run(graph: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
        let mut new_graph: Vec<Box<dyn Node>> = Vec::with_capacity(graph.len());

        for node in graph {


            // Simple example of how to insert a bufferize node before a flatten node.
            
            if let Some(flatten_node) = node.as_any().downcast_ref::<Flatten>() {
                let input = node.get_inputs().get(0).cloned().unwrap_or_else(|| panic!("Flatten should have input!"));
                let output = node.get_outputs().get(0).cloned().unwrap_or_else(|| panic!("Flatten should have output!"));

                let intermediate = ChannelID::new();
                let backloop = ChannelID::new();
                let bufferize_node = Box::new(Bufferize::new_inlined_streamify(vec![input], vec![intermediate], vec![backloop], vec![backloop], 1, vec![], false, None, next_id()));
                new_graph.push(bufferize_node);
                // Always push the original node as well, to keep the graph structure.
                new_graph.push(Box::new(Flatten::new(intermediate, output, flatten_node.ranks.clone())));
            } else {
                // Not a Flatten node, just append as is.
                new_graph.push(node);
            }
        }

        new_graph
    }
}

mod test {
    use crate::hwsim::dot::graph_dot::DotGenerator;
    use crate::simple_step_perf_parser::{
        prepare_graph_for_packing, run_packing, write_packing_dot, write_packing_summary,
        run_bluespec_codegen,
    };

    use super::*;

    // ======== Dynamic Tiling (MoE) ========
    #[test]
    fn parse_and_compile_mixtral_dynamic() {
        let file_name = "examples/small_mixtral_dyn_tile_b64_1103.pb";
        parse_and_compile(file_name);
    }

    #[test]
    fn parse_and_compile_small_mixtral_16_static() {
        let file_name = "examples/small_mixtral_static_16_b64_1103.pb";
        parse_and_compile(file_name);
    }

    #[test]
    fn parse_and_compile_small_mixtral_64_static() {
        let file_name = "examples/small_mixtral_static_64_b64_1103.pb";
        parse_and_compile(file_name);
    }

    #[test]
    fn parse_and_compile_attention_dynamic_seq_length() {
        let file_name = "examples/attention_dynamic_seq_len.pb";
        parse_and_compile(file_name);
    }

    #[test]
    fn parse_and_compile_simple_gemm() {
        let file_name = "examples/simple_gemm_hwsim_1103.pb";
        parse_and_compile(file_name);
    }

    #[test]
    fn parse_and_compile_paper_example() {
        let file_name = "examples/simple_plot_example.pb";
        parse_and_compile(file_name);
    }

    #[test]
    fn parse_and_compile_partition() {
        let file_name = "examples/simple_partition_1101.pb";
        parse_and_compile(file_name);
    }

    #[test]
    fn parse_and_compile_reassemble() {
        let file_name = "examples/simple_reassemble_1101.pb";
        parse_and_compile(file_name);
    }

    fn parse_and_compile(file_name: &str) {
        let hardware_tile_size = 16;
        println!("Testing with InsertExtraBufferizes: {}...", file_name);

        // 1. Load, parse, downtile, and run cleanup passes
        let nodes = prepare_graph_for_packing(file_name);

        // 2. Write DOT graph before inserting extra bufferizes
        DotGenerator::write_dot_graph(
            &nodes,
            None,
            &format!("{}_before_extra_bufferizes.dot", file_name),
            false,
        );
        println!("Wrote {}_before_extra_bufferizes.dot", file_name);

        // 3. Insert extra bufferizes
        let nodes = InsertExtraBufferizesPass::run(nodes);
        println!("Ran InsertExtraBufferizesPass");
        DotGenerator::write_dot_graph(
            &nodes,
            None,
            &format!("{}_after_extra_bufferizes.dot", file_name),
            false,
        );
        println!("Wrote {}_after_extra_bufferizes.dot", file_name);

        // 4. Run packing (after bufferize insertion)
        let (nodes, packed_groups) =
            run_packing(nodes, "packing_sweep_results_multi_detailed.csv");

        // 5. Write packing visualizations
        write_packing_dot(file_name, &nodes, &packed_groups);
        write_packing_summary(file_name, &packed_groups);

        // 6. Generate templates + Bluespec codegen
        run_bluespec_codegen(file_name, hardware_tile_size, &nodes, &packed_groups);

        println!("Parser test completed successfully!");
    }
}

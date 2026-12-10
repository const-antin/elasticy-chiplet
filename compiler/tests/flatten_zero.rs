use dam::channel::ChannelID;
use compiler::compiler::{
    graph::nodes::{Flatten, Node},
    passes::config_gen::config::{collect_meta_cfg_for_group, MetaCfg},
};
use std::collections::HashMap;

#[test]
fn encoded_flatten_preserves_saturating_stop_tokens() {
    // BSV subtracts in UInt#(4); rank zero must never turn st=0 into 15.
    for logical_rank in 0usize..16 {
        let input = ChannelID::new();
        let output = ChannelID::new();
        let node = Flatten::new(input, output, vec![logical_rank]);
        let id = node.get_id();
        let nodes: Vec<Box<dyn Node>> = vec![Box::new(node)];
        let configs = collect_meta_cfg_for_group(
            &nodes, &[0], &HashMap::from([(output, 1)]), &HashMap::from([(input, 0)]),
        );
        let MetaCfg::Flatten { rank, .. } = configs[&id] else { panic!("missing Flatten") };
        for st in 0u32..16 {
            let hardware_st = if st >= rank { st.wrapping_sub(1) & 15 } else { st };
            let dfsim_st = if st >= logical_rank as u32 { st.saturating_sub(1) } else { st };
            assert_eq!(hardware_st, dfsim_st, "logical rank {logical_rank}, st {st}");
        }
    }
}
